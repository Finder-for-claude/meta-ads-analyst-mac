#!/bin/sh
# Compila el lanzador de la app (MetaAdsAnalyst): binario universal (Apple Silicon e Intel) para macOS 11 o
# posterior. Necesita un Mac con las herramientas de línea de comandos de Xcode (xcode-select --install); sin Mac,
# lo compila GitHub Actions (.github/workflows/lanzador.yml) y el binario se guarda en esta carpeta.
set -eu
cd "$(dirname "$0")"
xcrun clang -fobjc-arc -fmodules -O2 -Wall \
  -arch arm64 -arch x86_64 -mmacosx-version-min=11.0 \
  -framework Cocoa \
  -o MetaAdsAnalyst main.m
# Firma ad hoc (sin certificado). El empaquetador vuelve a firmar la app entera al generar el zip.
codesign --force --sign - MetaAdsAnalyst
lipo -info MetaAdsAnalyst
codesign --display --verbose=2 MetaAdsAnalyst
