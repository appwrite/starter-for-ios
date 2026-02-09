import SwiftUI
import Appwrite

extension View {
    /// OAuth callback handler without onBecomeActive cleanup to avoid double resume crashes.
    func registerSafeOAuthHandler(onCallback: ((URL) -> Void)? = nil) -> some View {
        onOpenURL { url in
            let normalizedUrl: URL = {
                guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                    return url
                }
                if (components.queryItems == nil || components.queryItems?.isEmpty == true),
                   let fragment = components.fragment,
                   fragment.contains("=") {
                    components.query = fragment
                    components.fragment = nil
                    return components.url ?? url
                }
                return url
            }()

            // Only forward Appwrite OAuth callbacks to the Appwrite SDK WebAuthComponent.
            // Password recovery deep links also include `secret`/`userId` and should not be treated
            // as an OAuth cookie handoff.
            let host = URLComponents(url: normalizedUrl, resolvingAgainstBaseURL: false)?.host ?? ""
            if host.isEmpty || host == "oauth" {
                WebAuthComponent.handleIncomingCookie(from: normalizedUrl)
            }
#if os(macOS)
            Task { @MainActor in
                let windows = NSApplication.shared.windows
                if windows.count > 1 {
                    for window in windows.dropFirst() {
                        window.close()
                    }
                }
                windows.first?.makeKeyAndOrderFront(nil)
            }
            #endif
            onCallback?(normalizedUrl)
        }
    }
}
