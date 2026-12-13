"""Genera el paquete para clientes de macOS: entrega/Meta Ads Analyst <versión> (Mac).zip.

Se ejecuta en Windows con el Python del proyecto principal (empaquetar-mac.bat). Toma el programa de la carpeta
«Meta Ads Analyst» (o de la variable MAA_PROYECTO): el mismo código que la versión de Windows. El zip contiene:

    Meta Ads Analyst.app/              la app (Apple Silicon e Intel, macOS 11 o posterior)
      Contents/Info.plist
      Contents/MacOS/MetaAdsAnalyst    lanzador (lanzador/main.m, compilado en un Mac o en GitHub Actions)
      Contents/Resources/
        AppIcon.icns
        version.txt                    versión y compilación («1.0.8 20261213-120000»)
        programa.tar.gz                arrancar.py, backend/app y frontend/dist (igual en los dos tipos de Mac)
        python-arm64.tar.gz            Python 3.13 para Apple Silicon con las dependencias
        python-x86_64.tar.gz           Python 3.13 para Mac con Intel con las dependencias
      Contents/_CodeSignature/         firma ad hoc de la app (rcodesign): sin ella, macOS diría que está dañada
    LEEME.txt

La primera vez, la app instala programa.tar.gz y el Python de su procesador en
~/Library/Application Support/Meta Ads Analyst (programa)/<versión>. Los datos del usuario van en
~/Library/Application Support/Meta Ads Analyst y se conservan al actualizar.

Lo que se descarga (una vez; se guarda en «herramientas» y se comprueba su SHA-256):
- Python para macOS de python-build-standalone (Astral, GitHub);
- las dependencias para macOS de PyPI, en las mismas versiones que el entorno del proyecto (.venv);
- rcodesign (apple-platform-rs, GitHub), que firma la app desde Windows.

Antes de comprimir se comprueba que todo el código de macOS está firmado y es correcto (macho.py), que ningún
binario necesita una versión de macOS posterior a la 11 y que el paquete no lleva datos de este equipo.

Opciones: --pruebas  genera además entrega/pruebas-mac-<versión>.tar.gz (las pruebas del servidor, para los
                     Mac de GitHub Actions).
"""
from __future__ import annotations

import argparse
import compileall
import hashlib
import io
import os
import plistlib
import py_compile
import re
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
import zipfile
from importlib import metadata
from pathlib import Path, PurePosixPath

from packaging.markers import default_environment
from packaging.requirements import Requirement
from packaging.utils import canonicalize_name, parse_wheel_filename

import macho

HERE = Path(__file__).resolve().parent
SOURCE = Path(os.environ.get("MAA_PROYECTO") or HERE.parent / "Meta Ads Analyst").resolve()
TOOLS = HERE / "herramientas"
OUT = HERE / "entrega"
NAME = "Meta Ads Analyst"
APP = f"{NAME}.app"
EXECUTABLE = "MetaAdsAnalyst"
MIN_MACOS = "11.0"

# Python para macOS (https://github.com/astral-sh/python-build-standalone/releases/tag/20261211). Misma versión
# menor que el Python del proyecto: los .pyc se generan aquí y tienen que valer allí.
PBS_RELEASE = "20261211"
PY_VERSION = "3.13.18"
PY_MINOR = "3.13"
PYTHONS = {  # arquitectura de macOS: (nombre en python-build-standalone, SHA-256 publicado en SHA256SUMS)
    "arm64": ("aarch64", "137a78fae17e63f1e099bb4efb721bcdd71325ad56bb2d548611a641e794f26f"),
    "x86_64": ("x86_64", "12948b9d71fc1e7818bb5087dd17a0a04fd8e293eab2d9a6603ad97c557c1430"),
}
WHEEL_PLATFORMS = {"arm64": "macosx_11_0_arm64", "x86_64": "macosx_11_0_x86_64"}

# rcodesign (https://github.com/indygreg/apple-platform-rs/releases/tag/apple-codesign%2F0.29.0)
RCODESIGN_VERSION = "0.29.0"
RCODESIGN_ZIP = f"apple-codesign-{RCODESIGN_VERSION}-x86_64-pc-windows-msvc.zip"
RCODESIGN_SHA256 = "54bb500e2da7a8de02fcae0f331d1cac6e6d7173b4281042ff9c528ba3159aaa"

# Dependencias que uvicorn pediría en macOS pero que la app no usa: el servidor usa el bucle asyncio estándar
# (loop="asyncio" en app/__main__.py), igual que en Windows.
SKIP_DEPENDENCIES = {"uvloop"}

# Python: solo lo necesario para ejecutar el servidor.
PY_BIN = {"python3.13", "python3", "python"}
LIB_SKIP = {"site-packages", "test", "tkinter", "idlelib", "turtledemo", "ensurepip", "pydoc_data",
            "config-3.13-darwin", "turtle.py", "__pycache__", "__phello__", "_pyrepl"}
DYNLOAD_SKIP = re.compile(r"^(_tkinter|_xxtestfuzz|xxsubtype)\.")
# Lo que nunca puede acabar en el paquete (datos y secretos de este equipo, material de desarrollo).
FORBIDDEN = re.compile(r"(^|/)(data|\.venv|node_modules|\.git|tests|src)/|(^|/)\.env|\.db$|\.db-wal$|"
                       r"\.sqlite|\.log$", re.IGNORECASE)


def info(msg: str) -> None:
    print(f"  · {msg}", flush=True)


def fail(msg: str) -> None:
    print(f"\n  ERROR: {msg}\n", flush=True)
    sys.exit(1)


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url: str, target: Path, expected: str) -> None:
    """Descarga un archivo (si no está ya) y comprueba su SHA-256."""
    if target.exists() and sha256(target) == expected:
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    info(f"Descargando {target.name}…")
    tmp = target.with_name(target.name + ".descargando")
    request = urllib.request.Request(url, headers={"User-Agent": "empaquetador-mac"})
    with urllib.request.urlopen(request, timeout=120) as resp, tmp.open("wb") as out:
        shutil.copyfileobj(resp, out)
    got = sha256(tmp)
    if got != expected:
        tmp.unlink()
        fail(f"{target.name} no coincide con el publicado (SHA-256 {got}, se esperaba {expected}).")
    tmp.replace(target)


def app_version() -> str:
    text = (SOURCE / "backend" / "app" / "config.py").read_text(encoding="utf-8")
    found = re.search(r'^APP_VERSION = "([^"]+)"', text, re.MULTILINE)
    if not found or not re.fullmatch(r"[0-9A-Za-z._-]+", found.group(1)):
        fail("No se encuentra APP_VERSION en backend/app/config.py.")
    return found.group(1)


# --------------------------------------------------------------------------- Python y dependencias para macOS


def python_archive(arch: str) -> Path:
    pbs_arch, digest = PYTHONS[arch]
    name = f"cpython-{PY_VERSION}+{PBS_RELEASE}-{pbs_arch}-apple-darwin-install_only.tar.gz"
    url = (f"https://github.com/astral-sh/python-build-standalone/releases/download/{PBS_RELEASE}/"
           + name.replace("+", "%2B"))
    target = TOOLS / "python" / name
    download(url, target, digest)
    return target


def darwin_environment(arch: str) -> dict[str, str]:
    env = dict(default_environment())
    env.update(sys_platform="darwin", platform_system="Darwin", os_name="posix", platform_machine=arch,
               platform_release="", platform_version="", implementation_name="cpython",
               platform_python_implementation="CPython", python_version=PY_MINOR, python_full_version=PY_VERSION)
    return env


def closure(roots: list[Requirement]) -> dict[str, metadata.Distribution]:
    """Las distribuciones instaladas en el entorno del proyecto que piden `roots` en macOS (Apple Silicon e Intel),
    con todas sus dependencias."""
    found: dict[str, metadata.Distribution] = {}
    for arch in PYTHONS:
        env = darwin_environment(arch)
        pending = [(r, frozenset(r.extras)) for r in roots]
        seen: set[tuple[str, frozenset[str]]] = set()
        while pending:
            req, extras = pending.pop()
            key = (canonicalize_name(req.name), extras)
            if key in seen or key[0] in SKIP_DEPENDENCIES:
                continue
            seen.add(key)
            try:
                dist = metadata.distribution(req.name)
            except metadata.PackageNotFoundError:
                fail(f"Falta {req.name} en el entorno del proyecto (.venv): ábrelo una vez con scripts\\iniciar.bat.")
            if not req.specifier.contains(dist.version, prereleases=True):
                fail(f"{req.name} {dist.version} no cumple {req} (actualiza el entorno del proyecto).")
            found[key[0]] = dist
            for raw in dist.requires or []:
                sub = Requirement(raw)
                wanted = [{**env, "extra": e} for e in extras] or [{**env, "extra": ""}]
                if sub.marker is None or any(sub.marker.evaluate(w) for w in wanted):
                    pending.append((sub, frozenset(sub.extras)))
    return dict(sorted(found.items()))


def requirement_closure() -> dict[str, str]:
    """Nombre y versión de cada dependencia que necesita el servidor en macOS (las mismas versiones instaladas en
    el entorno del proyecto)."""
    roots = []
    for line in (SOURCE / "backend" / "requirements.txt").read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            roots.append(Requirement(line))
    return {name: dist.version for name, dist in closure(roots).items()}


def wheels(arch: str, pins: dict[str, str]) -> list[Path]:
    """Las ruedas (wheels) de PyPI para macOS de cada dependencia; pip comprueba sus hashes al descargarlas."""
    folder = TOOLS / "ruedas" / arch
    folder.mkdir(parents=True, exist_ok=True)

    def present() -> dict[str, Path]:
        have = {}
        for whl in folder.glob("*.whl"):
            name, version, _build, _tags = parse_wheel_filename(whl.name)
            if pins.get(name) == str(version):
                have[name] = whl
        return have

    have = present()
    missing = [f"{n}=={v}" for n, v in pins.items() if n not in have]
    if missing:
        info(f"Descargando de PyPI {len(missing)} dependencias para {arch}…")
        command = [sys.executable, "-m", "pip", "download", "--disable-pip-version-check", "--no-deps",
                   "--only-binary=:all:", "--platform", WHEEL_PLATFORMS[arch], "--python-version", PY_MINOR,
                   "--implementation", "cp", "--abi", f"cp{PY_MINOR.replace('.', '')}", "--abi", "abi3",
                   "--abi", "none", "--dest", str(folder), *missing]
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode != 0:
            fail("No se pudieron descargar las dependencias para macOS:\n" + result.stdout[-2000:] + result.stderr[-2000:])
        have = present()
    lost = [n for n in pins if n not in have]
    if lost:
        fail(f"No hay versión para macOS ({arch}) de: {', '.join(lost)}.")
    return [have[n] for n in pins]


def extract_wheel(whl: Path, site: Path) -> None:
    with zipfile.ZipFile(whl) as zf:
        for item in zf.infolist():
            if item.is_dir():
                continue
            parts = PurePosixPath(item.filename).parts
            if parts[0].endswith(".data"):
                if len(parts) < 3 or parts[1] not in ("purelib", "platlib"):
                    continue  # scripts, cabeceras y datos de instalación: no se usan
                parts = parts[2:]
            if "__pycache__" in parts or parts[-1].endswith(".pyc") or ".." in parts:
                continue
            target = site.joinpath(*parts)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(zf.read(item))


def unpack_python(archive: Path, dst: Path) -> tuple[dict[str, int], list[tarfile.TarInfo]]:
    """Copia de Python sin lo que no se usa. Devuelve los permisos de cada archivo y los enlaces simbólicos."""
    modes: dict[str, int] = {}
    links: list[tarfile.TarInfo] = []
    with tarfile.open(archive) as tar:
        for m in tar.getmembers():
            parts = PurePosixPath(m.name).parts
            if parts[0] != "python" or ".." in parts:
                continue
            rel = PurePosixPath(*parts)
            if len(parts) >= 3 and parts[1] == "bin":
                keep = parts[2] in PY_BIN
            elif len(parts) >= 3 and parts[1] == "lib":
                keep = parts[2] == f"python{PY_MINOR}" and (len(parts) < 4 or parts[3] not in LIB_SKIP)
                keep = keep and not (len(parts) == 5 and parts[3] == "lib-dynload" and DYNLOAD_SKIP.match(parts[4]))
                keep = keep and "__pycache__" not in parts
            else:
                keep = len(parts) <= 2 and parts[-1] in ("python", "bin", "lib")
            if not keep:
                continue
            if m.issym():
                links.append(m)
            elif m.isfile():
                target = dst.joinpath(*parts)
                target.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(m) as src:
                    target.write_bytes(src.read())
                modes[rel.as_posix()] = m.mode & 0o777
    return modes, links


def precompile(folder: Path, shown_as: str) -> None:
    """Compila todo de antemano, como en Windows. Con «unchecked hash» Python no compara fechas con los .py y no
    intenta reescribir los .pyc (la versión menor de Python es la misma: el formato es idéntico)."""
    ok = compileall.compile_dir(folder, quiet=2, workers=0, stripdir=str(folder), prependdir=shown_as,
                                invalidation_mode=py_compile.PycInvalidationMode.UNCHECKED_HASH)
    if not ok:
        fail(f"No se pudo compilar {folder}.")


# --------------------------------------------------------------------------- archivos .tar.gz


def add_tree(tar: tarfile.TarFile, root: Path, prefix: str, modes: dict[str, int], mtime: float) -> None:
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root).as_posix()
        name = f"{prefix}/{rel}" if prefix else rel
        ti = tarfile.TarInfo(name)
        ti.mtime, ti.uid, ti.gid, ti.uname, ti.gname = mtime, 0, 0, "", ""
        if path.is_dir():
            ti.type, ti.mode = tarfile.DIRTYPE, 0o755
            tar.addfile(ti)
            continue
        data = path.read_bytes()
        ti.size = len(data)
        ti.mode = modes.get(name, 0o755 if macho.is_macho(data[:4]) else 0o644)
        tar.addfile(ti, io.BytesIO(data))


def write_targz(target: Path, fill) -> None:
    tmp = target.with_name(target.name + ".tmp")
    with tarfile.open(tmp, "w:gz", compresslevel=9, format=tarfile.PAX_FORMAT) as tar:
        fill(tar)
    tmp.replace(target)


# --------------------------------------------------------------------------- comprobaciones


def check_program(prog: Path) -> list[str]:
    files = [p.relative_to(prog).as_posix() for p in prog.rglob("*") if p.is_file()]
    bad = [f for f in files if FORBIDDEN.search(f)]
    if bad:
        fail("El paquete contiene archivos que no deben salir de este equipo:\n    " + "\n    ".join(bad[:20]))
    for required in ("arrancar.py", "backend/app/__main__.py", "backend/app/analysis/parametros.json",
                     "frontend/dist/index.html"):
        if required not in files:
            fail(f"Falta {required} en el programa.")
    return files


def check_binaries(root: Path, arch: str) -> int:
    """Todo el código de macOS del Python de `arch`: de esa arquitectura, firmado si hace falta, para macOS 11 y
    sin bibliotecas que no estén en el paquete o en el sistema."""
    found: list[tuple[str, bytes]] = []
    names = set()
    for path in root.rglob("*"):
        if path.is_file():
            names.add(path.name)
            with path.open("rb") as f:
                if macho.is_macho(f.read(4)):
                    found.append((path.relative_to(root).as_posix(), path.read_bytes()))
    problems = []
    for rel, data in found:
        problems += macho.problems(rel, data, MIN_MACOS, names)
        if arch not in {s.arch for s in macho.analyze(data)}:
            problems.append(f"{rel}: no tiene código para {arch}")
    if problems:
        fail(f"Código de macOS ({arch}) que no funcionaría:\n    " + "\n    ".join(problems[:30]))
    if not found:
        fail(f"No hay ningún binario de macOS en el Python de {arch}.")
    return len(found)


# --------------------------------------------------------------------------- app


def rcodesign() -> Path:
    folder = TOOLS / "rcodesign"
    exe = folder / RCODESIGN_ZIP.removesuffix(".zip") / "rcodesign.exe"
    if exe.exists():
        return exe
    if not RCODESIGN_SHA256:
        fail(f"Falta rcodesign en {exe}.")
    archive = folder / RCODESIGN_ZIP
    url = ("https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F"
           f"{RCODESIGN_VERSION}/{RCODESIGN_ZIP}")
    download(url, archive, RCODESIGN_SHA256)
    with zipfile.ZipFile(archive) as zf:
        zf.extractall(folder)
    if not exe.exists():
        fail(f"El archivo {RCODESIGN_ZIP} no contiene rcodesign.exe.")
    return exe


def launcher() -> bytes:
    path = HERE / "lanzador" / EXECUTABLE
    if not path.exists():
        fail(f"Falta el lanzador compilado ({path}): se compila en GitHub Actions (lanzador.yml) o en un Mac con "
             "lanzador/compilar.sh.")
    data = path.read_bytes()
    if not macho.is_macho(data[:4]):
        fail(f"{path} no es un programa de macOS.")
    slices = macho.analyze(data)
    if {s.arch for s in slices} != {"arm64", "x86_64"}:
        fail(f"El lanzador debe ser universal (Apple Silicon e Intel): tiene {[s.arch for s in slices]}.")
    problems = macho.problems(EXECUTABLE, data, MIN_MACOS)
    if problems:
        fail("El lanzador no es válido:\n    " + "\n    ".join(problems))
    return data


def build_app(stage: Path, version: str, build: str, payloads: dict[str, Path]) -> Path:
    app = stage / APP
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Resources").mkdir()
    plist = (HERE / "lanzador" / "Info.plist").read_text(encoding="utf-8").replace("{version}", version)
    parsed = plistlib.loads(plist.encode("utf-8"))
    if parsed["CFBundleExecutable"] != EXECUTABLE or parsed["CFBundleShortVersionString"] != version:
        fail("lanzador/Info.plist no es válido.")
    (contents / "Info.plist").write_bytes(plist.encode("utf-8"))
    (contents / "PkgInfo").write_bytes(b"APPL????")
    (contents / "MacOS" / EXECUTABLE).write_bytes(launcher())
    shutil.copy2(HERE / "lanzador" / "AppIcon.icns", contents / "Resources" / "AppIcon.icns")
    (contents / "Resources" / "version.txt").write_text(f"{version} {build}\n", encoding="utf-8", newline="\n")
    for name, path in payloads.items():
        shutil.move(path, contents / "Resources" / name)
    return app


def sign(app: Path) -> None:
    """Firma ad hoc de la app entera. No es la firma de un desarrollador de Apple (el cliente confirma la apertura
    la primera vez), pero sin ella macOS no ejecuta la app en Apple Silicon y diría que está dañada."""
    exe = rcodesign()
    result = subprocess.run([str(exe), "sign", str(app)], capture_output=True, text=True)
    if result.returncode != 0:
        fail("No se pudo firmar la app:\n" + result.stdout[-3000:] + result.stderr[-3000:])
    problems = macho.verify_bundle(app)
    if problems:
        fail("La firma de la app no es correcta:\n    " + "\n    ".join(problems))


def write_zip(stage: Path, app: Path, readme: str, target: Path) -> int:
    """El zip que recibe el cliente, con los permisos de macOS (el lanzador, ejecutable) como los guarda un Mac."""
    tmp = target.with_name(target.name + ".tmp")
    count = 0
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        def add(name: str, data: bytes | None, mode: int) -> None:
            nonlocal count
            zi = zipfile.ZipInfo(name, date_time=time.localtime()[:6])
            zi.create_system = 3  # Unix: Archive Utility y ditto aplican estos permisos
            if data is None:
                zi.external_attr = ((0o040000 | mode) << 16) | 0x10
                zf.writestr(zi, b"")
                return
            zi.external_attr = (0o100000 | mode) << 16
            compress = name.endswith(".tar.gz") or name.endswith(".icns")
            zi.compress_type = zipfile.ZIP_STORED if compress else zipfile.ZIP_DEFLATED
            zf.writestr(zi, data)
            count += 1

        add(f"{APP}/", None, 0o755)
        for path in sorted(app.rglob("*")):
            name = f"{APP}/{path.relative_to(app).as_posix()}"
            if path.is_dir():
                add(name + "/", None, 0o755)
            else:
                executable = path.parent.name == "MacOS"
                add(name, path.read_bytes(), 0o755 if executable else 0o644)
        add("LEEME.txt", readme.encode("utf-8-sig"), 0o644)
    tmp.replace(target)
    return count


def tests_package(target: Path) -> None:
    """Las pruebas del servidor (tests/) y pytest para ejecutarlas con el Python de la app (pt/, todo Python puro)."""
    tests = SOURCE / "backend" / "tests"
    tools = closure([Requirement("pytest")])
    impure = [n for n, d in tools.items() if (d.read_text("WHEEL") or "").find("Root-Is-Purelib: true") < 0]
    if impure:
        fail(f"Las herramientas de pruebas deben ser Python puro: {impure}")

    def fill(tar: tarfile.TarFile) -> None:
        for path in sorted(tests.rglob("*")):
            if "__pycache__" in path.parts or path.suffix == ".pyc":
                continue
            tar.add(path, f"tests/{path.relative_to(tests).as_posix()}", recursive=False)
        for dist in tools.values():
            for f in dist.files or []:
                rel = PurePosixPath(str(f).replace("\\", "/"))
                if rel.parts[0] == ".." or "__pycache__" in rel.parts or rel.suffix == ".pyc":
                    continue
                src = Path(str(dist.locate_file(f)))
                if src.is_file():
                    tar.add(src, f"pt/{rel.as_posix()}", recursive=False)

    write_targz(target, fill)
    info("Pruebas: " + ", ".join(f"{n} {d.version}" for n, d in tools.items()))


# --------------------------------------------------------------------------- principal


def main() -> None:
    parser = argparse.ArgumentParser(description="Paquete de Meta Ads Analyst para macOS")
    parser.add_argument("--pruebas", action="store_true", help="Generar también el paquete de pruebas")
    args = parser.parse_args()
    if sys.version_info[:2] != tuple(int(x) for x in PY_MINOR.split(".")):
        fail(f"Usa el Python {PY_MINOR} del proyecto (.venv); este es {sys.version.split()[0]}.")
    if not (SOURCE / "backend" / "app" / "config.py").exists():
        fail(f"No se encuentra el proyecto en {SOURCE} (o indica su carpeta en la variable MAA_PROYECTO).")
    version = app_version()
    build = time.strftime("%Y%m%d-%H%M%S")
    print(f"\n  Meta Ads Analyst {version} para macOS — preparando el paquete…\n  Proyecto: {SOURCE}", flush=True)
    started = time.time()
    stage = OUT / "_preparacion-mac"
    if stage.exists():
        shutil.rmtree(stage)
    stage.mkdir(parents=True)
    mtime = time.time()
    launcher()  # se comprueba antes de hacer nada más
    rcodesign()

    info("Programa: servidor, interfaz y arranque…")
    prog = stage / "programa"
    shutil.copytree(SOURCE / "backend" / "app", prog / "backend" / "app",
                    ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
    dist = SOURCE / "frontend" / "dist"
    if not (dist / "index.html").exists():
        fail("La interfaz no está compilada: ejecuta scripts\\iniciar.bat --build en el proyecto.")
    shutil.copytree(dist, prog / "frontend" / "dist")
    shutil.copy2(HERE / "paquete" / "arrancar.py", prog / "arrancar.py")
    (prog / "version.txt").write_text(f"{version} {build}\n", encoding="utf-8", newline="\n")
    precompile(prog / "backend", "backend")
    program_files = check_program(prog)
    program_size = sum(p.stat().st_size for p in prog.rglob("*") if p.is_file())
    payloads = {"programa.tar.gz": stage / "programa.tar.gz"}
    write_targz(payloads["programa.tar.gz"], lambda tar: add_tree(tar, prog, "", {}, mtime))

    pins = requirement_closure()
    info("Dependencias: " + ", ".join(f"{n} {v}" for n, v in pins.items()))
    sizes = {}
    for arch in PYTHONS:
        info(f"Python {PY_VERSION} para {arch}…")
        root = stage / f"python-{arch}"
        modes, links = unpack_python(python_archive(arch), root)
        site = root / "python" / "lib" / f"python{PY_MINOR}" / "site-packages"
        site.mkdir(parents=True)
        for whl in wheels(arch, pins):
            extract_wheel(whl, site)
        binaries = check_binaries(root, arch)
        precompile(root / "python", "python")
        sizes[arch] = sum(p.stat().st_size for p in root.rglob("*") if p.is_file())
        kept = {p.relative_to(root).as_posix() for p in root.rglob("*")}
        missing = [link.name for link in links
                   if (PurePosixPath(link.name).parent / link.linkname).as_posix() not in kept]
        if missing:
            fail(f"Enlaces sin destino en el Python de {arch}: {missing}")

        def fill(tar: tarfile.TarFile, root: Path = root, modes: dict = modes, links: list = links) -> None:
            add_tree(tar, root, "", modes, mtime)
            for link in links:
                ti = tarfile.TarInfo(link.name)
                ti.type, ti.linkname, ti.mode, ti.mtime = tarfile.SYMTYPE, link.linkname, 0o755, mtime
                tar.addfile(ti)

        payloads[f"python-{arch}.tar.gz"] = stage / f"python-{arch}.tar.gz"
        write_targz(payloads[f"python-{arch}.tar.gz"], fill)
        info(f"  {binaries} binarios de macOS comprobados (firma, arquitectura, macOS {MIN_MACOS} o posterior).")
        shutil.rmtree(root)

    info("App y firma…")
    app = build_app(stage, version, build, payloads)
    sign(app)
    readme = (HERE / "paquete" / "LEEME.txt").read_text(encoding="utf-8").replace("{version}", version)
    target = OUT / f"{NAME} {version} (Mac).zip"
    count = write_zip(stage, app, readme, target)
    if args.pruebas:
        tests_package(OUT / f"pruebas-mac-{version}.tar.gz")
    shutil.rmtree(stage)

    print(f"\n  Listo en {time.time() - started:.0f} s: {target}")
    print(f"  {target.stat().st_size / 1e6:.1f} MB, {count} archivos en la app; SHA-256 {sha256(target)}")
    print(f"  Programa: {len(program_files)} archivos. Instalado en el Mac ocupa unos "
          f"{(max(sizes.values()) + program_size) / 1e6:.0f} MB.")
    if args.pruebas:
        print(f"  Pruebas: {OUT / f'pruebas-mac-{version}.tar.gz'}")
    print()


if __name__ == "__main__":
    main()
