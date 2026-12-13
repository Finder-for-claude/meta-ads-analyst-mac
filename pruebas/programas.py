"""Programas que ejecutó la app, a partir del registro de `eslogger exec` (macOS 13 o posterior).

    python programas.py exec.jsonl

Sigue el árbol de procesos desde el lanzador (Contents/MacOS/MetaAdsAnalyst): todo lo que ejecutan él y sus hijos.
Imprime una línea por programa y termina con código 1 si alguno necesita las herramientas de desarrollo de Xcode
(en un Mac sin ellas, macOS pediría instalarlas en vez de ejecutarlo) o está dentro de Xcode.
"""
import json
import re
import sys

# Programas de /usr/bin que en realidad son atajos a las herramientas de desarrollo (xcrun).
DEVELOPER_SHIMS = re.compile(
    r"^/usr/bin/(python3|pip3|git|clang|clang\+\+|cc|c\+\+|gcc|g\+\+|make|ld|lldb|swift|swiftc|xcrun|xcodebuild|"
    r"otool|nm|strip|lipo|codesign_allocate|install_name_tool|ranlib|ar|svn|cmake)$")


def pid(process: dict) -> int | None:
    token = process.get("audit_token") or {}
    return token.get("pid")


def main() -> int:
    ours: set[int] = set()
    programs: dict[str, int] = {}
    with open(sys.argv[1], encoding="utf-8", errors="replace") as log:
        for line in log:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            process = message.get("process") or {}
            target = ((message.get("event") or {}).get("exec") or {}).get("target") or {}
            path = (target.get("executable") or {}).get("path") or ""
            child = pid(target) or pid(process)
            if path.endswith("/Contents/MacOS/MetaAdsAnalyst"):
                ours.add(child)
                continue
            if process.get("ppid") in ours or pid(process) in ours:
                ours.add(child)
                programs[path] = programs.get(path, 0) + 1
    bad = []
    for path, times in sorted(programs.items()):
        flag = ""
        if DEVELOPER_SHIMS.match(path) or path.startswith(("/Library/Developer/", "/Applications/Xcode")):
            flag = "  <- necesita las herramientas de desarrollo de Xcode"
            bad.append(path)
        print(f"    {path} ({times} {'vez' if times == 1 else 'veces'}){flag}")
    if not ours:
        print("    (no se vio el lanzador en el registro)")
        return 2
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
