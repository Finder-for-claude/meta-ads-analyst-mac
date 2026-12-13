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
import subprocess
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
# Diagnóstico del portapapeles: anota cada clic, cada llamada al portapapeles y cómo termina.
CLIP_WATCH = """
window.__clip = [];
const note = (m) => window.__clip.push(Math.round(performance.now()) + ' ms: ' + m);
const c = navigator.clipboard;
if (c) {
  for (const name of ['writeText', 'write']) {
    if (!c[name]) continue;
    const orig = c[name].bind(c);
    c[name] = (...a) => {
      note(name + ' (foco=' + document.hasFocus() + ', ' + document.visibilityState + ')');
      return orig(...a).then(v => { note(name + ' ok'); return v; }, e => { note(name + ' error ' + e.name + ': ' + e.message); throw e; });
    };
  }
}
const ex = document.execCommand.bind(document);
document.execCommand = (...a) => { const r = ex(...a); note('execCommand ' + a[0] + ' = ' + r); return r; };
document.addEventListener('click', e => note('clic en ' + e.target.tagName + ' (isTrusted=' + e.isTrusted + ')'), true);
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


def clipboard() -> str:
    return subprocess.run(["/usr/bin/pbpaste"], capture_output=True, text=True).stdout


def wait_text(*texts: str, timeout: float = 8) -> str:
    end = time.time() + timeout
    while time.time() < end:
        body = js("return document.body.innerText;")
        for text in texts:
            if text in body:
                return text
        time.sleep(0.25)
    return ""


def t_selects():
    """Los desplegables (como el selector de cuenta, con icono a la izquierda) respetan su relleno en Safari."""
    info = js("""const s = document.querySelector('select[aria-label="Cuenta publicitaria"]');
        const icon = s.parentElement.querySelector('svg');
        const cs = getComputedStyle(s);
        return {appearance: cs.appearance || cs.webkitAppearance, pad: parseFloat(cs.paddingLeft),
                textStart: s.getBoundingClientRect().left + parseFloat(cs.paddingLeft),
                iconEnd: icon.getBoundingClientRect().right};""")
    assert info["appearance"] == "none", info
    assert info["textStart"] >= info["iconEnd"], f"el icono tapa el texto: {info}"
    return f"texto desde {info['textStart']:.0f}px, icono hasta {info['iconEnd']:.0f}px"


def clip_log() -> str:
    return " | ".join(js("return window.__clip || [];") or []) or "sin clic ni llamadas"


def front() -> None:
    """Safari delante, como cuando el cliente pulsa en su ventana (la de Chrome de la app estaba encima)."""
    subprocess.run(["/usr/bin/open", "-a", "Safari"], capture_output=True, timeout=30)  # sin AppleScript: no pide permisos
    time.sleep(1)


def t_entity_and_copy():
    js("""history.pushState({}, '', '/anuncios'); dispatchEvent(new PopStateEvent('popstate')); return true;""")
    wait_ready()
    href = js("const a = document.querySelector('main a[href^=\"/entidad/\"]'); return a && a.getAttribute('href');")
    assert href, "no hay enlaces a anuncios"
    js("document.querySelector(`main a[href=\"${arguments[0]}\"]`).click(); return true;", href)
    wait_ready()
    assert js("return location.pathname;") == href
    entity_id = href.rstrip("/").rsplit("/", 1)[-1]
    subprocess.run(["/usr/bin/pbcopy"], input="", text=True)
    front()
    js(CLIP_WATCH)
    click('main button[title="Copiar ID"]')  # clic real: Safari solo deja copiar tras un gesto del usuario
    seen = wait_text("ID copiado", "No se pudo copiar")
    shot("detalle-anuncio")
    log = clip_log()
    print(f"        portapapeles: {log}", flush=True)
    problems = errors()
    assert not problems, problems
    assert seen == "ID copiado", f"aviso: {seen or 'ninguno'} ({log})"
    assert clipboard() == entity_id, f"portapapeles: {clipboard()!r} ({log})"
    return f"{entity_id} en el portapapeles"


DOWNLOADS = Path.home() / "Downloads"


def new_download(before: set[str], suffix: str, timeout: float = 20) -> Path | None:
    """El archivo nuevo de Descargas con esa extensión (Safari lo escribe primero como .download)."""
    end = time.time() + timeout
    while time.time() < end:
        for f in DOWNLOADS.glob(f"*{suffix}"):
            if f.name not in before and f.stat().st_size > 0:
                return f
        time.sleep(0.5)
    return None


def t_downloads():
    """Descargas desde Safari: «Exportar tabla (CSV)» (archivo creado en el navegador) y el .md de un informe
    (archivo del servidor). Las dos deben acabar en Descargas, completas."""
    DOWNLOADS.mkdir(exist_ok=True)
    before = {f.name for f in DOWNLOADS.iterdir()}
    wd("POST", f"/session/{session}/url", {"url": APP + "/campanas"})
    wait_ready()
    js(WATCH)
    front()
    button = wd("POST", f"/session/{session}/element",
                {"using": "xpath", "value": "//main//button[contains(., 'Exportar tabla (CSV)')]"})
    wd("POST", f"/session/{session}/element/{next(iter(button.values()))}/click", {})
    csv_file = new_download(before, ".csv")
    shot("descarga-csv")
    assert csv_file, "el CSV no llegó a Descargas"
    text = csv_file.read_text(encoding="utf-8-sig")
    assert text.count("\n") >= 2 and ";" in text.splitlines()[0], text[:200]  # cabecera + filas, separador «;»

    created = js("""
        const acc = document.querySelector('select[aria-label="Cuenta publicitaria"]').value;
        const r = new XMLHttpRequest();
        r.open('POST', `/api/accounts/${acc}/reports`, false);
        r.setRequestHeader('Content-Type', 'application/json');
        r.setRequestHeader('X-MAA-Client', '1');
        r.send(JSON.stringify({title: 'Informe descargado en Safari'}));
        return r.status === 200 ? JSON.parse(r.responseText).id : 'HTTP ' + r.status;""")
    assert isinstance(created, int), created
    wd("POST", f"/session/{session}/url", {"url": APP + "/informes"})
    wait_ready()
    front()
    link = wd("POST", f"/session/{session}/element",
              {"using": "css selector", "value": f'main a[href="/api/reports/{created}/download?format=md"]'})
    wd("POST", f"/session/{session}/element/{next(iter(link.values()))}/click", {})
    md_file = new_download(before | {csv_file.name}, ".md")
    shot("descarga-informe")
    js("""const r = new XMLHttpRequest(); r.open('DELETE', `/api/reports/${arguments[0]}`, false);
          r.setRequestHeader('X-MAA-Client', '1'); r.send(); return r.status;""", created)
    assert md_file, "el informe .md no llegó a Descargas"
    body = md_file.read_text(encoding="utf-8")
    assert "Informe descargado en Safari" in body and len(body) > 5000, body[:200]
    problems = errors()
    assert not problems, problems
    return f"{csv_file.name} ({csv_file.stat().st_size} B) y {md_file.name} ({len(body)} caracteres)"


def t_report_copy():
    """«Copiar Markdown» copia un texto que primero hay que pedir al servidor (el caso difícil en Safari)."""
    created = js("""
        const acc = document.querySelector('select[aria-label="Cuenta publicitaria"]').value;
        const r = new XMLHttpRequest();
        r.open('POST', `/api/accounts/${acc}/reports`, false);
        r.setRequestHeader('Content-Type', 'application/json');
        r.setRequestHeader('X-MAA-Client', '1');
        r.send(JSON.stringify({title: 'Informe copiado en Safari'}));
        return r.status === 200 ? JSON.parse(r.responseText).id : 'HTTP ' + r.status;""")
    assert isinstance(created, int), created
    wd("POST", f"/session/{session}/url", {"url": APP + "/informes"})  # carga completa: la lista incluye el nuevo
    wait_ready()
    js(WATCH)
    js(CLIP_WATCH)
    front()
    subprocess.run(["/usr/bin/pbcopy"], input="", text=True)
    button = wd("POST", f"/session/{session}/element",
                {"using": "xpath", "value": "//main//button[contains(., 'Copiar Markdown')]"})
    wd("POST", f"/session/{session}/element/{next(iter(button.values()))}/click", {})
    seen = wait_text("Markdown copiado", "No se pudo copiar")
    shot("informes-copiar")
    js("""const r = new XMLHttpRequest(); r.open('DELETE', `/api/reports/${arguments[0]}`, false);
          r.setRequestHeader('X-MAA-Client', '1'); r.send(); return r.status;""", created)
    log = clip_log()
    print(f"        portapapeles: {log}", flush=True)
    assert seen == "Markdown copiado", f"aviso: {seen or 'ninguno'} ({log})"
    text = clipboard()
    assert "Informe copiado en Safari" in text and text.count("\n") > 20, f"portapapeles: {text[:200]!r} ({log})"
    return f"{len(text)} caracteres de Markdown en el portapapeles"


def main() -> None:
    global session
    OUT.mkdir(parents=True, exist_ok=True)
    for attempt in range(1, 4):  # la primera vez Safari puede tardar en abrirse (sobre todo en Mac con Intel)
        try:
            created = wd("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "safari"}}})
            break
        except AssertionError as exc:
            print(f"        intento {attempt}: {str(exc)[:200]}", flush=True)
            if attempt == 3:
                print("  safaridriver no consiguió controlar Safari en este Mac", flush=True)
                sys.exit(3)  # el guion lo distingue de un fallo del programa
            time.sleep(10)
    session = created["sessionId"]
    try:
        wd("POST", f"/session/{session}/window/rect", {"width": 1500, "height": 950})
        for name, fn in (("abrir el programa", t_open), ("funciones de Safari", t_safari_features),
                         ("desplegables", t_selects), ("todas las páginas", t_pages),
                         ("detalle y copiar", t_entity_and_copy), ("copiar un informe", t_report_copy),
                         ("descargas", t_downloads)):
            check(name, fn)
    finally:
        wd("DELETE", f"/session/{session}")
    print(f"\n  {'Todo correcto en Safari' if not FAILS else 'Fallos: ' + ', '.join(FAILS)}")
    sys.exit(1 if FAILS else 0)


if __name__ == "__main__":
    main()
