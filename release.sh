#!/bin/bash
# 사용법: ./release.sh <버전>   예) ./release.sh 1.0.1
# → build/CopyScreenshot-<버전>.dmg, build/CopyScreenshot-<버전>.zip 생성
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:?버전을 지정하세요 (예: 1.0.1)}
VERSION=${VERSION#v}

# Info.plist 버전 반영 (빌드용 사본에만 적용)
./build.sh
APP=build/CopyScreenshot.app
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"

# ZIP
ZIP=build/CopyScreenshot-$VERSION.zip
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

# DMG (앱 + Applications 바로가기)
DMG=build/CopyScreenshot-$VERSION.dmg
STAGE=build/dmg
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Copy Screenshot" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

echo "릴리스 파일:"
ls -lh "$ZIP" "$DMG"
