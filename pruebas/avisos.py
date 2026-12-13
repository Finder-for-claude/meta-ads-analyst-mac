"""Lista las ventanas de aviso del sistema que hay en pantalla (las que un cliente tendría que contestar).

    python avisos.py          -> una línea por aviso: «proceso | capa | título» (nada si no hay ninguno)

Sirve para detectar que macOS pidió algo al abrir o usar la app: Gatekeeper (CoreServicesUIAgent), permisos de
carpetas o de red local (UserNotificationCenter), el Llavero (SecurityAgent), el cortafuegos o la instalación de las
herramientas de desarrollo de Xcode. Usa CoreGraphics con ctypes: no necesita permisos ni AppleScript (que también
podría pedir permiso). Sin el permiso de grabación de pantalla el título sale vacío, pero el proceso sí se ve.
"""
import ctypes
import sys

SYSTEM_DIALOGS = {
    "CoreServicesUIAgent",        # Gatekeeper: «no se ha abierto», «descargada de internet»
    "UserNotificationCenter",     # avisos del sistema (permisos, cortafuegos)
    "SecurityAgent",              # Llavero y contraseñas
    "universalAccessAuthWarn",    # accesibilidad
    "tccd",
    "socketfilterfw",             # cortafuegos de aplicaciones
    "Install Command Line Developer Tools",
    "Instalar herramientas de línea de comandos",
    "Software Update",
    "System Settings",
    "Ajustes del Sistema",
}

CF = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
CG = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
VP = ctypes.c_void_p
CG.CGWindowListCopyWindowInfo.restype = VP
CG.CGWindowListCopyWindowInfo.argtypes = [ctypes.c_uint32, ctypes.c_uint32]
CF.CFArrayGetCount.restype = ctypes.c_long
CF.CFArrayGetCount.argtypes = [VP]
CF.CFArrayGetValueAtIndex.restype = VP
CF.CFArrayGetValueAtIndex.argtypes = [VP, ctypes.c_long]
CF.CFDictionaryGetValue.restype = VP
CF.CFDictionaryGetValue.argtypes = [VP, VP]
CF.CFStringCreateWithCString.restype = VP
CF.CFStringCreateWithCString.argtypes = [VP, ctypes.c_char_p, ctypes.c_uint32]
CF.CFStringGetCString.restype = ctypes.c_bool
CF.CFStringGetCString.argtypes = [VP, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32]
CF.CFNumberGetValue.restype = ctypes.c_bool
CF.CFNumberGetValue.argtypes = [VP, ctypes.c_int, VP]
CF.CFRelease.argtypes = [VP]
UTF8 = 0x08000100
ON_SCREEN_ONLY, EXCLUDE_DESKTOP = 1, 16


def key(text: str):
    return CF.CFStringCreateWithCString(None, text.encode(), UTF8)


def text(ref) -> str:
    if not ref:
        return ""
    buf = ctypes.create_string_buffer(1024)
    return buf.value.decode("utf-8", "replace") if CF.CFStringGetCString(ref, buf, len(buf), UTF8) else ""


def number(ref) -> int:
    value = ctypes.c_int(0)
    if ref:
        CF.CFNumberGetValue(ref, 9, ctypes.byref(value))  # kCFNumberIntType
    return value.value


def windows():
    owner_key, name_key, layer_key = key("kCGWindowOwnerName"), key("kCGWindowName"), key("kCGWindowLayer")
    found = []
    array = CG.CGWindowListCopyWindowInfo(ON_SCREEN_ONLY | EXCLUDE_DESKTOP, 0)
    if array:
        for i in range(CF.CFArrayGetCount(array)):
            info = CF.CFArrayGetValueAtIndex(array, i)
            found.append((text(CF.CFDictionaryGetValue(info, owner_key)), number(CF.CFDictionaryGetValue(info, layer_key)),
                          text(CF.CFDictionaryGetValue(info, name_key))))
        CF.CFRelease(array)
    return found


def main() -> None:
    every = "--todas" in sys.argv
    for owner, layer, name in windows():
        if every or owner in SYSTEM_DIALOGS:
            print(f"{owner} | {layer} | {name}")


if __name__ == "__main__":
    main()
