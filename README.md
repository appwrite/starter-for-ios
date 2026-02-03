# VibeWorkPlace Apple Client (macOS + iOS)

SwiftUI 기반의 VibeWorkPlace Apple 클라이언트입니다. Appwrite SDK가 연결되어 있으며
macOS와 iOS를 동시에 대상으로 빌드합니다.

---

## 🚀 Getting Started

1. `services/vibeworkplace-ios/VibeWorkPlace.xcodeproj`를 Xcode로 엽니다.
2. Scheme에서 **iOS(VibeWorkPlace)** 또는 **macOS(VibeWorkPlaceMac)** 타겟을 선택합니다.
3. 실행 대상(시뮬레이터/로컬 Mac)을 선택하고 Run 합니다.

---

## 🛠️ Development Guide

1. **Configure Appwrite**  
`Sources/Config.plist`에 Appwrite 프로젝트 정보가 설정되어 있습니다.  
필요 시 프로젝트 ID/Endpoint를 교체하세요.

2. **Customize as Needed**  
Modify the starter kit to suit your app's requirements. Adjust UI, features, or backend integrations as per your needs.  

3. **Run the App**  
Xcode에서 iOS 또는 macOS 타겟을 선택해 실행합니다.

---

## 📦 Building for Production

To create a production build of your app:

1. Open **Products** > **Schemes** in the menu bar.
2. Choose **Edit Scheme** or **New Scheme** to define your build settings.
   - For a new scheme, fill in the required information.
3. Go to **Run** > **Build Configuration** and select **Release**.
4. Build and deploy your app in release mode.

---

## 💡 Additional Notes

- OAuth 콜백 스킴은 `appwrite-callback-69280a99003699bb5af1`로 등록되어 있습니다.
- Appwrite SDK 사용법은 [Appwrite Documentation](https://appwrite.io/docs)를 참고하세요.
