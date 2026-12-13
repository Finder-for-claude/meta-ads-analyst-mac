"""Comprobación de binarios de macOS (Mach-O) sin necesitar un Mac.

El empaquetador lo usa para asegurarse de que todo el código que va en el paquete puede ejecutarse en un Mac:

- en Apple Silicon (arm64), macOS no ejecuta código sin firmar: cada binario debe llevar una firma (aunque sea
  «ad hoc», la que pone el enlazador de Apple) y esa firma tiene que corresponder al contenido. Aquí se recalculan
  los hashes de todas las páginas del código y se comparan con los de la firma;
- la versión mínima de macOS de cada binario (LC_BUILD_VERSION) no puede ser mayor que la que admite la app;
- las bibliotecas que carga cada binario tienen que ser del sistema o ir dentro del propio paquete.

Formato: <mach-o/loader.h>, <mach-o/fat.h> y <Kernel/kern/cs_blobs.h> (estructuras en big-endian para la firma).
"""
from __future__ import annotations

import hashlib
import plistlib
import struct
from dataclasses import dataclass, field
from pathlib import Path

FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
MH_MAGIC_64 = 0xFEEDFACF
CPU_ARM64 = 0x0100000C
CPU_X86_64 = 0x01000007
ARCH_NAMES = {CPU_ARM64: "arm64", CPU_X86_64: "x86_64"}

LC_CODE_SIGNATURE = 0x1D
LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_MACOSX = 0x24
DYLIB_COMMANDS = {0xC, 0x80000018, 0x8000001F, 0x20, 0x80000023}  # load, weak, reexport, lazy, upward

CSMAGIC_EMBEDDED_SIGNATURE = 0xFADE0CC0
CSMAGIC_CODEDIRECTORY = 0xFADE0C02
CSSLOT_CODEDIRECTORY = 0
CSSLOT_REQUIREMENTS = 2
CSSLOT_ALTERNATE = range(0x1000, 0x1005)
SPECIAL_INFO_PLIST = 1
SPECIAL_REQUIREMENTS = 2
SPECIAL_RESOURCES = 3
CS_ADHOC = 0x2
CS_LINKER_SIGNED = 0x20000
HASH_TYPES = {1: "sha1", 2: "sha256", 3: "sha256"}  # 3 = sha256 truncado a 20 bytes

SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")
RELATIVE_PREFIXES = ("@rpath/", "@loader_path/", "@executable_path/")


def is_macho(head: bytes) -> bool:
    if len(head) < 4:
        return False
    big = struct.unpack(">I", head[:4])[0]
    little = struct.unpack("<I", head[:4])[0]
    return big in (FAT_MAGIC, FAT_MAGIC_64) or little == MH_MAGIC_64


@dataclass
class Slice:
    arch: str
    minos: str | None = None
    signed: bool = False
    adhoc: bool = False
    linker_signed: bool = False
    signature_ok: bool = False
    problem: str | None = None
    dylibs: list[str] = field(default_factory=list)
    rpaths: list[str] = field(default_factory=list)
    identifier: str | None = None
    hash_name: str | None = None
    hash_size: int = 0
    special: dict[int, bytes] = field(default_factory=dict)  # hashes de los «special slots» (Info.plist, etc.)
    blobs: dict[int, bytes] = field(default_factory=dict)    # blobs de la firma por tipo (requisitos, etc.)


def _version(v: int) -> str:
    return f"{v >> 16}.{(v >> 8) & 0xFF}.{v & 0xFF}"


def _check_signature(data: bytes, sl: Slice, dataoff: int, datasize: int) -> None:
    blob = data[dataoff:dataoff + datasize]
    if len(blob) < 12 or struct.unpack(">I", blob[:4])[0] != CSMAGIC_EMBEDDED_SIGNATURE:
        sl.problem = "firma ilegible"
        return
    _magic, _length, count = struct.unpack(">III", blob[:12])
    directories = []
    for i in range(count):
        slot_type, offset = struct.unpack(">II", blob[12 + 8 * i:20 + 8 * i])
        if slot_type == CSSLOT_CODEDIRECTORY or slot_type in CSSLOT_ALTERNATE:
            directories.append(offset)
        else:
            length = struct.unpack(">I", blob[offset + 4:offset + 8])[0]
            sl.blobs[slot_type] = blob[offset:offset + length]
    if not directories:
        sl.problem = "la firma no tiene CodeDirectory"
        return
    for number, cd_offset in enumerate(directories):  # el principal y los alternativos (otros hashes)
        cd = blob[cd_offset:]
        magic, _length, _version_cd, flags, hash_offset, ident, n_special, n_code, code_limit = struct.unpack(
            ">IIIIIIIII", cd[:36])
        hash_size, hash_type, _platform, page_shift = struct.unpack(">BBBB", cd[36:40])
        if magic != CSMAGIC_CODEDIRECTORY:
            sl.problem = "CodeDirectory no válido"
            return
        algo = HASH_TYPES.get(hash_type)
        if algo is None:
            sl.problem = f"tipo de hash desconocido ({hash_type})"
            return
        page = 1 << page_shift if page_shift else code_limit
        for n in range(n_code):
            start = n * page
            chunk = data[start:min(start + page, code_limit)]
            expected = cd[hash_offset + n * hash_size:hash_offset + (n + 1) * hash_size]
            if hashlib.new(algo, chunk).digest()[:hash_size] != expected:
                sl.problem = f"la firma no corresponde al contenido (página {n})"
                return
        if n_code * page < code_limit:
            sl.problem = "la firma no cubre todo el código"
            return
        if number == 0 or algo == "sha256" and sl.hash_name != "sha256":
            sl.signed = True
            sl.adhoc = bool(flags & CS_ADHOC)
            sl.linker_signed = bool(flags & CS_LINKER_SIGNED)
            sl.identifier = cd[ident:cd.index(b"\0", ident)].decode("utf-8", "replace")
            sl.hash_name, sl.hash_size = algo, hash_size
            sl.special = {i: cd[hash_offset - i * hash_size:hash_offset - (i - 1) * hash_size]
                          for i in range(1, n_special + 1)}
    sl.signature_ok = True


def _parse_thin(data: bytes) -> Slice:
    magic, cputype, _sub, _ftype, ncmds, _sizeofcmds, _flags, _res = struct.unpack("<IiiIIIII", data[:32])
    if magic != MH_MAGIC_64:
        raise ValueError("no es un Mach-O de 64 bits")
    sl = Slice(arch=ARCH_NAMES.get(cputype & 0xFFFFFFFF, hex(cputype & 0xFFFFFFFF)))
    off = 32
    sig = None
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack("<II", data[off:off + 8])
        if cmd == LC_CODE_SIGNATURE:
            sig = struct.unpack("<II", data[off + 8:off + 16])
        elif cmd == LC_BUILD_VERSION:
            _platform, minos = struct.unpack("<II", data[off + 8:off + 16])
            sl.minos = _version(minos)
        elif cmd == LC_VERSION_MIN_MACOSX:
            sl.minos = _version(struct.unpack("<I", data[off + 8:off + 12])[0])
        elif cmd in DYLIB_COMMANDS or cmd == 0x8000001C:  # dylibs y LC_RPATH
            name_off = struct.unpack("<I", data[off + 8:off + 12])[0]
            raw = data[off + name_off:off + cmdsize]
            name = raw.split(b"\0", 1)[0].decode("utf-8", "replace")
            (sl.rpaths if cmd == 0x8000001C else sl.dylibs).append(name)
        off += cmdsize
    if sig is None:
        sl.problem = "sin firma"
    else:
        _check_signature(data, sl, *sig)
    return sl


def analyze(data: bytes) -> list[Slice]:
    big = struct.unpack(">I", data[:4])[0]
    if big in (FAT_MAGIC, FAT_MAGIC_64):
        n = struct.unpack(">I", data[4:8])[0]
        slices = []
        for i in range(n):
            if big == FAT_MAGIC:
                _cpu, _sub, offset, size, _align = struct.unpack(">iiIII", data[8 + 20 * i:28 + 20 * i])
            else:
                _cpu, _sub, offset, size, _align, _res = struct.unpack(">iiQQII", data[8 + 32 * i:40 + 32 * i])
            slices.append(_parse_thin(data[offset:offset + size]))
        return slices
    return [_parse_thin(data)]


def _ver_tuple(v: str) -> tuple[int, int, int]:
    parts = [int(x) for x in v.split(".")] + [0, 0, 0]
    return parts[0], parts[1], parts[2]


def problems(path: str, data: bytes, max_minos: str, inside: set[str] | None = None) -> list[str]:
    """Problemas de un binario para ejecutarse en macOS `max_minos` o posterior (lista vacía = correcto).

    `inside`: nombres de las bibliotecas que van dentro del paquete (para las rutas @rpath/@loader_path)."""
    found = []
    for sl in analyze(data):
        tag = f"{path} [{sl.arch}]"
        if sl.arch == "arm64" and not sl.signature_ok:
            found.append(f"{tag}: {sl.problem or 'firma no válida'} (Apple Silicon no lo ejecutaría)")
        elif sl.signed and not sl.signature_ok:
            found.append(f"{tag}: {sl.problem}")
        if sl.minos and _ver_tuple(sl.minos) > _ver_tuple(max_minos):
            found.append(f"{tag}: necesita macOS {sl.minos} (la app admite desde {max_minos})")
        for lib in sl.dylibs:
            if lib.startswith(SYSTEM_PREFIXES):
                continue
            if lib.startswith(RELATIVE_PREFIXES) and (inside is None or lib.rsplit("/", 1)[-1] in inside):
                continue
            found.append(f"{tag}: carga una biblioteca que no está en el paquete ni en macOS: {lib}")
    return found


# ------------------------------------------------------------------------------------------- firma de la app


def _digest(name: str, size: int, data: bytes) -> bytes:
    return hashlib.new(name, data).digest()[:size]


def verify_bundle(app: Path) -> list[str]:
    """Comprueba la firma de una app (.app) como `codesign --verify --strict`: la del ejecutable principal (cada
    arquitectura), que esa firma corresponda a este Info.plist y a esta lista de recursos, y que la lista de
    recursos (_CodeSignature/CodeResources) corresponda a todos los archivos de la app. Lista vacía = correcta."""
    contents = app / "Contents"
    found: list[str] = []
    info_bytes = (contents / "Info.plist").read_bytes()
    info = plistlib.loads(info_bytes)
    exe = contents / "MacOS" / info["CFBundleExecutable"]
    resources_path = contents / "_CodeSignature" / "CodeResources"
    if not resources_path.exists():
        return ["falta _CodeSignature/CodeResources (la app no está firmada)"]
    resources_bytes = resources_path.read_bytes()
    for sl in analyze(exe.read_bytes()):
        tag = f"{exe.name} [{sl.arch}]"
        if not sl.signature_ok:
            found.append(f"{tag}: {sl.problem or 'sin firma'}")
            continue
        if sl.linker_signed:
            found.append(f"{tag}: solo tiene la firma del enlazador (macOS diría que la app está dañada)")
        if sl.identifier != info["CFBundleIdentifier"]:
            found.append(f"{tag}: identificador {sl.identifier!r} distinto de {info['CFBundleIdentifier']!r}")
        checks = {SPECIAL_INFO_PLIST: ("Info.plist", info_bytes), SPECIAL_RESOURCES: ("CodeResources", resources_bytes)}
        if CSSLOT_REQUIREMENTS in sl.blobs:
            checks[SPECIAL_REQUIREMENTS] = ("requisitos", sl.blobs[CSSLOT_REQUIREMENTS])
        for slot, (what, data) in checks.items():
            if sl.special.get(slot) != _digest(sl.hash_name, sl.hash_size, data):
                found.append(f"{tag}: la firma no corresponde a {what}")

    listed = plistlib.loads(resources_bytes)
    files2 = listed.get("files2", {})
    actual = {}
    for path in contents.rglob("*"):
        rel = path.relative_to(contents).as_posix()
        if path.is_file() and not rel.startswith("_CodeSignature/") and rel not in ("Info.plist", "PkgInfo") \
                and path != exe:
            actual[rel] = path
    for rel, path in actual.items():
        entry = files2.get(rel)
        expected = entry.get("hash2") if isinstance(entry, dict) else None
        if expected is None:
            found.append(f"{rel}: no está en la lista firmada de recursos")
        elif expected != hashlib.sha256(path.read_bytes()).digest():
            found.append(f"{rel}: no corresponde a la lista firmada de recursos")
    for rel in files2:
        if rel not in actual:
            found.append(f"{rel}: está en la lista firmada pero no en la app")
    for rel, entry in listed.get("files", {}).items():
        digest = entry.get("hash") if isinstance(entry, dict) else entry
        if rel in actual and isinstance(digest, bytes) and digest != hashlib.sha1(actual[rel].read_bytes()).digest():
            found.append(f"{rel}: no corresponde a la lista firmada de recursos (sha1)")
    return found
