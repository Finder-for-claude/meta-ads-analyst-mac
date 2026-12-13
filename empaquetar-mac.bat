@echo off
rem Genera el paquete de Meta Ads Analyst para macOS: entrega\Meta Ads Analyst <version> (Mac).zip
rem Usa el Python del proyecto principal: la carpeta "Meta Ads Analyst" junto a esta (o la variable MAA_PROYECTO).
rem Opcion: --pruebas (genera tambien el paquete de pruebas para los Mac de GitHub Actions).
setlocal EnableExtensions
chcp 65001 >nul
set "PYTHONUTF8=1"
set "HERE=%~dp0"
if not defined MAA_PROYECTO set "MAA_PROYECTO=%HERE%..\Meta Ads Analyst"
set "PY=%MAA_PROYECTO%\.venv\Scripts\python.exe"
if exist "%PY%" goto run
echo.
echo   No se encuentra el Python del proyecto: %PY%
echo   Abre una vez scripts\iniciar.bat en la carpeta del proyecto (Meta Ads Analyst).
echo.
if not defined MAA_SIN_PAUSA pause
exit /b 1

:run
"%PY%" "%HERE%empaquetar_mac.py" %*
set "CODE=%ERRORLEVEL%"
if not defined MAA_SIN_PAUSA pause
exit /b %CODE%
