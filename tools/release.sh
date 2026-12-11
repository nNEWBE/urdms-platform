#!/usr/bin/env bash
# One command from "code is ready" to "installed apps update themselves".
#
#   tools/release.sh patch|minor|major|X.Y.Z [--deploy]
#
# 1. bumps the version everywhere (tools/bump-version.py)
# 2. builds the agent (jar + private JRE), the Windows app, the installer and the Android APKs
# 3. with --deploy: publishes site + installer + agent + manifest.json to the VPS (deploy/publish-site.sh)
#
# After a deploy, running desktop apps see the new version in manifest.json and show the update pop-up; the server
# picks the agent jar out of downloads/ and updates every connected lab PC on its own.
# Run from Git Bash. JAVA_HOME must point to a JDK 21+ (jlink is needed); Flutter must be on PATH.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PART="${1:?usage: tools/release.sh patch|minor|major|X.Y.Z [--deploy]}"
cd "$ROOT"
python tools/bump-version.py "$PART"

export JAVA_TOOL_OPTIONS="-Djdk.net.unixdomain.tmpdir=C:/ProgramData/URDMS/tmp"
echo "== agent"; powershell -NoProfile -Command "& '.\\agent-windows\\build-dist.cmd'"
cd controller-app
echo "== windows app"; flutter build windows --release
echo "== installer"; powershell -NoProfile -Command "& '.\\installer\\build-installer.cmd'"
echo "== android"; flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
cd "$ROOT"
if [ "${2:-}" = "--deploy" ]; then
  deploy/publish-site.sh
else
  echo "Built. Run deploy/publish-site.sh (or re-run with --deploy) to publish."
fi
