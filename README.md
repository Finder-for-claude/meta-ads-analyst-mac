# Meta Ads Analyst para Mac

Esta carpeta crea el paquete de **Meta Ads Analyst para macOS**: un zip con la app «Meta Ads Analyst», lista para
Mac con Apple Silicon o con Intel y macOS 11 o posterior. El programa es el mismo que el de Windows: se toma de la
carpeta del proyecto (`..\Meta Ads Analyst`). Aquí solo está lo propio de macOS. Así, cualquier cambio en el
programa llega a las dos versiones sin duplicar código.

## Generar el paquete (en Windows)

1. Compila la interfaz del proyecto, si ha cambiado (`scripts\iniciar.bat --build` en el proyecto).
2. Ejecuta **`empaquetar-mac.bat`**. El resultado es `entrega\Meta Ads Analyst <versión> (Mac).zip`.

La primera vez descarga lo necesario y lo guarda en `herramientas\` (sin versionar). Cada descarga se comprueba
con su SHA-256:

- **Python 3.13 para macOS**, de [python-build-standalone](https://github.com/astral-sh/python-build-standalone)
  (Astral): uno para Apple Silicon y otro para Intel.
- **Las dependencias del servidor para macOS**, de PyPI. Son las mismas versiones que tiene instaladas el
  entorno del proyecto (`.venv`).
- **[rcodesign](https://github.com/indygreg/apple-platform-rs)**, que firma la app desde Windows.

Antes de crear el zip, el empaquetador comprueba lo siguiente:

- **Firmas.** Todo el código de macOS está firmado y la firma corresponde al contenido. Sin esa firma, un Mac con
  Apple Silicon no lo ejecuta (lo hace `macho.py`).
- **Versión de macOS.** Ningún binario necesita una versión posterior a macOS 11.
- **Bibliotecas.** Cada binario solo usa bibliotecas del sistema o del propio paquete.
- **Firma de la app.** La firma ad hoc cubre el lanzador, el `Info.plist` y todos los recursos. Es la misma
  comprobación que hace `codesign --verify --strict`.
- **Privacidad.** El paquete no incluye datos de este equipo (base de datos, `.env`, registros).

## Cómo funciona la app en el Mac

| Parte | Qué hace |
|---|---|
| `lanzador/main.m` | Ejecutable de la app (Objective-C, AppKit). La primera vez instala el programa en `~/Library/Application Support/Meta Ads Analyst (programa)/<versión>` con una ventana de progreso. Después abre el servidor con el Python incluido. Mientras el programa está abierto, la app sigue en el Dock. Al pulsar su icono vuelve a abrir la ventana. Con ⌘Q (o «Salir») cierra el servidor. |
| `paquete/arrancar.py` | Arranca el servidor (`python -m app`) con `--exit-with-parent`: si la app termina de golpe, el servidor se cierra solo. |
| Ventana | El servidor abre una ventana de aplicación en Google Chrome, Microsoft Edge o Brave si alguno está instalado. Si no, usa el navegador predeterminado (Safari 16.4 o posterior). |
| Claves de Meta | Se guardan en el Llavero de inicio de sesión (`backend/app/security/keychain_macos.py`). En la base de datos solo queda una referencia. |
| Datos | Se guardan en `~/Library/Application Support/Meta Ads Analyst` y se conservan al actualizar. |

**Por qué el programa se instala fuera de la app.** Una app descargada de internet puede ejecutarse desde una
ubicación aleatoria de solo lectura (*App Translocation*), y todos sus archivos llevan la marca de «descargado»
(*cuarentena*). Con esa marca, macOS pediría permiso por cada biblioteca de Python. Por eso el lanzador copia el
programa a su carpeta y quita la marca solo de los archivos que él mismo ha instalado.

**Primera apertura.** La app no está firmada con un certificado de desarrollador de Apple ni notarizada (eso
requiere la cuenta de pago del Apple Developer Program). Por eso, la primera vez, el cliente confirma que quiere
abrirla con «Abrir igualmente» en Ajustes del Sistema › Privacidad y seguridad. Los pasos están en
`paquete/LEEME.txt`, que va dentro del zip.

## Lanzador compilado

`lanzador/MetaAdsAnalyst` es el binario compilado de `main.m`. Se compila en un Mac. Desde Windows se hace con
GitHub Actions (`.github/workflows/lanzador.yml`). Solo hay que volver a compilarlo si cambia `main.m`.

```sh
sh lanzador/compilar.sh          # en un Mac con las herramientas de Xcode
```

El icono (`lanzador/AppIcon.icns`) se genera con `lanzador/crear-icono.ps1`, con el mismo diseño que el de Windows.

## Enviar el zip al cliente

- **Envía el zip tal cual.** No lo descomprimas ni lo vuelvas a comprimir en Windows: el zip de Windows no guarda
  el permiso de ejecución del lanzador, y en el Mac la app no se abriría («está dañada» o «no se puede abrir»).
- **Pesa unos 43 MB**, más de lo que admite un adjunto de correo (25 MB en Gmail y en Outlook.com). Usa
  Google Drive, iCloud Drive, Dropbox, WeTransfer o AirDrop. Gmail y Outlook convierten los adjuntos grandes en un
  enlace a Drive u OneDrive, y eso también sirve.
- Por cualquiera de esas vías, el Mac marca el zip como «descargado de internet». Por eso la primera vez hay que
  confirmar «Abrir igualmente», como explica el `LEEME.txt` del zip.

## Pruebas en Macs reales (GitHub Actions)

1. Ejecuta `empaquetar-mac.bat --pruebas`. Genera además `entrega\pruebas-mac-<versión>.tar.gz`, con las
   pruebas del servidor y pytest.
2. Publica los dos archivos en una *release* de prueba del repositorio de pruebas.
3. Lanza el flujo «Probar en Mac» (`pruebas.yml`) con el nombre de esa release.

`pruebas/probar-en-mac.sh` hace en cada Mac lo mismo que un cliente y comprueba cada paso. Por defecto prueba en
macOS 27 (imagen `xcode-27` de GitHub, solo Apple Silicon), macOS 26 (Apple Silicon e Intel) y macOS 15. Chrome y
Edge de esos Macs se marcan como ya usados, como en el Mac de un cliente:

1. Descomprime el zip descargado, con la marca de cuarentena.
2. Verifica la firma (`codesign --verify --deep --strict`).
3. Primera apertura: instala el programa y comprueba que no quedan marcas de cuarentena y que se borran las
   versiones anteriores.
4. Prueba la API (`pruebas/humo.py`): modo demo, vistas, informes y descargas, historial, claves en el Llavero
   real y conexión HTTPS con la API de Meta.
5. Prueba la interfaz en Safari (`pruebas/navegador.py`): todas las páginas, sin errores, con capturas; los
   desplegables, y que «Copiar ID» y «Copiar Markdown» dejan el texto en el portapapeles (`pbpaste`).
6. Reabre la ventana, sale con ⌘Q y con «Salir» de macOS, y fuerza el cierre de la app (el servidor debe
   cerrarse solo).
7. Vuelve a abrirla sin reinstalar, y también desde `/Applications` de solo lectura.
8. Abre el programa en Safari como navegador predeterminado (`MAA_NAVEGADOR=predeterminado`).
9. Ejecuta todas las pruebas del servidor (pytest) con el Python incluido.
10. Prueba los riesgos de descargar, descomprimir, abrir y usar la app (`pruebas/riesgos.sh`): el zip,
    la Utilidad de Archivos, App Translocation, Descargas, Escritorio y exFAT, segunda copia, puerto ocupado
    (también con la ventana de aviso real), otra cuenta de usuario, rutas con acentos y emoji, disco lleno,
    instalación interrumpida, programa dañado, cortafuegos y programas que ejecuta la app (`pruebas/programas.py`).
    Si la app se queda abierta cuando no debe, guarda su pila (`pila-*.txt`) y una captura.
11. Abre una copia sin aprobar y comprueba que macOS muestra el aviso de Gatekeeper y no la deja arrancar
    (captura `gatekeeper-primera-vez.png`).

El resultado de la 1.0.9 (14-12-2026), en macOS 27.0.1, 26.7.3 (Apple Silicon e Intel) y 15.8.3, está en
`docs/ARQUITECTURA.md` del proyecto (sección 7, *Paquete para macOS*).
