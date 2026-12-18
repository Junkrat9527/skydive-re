#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 可选：本机未提交的签名配置（scripts/local_signing.env，已加入 .gitignore）。
# 用于在公开仓库不出现任何本地证书/钥匙串路径的前提下继续使用本机固定签名身份。
if [ -f "scripts/local_signing.env" ]; then
  # shellcheck disable=SC1091
  . "scripts/local_signing.env"
fi

SIGN_MODE="${SKYDIVE_RE_SIGN_MODE:-stable}"
if [ "${1:-}" = "--adhoc" ]; then
  SIGN_MODE="adhoc"
fi
SIGN_IDENTITY="${SKYDIVE_RE_SIGN_IDENTITY:-Skydive RE Local Signing}"
SIGN_KEYCHAIN="${SKYDIVE_RE_SIGN_KEYCHAIN:-$HOME/Library/Keychains/skydive-re-signing.keychain-db}"
SIGN_KEYCHAIN_PASS_FILE="${SKYDIVE_RE_KEYCHAIN_PASS_FILE:-$HOME/.config/skydive-re-signing/keychain.pass}"

echo "== swift build -c release =="
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/skydive-re"
APP_DIR="build/SkydiveRE.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/skydive-re"
chmod +x "$APP_DIR/Contents/MacOS/skydive-re"

echo "== app icon =="
ICON_SCRIPT="scripts/generate_app_icon.swift"
ICON_SRC="Resources/SkydiveRE.icns"
if [ ! -f "$ICON_SRC" ] || [ "$ICON_SCRIPT" -nt "$ICON_SRC" ]; then
  swift "$ICON_SCRIPT" "$ICON_SRC"
fi
cp "$ICON_SRC" "$APP_DIR/Contents/Resources/SkydiveRE.icns"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Skydive RE</string>
    <key>CFBundleExecutable</key>
    <string>skydive-re</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.cleanroom.skydive-re</string>
    <key>CFBundleIconFile</key>
    <string>SkydiveRE.icns</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Skydive RE</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.4.0</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
    <key>NSMicrophoneUsageDescription</key>
    <string>Skydive RE 在语音输入时使用麦克风采集音频并发送到已配置的 ASR 服务转写；开启录制时也用于把麦克风音频混入本地录制文件。不绕过系统隐私权限。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>仅在用户选择“macOS 系统语音识别”并开始语音输入时使用系统 Speech API 转写音频；优先本机识别，不绕过系统隐私权限。</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Skydive RE 需要读取当前屏幕截图以生成桌面操作动作，并在开启录制时采集屏幕画面；开启系统音频录制时也通过 ScreenCaptureKit 采集系统音频。不绕过系统隐私权限。</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Skydive RE 仅用于用户主动触发的系统设置跳转。</string>
</dict>
</plist>
PLIST

# 图标契约校验：只用标准 CFBundleIconFile=<name>.icns；没有 Assets.car 时绝不能写 CFBundleIconName，
# 否则 LaunchServices 会标记 supports-asset-catalog，Finder/Dock 可能回退为默认占位图。
if [ ! -s "$APP_DIR/Contents/Resources/SkydiveRE.icns" ]; then
  echo "ERROR: missing or empty Resources/SkydiveRE.icns" >&2
  exit 1
fi
ICON_FILE_KEY="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$APP_DIR/Contents/Info.plist")"
if [ "$ICON_FILE_KEY" != "SkydiveRE.icns" ]; then
  echo "ERROR: CFBundleIconFile must be SkydiveRE.icns (got: $ICON_FILE_KEY)" >&2
  exit 1
fi
if /usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$APP_DIR/Contents/Info.plist" >/dev/null 2>&1; then
  echo "ERROR: CFBundleIconName must not be set without Assets.car" >&2
  exit 1
fi
ICON_CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$ICON_CHECK_DIR"' EXIT
if ! iconutil -c iconset "$APP_DIR/Contents/Resources/SkydiveRE.icns" -o "$ICON_CHECK_DIR/SkydiveRE.iconset"; then
  echo "ERROR: iconutil could not decode SkydiveRE.icns" >&2
  exit 1
fi

if [ "$SIGN_MODE" = "adhoc" ] || [ "$SIGN_IDENTITY" = "-" ]; then
  echo "== ad-hoc codesign =="
  codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
else
  echo "== codesign with stable identity: $SIGN_IDENTITY =="
  if [ ! -f "$SIGN_KEYCHAIN" ]; then
    echo "ERROR: signing keychain not found: $SIGN_KEYCHAIN" >&2
    echo "       Use './scripts/build_app.sh --adhoc' for the legacy ad-hoc signature." >&2
    exit 1
  fi
  if [ ! -f "$SIGN_KEYCHAIN_PASS_FILE" ]; then
    echo "ERROR: signing keychain password file not found: $SIGN_KEYCHAIN_PASS_FILE" >&2
    exit 1
  fi
  security unlock-keychain -p "$(<"$SIGN_KEYCHAIN_PASS_FILE")" "$SIGN_KEYCHAIN" >/dev/null
  if ! security find-identity -v -p codesigning "$SIGN_KEYCHAIN" | grep -Fq "$SIGN_IDENTITY"; then
    echo "ERROR: codesigning identity '$SIGN_IDENTITY' not found/valid in $SIGN_KEYCHAIN" >&2
    exit 1
  fi
  codesign --force --deep --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" --timestamp=none "$APP_DIR"
  codesign --verify --deep --strict --verbose=2 "$APP_DIR"
fi

echo "== result =="
ls -l "$APP_DIR/Contents/MacOS/skydive-re"
ls -l "$APP_DIR/Contents/Resources/SkydiveRE.icns"
codesign -dvv "$APP_DIR" 2>&1 | grep -E "Identifier=|Authority=|CDHash=|Signature=" || true
echo "Bundle: $APP_DIR"
echo "Run CLI: $APP_DIR/Contents/MacOS/skydive-re selftest"
echo "Run UI : open -a \"$PWD/$APP_DIR\"   (or --args ui)"
