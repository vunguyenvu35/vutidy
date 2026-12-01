#!/bin/zsh
# Đóng gói dist/Vutidy.app từ mã nguồn.
#   scripts/make-app.sh [--open]
#   CONFIG=debug|release     mặc định release (debug build nhanh hơn khi phát triển)
#   ARCHS=arm64|x86_64|universal  build một kiến trúc riêng hoặc cả hai gộp (mặc định: kiến trúc của máy build)
#   CODESIGN_IDENTITY="…"    chứng chỉ ký (mặc định ad-hoc "-"); chứng chỉ thật sẽ bật hardened runtime
#   DIST_DIR=…               thư mục đầu ra (mặc định dist)
#   BUILD_NUMBER=…           số build trong Info.plist (mặc định GITHUB_RUN_NUMBER hoặc 1)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG=${CONFIG:-release}
VERSION=$(tr -d '[:space:]' < VERSION)
BUILD_NUMBER=${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}
ARCH_FLAGS=()
case "${ARCHS:-}" in
  universal) ARCH_FLAGS=(--arch arm64 --arch x86_64) ;;
  arm64|x86_64) ARCH_FLAGS=(--arch "$ARCHS") ;;
esac

swift build -c "$CONFIG" --product Vutidy "${ARCH_FLAGS[@]}"
swift build -c "$CONFIG" --product VutidyHealthMonitor "${ARCH_FLAGS[@]}"
BIN=$(swift build -c "$CONFIG" "${ARCH_FLAGS[@]}" --show-bin-path)

DIST=${DIST_DIR:-dist}
APP="$DIST/Vutidy.app"
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Vutidy" "$APP/Contents/MacOS/Vutidy"
cp docs/assets/brand/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Resource bundle của các target (rules.json, ảnh QR, icon app)
for b in "$BIN"/*.bundle; do cp -R "$b" "$APP/Contents/Resources/"; done

cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Vutidy</string>
  <key>CFBundleDisplayName</key><string>Vutidy</string>
  <key>CFBundleIdentifier</key><string>com.vutidy.app</string>
  <key>CFBundleExecutable</key><string>Vutidy</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Cho phép macOS dùng GPU tích hợp: không khai báo thì máy có GPU rời (AMD) bị ép dùng GPU rời, tốn điện và lần vẽ đầu bị chặn ~0,8 giây để đánh thức nó. -->
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict></plist>
P

# Vutidy HealthMonitor: tiến trình nền (Login Item) theo dõi Thùng rác/pin khi đã thoát Vutidy. Là app riêng (bundle ID riêng) nằm trong
# Contents/Library/LoginItems để SMAppService.loginItem đăng ký được; macOS cũng cấp Full Disk Access cho nó riêng.
HM="$APP/Contents/Library/LoginItems/Vutidy HealthMonitor.app"
mkdir -p "$HM/Contents/MacOS" "$HM/Contents/Resources"
cp "$BIN/VutidyHealthMonitor" "$HM/Contents/MacOS/VutidyHealthMonitor"
cp docs/assets/brand/AppIcon.icns "$HM/Contents/Resources/AppIcon.icns"
cat > "$HM/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Vutidy HealthMonitor</string>
  <key>CFBundleDisplayName</key><string>Vutidy HealthMonitor</string>
  <key>CFBundleIdentifier</key><string>com.vutidy.app.healthmonitor</string>
  <key>CFBundleExecutable</key><string>VutidyHealthMonitor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <!-- Không Dock, không menu bar: chỉ chạy nền. -->
  <key>LSUIElement</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict></plist>
P

# Ký ad-hoc theo mặc định: mỗi lần build là một "app mới" với macOS nên quyền Full Disk Access có thể phải cấp lại.
# Ký bằng chứng chỉ cố định (CODESIGN_IDENTITY) để quyền được giữ qua các lần build; chứng chỉ thật cần hardened runtime
# + timestamp để có thể notarize.
IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" && "$CONFIG" == "debug" ]]; then
  # Chỉ cho bản DEV (CONFIG=debug, ký ad-hoc): mặc định yêu cầu định danh của ad-hoc là cdhash, đổi theo từng bản build nên macOS coi mỗi lần build
  # là một app mới và thu hồi Full Disk Access. Đặt yêu cầu theo bundle ID để quyền đã cấp vẫn khớp sau khi build lại. KHÔNG dùng cho bản phát hành
  # (kể cả ad-hoc): mọi file mang cùng bundle ID đều thỏa yêu cầu này. Bản release ký bằng Developer ID (CODESIGN_IDENTITY) hoặc ad-hoc thường.
  # Ký từ trong ra ngoài (helper trước, app sau) vì mỗi bundle có yêu cầu riêng, nên không dùng --deep.
  codesign --force --sign - -r="designated => identifier \"com.vutidy.app.healthmonitor\"" "$HM"
  codesign --force --sign - -r="designated => identifier \"com.vutidy.app\"" "$APP"
elif [[ "$IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP"
else
  codesign --force --deep --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"

codesign --verify --deep --strict "$HM"
echo "Đã tạo $APP (v$VERSION, build $BUILD_NUMBER, $(lipo -archs "$APP/Contents/MacOS/Vutidy"))"
if [[ "${1:-}" == "--open" ]]; then open "$APP"; fi
