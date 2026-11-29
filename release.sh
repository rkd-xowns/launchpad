#!/bin/zsh
# 빌드 → 공증 → Launchpad.zip 만들기. 먼저 notarytool store-credentials notary 가 돼 있어야 함
set -e
cd "${0:A:h}"
./build.sh
codesign -dvv build/Launchpad.app 2>&1 | grep -q "Developer ID" || { echo "Developer ID 인증서 없음"; exit 1; }
rm -f Launchpad.zip
ditto -c -k --keepParent build/Launchpad.app Launchpad.zip
xcrun notarytool submit Launchpad.zip --keychain-profile notary --wait
xcrun stapler staple build/Launchpad.app
rm Launchpad.zip && ditto -c -k --keepParent build/Launchpad.app Launchpad.zip
spctl -a -vv build/Launchpad.app
echo "공증 끝: Launchpad.zip"
