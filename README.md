# Copy Screenshot

macOS 메뉴 막대 앱입니다. 스크린샷이 저장되면 자동으로 클립보드에 복사합니다.

## 기능

- 스크린샷 저장 폴더 감시 후 새 이미지를 클립보드로 자동 복사
- 스크린샷 저장 위치 확인·변경·기본값(데스크탑) 재설정
- 스크린샷 파일만 복사 / 복사 후 캡처 파일을 휴지통으로 이동 / 복사 시 소리
- 로그인 시 자동 실행

macOS 13 이상, Apple Silicon·Intel 모두 지원(Universal).

## 설치

1. [Releases](https://github.com/baboleevan/macos-copy-screenshot/releases/latest)에서 `CopyScreenshot-<버전>.dmg`를 내려받습니다.
2. DMG를 열고 `CopyScreenshot.app`을 `Applications`로 끌어다 놓습니다.
3. 처음 실행할 때 "확인되지 않은 개발자" 경고가 나오면 아래 중 하나를 합니다.
   - Finder에서 앱을 우클릭 → **열기** → **열기**
   - 또는 터미널에서 실행:
     ```bash
     xattr -dr com.apple.quarantine /Applications/CopyScreenshot.app
     ```

이 앱은 Apple 공증(notarization) 없이 ad-hoc 서명으로 배포되므로 위 단계가 필요합니다.

## 직접 빌드

Xcode Command Line Tools가 필요합니다.

```bash
./build.sh            # build/CopyScreenshot.app 생성
./build.sh install    # ~/Applications 에 설치 후 실행
./release.sh 1.0.0    # build/ 에 DMG·ZIP 생성
```

## 릴리스 배포

`v*` 태그를 푸시하면 GitHub Actions가 빌드해 Release에 DMG·ZIP을 올립니다.

```bash
git tag v1.0.1
git push origin v1.0.1
```
