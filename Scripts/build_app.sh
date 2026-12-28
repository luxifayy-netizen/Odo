#!/bin/zsh
# INPUT: SwiftPM workspace root containing Package.swift (and optional VERSION file or git tags).
# OUTPUT: Compiled, ad-hoc signed native macOS bundle at dist/Odo.app (and ~/Applications/Odo.app), plus optional zip when MAKE_ZIP=1.
# POS: Release packaging script in Scripts/build_app.sh.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT/dist"
APP_BUNDLE="$DIST_DIR/Odo.app"

resolve_version() {
  local raw="${1:-}"
  if [[ -z "$raw" && -f "$ROOT/VERSION" ]]; then
    raw="$(awk 'NF { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }' "$ROOT/VERSION")"
  fi
  if [[ -z "$raw" ]]; then
    raw="$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null || true)"
  fi
  raw="${raw#v}"
  [[ -n "$raw" ]] || raw="0.0.0"
  local semver_re='^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$'
  if [[ ! "$raw" =~ $semver_re ]]; then
    echo "✗ Invalid version string: '$raw' (expected SemVer, e.g. 1.0.1)" >&2
    exit 1
  fi
  printf '%s' "$raw"
}

resolve_build_number() {
  local raw="${1:-${BUILD_NUMBER:-}}"
  if [[ -z "$raw" ]]; then
    raw="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || true)"
  fi
  local digits_re='^[0-9]+$'
  [[ "$raw" =~ $digits_re ]] || raw="1"
  printf '%s' "$raw"
}

VERSION="$(resolve_version "${1:-}")"
BUILD_NUMBER="$(resolve_build_number "${2:-}")"

echo "▸ Building Odo v${VERSION} (${BUILD_NUMBER}) & odo-cli (Release)…"
cd "$ROOT"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$BIN_DIR/TokenMonitor"
CLI_BIN_PATH="$BIN_DIR/odo-cli"

TMP_DIR="$(mktemp -d "$ROOT/.tokenbar-build.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
ICNS_PATH="$TMP_DIR/AppIcon.icns"

echo "▸ Generating AppIcon.icns…"
swift "$ROOT/Scripts/make_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$ICNS_PATH"

mkdir -p "$DIST_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/TokenMonitor"
chmod +x "$APP_BUNDLE/Contents/MacOS/TokenMonitor"
cp "$CLI_BIN_PATH" "$APP_BUNDLE/Contents/MacOS/odo-cli"
chmod +x "$APP_BUNDLE/Contents/MacOS/odo-cli"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Odo</string>
  <key>CFBundleExecutable</key>
  <string>TokenMonitor</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.odo.app</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>zh-Hans</string>
  </array>
  <key>CFBundleName</key>
  <string>Odo</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.developer-tools</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSDesktopFolderUsageDescription</key>
  <string>Odo reads project session metadata when handing off coding tasks across Claude, Codex, and Antigravity.</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>Odo reads project session metadata when handing off coding tasks across Claude, Codex, and Antigravity.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Odo reads project session metadata when handing off coding tasks across Claude, Codex, and Antigravity.</string>
</dict>
</plist>
PLIST

/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE"

if [[ "${SKIP_USER_APPS:-0}" != "1" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Odo.app"
  ditto "$APP_BUNDLE" "$HOME/Applications/Odo.app"
  echo "✓ Installed copy at $HOME/Applications/Odo.app"
fi

if [[ "${MAKE_ZIP:-0}" == "1" ]]; then
  ZIP_PATH="$DIST_DIR/Odo-v${VERSION}-macOS.zip"
  rm -f "$ZIP_PATH"
  ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  echo "✓ Packaged $ZIP_PATH"
  shasum -a 256 "$ZIP_PATH"
fi

echo "✓ Built $APP_BUNDLE (v${VERSION}, build ${BUILD_NUMBER})"
