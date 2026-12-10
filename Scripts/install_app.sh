#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
SOURCE="$ROOT/TokenBar.app"
DESTINATION="/Applications/TokenBar.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# Keep rollback archives out of application discovery and preserve the installed
# bundle directory so login items continue to reference the same application.
codesign --verify --deep --strict "$SOURCE"
[[ ! -L "$SOURCE" && ! -L "$DESTINATION" ]]
[[ "$(plutil -extract CFBundleIdentifier raw -o - "$SOURCE/Contents/Info.plist")" == "com.wuruoye.TokenBar" ]]
mkdir -p "$ROOT/.build/install"
if [[ -d "$DESTINATION" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$DESTINATION/Contents/Info.plist")" == "com.wuruoye.TokenBar" ]]
  rollback="$ROOT/.build/install/TokenBar-previous.zip"
  if [[ ! -f "$rollback" ]] || ! diff -qr "$SOURCE/Contents" "$DESTINATION/Contents" >/dev/null; then
    ditto -c -k --sequesterRsrc --keepParent "$DESTINATION" "$rollback"
  fi
fi

STAGING="$(mktemp -d "$ROOT/.build/install/.staging.XXXXXX")"
cleanup() {
  local status=$?
  if [[ $status -ne 0 && -d "$STAGING/previousContents" ]]; then
    rm -rf -- "$DESTINATION/Contents"
    mv "$STAGING/previousContents" "$DESTINATION/Contents"
    echo "Restored the previous installed application." >&2
  fi
  rm -rf -- "$STAGING"
  return "$status"
}
trap cleanup EXIT
ditto "$SOURCE/Contents" "$STAGING/Contents"

installed_pids() {
  # macOS comm contains the executable path even when the app was launched with arguments.
  ps -axo uid=,pid=,comm= | awk -v uid="$UID" -v app="$DESTINATION/Contents/MacOS/TokenBar" \
    '$1 == uid && $3 == app {print $2}'
}

PIDS="$(installed_pids)"
for pid in $PIDS; do
  kill -TERM "$pid" || ! kill -0 "$pid" 2>/dev/null
done
for ((attempt = 0; attempt < 50; attempt++)); do
  PIDS="$(installed_pids)"
  [[ -n "$PIDS" ]] || break
  sleep 0.1
done
PIDS="$(installed_pids)"
if [[ -n "$PIDS" ]]; then
  echo "TokenBar is still shutting down; installation remains staged at $SOURCE" >&2
  exit 1
fi

mkdir -p "$DESTINATION"
if [[ -d "$DESTINATION/Contents" ]]; then
  mv "$DESTINATION/Contents" "$STAGING/previousContents"
fi
mv "$STAGING/Contents" "$DESTINATION/Contents"
codesign --verify --deep --strict "$DESTINATION"
cmp "$SOURCE/Contents/MacOS/TokenBar" "$DESTINATION/Contents/MacOS/TokenBar"
cmp "$SOURCE/Contents/Helpers/tokenbar-helper" "$DESTINATION/Contents/Helpers/tokenbar-helper"
ditto -c -k --sequesterRsrc --keepParent "$SOURCE" "$ROOT/.build/install/TokenBar-current.zip"
# 尚未被 Finder/Spotlight 注册的构建副本也可以正常完成安装。
"$LSREGISTER" -u "$SOURCE" || true
rm -rf -- "$SOURCE"
"$LSREGISTER" -f "$DESTINATION"
echo "Installed $DESTINATION; build and rollback copies are ZIP archives in .build/install."
