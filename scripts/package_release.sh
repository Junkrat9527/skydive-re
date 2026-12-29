#!/bin/bash
set -euo pipefail
# 打包 v0.5.1 发布 dmg（arm64 / x86_64 / universal）+ .sha256 校验文件。
# 无第三方依赖；可重复执行（每次重建 build/SkydiveRE-<arch>.app 与 dist/*.dmg）。
# 用法：
#   ./scripts/package_release.sh            # 依次打包三个架构
#   ./scripts/package_release.sh arm64      # 只打指定架构（arm64|x86_64|universal）
#   SKYDIVE_RE_SIGN_MODE=adhoc ./scripts/package_release.sh  # ad-hoc 签名
# 未传架构参数且存在 SKYDIVE_RE_PACKAGE_ARCHES 时按空格分隔列表处理。

cd "$(dirname "$0")/.."

if [ -f "scripts/local_signing.env" ]; then
  # shellcheck disable=SC1091
  . "scripts/local_signing.env"
fi

VERSION="0.5.1"
X86_TRIPLE="x86_64-apple-macosx14.0"
BUILD_DIR="build"
DIST_DIR="dist"
VOL_NAME="SkydiveRE"
ARM_APP="$BUILD_DIR/SkydiveRE.app"

SIGN_MODE="${SKYDIVE_RE_SIGN_MODE:-stable}"
if [ "${1:-}" = "--adhoc" ] || [ "${SKYDIVE_RE_SIGN_MODE:-}" = "adhoc" ]; then
  SIGN_MODE="adhoc"
fi
SIGN_IDENTITY="${SKYDIVE_RE_SIGN_IDENTITY:-Skydive RE Local Signing}"
SIGN_KEYCHAIN="${SKYDIVE_RE_SIGN_KEYCHAIN:-$HOME/Library/Keychains/skydive-re-signing.keychain-db}"
SIGN_KEYCHAIN_PASS_FILE="${SKYDIVE_RE_KEYCHAIN_PASS_FILE:-$HOME/.config/skydive-re-signing/keychain.pass}"

# 解析要打包的架构
if [ "$#" -ge 1 ] && [ "${1#-}" = "$1" ]; then
  ARCHES=("$@")
elif [ -n "${SKYDIVE_RE_PACKAGE_ARCHES:-}" ]; then
  # shellcheck disable=SC2206
  ARCHES=(${SKYDIVE_RE_PACKAGE_ARCHES})
else
  ARCHES=(arm64 x86_64 universal)
fi
for arch in "${ARCHES[@]}"; do
  case "$arch" in
    arm64|x86_64|universal) ;;
    *) echo "ERROR: 未知架构 '$arch'（可选：arm64 x86_64 universal）" >&2; exit 2 ;;
  esac
done

mkdir -p "$BUILD_DIR" "$DIST_DIR"

# 复用 build_app.sh 的 Info.plist / 图标 / 签名逻辑：
# - arm64 直接复用 build_app.sh 产出的 build/SkydiveRE.app 并复制为 build/SkydiveRE-arm64.app；
# - x86_64 / universal 以 arm64 的 Info.plist 与图标为模板，只替换可执行文件并重签。
write_info_plist() {
  local app_dir="$1"
  local template_plist="$2"
  cp "$template_plist" "$app_dir/Contents/Info.plist"
  local short
  short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app_dir/Contents/Info.plist")"
  if [ "$short" != "$VERSION" ]; then
    echo "ERROR: arm64 Info.plist CFBundleShortVersionString=$short，期望 $VERSION；请先运行 ./scripts/build_app.sh" >&2
    exit 1
  fi
}

sign_app() {
  local app_dir="$1"
  if [ "$SIGN_MODE" = "adhoc" ] || [ "$SIGN_IDENTITY" = "-" ]; then
    echo "== ad-hoc codesign: $app_dir =="
    codesign --force --deep --sign - "$app_dir" >/dev/null 2>&1 || true
    return
  fi
  echo "== codesign: $app_dir ($SIGN_IDENTITY) =="
  if [ ! -f "$SIGN_KEYCHAIN" ]; then
    echo "ERROR: signing keychain not found: $SIGN_KEYCHAIN" >&2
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
  codesign --force --deep --sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN" --timestamp=none "$app_dir"
  codesign --verify --deep --strict --verbose=2 "$app_dir"
}

ensure_arm64_app() {
  if [ ! -x "$ARM_APP/Contents/MacOS/skydive-re" ] || [ ! -f "$ARM_APP/Contents/Info.plist" ]; then
    echo "== build_app.sh needed =="
    ./scripts/build_app.sh
  else
    local short
    short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ARM_APP/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$short" != "$VERSION" ]; then
      echo "ERROR: $ARM_APP 版本为 '$short'，不是 $VERSION；请先重新运行 ./scripts/build_app.sh" >&2
      exit 1
    fi
  fi
}

build_arm64() {
  ensure_arm64_app
  local out="$BUILD_DIR/SkydiveRE-arm64.app"
  rm -rf "$out"
  cp -R "$ARM_APP" "$out"
  echo "== arm64 app ready: $out =="
}

build_x86_64() {
  ensure_arm64_app
  local out="$BUILD_DIR/SkydiveRE-x86_64.app"
  rm -rf "$out"
  mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
  cp "$ARM_APP/Contents/Resources/SkydiveRE.icns" "$out/Contents/Resources/SkydiveRE.icns"
  write_info_plist "$out" "$ARM_APP/Contents/Info.plist"
  echo "== swift build -c release --triple $X86_TRIPLE =="
  swift build -c release --triple "$X86_TRIPLE"
  local bin_dir
  bin_dir="$(swift build -c release --triple "$X86_TRIPLE" --show-bin-path)"
  local bin="$bin_dir/skydive-re"
  if [ ! -x "$bin" ]; then
    echo "ERROR: x86_64 产物不存在：$bin" >&2
    exit 1
  fi
  cp "$bin" "$out/Contents/MacOS/skydive-re"
  chmod +x "$out/Contents/MacOS/skydive-re"
  sign_app "$out"
  echo "== x86_64 app ready: $out =="
}

build_universal() {
  build_arm64
  build_x86_64
  local arm_ver="$BUILD_DIR/SkydiveRE-arm64.app"
  local x86_ver="$BUILD_DIR/SkydiveRE-x86_64.app"
  local out="$BUILD_DIR/SkydiveRE-universal.app"
  rm -rf "$out"
  mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources"
  cp "$ARM_APP/Contents/Resources/SkydiveRE.icns" "$out/Contents/Resources/SkydiveRE.icns"
  write_info_plist "$out" "$ARM_APP/Contents/Info.plist"
  lipo -create \
    "$arm_ver/Contents/MacOS/skydive-re" \
    "$x86_ver/Contents/MacOS/skydive-re" \
    -output "$out/Contents/MacOS/skydive-re"
  chmod +x "$out/Contents/MacOS/skydive-re"
  lipo -info "$out/Contents/MacOS/skydive-re"
  sign_app "$out"
  echo "== universal app ready: $out =="
}

package_dmg() {
  local arch="$1"
  local app_dir="$BUILD_DIR/SkydiveRE-$arch.app"
  local dmg="$DIST_DIR/SkydiveRE-$VERSION-macOS-$arch.dmg"
  local sha="$dmg.sha256"
  if [ ! -d "$app_dir" ]; then
    echo "ERROR: 缺少 $app_dir" >&2
    exit 1
  fi
  rm -f "$dmg" "$sha"
  # 挂载后应用固定命名为 SkydiveRE.app（与 README 安装步骤一致），并附 Applications 快捷链接。
  local stage="$BUILD_DIR/dmg-stage-$arch"
  rm -rf "$stage"
  mkdir -p "$stage"
  cp -R "$app_dir" "$stage/SkydiveRE.app"
  ln -s /Applications "$stage/Applications"
  echo "== hdiutil create: $dmg =="
  hdiutil create -volname "$VOL_NAME" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
  echo "== hdiutil verify: $dmg =="
  hdiutil verify "$dmg" >/dev/null
  (cd "$DIST_DIR" && shasum -a 256 "SkydiveRE-$VERSION-macOS-$arch.dmg" > "SkydiveRE-$VERSION-macOS-$arch.dmg.sha256")
  (cd "$DIST_DIR" && shasum -a 256 -c "SkydiveRE-$VERSION-macOS-$arch.dmg.sha256")
  local bytes
  bytes="$(stat -f%z "$dmg")"
  echo "PACKAGED arch=$arch file=$(basename "$dmg") bytes=$bytes sha256=$(cut -d' ' -f1 "$sha")"
}

for arch in "${ARCHES[@]}"; do
  case "$arch" in
    arm64) build_arm64 ;;
    x86_64) build_x86_64 ;;
    universal) build_universal ;;
  esac
  package_dmg "$arch"
done

echo "== dist =="
ls -l "$DIST_DIR"/SkydiveRE-"$VERSION"-macOS-*.dmg "$DIST_DIR"/SkydiveRE-"$VERSION"-macOS-*.dmg.sha256 2>/dev/null || true
