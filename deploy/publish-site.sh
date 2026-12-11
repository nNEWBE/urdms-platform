#!/usr/bin/env bash
# Publishes the public website to the server: landing page at /, web console at /app/, and the
# Windows/Android downloads at /downloads/. Run from Git Bash after building:
#   agent-windows/build-dist.cmd, flutter build windows --release, controller-app/installer/build-installer.cmd,
#   flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
# Normally run through tools/release.sh, which bumps the version and does all of these builds first.
# Usage: deploy/publish-site.sh [ssh-target]   (default root@103.120.194.19 with ~/.ssh/urdms_vps)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/controller-app"
TARGET="${1:-root@103.120.194.19}"
SSH=(ssh -i "$HOME/.ssh/urdms_vps" -o BatchMode=yes)
SCP=(scp -i "$HOME/.ssh/urdms_vps" -o BatchMode=yes -q -r)
REMOTE=/opt/urdms/deploy

VERSION=$(grep '^version:' "$APP/pubspec.yaml" | tr -d '\r' | sed 's/version: *//; s/+.*//')
BUILD=$(grep '^version:' "$APP/pubspec.yaml" | tr -d '\r' | sed 's/.*+//')
SETUP="$APP/build/installer/URDMS-Setup.exe"
APK64="$APP/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk"
APK32="$APP/build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk"
AGENT_JAR="$ROOT/agent-windows/dist/urdms-agent.jar"
for f in "$SETUP" "$APK64" "$APK32" "$AGENT_JAR"; do [ -f "$f" ] || { echo "Missing $f - build it first."; exit 1; }; done

echo "Building the web console for /app/ ..."
(cd "$APP" && MSYS2_ARG_CONV_EXCL="--base-href" flutter build web --release --base-href=/app/ >/dev/null)

STAGE="$APP/build/site"
rm -rf "$STAGE"
mkdir -p "$STAGE/app" "$STAGE/downloads" "$STAGE/landing-assets"
cp "$ROOT/deploy/landing/index.html" "$ROOT/deploy/landing/flutter_service_worker.js" "$STAGE/"
cp "$APP/web/favicon.png" "$STAGE/favicon.png"
cp "$APP/web/icons/Icon-192.png" "$STAGE/landing-assets/icon-192.png"
cp "$APP/web/icons/Icon-512.png" "$STAGE/landing-assets/icon-512.png"
cp -r "$ROOT/deploy/landing/fonts" "$STAGE/landing-assets/fonts"
cp -r "$APP/build/web/." "$STAGE/app/"
cp "$SETUP" "$STAGE/downloads/URDMS-Setup.exe"
cp "$APK64" "$STAGE/downloads/URDMS-Android.apk"
cp "$APK32" "$STAGE/downloads/URDMS-Android-32bit.apk"
# The lab agent: the server picks it up from here by itself (AgentReleaseService.syncFromSite) and tells
# every connected PC that runs another build to update - a deploy is a release, nobody presses "Publish".
cp "$AGENT_JAR" "$STAGE/downloads/urdms-agent.jar"
size() { stat -c %s "$1"; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
NOTES="${RELEASE_NOTES:-}"
# Desktop apps poll this file: a higher "version" than the one they run shows the update pop-up.
# "build" is the Android versionCode / pubspec build number; "sha256" is verified before the installer runs.
cat > "$STAGE/downloads/manifest.json" <<EOF
{"version":"$VERSION","build":$BUILD,"publishedAt":"$(date -u +%Y-%m-%dT%H:%M:%SZ)","notes":$(printf '%s' "$NOTES" | python -c 'import json,sys;print(json.dumps(sys.stdin.read()))' 2>/dev/null || echo '""'),
"windows":{"file":"URDMS-Setup.exe","size":$(size "$SETUP"),"sha256":"$(sha "$SETUP")"},
"android":{"file":"URDMS-Android.apk","size":$(size "$APK64"),"sha256":"$(sha "$APK64")"},
"android32":{"file":"URDMS-Android-32bit.apk","size":$(size "$APK32"),"sha256":"$(sha "$APK32")"},
"agent":{"file":"urdms-agent.jar","version":"$VERSION","size":$(size "$AGENT_JAR"),"sha256":"$(sha "$AGENT_JAR")"}}
EOF

echo "Uploading to $TARGET ..."
"${SSH[@]}" "$TARGET" "rm -rf $REMOTE/web.new && mkdir -p $REMOTE/web.new"
"${SCP[@]}" "$STAGE/." "$TARGET:$REMOTE/web.new/"
# Swap in place (the server container mounts $REMOTE/web, so keep the directory and replace its contents).
"${SSH[@]}" "$TARGET" "set -e; cd $REMOTE; rm -rf web.old; mkdir web.old; cp -a web/. web.old/; find web -mindepth 1 -delete; cp -a web.new/. web/; rm -rf web.new; ls web web/downloads"
echo "Published v$VERSION: https://103-120-194-19.sslip.io/"
