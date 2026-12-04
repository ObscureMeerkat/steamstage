#!/bin/sh
# Builds SteamStage and installs it to /Applications, replacing the running copy.
# Because the app is signed with the same certificate every time, macOS keeps its
# Accessibility and Screen Recording approvals across reinstalls.
set -e
cd "$(dirname "$0")"
sh build.sh
pkill -x SteamStage || true
sleep 1.5
rm -rf /Applications/SteamStage.app
ditto build/SteamStage.app /Applications/SteamStage.app
rm -rf build/SteamStage.app
open /Applications/SteamStage.app
echo "installed and started: /Applications/SteamStage.app"
