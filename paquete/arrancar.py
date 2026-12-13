"""Arranque del programa en macOS. Lo ejecuta la app (Contents/MacOS/MetaAdsAnalyst) con el Python incluido:

    python/bin/python3 -I -X utf8 arrancar.py [--exit-with-parent] [--no-browser]

Equivale a `python -m app` desde la carpeta backend (como iniciar.bat en Windows). Con -I, Python no añade la
carpeta actual ni lee variables PYTHON*, así que aquí se añade la carpeta del servidor de forma explícita.
"""
import os
import runpy
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
BACKEND = os.path.join(HERE, "backend")
if not os.environ.get("MAA_DATA_DIR"):
    os.environ["MAA_DATA_DIR"] = os.path.expanduser("~/Library/Application Support/Meta Ads Analyst")
sys.path.insert(0, BACKEND)
os.chdir(BACKEND)
sys.argv[0] = "app"
runpy.run_module("app", run_name="__main__", alter_sys=True)
