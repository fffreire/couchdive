#!/bin/sh
# Builds Couchdive on your Mac, puts it in Applications and opens it.
set -e
cd "$(dirname "$0")"
[ "$1" = "--keep-permissions" ] && touch .keep-permissions
bin/build
# The first time, permissions tied to the old exact build still have to go.
KEPT=$(codesign -d -r- /Applications/Couchdive.app 2>/dev/null | grep -c 'designated => identifier "app.couchdive.mac"$' || true)
pkill -x Couchdive || true
rm -rf /Applications/Couchdive.app
cp -R build/Couchdive.app /Applications/
if [ -z "$COUCHDIVE_SIGN_ID" ] && { [ ! -f .keep-permissions ] || [ "$KEPT" = 0 ]; }; then
  # macOS treats every unsigned rebuild as a new app, so old permissions would look on but not work.
  tccutil reset Accessibility app.couchdive.mac >/dev/null 2>&1 || true
  tccutil reset ScreenCapture app.couchdive.mac >/dev/null 2>&1 || true
  tccutil reset Microphone app.couchdive.mac >/dev/null 2>&1 || true
  tccutil reset SpeechRecognition app.couchdive.mac >/dev/null 2>&1 || true
fi
open /Applications/Couchdive.app
echo "Couchdive is in your menu bar. Turn on the permissions it lists, then just talk while the bar shows a waveform."
