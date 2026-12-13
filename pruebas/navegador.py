"""Prueba de la interfaz en Safari (WebDriver de Safari, incluido en macOS). La ejecuta probar-en-mac.sh con el
Python de la app; no necesita nada más (habla el protocolo WebDriver directamente).

Abre el programa en Safari, recorre todas las páginas como lo haría una persona (con los enlaces del menú), comprueba
que cada una se muestra sin errores de JavaScript y guarda una captura de cada página. También comprueba lo que
Safari trata de forma distinta: contexto seguro de localhost, portapapeles con un clic de verdad y CSS moderno.

Uso: python3 -I navegador.py <puerto de safaridriver> <carpeta para las capturas> [puerto del programa]
"""
from __future__ import annotations

import base64
import json
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

DRIVER = f"http://127.0.0.1:{sys.argv[1]}"
OUT = Path(sys.argv[2])
APP = f"http://localhost:{sys.argv[3] if len(sys.argv) > 3 else 8765}"
FAILS: list[str] = []
PAGES = [("/", "Panel"), ("/campanas", "Campañas"), ("/conjuntos", "Conjuntos"), ("/anuncios", "Anuncios"),
         ("/comparar", "Comparar"), ("/recomendaciones", "Recomendaciones"), ("/informes", "Informes"),
         ("/historial", "Historial"), ("/ajustes", "Ajustes"), ("/personalizacion", "Personalización"),
         ("/configuracion", "Configuración"), ("/demo", "Demo"), ("/conexion", "Conexión")]

WATCH = """
window.__errores = [];
window.addEventListener('error', e => window.__errores.push('error: ' + (e.message || e.type)));
window.addEventListener('unhandledrejection', e => window.__errores.push('promesa: ' + String(e.reason)));
return true;
"""
READY = """
const main = document.querySelector('main');
const text = document.body.innerText || '';
if (text.includes('No se puede conectar con el servidor local')) return 'error-servidor';
if (!main) return 0;
const busy = main.querySelector('[aria-busy="true"], .animate-pulse, .animate-spin');
return busy ? -1 : main.innerText.length;
"""


def wd(method: str, path: str, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(DRIVER + path, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return json.loads(resp.read() or b"{}").get("value")
    except urllib.error.HTTPError as exc:
        raise AssertionError(f"WebDriver {method} {path}: {exc.code} {exc.read()[:400]!r}") from None


def check(name: str, fn) -> None:
    try:
        detail = fn()
        print(f"  OK    {name}" + (f" ({detail})" if detail else ""), flush=True)
    except Exception as exc:  # noqa: BLE001
        FAILS.append(name)
        print(f"  FALLO {name}: {type(exc).__name__}: {exc}", flush=True)
        try:
            shot(f"fallo-{len(FAILS)}")
        except Exception:  # noqa: BLE001
            pass


session = None


def js(script: str, *args):
    return wd("POST", f"/session/{session}/execute/sync", {"script": script, "args": list(args)})


def shot(name: str) -> None:
    png = wd("GET", f"/session/{session}/screenshot")
    (OUT / f"{name}.png").write_bytes(base64.b64decode(png))


def wait_ready(timeout: float = 30) -> int:
    end = time.time() + timeout
    last = None
    while time.time() < end:
        last = js(READY)
        if last == "error-servidor":
            raise AssertionError("la interfaz no puede conectar con el servidor local")
        if isinstance(last, int) and last > 40:
            time.sleep(0.6)  # gráficos y animaciones
            return last
        time.sleep(0.4)
    raise AssertionError(f"la página no termina de cargar (estado {last!r})")


def errors() -> list[str]:
    return js("const e = window.__errores || []; window.__errores = []; return e;") or []


def element(css: str) -> str:
    found = wd("POST", f"/session/{session}/element", {"using": "css selector", "value": css})
    return next(iter(found.values()))


def click(css: str) -> None:
    wd("POST", f"/session/{session}/element/{element(css)}/click", {})


def t_open():
    wd("POST", f"/session/{session}/url", {"url": APP + "/"})
    length = wait_ready(60)
    js(WATCH)
    title = js("return document.title;")
    assert title == "Meta Ads Analyst", title
    return f"{length} caracteres en el panel"


def t_safari_features():
    info = js("""return {
        secure: window.isSecureContext,
        clipboard: !!(navigator.clipboard && navigator.clipboard.writeText),
        clipboardItem: typeof ClipboardItem === 'function',
        oklch: CSS.supports('color', 'oklch(0.6 0.1 250)'),
        property: typeof CSS.registerProperty === 'function',
        lookbehind: (() => { try { return new RegExp('(?<=a)b').test('ab'); } catch (e) { return false; } })(),
        font: getComputedStyle(document.body).fontFamily,
        ua: navigator.userAgent,
    };""")
    print(f"        Safari: {info['ua']}", flush=True)
    missing = [k for k in ("secure", "clipboard", "clipboardItem", "oklch", "lookbehind") if not info[k]]
    assert not missing, f"Safari no admite: {missing}"
    return f"localhost es contexto seguro; portapapeles, oklch y expresiones con lookbehind disponibles"


def t_pages():
    done = []
    for path, label in PAGES:
        if path != "/":
            js("""const a = document.querySelector(`nav a[href="${arguments[0]}"]`);
                  if (a) { a.click(); return true; }
                  history.pushState({}, '', arguments[0]); dispatchEvent(new PopStateEvent('popstate')); return false;""",
               path)
        wait_ready()
        current = js("return location.pathname;")
        assert current == path, f"{label}: está en {current}"
        problems = errors()
        assert not problems, f"{label}: {problems}"
        shot(f"pagina{len(done) + 1:02d}-{path.strip('/') or 'panel'}")
        done.append(label)
    return ", ".join(done)


def t_entity_and_copy():
    js("""history.pushState({}, '', '/anuncios'); dispatchEvent(new PopStateEvent('popstate')); return true;""")
    wait_ready()
    href = js("const a = document.querySelector('main a[href^=\"/entidad/\"]'); return a && a.getAttribute('href');")
    assert href, "no hay enlaces a anuncios"
    js("document.querySelector(`main a[href=\"${arguments[0]}\"]`).click(); return true;", href)
    wait_ready()
    assert js("return location.pathname;") == href
    click('main button[title="Copiar ID"]')  # clic real: Safari solo deja copiar tras un gesto del usuario
    time.sleep(1.0)
    toast = js("return document.body.innerText;")
    shot("detalle-anuncio")
    problems = errors()
    assert not problems, problems
    assert "ID copiado" in toast, "no apareció el aviso «ID copiado»" + (" (falló la copia)" if "No se pudo copiar" in toast else "")
    return href


def main() -> None:
    global session
    OUT.mkdir(parents=True, exist_ok=True)
    created = wd("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "safari"}}})
    session = created["sessionId"]
    try:
        wd("POST", f"/session/{session}/window/rect", {"width": 1500, "height": 950})
        for name, fn in (("abrir el programa", t_open), ("funciones de Safari", t_safari_features),
                         ("todas las páginas", t_pages), ("detalle y copiar", t_entity_and_copy)):
            check(name, fn)
    finally:
        wd("DELETE", f"/session/{session}")
    print(f"\n  {'Todo correcto en Safari' if not FAILS else 'Fallos: ' + ', '.join(FAILS)}")
    sys.exit(1 if FAILS else 0)


if __name__ == "__main__":
    main()
