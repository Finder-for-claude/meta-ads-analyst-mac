#!/bin/bash
# Prueba completa del paquete para clientes en un Mac de verdad (la ejecuta GitHub Actions: pruebas.yml).
#
#   pruebas/probar-en-mac.sh "Meta Ads Analyst 1.0.8 (Mac).zip" [pruebas-mac-1.0.8.tar.gz]
#
# Hace lo que haría un cliente y comprueba cada paso: descomprimir el zip descargado (con la marca de cuarentena
# de internet), firma de la app, primera apertura con instalación, servidor, ventana, API (demo, informes, Llavero,
# HTTPS con Meta), interfaz en Safari, reabrir desde el Dock, salir, cierre si la app termina de golpe, segunda
# apertura sin reinstalar, app en /Applications de solo lectura y las pruebas del servidor con el Python incluido.
# No necesita contraseñas: usa un llavero temporal. Deja registros y capturas en $RESULTADOS (./resultados).
set -uo pipefail

ZIP="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
TESTS="${2:-}"
[ -n "$TESTS" ] && TESTS="$(cd "$(dirname "$TESTS")" && pwd)/$(basename "$TESTS")"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${RESULTADOS:-$PWD/resultados}"
mkdir -p "$OUT"
PORT=8765
NAME="Meta Ads Analyst"
DATA="$HOME/Library/Application Support/$NAME"
PROGS="$HOME/Library/Application Support/$NAME (programa)"
WORK="$HOME/Descargas de prueba ñ"
FAILS=()

say() { printf '\n== %s\n' "$*"; }
ok() { printf '  OK    %s\n' "$*"; }
ko() { printf '  FALLO %s\n' "$*"; FAILS+=("$*"); }
warn() { printf '  AVISO %s\n' "$*"; }
health() { curl -s --max-time 2 "http://127.0.0.1:$PORT/api/health"; }
up() { health | grep -q '"Meta Ads Analyst"'; }
wait_up() { local i; for i in $(seq 1 "${1:-240}"); do up && return 0; sleep 0.5; done; return 1; }
wait_down() { local i; for i in $(seq 1 "${1:-60}"); do curl -s -o /dev/null --max-time 1 "http://127.0.0.1:$PORT/" || return 0; sleep 0.5; done; return 1; }
launcher_pid() { pgrep -f "/Contents/MacOS/MetaAdsAnalyst" | head -1; }
server_pid() { pgrep -f "arrancar.py --exit-with-parent" | head -1; }
gone() { local i; for i in $(seq 1 "${2:-60}"); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.5; done; return 1; }
limited() {  # ejecuta una orden con un tiempo máximo (macOS no trae «timeout»)
  local secs=$1; shift
  "$@" & local pid=$! i
  for i in $(seq 1 $((secs * 2))); do kill -0 "$pid" 2>/dev/null || { wait "$pid"; return $?; }; sleep 0.5; done
  kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124
}
collect() {
  cp "$DATA/lanzador.log" "$OUT/lanzador-$1.log" 2>/dev/null || true
  cp "$DATA/app.log" "$OUT/app-$1.log" 2>/dev/null || true
  screencapture -x "$OUT/pantalla-$1.png" 2>/dev/null || true
}
open_app() {  # abre la app como lo hace Finder (LaunchServices) y espera al servidor
  local started=$SECONDS
  limited 60 open "$1" || { ko "open $1 (código $?)"; collect "$3"; return 1; }  # nunca se queda esperando
  if wait_up "${2:-240}"; then ok "servidor listo en $((SECONDS - started)) s ($3)"; return 0; fi
  ko "el servidor no arrancó ($3)"; collect "$3"; return 1
}
quit_app() {  # sale como con ⌘Q (SIGTERM al lanzador; la app lo trata igual que «Salir»)
  local app server
  app=$(launcher_pid); server=$(server_pid)
  [ -n "$app" ] || { ko "no hay lanzador que cerrar ($1)"; return 1; }
  kill -TERM "$app"
  if gone "$app" 40 && { [ -z "$server" ] || gone "$server" 10; } && wait_down 10; then
    ok "salir: app y servidor cerrados, puerto libre ($1)"
  else
    ko "salir: algo sigue abierto ($1)"; ps aux | grep -E "MetaAdsAnalyst|arrancar.py" | grep -v grep; collect "salir-$1"
    pkill -9 -f "/Contents/MacOS/MetaAdsAnalyst"; pkill -9 -f "arrancar.py"; wait_down 10
  fi
}

say "Sistema"
sw_vers; uname -m; echo "Apple Silicon: $(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)"
ARCH=$( [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ] && echo arm64 || echo x86_64 )
pkill -f "/Contents/MacOS/MetaAdsAnalyst" 2>/dev/null; rm -rf "$DATA" "$PROGS" "$WORK"; mkdir -p "$WORK"
launchctl setenv MAA_SIN_DIALOGOS 1  # sin ventanas de error que esperen a alguien

say "Llavero temporal (como el llavero de inicio de sesión de un usuario)"
KC="$HOME/Library/Keychains/maa-pruebas.keychain-db"
security delete-keychain "$KC" 2>/dev/null
security create-keychain -p pruebas "$KC" && security set-keychain-settings "$KC" && security unlock-keychain -p pruebas "$KC" \
  && security list-keychains -d user -s "$KC" $(security list-keychains -d user | tr -d '"') \
  && security default-keychain -d user -s "$KC" && ok "llavero $(security default-keychain -d user | tr -d ' "')" \
  || ko "no se pudo preparar el llavero"

say "Descargar y descomprimir como un cliente"
xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$ZIP"
ditto -x -k "$ZIP" "$WORK" && ok "descomprimido en $WORK" || ko "no se pudo descomprimir"
APP="$WORK/$NAME.app"
ls -la "$WORK"
[ -f "$WORK/LEEME.txt" ] && ok "LEEME.txt" || ko "falta LEEME.txt"
xattr -p com.apple.quarantine "$APP" >/dev/null 2>&1 && ok "la app tiene la marca de cuarentena (como al descargarla)" \
  || warn "ditto no copió la marca de cuarentena"
[ -x "$APP/Contents/MacOS/MetaAdsAnalyst" ] && ok "el lanzador es ejecutable" || ko "el lanzador no es ejecutable"
ARCHS=" $(lipo -archs "$APP/Contents/MacOS/MetaAdsAnalyst") "
[[ "$ARCHS" == *" arm64 "* && "$ARCHS" == *" x86_64 "* ]] && ok "lanzador universal (Intel y Apple Silicon)" || ko "lanzador:$ARCHS"
plutil -lint "$APP/Contents/Info.plist" >/dev/null && ok "Info.plist válido" || ko "Info.plist no válido"
GKCOPY="$HOME/Copia para Gatekeeper/$NAME.app"; rm -rf "$HOME/Copia para Gatekeeper"; mkdir -p "$HOME/Copia para Gatekeeper"
ditto "$APP" "$GKCOPY"   # se abre al final, sin haberla aprobado nunca, para ver el aviso de Gatekeeper
# Un cliente con Chrome o Edge ya los ha abierto alguna vez. En los Mac de GitHub están instalados pero nunca se han
# abierto: macOS pediría confirmarlos y la ventana del programa no se vería.
for b in "/Applications/Google Chrome.app" "/Applications/Microsoft Edge.app"; do
  [ -d "$b" ] || continue
  sudo -n xattr -dr com.apple.quarantine "$b" 2>/dev/null
  xattr -p com.apple.quarantine "$b" >/dev/null 2>&1 && warn "no se pudo marcar como ya usado: $b" || echo "  $b: como en un Mac donde ya se ha usado"
done
# …y ya pasaron su bienvenida (si no, la primera vez muestran su pantalla de bienvenida encima de todo).
for d in "Google/Chrome" "Microsoft Edge"; do
  mkdir -p "$HOME/Library/Application Support/$d" && touch "$HOME/Library/Application Support/$d/First Run"
done

say "Firma (sin firma válida, macOS diría que la app está dañada)"
if codesign --verify --deep --strict --verbose=2 "$APP" 2>&1; then ok "codesign --verify --deep --strict"; else ko "firma no válida"; fi
codesign -dvvv "$APP" 2>&1 | grep -E "Identifier|Format|CodeDirectory|Signature|Sealed|Info.plist" || true
echo "  Evaluación de Gatekeeper (se espera «rejected»: no está notarizada; el cliente confirma con «Abrir igualmente»):"
spctl --assess --type execute -vv "$APP" 2>&1 | sed 's/^/    /' || true
if command -v syspolicy_check >/dev/null; then syspolicy_check distribution "$APP" 2>&1 | head -20 | sed 's/^/    /' || true; fi

say "Primera apertura (el cliente ya ha confirmado «Abrir igualmente»)"
# La aprobación del cliente se simula quitando la marca a la app; los archivos internos la conservan, como pasa de
# verdad, y el lanzador tiene que instalar el programa sin ella.
xattr -dr com.apple.quarantine "$APP"
for f in "$APP"/Contents/Resources/*.tar.gz; do xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;" "$f"; done
mkdir -p "$PROGS/0.0.1/python" && echo viejo > "$PROGS/0.0.1/instalado.txt"   # versión anterior: se debe borrar
open_app "$APP" 480 "primera" || { collect primera; }
BUILD=$(cat "$APP/Contents/Resources/version.txt")
VERSION=${BUILD%% *}
PROG="$PROGS/$VERSION"
PY="$PROG/python/bin/python3"
[ "$(cat "$PROG/instalado.txt" 2>/dev/null)" = "$BUILD" ] && ok "instalado $BUILD en $PROG" || ko "instalación incompleta"
file "$PROG/python/bin/python3.13" | grep -q "$ARCH" && ok "Python de $ARCH: $("$PY" -c 'import platform,sys; print(sys.version.split()[0], platform.machine())')" \
  || ko "Python de otra arquitectura: $(file "$PROG/python/bin/python3.13")"
if xattr -lr "$PROG" 2>/dev/null | grep -q com.apple.quarantine; then ko "quedan archivos con cuarentena en el programa"; else ok "el programa instalado no tiene marcas de cuarentena"; fi
sleep 3
[ -d "$PROGS/0.0.1" ] && ko "no se borró la versión anterior" || ok "versión anterior borrada"
APP_PID=$(launcher_pid); SRV_PID=$(server_pid)
[ -n "$SRV_PID" ] && [ "$(ps -o ppid= -p "$SRV_PID" | tr -d ' ')" = "$APP_PID" ] && ok "el servidor es hijo de la app (PID $APP_PID → $SRV_PID)" \
  || ko "procesos: app=$APP_PID servidor=$SRV_PID"
health | "$PY" -c 'import json,sys; h=json.load(sys.stdin); print("  ", h)'
sleep 6
if pgrep -fl -- "--app=http://localhost:$PORT" >/dev/null; then ok "ventana de aplicación abierta: $(pgrep -fl -- "--app=http://localhost:$PORT" | head -1 | cut -c1-120)"
elif pgrep -x Safari >/dev/null; then ok "ventana abierta en Safari"; else warn "no se ve la ventana (¿sin navegador?)"; fi
screencapture -x "$OUT/ventana-inicial.png" 2>/dev/null

say "API (modo demo, análisis, informes, Llavero, HTTPS con Meta)"
"$PY" -I -X utf8 "$HERE/humo.py" "$PROG" "$DATA" "$PORT" || ko "prueba de la API"

say "Interfaz en Safari"
pkill -x Safari 2>/dev/null; sleep 1
# Primera apertura de Safari antes de controlarlo: en los Mac con Intel de GitHub tarda tanto que safaridriver
# se rinde («session timed out while connecting to a Safari instance»).
limited 30 open -g -a Safari; sleep 20; pkill -x Safari 2>/dev/null; sleep 3
if sudo -n safaridriver --enable 2>/dev/null; then
  safaridriver -p 4444 & DRIVER=$!; sleep 2
  "$PY" -I -X utf8 "$HERE/navegador.py" 4444 "$OUT/safari" "$PORT"; rc=$?
  if [ "$rc" -eq 3 ]; then
    warn "safaridriver no pudo controlar Safari en este Mac de pruebas (Safari se comprueba también en «navegador predeterminado»)"
  elif [ "$rc" -ne 0 ]; then ko "interfaz en Safari"; fi
  kill "$DRIVER" 2>/dev/null; pkill -x Safari 2>/dev/null
else
  warn "no se pudo activar safaridriver (sin sudo): se omite la prueba en Safari"
fi

say "Reabrir (doble clic en la app abierta / clic en el Dock)"
limited 60 open "$APP"; sleep 4
grep -q "Se abre una ventana" "$DATA/lanzador.log" && ok "la app abre otra ventana" || ko "no se reabrió la ventana"
[ "$(pgrep -f "/Contents/MacOS/MetaAdsAnalyst" | wc -l | tr -d ' ')" = "1" ] && [ "$(pgrep -f "arrancar.py --exit-with-parent" | wc -l | tr -d ' ')" = "1" ] \
  && ok "sigue habiendo una sola app y un solo servidor" || ko "procesos duplicados"
up && ok "el servidor sigue en marcha" || ko "el servidor se cayó al reabrir"

say "Salir"
cp "$DATA/lanzador.log" "$OUT/lanzador-primera.log"; cp "$DATA/app.log" "$OUT/app-primera.log" 2>/dev/null
quit_app "⌘Q"
grep -q "Saliendo" "$DATA/lanzador.log" && ok "salida ordenada registrada" || ko "sin salida ordenada en el registro"

say "Segunda apertura (sin reinstalar) y cierre con AppleScript"
STAMP=$(stat -f %m "$PROG/instalado.txt")
open_app "$APP" 120 "segunda"
[ "$(stat -f %m "$PROG/instalado.txt")" = "$STAMP" ] && ok "no se reinstaló" || ko "se reinstaló sin motivo"
if limited 30 osascript -e "tell application \"$NAME\" to quit" 2>"$OUT/osascript.txt"; then
  APP_PID=$(launcher_pid)
  if wait_down 40 && { [ -z "$APP_PID" ] || gone "$APP_PID" 20; }; then ok "«Salir» de macOS cierra la app y el servidor"; else ko "«Salir» de macOS no cerró todo"; quit_app "tras-applescript"; fi
else
  warn "AppleScript no permitido en este Mac ($(cat "$OUT/osascript.txt")): se sale con SIGTERM"; quit_app "segunda"
fi

say "Cierre forzado de la app (el servidor debe cerrarse solo)"
open_app "$APP" 120 "forzado"
SRV_PID=$(server_pid)
kill -9 "$(launcher_pid)"
if gone "$SRV_PID" 30 && wait_down 10; then ok "el servidor se cerró al terminar la app de golpe"; else ko "el servidor siguió abierto sin la app"; pkill -9 -f arrancar.py; fi

say "App en /Applications, de solo lectura y con espacios en la ruta"
ditto "$APP" "/Applications/$NAME.app" && chmod -R a-w "/Applications/$NAME.app"
open_app "/Applications/$NAME.app" 120 "aplicaciones" && grep -q "desde /Applications/$NAME.app" "$DATA/lanzador.log" \
  && ok "funciona desde /Applications" || ko "no funciona desde /Applications"
quit_app "aplicaciones"
chmod -R u+w "/Applications/$NAME.app"; rm -rf "/Applications/$NAME.app"

say "Sin Chrome, Edge ni Brave: el programa se abre en el navegador predeterminado"
launchctl setenv MAA_NAVEGADOR predeterminado
pkill -x Safari 2>/dev/null; pkill -x "Google Chrome" 2>/dev/null; sleep 2  # las ventanas anteriores se reconectarían
if open_app "$APP" 120 "navegador predeterminado"; then
  BROWSER_SEEN=""
  for i in $(seq 1 40); do  # quién está conectado al servidor (Safari conecta con com.apple.WebKit.Networking)
    BROWSER_SEEN=$(lsof +c 0 -nP -iTCP:"$PORT" -sTCP:ESTABLISHED 2>/dev/null | awk 'NR>1 {print $1}' \
      | grep -v -i -E "^(python.*|curl)$" | sort -u | tr '\n' ' ')
    [ -n "$BROWSER_SEEN" ] && break; sleep 0.5
  done
  sleep 3; screencapture -x "$OUT/navegador-predeterminado.png"
  case "$BROWSER_SEEN" in
    *WebKit*|*Safari*) ok "abierto en Safari, el navegador predeterminado (conectado: $BROWSER_SEEN)" ;;
    "") ko "ningún navegador cargó el programa" ;;
    *) warn "el navegador predeterminado de este Mac no es Safari (conectado: $BROWSER_SEEN)" ;;
  esac
  quit_app "navegador predeterminado"
fi
launchctl unsetenv MAA_NAVEGADOR; pkill -x Safari 2>/dev/null

say "Pruebas del servidor con el Python incluido"
if [ -n "$TESTS" ]; then
  T="$HOME/maa-pruebas"; rm -rf "$T"; mkdir -p "$T"
  ditto "$PROG/backend" "$T/backend" && tar -xzf "$TESTS" -C "$T"
  mv "$T/tests" "$T/backend/tests"
  (cd "$T/backend" && PYTHONPATH="$T/pt" MAA_PROBAR_LLAVERO=1 "$PY" -X utf8 -m pytest -q -p no:cacheprovider tests 2>&1) \
    > "$OUT/pytest.txt"
  tail -25 "$OUT/pytest.txt"
  grep -qE "^[0-9]+ passed" "$OUT/pytest.txt" && ! grep -qE "[0-9]+ (failed|error)" "$OUT/pytest.txt" \
    && ok "pytest: $(grep -E 'passed' "$OUT/pytest.txt" | tail -1)" || ko "pytest"
else
  warn "sin paquete de pruebas"
fi

# Riesgos al descargar, descomprimir, abrir y usar la app (Utilidad de Archivos, App Translocation, segunda copia,
# puerto ocupado, otra cuenta, rutas raras, exFAT, disco lleno, instalación interrumpida o dañada, cortafuegos…).
. "$HERE/riesgos.sh"

say "Gatekeeper: lo que ve el cliente al abrir la app descargada por primera vez (copia sin abrir)"
# Comparación: una app mínima firmada igual (ad hoc, sin notarizar) para distinguir lo que es propio de esta app.
CTRL="$HOME/Control.app"; rm -rf "$CTRL"; mkdir -p "$CTRL/Contents/MacOS"
printf 'int main(void){return 0;}' | clang -x c - -o "$CTRL/Contents/MacOS/Control" -mmacosx-version-min=11.0
cat > "$CTRL/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Control</string>
<key>CFBundleIdentifier</key><string>com.ejemplo.control</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
codesign --force --sign - "$CTRL" 2>/dev/null
if command -v syspolicy_check >/dev/null; then
  echo "  App de comparación (mínima, firma ad hoc, sin notarizar):"
  limited 90 syspolicy_check distribution "$CTRL" > "$OUT/syspolicy-control.txt" 2>&1
  grep -E "Severity|Full Error|passed|failed" "$OUT/syspolicy-control.txt" | sed 's/^/    /'
fi
# «open» espera a que alguien responda al aviso de Gatekeeper: se lanza aparte y se cierra el aviso después.
open "$GKCOPY" 2>/dev/null & OPEN_PID=$!
sleep 10
screencapture -x "$OUT/gatekeeper-primera-vez.png"
GK=$(spctl --status 2>&1); echo "  Gatekeeper en este Mac: $GK"
# Mientras macOS espera la respuesta, el proceso existe pero está detenido: lo que cuenta es si el servidor arranca.
if up; then
  if [[ "$GK" == *enabled* ]]; then ko "macOS abrió la app descargada sin pedir confirmación"; else warn "Gatekeeper está desactivado en este Mac de pruebas"; fi
else
  ok "macOS no la abre sin la confirmación del cliente (captura: gatekeeper-primera-vez.png)"
fi
killall CoreServicesUIAgent 2>/dev/null; sleep 2
kill "$OPEN_PID" 2>/dev/null; sleep 1; kill -9 "$OPEN_PID" 2>/dev/null
pkill -9 -f "$GKCOPY/Contents/MacOS/MetaAdsAnalyst" 2>/dev/null
limited 60 log show --last 3m --style compact --predicate 'process == "syspolicyd"' > "$OUT/syspolicyd.txt" 2>/dev/null
grep -iE "meta ads analyst|MetaAdsAnalyst|xprotect|malware|damaged|notari" "$OUT/syspolicyd.txt" | tail -15 | cut -c1-260 | sed 's/^/    /'

cp "$DATA"/*.log "$OUT/" 2>/dev/null
security default-keychain -d user -s login.keychain-db 2>/dev/null; security delete-keychain "$KC" 2>/dev/null
launchctl unsetenv MAA_SIN_DIALOGOS

say "Resultado ($(sw_vers -productVersion), $ARCH)"
if [ ${#FAILS[@]} -eq 0 ]; then echo "  Todo correcto."; exit 0; fi
printf '  Fallos:\n'; printf '    - %s\n' "${FAILS[@]}"; exit 1
