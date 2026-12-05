#!/bin/zsh
# 빌드해서 ~/Applications/Launchpad.app 에 설치함
set -e
cd "${0:A:h}"
APP=build/Launchpad.app
rm -rf build && mkdir -p $APP/Contents/MacOS $APP/Contents/Resources

swiftc -O -o $APP/Contents/MacOS/Launchpad Launchpad.swift 2>&1 | grep -v '^$' || true
[ -x $APP/Contents/MacOS/Launchpad ] || { echo "빌드 실패"; exit 1; }
$APP/Contents/MacOS/Launchpad --selftest

swift make-icon.swift build/icon.png
mkdir build/AppIcon.iconset
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon.png --out build/AppIcon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon.png --out build/AppIcon.iconset/icon_${n}x${n}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns

cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Launchpad</string>
  <key>CFBundleDisplayName</key><string>Launchpad</string>
  <key>CFBundleIdentifier</key><string>com.nadogaebal.launchpad</string>
  <key>CFBundleExecutable</key><string>Launchpad</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.5</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © 2026 nadogaebal. All rights reserved.</string>
  <key>CFBundleVersion</key><string>6</string>
  <key>NSAppleEventsUsageDescription</key><string>앱 스토어 앱을 휴지통으로 옮길 때 Finder에 맡깁니다.</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
</dict></plist>
EOF
# Developer ID 인증서가 있으면 공증용 서명(하드닝 런타임), 없으면 임시 서명
ID=$(security find-identity -v -p codesigning | grep -o '"Developer ID Application[^"]*"' | head -1 | tr -d '"')
if [ -n "$ID" ]; then
  cat > build/ent.plist <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.automation.apple-events</key><true/>
</dict></plist>
ENT
  codesign --force --options runtime --timestamp --entitlements build/ent.plist --sign "$ID" $APP
else
  codesign --force --sign - $APP
fi
mkdir -p ~/Applications
rm -rf ~/Applications/Launchpad.app && cp -R $APP ~/Applications/
echo "설치됨: ~/Applications/Launchpad.app"
# 실행 중인 옛 판을 새 판으로 바꿔 띄움(안 하면 고친 게 안 보임)
pkill -f "$HOME/Applications/Launchpad.app/Contents/MacOS/Launchpad" && sleep 0.5
open -g ~/Applications/Launchpad.app
