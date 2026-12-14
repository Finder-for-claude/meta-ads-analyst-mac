"""Prueba de funcionamiento del programa instalado en un Mac (la ejecuta probar-en-mac.sh con el Python de la app).

Recorre la API como lo hace la interfaz: modo demo, panel, entidades, análisis, informes y descargas, y las claves
de Meta en el Llavero real (con comprobación de que en la base de datos solo queda una referencia).

Uso: python3 -I humo.py <carpeta del programa instalado> <carpeta de datos> [puerto]
"""
from __future__ import annotations

import json
import sqlite3
import subprocess
import sys
import unicodedata
import time
import urllib.error
import urllib.request
from pathlib import Path

PROGRAM = Path(sys.argv[1])
DATA = Path(sys.argv[2])
PORT = int(sys.argv[3]) if len(sys.argv) > 3 else 8765
BASE = f"http://127.0.0.1:{PORT}"
FAILS: list[str] = []


def call(method: str, path: str, body=None, raw: bool = False, expect: int = 200):
    data = json.dumps(body).encode() if body is not None else None
    headers = {"X-MAA-Client": "1"}
    if data is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(BASE + path, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            status, payload, ctype = resp.status, resp.read(), resp.headers.get("Content-Type", "")
    except urllib.error.HTTPError as exc:
        status, payload, ctype = exc.code, exc.read(), exc.headers.get("Content-Type", "")
    if status != expect:
        raise AssertionError(f"{method} {path}: HTTP {status} (se esperaba {expect}): {payload[:300]!r}")
    if raw:
        return payload, ctype
    return json.loads(payload) if payload else None


def check(name: str, fn) -> None:
    try:
        detail = fn()
        print(f"  OK    {name}" + (f" ({detail})" if detail else ""), flush=True)
    except Exception as exc:  # noqa: BLE001 - se informa de cualquier fallo y se sigue
        FAILS.append(name)
        print(f"  FALLO {name}: {type(exc).__name__}: {exc}", flush=True)


def keychain_item(account: str) -> bool:
    """Si el Llavero tiene el elemento (solo atributos: sin leer el secreto, no pide permiso)."""
    found = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", "Meta Ads Analyst", "-a", account],
                           capture_output=True, text=True)
    return found.returncode == 0


def secret_row(name: str, present: bool = True) -> bytes | None:
    """Lo guardado en la base de datos. El servidor confirma los cambios justo después de responder: se espera un
    momento a que aparezcan (o desaparezcan)."""
    for _ in range(30):
        conn = sqlite3.connect(DATA / "meta_ads_analyst.db")
        try:
            row = conn.execute("SELECT blob FROM secrets WHERE name = ?", (name,)).fetchone()
        finally:
            conn.close()
        if (row is not None) == present:
            break
        time.sleep(0.1)
    return bytes(row[0]) if row else None


state: dict = {}


def t_health():
    h = call("GET", "/api/health")
    assert h["app"] == "Meta Ads Analyst" and h.get("platform") == "mac", h
    return f"versión {h.get('version')}"


def t_info():
    i = call("GET", "/api/app/info")
    assert i["platform"] == "mac" and i["can_open_folder"] is True, i
    # Misma carpeta; macOS puede escribir los acentos de dos formas (NFC o NFD) y APFS las trata como iguales.
    same = unicodedata.normalize("NFC", str(Path(i["data_dir"]).resolve())) == unicodedata.normalize("NFC", str(DATA.resolve()))
    assert same, (i["data_dir"], DATA)
    assert i["python"].startswith("3.13."), i["python"]
    return f"Python {i['python']}, datos en {i['data_dir']}"


def t_demo():
    s = call("PUT", "/api/app/mode", {"mode": "demo", "timezone": "America/Costa_Rica"})
    assert s["mode"] == "demo" and s["accounts"], s
    state["account"] = s["active_account_id"] or s["accounts"][0]["id"]
    assert s["app"]["platform"] == "mac", s["app"]
    assert s["meta"]["secure_storage"] is True and s["meta"]["secure_storage_kind"] == "keychain", s["meta"]
    return f"{len(s['accounts'])} cuentas demo"


def t_views():
    acc = state["account"]
    for path in (f"/api/accounts/{acc}/overview", f"/api/accounts/{acc}/entities?level=campaign",
                 f"/api/accounts/{acc}/entities?level=adset", f"/api/accounts/{acc}/entities?level=ad",
                 f"/api/accounts/{acc}/analysis", f"/api/accounts/{acc}/structure", f"/api/accounts/{acc}/notices",
                 f"/api/accounts/{acc}/charts", f"/api/accounts/{acc}/history/kpis", f"/api/accounts/{acc}/sales",
                 f"/api/accounts/{acc}/settings", "/api/app/catalog", "/api/params/status",
                 "/api/seasons?from=2026-11-01&to=2026-12-31",
                 "/api/meta/status", "/api/demo/accounts"):
        call("GET", path)
    ads = call("GET", f"/api/accounts/{acc}/entities?level=ad")["items"]
    assert ads, "sin anuncios"
    call("GET", f"/api/entities/ad/{ads[0]['id']}")
    return f"16 vistas y {len(ads)} anuncios"


def t_reports():
    acc = state["account"]
    rep = call("POST", f"/api/accounts/{acc}/reports", {"title": "Prueba en Mac ñ"})
    md, ctype = call("GET", f"/api/reports/{rep['id']}/download?format=md", raw=True)
    assert "Prueba en Mac ñ" in md.decode("utf-8") and "markdown" in ctype, ctype
    meta = json.loads(call("GET", f"/api/reports/{rep['id']}/download?format=json", raw=True)[0])
    assert meta["meta"]["title"] == "Prueba en Mac ñ"
    for fmt in ("csv", "csv_daily"):
        text = call("GET", f"/api/reports/{rep['id']}/download?format={fmt}", raw=True)[0].decode("utf-8-sig")
        assert text.count("\n") > 1, fmt
    files = list((DATA / "reports").rglob("*.md"))
    assert files, "no hay informes en la carpeta de datos"
    preview, _ = call("GET", f"/api/reports/{rep['id']}/preview", raw=True)
    assert "Prueba en Mac ñ" in preview.decode("utf-8")
    call("DELETE", f"/api/reports/{rep['id']}")
    return f"md, json y csv; guardado en {files[0].parent.name}/"


def t_snapshot():
    acc = state["account"]
    call("POST", f"/api/accounts/{acc}/history/snapshot", {})
    runs = call("GET", f"/api/accounts/{acc}/history/runs")["items"]
    assert runs
    return f"{len(runs)} análisis guardados"


SECRET = "abcdef0123456789abcdef0123456789"


def t_keychain():
    st = call("PUT", "/api/meta/app-secret", {"app_secret": SECRET})
    assert st["app_secret_source"] == "store" and st["secure_storage_kind"] == "keychain", st
    assert not st.get("store_error"), st.get("store_error")
    blob = secret_row("meta_app_secret")
    assert blob and blob.startswith(b"keychain:v1:"), blob
    account = blob[len(b"keychain:v1:"):].decode()
    assert keychain_item(account), "el App Secret no está en el Llavero"
    db_bytes = b"".join(p.read_bytes() for p in DATA.glob("meta_ads_analyst.db*"))
    assert SECRET.encode() not in db_bytes, "el secreto está en la base de datos"
    # Otro proceso (como el servidor al volver a abrirse) lee la clave del Llavero.
    code = ("import sys; sys.path.insert(0, sys.argv[1]); from app import config, db; "
            "from app.security import secrets as s; print(s.get_secret(db.connect(config.DB_PATH), 'meta_app_secret'))")
    out = subprocess.run([sys.executable, "-I", "-X", "utf8", "-c", code, str(PROGRAM / "backend")],
                         capture_output=True, text=True, timeout=60,
                         env={"MAA_DATA_DIR": str(DATA), "HOME": str(Path.home())})
    assert out.returncode == 0, out.stderr[-1500:]
    assert out.stdout.strip() == SECRET, out.stdout
    st = call("DELETE", "/api/meta/app-secret")
    assert not st["app_secret_configured"], st
    assert not keychain_item(account), "el App Secret sigue en el Llavero"
    assert secret_row("meta_app_secret", present=False) is None
    return "guardado en el Llavero, leído por otro proceso y borrado"


def t_meta_https():
    """Conexión real con la API de Meta (HTTPS con los certificados incluidos): un token falso se rechaza."""
    try:
        call("POST", "/api/meta/token", {"access_token": "EAAB" + "x1Y2z3" * 8}, expect=401)
    except AssertionError as exc:
        raise AssertionError(f"Meta no respondió como se esperaba (¿falla HTTPS?): {exc}") from None
    st = call("GET", "/api/meta/status")
    assert not st["token_configured"], st
    return "graph.facebook.com responde y rechaza el token de prueba"


def t_static():
    html, ctype = call("GET", "/", raw=True)
    assert b'id="root"' in html and "text/html" in ctype
    import re

    script = re.search(rb'src="(/assets/[^"]+\.js)"', html)
    assert script, "sin script en index.html"
    js, jtype = call("GET", script.group(1).decode(), raw=True)
    assert "javascript" in jtype and len(js) > 1000, jtype
    call("GET", "/ajustes", raw=True)  # rutas de la interfaz: sirven index.html
    return f"{script.group(1).decode()} ({len(js) // 1024} KB)"


def t_folder():
    call("POST", "/api/app/open-data-folder")
    return "Finder"


def t_logs():
    log = DATA / "app.log"
    assert log.exists() and log.stat().st_size > 0, "sin app.log"
    return f"app.log {log.stat().st_size} bytes"


for title, fn in (("servidor", t_health), ("información", t_info), ("modo demo", t_demo), ("vistas", t_views),
                  ("informes", t_reports), ("historial", t_snapshot), ("Llavero", t_keychain), ("API de Meta", t_meta_https),
                  ("interfaz", t_static), ("abrir carpeta", t_folder), ("registro", t_logs)):
    check(title, fn)

print(f"\n  {'Todo correcto' if not FAILS else 'Fallos: ' + ', '.join(FAILS)}")
sys.exit(1 if FAILS else 0)
