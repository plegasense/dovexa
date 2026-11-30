#!/bin/zsh -l
# Compila el App Bundle firmado de Dovexa para Google Play (solo arm64, que es
# la única arquitectura para la que hay Open CASCADE compilado).
# Uso: doble clic en Finder, o ./tools/build_release_android.command
# Resultado: releases/android/Dovexa-<versión>-<build>.aab
# La firma se lee de claves/key.properties (carpeta del proyecto, fuera de git).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Se compila desde una copia en una ruta sin rutas del equipo: las rutas de compilación acaban dentro del binario.
B=/Users/Shared/dovexa-build
mkdir -p "$B/third_party/_install" "$ROOT/releases/android"
rsync -a --delete --exclude build --exclude .dart_tool --exclude ios --exclude macos "$ROOT/app" "$ROOT/core" "$ROOT/tools" "$B/" || exit 1
rsync -a --delete "$ROOT/third_party/draco" "$ROOT/third_party/laszip" "$ROOT/third_party/libredwg" "$B/third_party/" || exit 1
rsync -a "$ROOT/third_party/_install/occt-android-arm64-v8a" "$B/third_party/_install/" || exit 1
# Las bibliotecas de Open CASCADE ya compiladas llevan la ruta vieja: se sustituye por una neutra de igual longitud.
python3 "$ROOT/tools/scrub_paths.py" "$B/third_party/_install/occt-android-arm64-v8a/lib" "$ROOT" || exit 1
# La caché de Gradle también acaba en resources.pb del AAB: se usa una ruta sin rutas del equipo.
export GRADLE_USER_HOME=/Users/Shared/dovexa-gradle
mkdir -p "$GRADLE_USER_HOME"
cd "$B/app" || exit 1
# La versión que se ve en Ajustes debe ser la de pubspec.yaml.
V=$(sed -n 's/^version: *//p' pubspec.yaml)
grep -qF "kAppVersion = '${V%+*} (${V#*+})'" lib/ui/licenses.dart || { echo "Error: kAppVersion (lib/ui/licenses.dart) no coincide con pubspec.yaml ($V)."; exit 1; }
F="$ROOT/sdk/flutter/bin/flutter"; [ -x "$F" ] || F=flutter
export DOVEXA_KEY_PROPERTIES="$ROOT/claves/key.properties"
VER=$(grep '^version:' pubspec.yaml | sed 's/version: *//; s/+/-/')
LOG="$ROOT/releases/android/build-$VER.log"
mkdir -p "$ROOT/releases/android"
echo "Compilando Dovexa $VER... no cierres esta ventana."
{ "$F" --version; "$F" build appbundle --release --target-platform android-arm64; } > "$LOG" 2>&1
RC=$?
AAB="$B/app/build/app/outputs/bundle/release/app-release.aab"
# Nada se entrega sin revisar: ni rutas de este equipo ni textos personales dentro del paquete.
if [ $RC -eq 0 ]; then
  python3 "$ROOT/.githooks/revisa.py" paquete "$AAB" >> "$LOG" 2>&1 || { tail -20 "$LOG"; RC=90; }
fi
if [ $RC -eq 0 ]; then
  cp "$AAB" "$ROOT/releases/android/Dovexa-$VER.aab" || exit 1
  rm -f "$LOG"
  echo "Listo: releases/android/Dovexa-$VER.aab"
else
  echo "Error (código $RC). Detalles en $LOG"
fi
exit $RC
