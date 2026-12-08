#!/bin/bash
# 사용법: ./build.sh            → build/CopyScreenshot.app 생성
#         ./build.sh install    → ~/Applications 에 설치 후 실행
set -euo pipefail
cd "$(dirname "$0")"
APP=build/CopyScreenshot.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
[[ -f Icon/AppIcon.icns ]] || Icon/make-icns.sh A
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
swiftc -O -swift-version 5 -target arm64-apple-macos13.0 Sources/main.swift -o build/CopyScreenshot-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos13.0 Sources/main.swift -o build/CopyScreenshot-x86_64
lipo -create build/CopyScreenshot-arm64 build/CopyScreenshot-x86_64 -output "$APP/Contents/MacOS/CopyScreenshot"
rm build/CopyScreenshot-arm64 build/CopyScreenshot-x86_64
codesign --force --deep --sign - "$APP"
echo "빌드 완료: $APP"

if [[ "${1:-}" == "install" ]]; then
  mkdir -p ~/Applications
  # 실행 중인 앱을 종료하고 완전히 꺼질 때까지 기다림 (5초 넘으면 강제 종료)
  if pgrep -x CopyScreenshot >/dev/null; then
    pkill -x CopyScreenshot || true
    for _ in {1..50}; do
      pgrep -x CopyScreenshot >/dev/null || break
      sleep 0.1
    done
    pkill -9 -x CopyScreenshot 2>/dev/null || true
    echo "기존 앱 종료"
  fi
  rm -rf ~/Applications/CopyScreenshot.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/CopyScreenshot.app
  echo "설치 및 실행: ~/Applications/CopyScreenshot.app"
fi
