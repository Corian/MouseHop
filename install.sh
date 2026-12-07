#!/bin/bash
# Builds MouseHop and installs it in /Applications, replacing any copy that's there.
set -euo pipefail
cd "$(dirname "$0")"

bash build.sh

if pgrep -xq MouseHop; then
    osascript -e 'quit app "MouseHop"' || true
    for _ in {1..20}; do pgrep -xq MouseHop || break; sleep 0.25; done
    pkill -x MouseHop || true
fi

rm -rf /Applications/MouseHop.app
mv MouseHop.app /Applications/
open /Applications/MouseHop.app
echo "Installed /Applications/MouseHop.app"
