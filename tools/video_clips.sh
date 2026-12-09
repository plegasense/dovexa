#!/usr/bin/env bash
# Clips de pantalla (en inglés) con los ejemplos propios de Dovexa, para el vídeo de YouTube.
# Uso: tools/video_clips.sh <serie_adb>  → store/video/clips/<escena>.mp4
set -uo pipefail
source "$(dirname "$0")/env.sh"
cd "$DOVEXA_ROOT/app"
ADB="$ANDROID_HOME/platform-tools/adb"; S="$1"; APP=app.datum.datum; OUT=../store/video/clips; mkdir -p "$OUT"
SM=assets/samples
# escena|archivo|CAD|defines|espera|gesto (rotar = swipe)
SCENES=(
 "step|../testdata/step/reductor.step|e:0.3||22|rot|"
 "fdm|$SM/dovexa.gcode||--dart-define=DOVEXA_SLIDER=0.55|18|rot|"
 "cnc|$SM/dovexa.nc|||14|rot|100,1204"
 "stl|$SM/dovexa.stl|||10|rot|2480,1000"
 "cloud|$SM/dovexa.ply|||10|rot|"
 "dxf|$SM/dovexa.dxf|||10|rot|2480,820"
)
for sc in "${SCENES[@]}"; do
  IFS='|' read -r name file cad defs wait g tap <<<"$sc"
  [ -n "${ONLY:-}" ] && [ "$name" != "$ONLY" ] && continue
  base="$(basename "$file")"
  "$ADB" -s "$S" push "$file" "/data/local/tmp/$base" >/dev/null
  flutter build apk --profile --target-platform android-arm64 --dart-define=DOVEXA_OPEN="/data/user/0/$APP/files/$base" --dart-define=DOVEXA_CAD="$cad" $defs >/dev/null 2>&1
  "$ADB" -s "$S" install -r build/app/outputs/flutter-apk/app-profile.apk >/dev/null
  "$ADB" -s "$S" shell "run-as $APP sh -c 'mkdir -p files; cp /data/local/tmp/$base files/$base'"
  "$ADB" -s "$S" shell cmd locale set-app-locales $APP --locales en-GB >/dev/null 2>&1
  "$ADB" -s "$S" shell am force-stop $APP
  "$ADB" -s "$S" shell am start -n $APP/.MainActivity >/dev/null
  sleep "$wait"
  "$ADB" -s "$S" shell "screenrecord --size 1920x1200 --bit-rate 16000000 --time-limit 12 /sdcard/c_$name.mp4" &
  sleep 2
  if [ -n "$tap" ]; then "$ADB" -s "$S" shell input tap "${tap%%,*}" "${tap##*,}"; sleep 3; fi
  if [ "$g" = rot ]; then
    "$ADB" -s "$S" shell input swipe 1000 800 1500 800 2500; sleep 1
    "$ADB" -s "$S" shell input swipe 1500 800 1100 700 2500; sleep 1
  fi
  wait
  "$ADB" -s "$S" pull "/sdcard/c_$name.mp4" "$OUT/$name.mp4" >/dev/null
  echo "$name"
done
