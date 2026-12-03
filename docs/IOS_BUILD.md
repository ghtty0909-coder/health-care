# 렙체크 AI iOS 빌드 안내 (Capacitor 7)

## 요약
- 웹 기술(HTML/CSS/JavaScript, ES 모듈) + Capacitor 7 래핑 앱
- AI: Google MediaPipe Tasks Vision `@mediapipe/tasks-vision` 1.2.3, Pose Landmarker(full) 모델을 앱 안에 번들 → 완전 오프라인
- 서버·API·로그인·결제·광고·분석 SDK 없음. 기록은 기기 내 localStorage
- Bundle ID(안드로이드와 동일): `com.repcheck.ai` (원하면 변경 가능)

## 빌드 순서 (macOS, Xcode 16 이상, Node 20 이상)
iOS 프로젝트(`ios/`, Swift Package Manager 방식)가 저장소에 이미 들어 있어요. **`npx cap add ios`는 하지 마세요** (아래 수정이 사라져요).
```
unzip repcheck-source.zip && cd repcheck
npm install                      # www/vendor 에 MediaPipe wasm·번들 복사
npx cap sync ios                 # 웹 파일을 ios/App/App/public 으로 복사
npx cap open ios                 # Xcode 열림 (처음엔 패키지 받는 데 1~2분)
```
Xcode에서 Signing & Capabilities → 팀 선택 → Product → Archive → App Store Connect 업로드.

이미 들어 있는 설정:
- SceneDelegate + `UIApplicationSceneManifest` (iOS 27 실행 즉시 종료 방지)
- 버전 1.0.0, 빌드 2 / Bundle ID `com.repcheck.ai`
- 앱 아이콘 1024px, 사진·카메라 사용 문구, `ITSAppUsesNonExemptEncryption = NO`

## Info.plist에 추가 권장
영상은 `<input type="file" accept="video/*">`로 고르고(iOS 사진 선택기), 카메라는 직접 쓰지 않아요.
심사에서 문구를 요구할 경우를 대비해 아래를 넣어 두면 안전해요.
- `NSPhotoLibraryUsageDescription`: 운동 영상을 선택해 자세를 분석하기 위해 사진 보관함에 접근합니다. 영상은 기기 밖으로 전송되지 않습니다.
- `NSCameraUsageDescription`: 운동 영상을 촬영해 자세를 분석하기 위해 카메라를 사용합니다. 영상은 기기 밖으로 전송되지 않습니다.

## 확인할 점
- iOS WKWebView에서 MediaPipe는 GPU 실패 시 CPU로 자동 전환해요(`www/js/pose.js`).
- 아이폰 영상(HEVC)은 iOS에서 재생·분석 가능.
- 앱 아이콘: `assets/icon-only.png`(1024×1024). `npx @capacitor/assets generate --ios`로 iOS 아이콘 세트 생성 가능.
- 수출 규정(암호화): 표준 HTTPS 외 암호화 없음 → `ITSAppUsesNonExemptEncryption = NO`
- 앱 개인정보 라벨: "데이터를 수집하지 않음"

## ⚠️ iOS 27 실행 즉시 종료 문제 (필수 수정)
iOS·iPadOS 27부터 SceneDelegate(UIScene 생명주기)가 없는 앱은 실행하자마자 종료돼요.
저장소의 `ios/` 프로젝트에는 이미 SceneDelegate.swift와 `UIApplicationSceneManifest`가 들어 있어요. 새로 `npx cap add ios`를 했다면 직접 추가해야 해요.
자세한 코드: 프로젝트 파일 `iOS_크래시_수정방법.md` (또는 Capacitor 9로 업그레이드하면 템플릿에 기본 포함).
