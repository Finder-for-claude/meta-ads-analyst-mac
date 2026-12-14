# Riesgos al descargar, descomprimir, abrir y usar la app en un Mac. Lo carga probar-en-mac.sh después de las
# pruebas normales (usa sus funciones y variables: APP, PROG, PROGS, DATA, PORT, NAME, OUT, ZIP, VERSION, BUILD…).
# Cada apartado deja el Mac como estaba. Ninguna orden puede quedarse esperando: todo lleva tiempo máximo.

TPY="$HOME/maa-python/bin/python3"   # Python para las herramientas de prueba (no depende del programa instalado)
rm -rf "$HOME/maa-python"; ditto "$PROG/python" "$HOME/maa-python"

stuck() {  # el lanzador sigue abierto cuando no debería: se guarda dónde está parado (pila) y una captura
  local p; p=$(launcher_pid); [ -n "$p" ] || return 0
  ps -o pid,ppid,stat,etime,command -p "$p" | cut -c1-200
  limited 30 sample "$p" 2 -file "$OUT/pila-$(echo "$1" | tr -c 'a-zA-Z0-9' '-').txt" >/dev/null 2>&1
  screencapture -x "$OUT/atascada-$(echo "$1" | tr -c 'a-zA-Z0-9' '-').png" 2>/dev/null
  cp "$DATA/lanzador.log" "$OUT/lanzador-atascada-$(echo "$1" | tr -c 'a-zA-Z0-9' '-').log" 2>/dev/null
}
all_down() {  # cierra cualquier resto de la app (de un apartado anterior), aunque haya que forzarlo
  pkill -f "/Contents/MacOS/MetaAdsAnalyst" 2>/dev/null; pkill -f "arrancar.py" 2>/dev/null
  local i; for i in $(seq 1 20); do [ -z "$(launcher_pid)" ] && break; sleep 0.5; done
  if [ -n "$(launcher_pid)" ]; then
    ko "la app no se cerró con SIGTERM (como ⌘Q)"; stuck "sigterm"
    pkill -9 -f "/Contents/MacOS/MetaAdsAnalyst" 2>/dev/null
  fi
  pkill -9 -f "arrancar.py" 2>/dev/null; wait_down 20; sleep 1
}
count() { pgrep -f "$1" | wc -l | tr -d ' '; }
log_has() { grep -q -- "$1" "${2:-$DATA/lanzador.log}" 2>/dev/null; }
no_dialogs() {  # ningún aviso del sistema en pantalla (Gatekeeper, permisos, Llavero, cortafuegos, Xcode…)
  local found
  found=$("$TPY" -I "$HERE/avisos.py" 2>&1)
  if [ -z "$found" ]; then ok "macOS no mostró ningún aviso ($1)"; return 0; fi
  ko "macOS mostró un aviso ($1): $found"; screencapture -x "$OUT/aviso-$(echo "$1" | tr -c 'a-zA-Z0-9' '-').png"
  killall CoreServicesUIAgent UserNotificationCenter 2>/dev/null; return 1
}
wait_exit() {  # espera a que el lanzador termine solo (fallos que deben avisar y cerrar la app)
  local i; for i in $(seq 1 "${1:-120}"); do [ -z "$(launcher_pid)" ] && return 0; sleep 0.5; done
  stuck "${2:-sin-cerrar}"; return 1
}
quarantine() { xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");Safari;$(uuidgen)" "$1"; }
approve() {  # como «Abrir igualmente»: la app aprobada, los archivos internos con la marca de internet
  xattr -dr com.apple.quarantine "$1"
  local f; for f in "$1"/Contents/Resources/[!.]*.tar.gz; do quarantine "$f"; done
}

"$TPY" -I "$HERE/avisos.py" --todas > "$OUT/ventanas-al-empezar.txt" 2>&1
all_down


say "El zip: nombres sencillos y sin archivos de otros sistemas"
BAD=$(zipinfo -1 "$ZIP" | LC_ALL=C grep -n '[^ -~]' || true)
[ -z "$BAD" ] && ok "todos los nombres del zip son ASCII (se descomprime igual con cualquier programa)" || ko "nombres con caracteres especiales: $BAD"
JUNK=$(zipinfo -1 "$ZIP" | grep -E '(^|/)(__MACOSX|\._|\.DS_Store|Thumbs\.db|desktop\.ini)' || true)
[ -z "$JUNK" ] && ok "sin archivos de otros sistemas (__MACOSX, ._*, .DS_Store, Thumbs.db)" || ko "archivos sobrantes: $JUNK"
zipinfo "$ZIP" | grep -q " stor \| defN " && ok "compresión estándar (deflate)" || warn "compresión no estándar"


say "Descomprimir con doble clic (Utilidad de Archivos) en Descargas"
DL="$HOME/Downloads"; mkdir -p "$DL"
ZNAME=$(basename "$ZIP"); STEM="${ZNAME%.zip}"
rm -rf "$DL/$ZNAME" "$DL/$STEM"*
cp "$ZIP" "$DL/$ZNAME"; quarantine "$DL/$ZNAME"
limited 30 open -g -a "Archive Utility" "$DL/$ZNAME" || warn "open de la Utilidad de Archivos (código $?)"
for i in $(seq 1 120); do  # termina cuando la Utilidad de Archivos se cierra sola
  [ -d "$DL/$STEM/$NAME.app" ] && ! pgrep -x "Archive Utility" >/dev/null && break; sleep 0.5
done
DLAPP="$DL/$STEM/$NAME.app"
if [ -d "$DLAPP" ]; then
  ok "la Utilidad de Archivos creó «Descargas/${STEM}» con la app"
  ls -la "$DL/$STEM"
  [ -f "$DL/$STEM/LEEME.txt" ] && ok "LEEME.txt junto a la app" || ko "falta LEEME.txt"
else
  ko "la Utilidad de Archivos no descomprimió el zip"; screencapture -x "$OUT/utilidad-de-archivos.png"
  pkill -x "Archive Utility"; mkdir -p "$DL/$STEM"; ditto -x -k "$DL/$ZNAME" "$DL/$STEM"
fi
[ -x "$DLAPP/Contents/MacOS/MetaAdsAnalyst" ] && ok "el lanzador conserva el permiso de ejecución" || ko "el lanzador perdió el permiso de ejecución"
xattr -p com.apple.quarantine "$DLAPP" >/dev/null 2>&1 && ok "la app lleva la marca de internet (macOS la revisará al abrirla)" \
  || warn "la Utilidad de Archivos no propagó la marca de internet"
codesign --verify --deep --strict "$DLAPP" 2>&1 && ok "firma intacta tras descomprimir con doble clic" || ko "firma dañada al descomprimir con doble clic"
diff -rq "$APP" "$DLAPP" >"$OUT/diferencias-utilidad.txt" 2>&1 && ok "contenido idéntico al del zip" || { ko "contenido distinto:"; head "$OUT/diferencias-utilidad.txt"; }
no_dialogs "descomprimir"


say "Abrir la app aprobada sin sacarla de Descargas (App Translocation: macOS la ejecuta desde una copia aleatoria)"
# Como en el Mac del cliente: la Utilidad de Archivos marca todos los archivos (0083) y, al pulsar «Abrir
# igualmente», macOS marca la app como aprobada (00c3) sin quitar la marca. Mientras no se mueva de Descargas con
# el Finder, macOS la abre cada vez desde una copia aleatoria de solo lectura (App Translocation).
QID=$(uuidgen); QTS=$(printf '%x' "$(date +%s)")
find "$DLAPP" -exec xattr -w com.apple.quarantine "0083;$QTS;Safari;$QID" {} \;
xattr -w com.apple.quarantine "00c3;$QTS;Safari;$QID" "$DLAPP"
rm -rf "$PROGS"   # instalación nueva leyendo la app desde la copia trasladada
open "$DLAPP" 2>/dev/null &   # en segundo plano: si Gatekeeper preguntara, open esperaría a que alguien conteste
OPENER=$!
if wait_up 240; then
  ok "la app aprobada se abre sin preguntar nada más"
  TLPATH=$(grep -o 'desde .*' "$DATA/lanzador.log" | head -1 | cut -c7-)
  case "$TLPATH" in
    *AppTranslocation*) ok "macOS la ejecuta desde una copia trasladada: $TLPATH"
      ( : > "$TLPATH/escritura" ) 2>/dev/null && { ko "la copia trasladada admite escritura"; rm -f "$TLPATH/escritura"; } \
        || ok "la copia trasladada es de solo lectura" ;;
    *) warn "macOS no la trasladó en este Mac (desde $TLPATH)" ;;
  esac
  [ "$(cat "$PROG/instalado.txt" 2>/dev/null)" = "$BUILD" ] && ok "instalado desde la app trasladada" || ko "instalación incompleta desde la app trasladada"
  xattr -lr "$PROG" 2>/dev/null | grep -q com.apple.quarantine && ko "el programa instalado conserva la marca de internet" \
    || ok "el programa instalado no conserva la marca de internet"
  sleep 4; no_dialogs "trasladada"
  quit_app "trasladada"
else
  screencapture -x "$OUT/trasladada.png"
  warn "Gatekeeper no acepta en este Mac de pruebas la aprobación simulada (00c3): ver trasladada.png"
  killall CoreServicesUIAgent 2>/dev/null
fi
kill "$OPENER" 2>/dev/null; all_down


say "Abrir la app desde Descargas y desde el Escritorio, sin moverla (instalación leyendo desde esas carpetas)"
approve "$DLAPP"   # aprobada y sin marca en la app: así no se traslada y se lee de verdad desde Descargas
for WHERE in Descargas Escritorio; do
  place="$DLAPP"
  if [ "$WHERE" = Escritorio ]; then place="$HOME/Desktop/$NAME.app"; rm -rf "$place"; ditto "$DLAPP" "$place"; approve "$place"; fi
  rm -rf "$PROGS"
  if open_app "$place" 480 "$WHERE"; then
    log_has "desde $place" && ok "abierta desde $place" || ko "el registro no muestra $place"
    sleep 4; no_dialogs "$WHERE"
    quit_app "$WHERE"
  fi
done
rm -rf "$HOME/Desktop/$NAME.app"; all_down


say "Abrir una segunda copia de la app con la primera abierta"
open_app "$APP" 120 "primera copia"
FIRST=$(launcher_pid)
for second in "$DLAPP" "$APP"; do   # otra copia en otra carpeta, y otra instancia de la misma copia
  limited 60 open -n "$second"
  sleep 3
  for i in $(seq 1 60); do [ "$(count /Contents/MacOS/MetaAdsAnalyst)" = 1 ] && break; sleep 0.5; done
  if [ "$(count /Contents/MacOS/MetaAdsAnalyst)" = 1 ] && [ "$(launcher_pid)" = "$FIRST" ] \
     && [ "$(count 'arrancar.py --exit-with-parent')" = 1 ] && up; then
    ok "la segunda copia abrió la ventana y se cerró; sigue una sola app con un solo servidor ($second)"
  else
    ko "segunda copia ($second): apps=$(count /Contents/MacOS/MetaAdsAnalyst) servidores=$(count 'arrancar.py --exit-with-parent')"
    ps aux | grep -E "MetaAdsAnalyst|arrancar.py" | grep -v grep
  fi
done
log_has "ya estaba abierto" && ok "registrado: «ya estaba abierto»" || ko "la segunda copia no dejó constancia en el registro"
quit_app "dos copias"; all_down


say "El puerto 8765 lo usa otro programa (en 127.0.0.1 y en ::1)"
for bind in 127.0.0.1 ::1; do
  "$TPY" -I -m http.server "$PORT" --bind "$bind" --directory "$OUT" >/dev/null 2>&1 &
  OTHER=$!; sleep 2
  STAMP=$(stat -f %m "$PROG/instalado.txt")
  limited 60 open "$APP"; sleep 1
  if wait_exit 120 "puerto-$bind"; then ok "la app avisa y se cierra (otro programa en $bind)"; else ko "la app no se cerró (otro programa en $bind)"; all_down; fi
  grep -q "otro programa" "$DATA/lanzador.log" "$DATA/app.log" 2>/dev/null && ok "el aviso dice que el puerto lo usa otro programa" \
    || { ko "el aviso no explica el problema"; tail -5 "$DATA/lanzador.log"; }
  [ "$(stat -f %m "$PROG/instalado.txt")" = "$STAMP" ] && ok "no reinstaló el programa por error" || ko "reinstaló el programa sin motivo"
  kill -0 "$OTHER" 2>/dev/null && ok "el otro programa sigue funcionando" || ko "la app cerró el otro programa"
  [ "$(count 'arrancar.py')" = 0 ] && ok "no quedó ningún servidor abierto" || ko "quedó un servidor abierto"
  kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null; all_down
done

say "Un error tal como lo ve el cliente: ventana de aviso (puerto ocupado) y salir con el aviso abierto"
# Las demás pruebas de errores van sin ventanas (MAA_SIN_DIALOGOS). Esta comprueba la ventana de verdad: que aparece
# y que la app nunca se queda bloqueada (en un Mac con Intel de pruebas, macOS no llegaba a dibujarla).
launchctl unsetenv MAA_SIN_DIALOGOS
"$TPY" -I -m http.server "$PORT" --bind 127.0.0.1 --directory "$OUT" >/dev/null 2>&1 &
OTHER=$!; sleep 2
limited 60 open "$APP"; SHOWN=""
for i in $(seq 1 90); do  # hasta 45 s
  [ -z "$(launcher_pid)" ] && break
  "$TPY" -I "$HERE/avisos.py" --todas 2>/dev/null | grep -q "^Meta Ads Analyst |" && { SHOWN=1; break; }
  sleep 0.5
done
if [ -n "$SHOWN" ]; then
  ok "el cliente ve la ventana de aviso del error"
  sleep 1; screencapture -x "$OUT/aviso-de-error.png" 2>/dev/null
  log_has "otro programa" && ok "el error queda en el registro" || ko "el error no está en el registro"
  pkill -TERM -f "/Contents/MacOS/MetaAdsAnalyst"  # como ⌘Q o «Salir» en el Dock con el aviso abierto
  if wait_exit 30 "aviso-abierto"; then ok "con el aviso abierto, salir cierra la app"; else ko "con el aviso abierto, la app no se cierra"; fi
elif [ -z "$(launcher_pid)" ]; then
  if log_has "no llegó a mostrarse"; then
    ok "la app no se quedó bloqueada: se cerró sola y dejó el error en el registro"
    warn "macOS no dibujó la ventana de aviso en este Mac de pruebas (su servicio de iconos no respondió)"
  else
    ko "la app se cerró sin mostrar el aviso"; tail -5 "$DATA/lanzador.log"
  fi
else
  ko "la app sigue abierta sin mostrar el aviso (bloqueada)"; stuck "aviso-bloqueado"
fi
kill "$OTHER" 2>/dev/null; wait "$OTHER" 2>/dev/null
launchctl setenv MAA_SIN_DIALOGOS 1; all_down


say "Meta Ads Analyst ya abierto en otra cuenta de usuario del Mac"
# macOS no deja que otra cuenta use un puerto que la anterior acaba de cerrar (TIME_WAIT, unos 30 s).
for i in $(seq 1 90); do netstat -an -p tcp | grep -q "127.0.0.1.$PORT .*TIME_WAIT" || break; sleep 1; done
echo "  puerto libre para otra cuenta tras ${i} s"
OTHERDIR=/private/tmp/maa-otra-cuenta
sudo -n rm -rf "$OTHERDIR"; mkdir -p "$OTHERDIR/datos"; ditto "$PROG" "$OTHERDIR/programa"
chmod -R a+rX "$OTHERDIR"; sudo -n chown -R nobody "$OTHERDIR/datos"
sudo -n -u nobody env HOME="$OTHERDIR/datos" MAA_DATA_DIR="$OTHERDIR/datos" \
  "$OTHERDIR/programa/python/bin/python3" -I -X utf8 "$OTHERDIR/programa/arrancar.py" --no-browser > "$OUT/otra-cuenta.log" 2>&1 &
if wait_up 120; then
  echo "  servidor de la otra cuenta: $(health)"
  limited 60 open "$APP"; sleep 1
  if wait_exit 120 "otra-cuenta"; then ok "la app no usa el programa de la otra cuenta: avisa y se cierra"; else ko "la app no se cerró"; fi
  grep -q "otra cuenta de usuario" "$DATA/lanzador.log" "$DATA/app.log" 2>/dev/null && ok "el aviso explica que está abierto en otra cuenta" \
    || { ko "el aviso no menciona la otra cuenta"; tail -5 "$DATA/lanzador.log"; }
  pgrep -f "/Contents/MacOS/MetaAdsAnalyst" >/dev/null && ko "la app siguió abierta" || true
else
  warn "no se pudo arrancar el programa como otro usuario (ver otra-cuenta.log)"
fi
sudo -n pkill -u nobody -f arrancar.py; wait_down 20; sudo -n rm -rf "$OTHERDIR"; all_down


say "Carpetas con espacios, acentos, emoji y comillas, y el programa en un disco que distingue mayúsculas"
CS_IMG="$HOME/maa-mayusculas.dmg"; CS_VOL="$HOME/Disco MAA"; rm -f "$CS_IMG"; mkdir -p "$CS_VOL"
if hdiutil create -quiet -size 500m -fs "Case-sensitive APFS" -volname "MAA Mayúsculas" "$CS_IMG" \
   && hdiutil attach -quiet -nobrowse -mountpoint "$CS_VOL" "$CS_IMG"; then
  SDATA="$HOME/Datos ñ á 😀 (prueba) 'x'"; SPROGS="$CS_VOL/Programa ñ 😀"
  rm -rf "$SDATA"
  launchctl setenv MAA_DATA_DIR "$SDATA"; launchctl setenv MAA_PROGRAM_DIR "$SPROGS"
  if open_app "$APP" 480 "rutas especiales"; then
    [ "$(cat "$SPROGS/$VERSION/instalado.txt" 2>/dev/null)" = "$BUILD" ] && ok "instalado en «${SPROGS}» (disco que distingue mayúsculas)" || ko "no se instaló en $SPROGS"
    [ -f "$SDATA/lanzador.log" ] && ok "datos en «${SDATA}»" || ko "sin datos en $SDATA"
    "$TPY" -I -X utf8 "$HERE/humo.py" "$SPROGS/$VERSION" "$SDATA" "$PORT" > "$OUT/humo-rutas.txt" 2>&1 \
      && ok "API completa con esas carpetas (informes, Llavero, CSV…)" || { ko "la API falla con esas carpetas"; tail -15 "$OUT/humo-rutas.txt"; }
    sleep 2; no_dialogs "rutas especiales"
    cp "$SDATA/lanzador.log" "$OUT/lanzador-rutas.log" 2>/dev/null
    quit_app "rutas especiales"
  fi
  launchctl unsetenv MAA_DATA_DIR; launchctl unsetenv MAA_PROGRAM_DIR; all_down
  hdiutil detach -quiet "$CS_VOL" || hdiutil detach -quiet -force "$CS_VOL"; rm -rf "$SDATA"
else
  ko "no se pudo crear el disco de prueba que distingue mayúsculas"
fi
rm -f "$CS_IMG"


say "La app en un disco externo exFAT (por ejemplo, una memoria USB)"
EX_IMG="$HOME/maa-usb.dmg"; EX_VOL="$HOME/USB MAA"; rm -f "$EX_IMG"; mkdir -p "$EX_VOL"
if hdiutil create -quiet -size 300m -fs ExFAT -volname "MAAUSB" "$EX_IMG" && hdiutil attach -quiet -nobrowse -mountpoint "$EX_VOL" "$EX_IMG"; then
  ditto "$DLAPP" "$EX_VOL/$NAME.app" && approve "$EX_VOL/$NAME.app"
  codesign --verify --deep --strict "$EX_VOL/$NAME.app" 2>"$OUT/codesign-exfat.txt" && ok "firma válida en exFAT" \
    || warn "codesign en exFAT: $(head -2 "$OUT/codesign-exfat.txt" | tr '\n' ' ')"
  rm -rf "$PROGS"
  if open_app "$EX_VOL/$NAME.app" 480 "exfat"; then ok "funciona desde un disco exFAT"; sleep 2; no_dialogs "exfat"; quit_app "exfat"; fi
  all_down; hdiutil detach -quiet "$EX_VOL" || hdiutil detach -quiet -force "$EX_VOL"
else
  warn "no se pudo crear el disco exFAT de prueba"
fi
rm -f "$EX_IMG"


say "Sin espacio libre en el disco al instalar"
FULL_IMG="$HOME/maa-lleno.dmg"; FULL_VOL="$HOME/Disco lleno"; rm -f "$FULL_IMG"; mkdir -p "$FULL_VOL"
if hdiutil create -quiet -size 60m -fs HFS+ -volname "MAALLENO" "$FULL_IMG" && hdiutil attach -quiet -nobrowse -mountpoint "$FULL_VOL" "$FULL_IMG"; then
  launchctl setenv MAA_PROGRAM_DIR "$FULL_VOL/Programa"
  limited 60 open "$APP"; sleep 1
  if wait_exit 120 "disco-lleno"; then ok "la app avisa y se cierra"; else ko "la app no terminó"; all_down; fi
  log_has "No queda espacio libre suficiente" && ok "el aviso dice que falta espacio: $(grep -o 'No queda espacio[^.]*' "$DATA/lanzador.log" | head -1)" \
    || { ko "el aviso no explica que falta espacio"; tail -5 "$DATA/lanzador.log"; }
  ls -A "$FULL_VOL/Programa" 2>/dev/null | grep -v "^\.instalar\.lock$" | grep -q . && ko "quedaron restos: $(ls -A "$FULL_VOL/Programa")" \
    || ok "no quedó ninguna instalación a medias"
  launchctl unsetenv MAA_PROGRAM_DIR; all_down
  hdiutil detach -quiet "$FULL_VOL" || hdiutil detach -quiet -force "$FULL_VOL"
else
  ko "no se pudo crear el disco lleno de prueba"
fi
rm -f "$FULL_IMG"


say "Salir a mitad de la primera instalación (⌘Q y salida forzada) y volver a abrir"
for how in TERM KILL; do
  rm -rf "$PROGS"
  open "$APP" &   # en segundo plano: hay que congelar tar en cuanto empiece (la instalación dura 1-2 s)
  TAR=""
  for i in $(seq 1 3000); do TAR=$(pgrep -f "instalando-" | head -1); [ -n "$TAR" ] && break; done
  if [ -n "$TAR" ]; then
    kill -STOP "$TAR"   # a mitad de descomprimir
    echo "  instalación congelada a mitad: $(du -sh "$PROGS"/.*.instalando-* 2>/dev/null | head -1)"
    sleep 1; P=$(launcher_pid); kill -"$how" "$P"
    gone "$P" 30 && ok "la app se cerró a mitad de la instalación (SIG$how)" || ko "la app no se cerró durante la instalación (SIG$how)"
    kill -9 "$TAR" 2>/dev/null   # como un corte de luz: la descompresión queda a medias
  else
    ko "no se vio la instalación para interrumpirla (SIG$how)"; all_down
  fi
  ls -A "$PROGS"; sleep 1
  if open_app "$APP" 480 "tras SIG$how"; then
    [ "$(cat "$PROG/instalado.txt" 2>/dev/null)" = "$BUILD" ] && ok "instalación completa al volver a abrir (tras SIG$how)" || ko "instalación incompleta (tras SIG$how)"
    sleep 4
    LEFT=$(ls -A "$PROGS" | grep -v -x -e "$VERSION" -e ".instalar.lock")
    [ -z "$LEFT" ] && ok "sin restos de la instalación interrumpida" || ko "restos: $LEFT"
    quit_app "tras SIG$how"
  fi
  all_down
done


say "Programa instalado dañado (por ejemplo, por un limpiador de disco): la app se repara sola"
rm -f "$PROG/python/bin/python3.13"
if open_app "$APP" 480 "sin Python"; then
  [ -x "$PROG/python/bin/python3.13" ] && ok "faltaba Python: se reinstaló solo" || ko "sigue faltando Python"
  quit_app "sin Python"
fi
all_down
rm -f "$PROG/backend/app/api/routes_admin.py"
if open_app "$APP" 480 "archivo borrado"; then
  log_has "se reinstala el programa" && ok "el servidor no arrancaba: se reinstaló solo y arrancó" || ko "arrancó sin reinstalar (¿?)"
  [ -f "$PROG/backend/app/api/routes_admin.py" ] && ok "archivo recuperado" || ko "sigue faltando el archivo"
  quit_app "archivo borrado"
fi
all_down


say "Cortafuegos de macOS activado (modo sigiloso y «bloquear todas las conexiones entrantes»)"
FW=/usr/libexec/ApplicationFirewall/socketfilterfw
echo "  antes: $("$FW" --getglobalstate 2>&1 | head -1)"
if sudo -n "$FW" --setglobalstate on >/dev/null 2>&1 && sudo -n "$FW" --setstealthmode on >/dev/null 2>&1; then
  echo "  ahora: $("$FW" --getglobalstate 2>&1 | head -1)"
  if open_app "$APP" 120 "cortafuegos"; then sleep 6; no_dialogs "cortafuegos"; screencapture -x "$OUT/cortafuegos.png"; quit_app "cortafuegos"; fi
  if sudo -n "$FW" --setblockall on >/dev/null 2>&1; then
    if open_app "$APP" 120 "bloquear todo"; then sleep 6; no_dialogs "bloquear todo"; quit_app "bloquear todo"; fi
    sudo -n "$FW" --setblockall off >/dev/null 2>&1
  fi
  "$FW" --listapps 2>/dev/null | grep -E "Meta Ads Analyst|MetaAdsAnalyst|python3\.13" && ko "el cortafuegos registró la app" \
    || ok "el cortafuegos no tuvo que preguntar por la app"
  sudo -n "$FW" --setstealthmode off >/dev/null 2>&1; sudo -n "$FW" --setglobalstate off >/dev/null 2>&1
else
  warn "no se pudo activar el cortafuegos en este Mac"
fi
all_down


say "Programas que ejecuta la app (ninguno debe necesitar las herramientas de desarrollo de Xcode)"
rm -rf "$PROGS"
sudo -n eslogger exec > "$OUT/exec.jsonl" 2>"$OUT/eslogger.txt" &
sleep 3
if [ -s "$OUT/eslogger.txt" ] && ! pgrep -x eslogger >/dev/null; then
  warn "eslogger no disponible: $(head -1 "$OUT/eslogger.txt")"
else
  if open_app "$APP" 480 "programas"; then
    sleep 3
    curl -s -o /dev/null --max-time 20 -X POST -H "X-MAA-Client: 1" "http://127.0.0.1:$PORT/api/app/open-data-folder"
    limited 60 open "$APP"; sleep 4   # reabrir: otra ventana
    quit_app "programas"
  fi
  sleep 2
fi
sudo -n pkill -x eslogger 2>/dev/null; sleep 1
if [ -s "$OUT/exec.jsonl" ]; then
  "$TPY" -I "$HERE/programas.py" "$OUT/exec.jsonl"; CODE=$?
  case $CODE in
    0) ok "solo ejecuta programas que trae macOS o la propia app" ;;
    2) warn "el registro de eslogger no incluye la app" ;;
    *) ko "ejecuta programas de las herramientas de desarrollo de Xcode (en un Mac sin ellas pediría instalarlas)" ;;
  esac
fi
all_down
