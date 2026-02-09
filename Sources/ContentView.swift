import SwiftUI

private enum BootstrapPhase {
    case idle
    case checking
    case done
}

private struct FailureHint: Equatable {
    let cause: String
    let next: String
}

struct ContentView: View {
    @EnvironmentObject var appwrite: AppwriteSDK
    @State private var newProjectName = ""
    @State private var newFileName = "untitled.md"
    @State private var editorText = ""
    @State private var paymentResult = ""
    @State private var bootstrapPhase: BootstrapPhase = .idle

    var body: some View {
        Group {
            if appwrite.currentUser == nil {
                LoginView(bootstrapPhase: bootstrapPhase)
            } else {
                WorkspaceView(
                    newProjectName: $newProjectName,
                    newFileName: $newFileName,
                    editorText: $editorText,
                    paymentResult: $paymentResult
                )
            }
        }
        .onAppear {
            bootstrapPhase = .checking
            Task {
                await appwrite.bootstrap()
                bootstrapPhase = .done
            }
        }
        .onChange(of: appwrite.selectedFile) { _, file in
            guard let file else { return }
            newFileName = file.name
            editorText = file.content
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var appwrite: AppwriteSDK
    let bootstrapPhase: BootstrapPhase

    enum AuthMode: String, CaseIterable, Identifiable {
        case login = "Login"
        case signup = "Sign Up"
        case reset = "Reset"

        var id: String { rawValue }
    }

    // Email-first: GitHub is optional and configured post-login (Integrations).
    @State private var mode: AuthMode = .login
    @State private var email: String = ""
    @State private var name: String = ""
    @State private var mfaOtp: String = ""
    @State private var password: String = ""
    @State private var passwordAgain: String = ""
    @State private var newPassword: String = ""
    @State private var newPasswordAgain: String = ""

    private var projectInfoLine: String {
        let info = appwrite.getProjectInfo()
        return "Endpoint: \(info.endpoint)  |  Project: \(info.projectId)"
    }

    private var bootstrapStatusLine: String {
        switch bootstrapPhase {
        case .checking:
            return "Bootstrap: 세션 확인 중..."
        case .done:
            return "Bootstrap: 세션 확인 완료 — 로그인해 주세요."
        case .idle:
            return "Bootstrap: 준비 중..."
        }
    }

    private var networkFailureHint: FailureHint? {
        guard let error = appwrite.lastError, !error.isEmpty else { return nil }
        let lowered = error.lowercased()
        guard isNetworkError(lowered) else { return nil }
        return FailureHint(
            cause: "네트워크/엔드포인트에 연결할 수 없습니다.",
            next: "Endpoint와 네트워크를 확인한 뒤 다시 시도하세요."
        )
    }

    var body: some View {
        ZStack {
            MondrianBackground()
            MondrianCard(width: 720) {
                VStack(spacing: 18) {
                    Text("VibeWorkPlace")
                        .font(.system(size: 42, weight: .bold, design: .serif))
                        .foregroundStyle(.black)

                    VStack(spacing: 6) {
                        Text(projectInfoLine)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: 560)
                            .multilineTextAlignment(.center)

                        Text(bootstrapStatusLine)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 560)
                            .multilineTextAlignment(.center)
                    }

                    MondrianModePicker(mode: $mode)

                    Group {
                        switch mode {
                        case .login:
                            VStack(spacing: 12) {
                                Text("이메일과 비밀번호로 로그인하세요.")
                                    .foregroundStyle(.secondary)
                                TextField("Email", text: $email)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    #endif
                                SecureField("Password", text: $password)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)

                                Button(appwrite.isLoading ? "로그인 중..." : "로그인") {
                                    appwrite.traceDecision("Email login")
                                    Task {
                                        await appwrite.loginWithEmail(email: email, password: password)
                                        if appwrite.currentUser != nil {
                                            appwrite.traceEvidence("Login ok")
                                        } else if appwrite.mfaChallengeId != nil || appwrite.mfaInFlight {
                                            appwrite.traceTransition("MFA required")
                                        } else if let error = appwrite.lastError, !error.isEmpty {
                                            appwrite.traceBlocked("Login failed", detail: error)
                                        }
                                    }
                                }
                                .buttonStyle(MondrianPrimaryButtonStyle())
                                .disabled(appwrite.isLoading)
                            }
                        case .signup:
                            VStack(spacing: 12) {
                                Text("새 계정을 생성합니다.")
                                    .foregroundStyle(.secondary)
                                TextField("Name", text: $name)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                TextField("Email", text: $email)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    #endif
                                SecureField("Password", text: $password)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                SecureField("Confirm password", text: $passwordAgain)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                Button(appwrite.isLoading ? "생성 중..." : "계정 만들기") {
                                    let a = password.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let b = passwordAgain.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !a.isEmpty else {
                                        appwrite.lastError = "Password를 입력해 주세요."
                                        return
                                    }
                                    guard a == b else {
                                        appwrite.lastError = "비밀번호 확인이 일치하지 않습니다."
                                        return
                                    }
                                    Task { await appwrite.signUpWithEmail(name: name, email: email, password: a) }
                                }
                                .buttonStyle(MondrianPrimaryButtonStyle())
                                .disabled(appwrite.isLoading)
                            }
                        case .reset:
                            VStack(spacing: 12) {
                                Text("비밀번호를 재설정합니다. 메일의 링크를 눌러 앱으로 돌아오면 계속 진행됩니다.")
                                    .foregroundStyle(.secondary)

                                TextField("Email", text: $email)
                                    .textFieldStyle(MondrianTextFieldStyle())
                                    .frame(width: 420)
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    #endif

                                Button(appwrite.recoveryInFlight ? "전송 중..." : "재설정 이메일 보내기") {
                                    Task { await appwrite.requestPasswordReset(email: email) }
                                }
                                .buttonStyle(MondrianPrimaryButtonStyle())
                                .disabled(appwrite.recoveryInFlight)

                                if appwrite.recoveryUserId != nil && appwrite.recoverySecret != nil {
                                    Divider()
                                    SecureField("New password", text: $newPassword)
                                        .textFieldStyle(MondrianTextFieldStyle())
                                        .frame(width: 420)
                                    SecureField("Confirm new password", text: $newPasswordAgain)
                                        .textFieldStyle(MondrianTextFieldStyle())
                                        .frame(width: 420)
                                    Button(appwrite.recoveryInFlight ? "변경 중..." : "비밀번호 변경") {
                                        Task { await appwrite.submitPasswordReset(password: newPassword, passwordAgain: newPasswordAgain) }
                                    }
                                    .buttonStyle(MondrianPrimaryButtonStyle())
                                    .disabled(appwrite.recoveryInFlight)
                                } else {
                                    Text("메일의 링크를 눌러 앱으로 돌아오면, 새 비밀번호 입력이 열립니다.")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 520)
                                        .multilineTextAlignment(.center)
                                }

                                Button("Clear local session") {
                                    appwrite.resetLocalAuth()
                                    mfaOtp = ""
                                    password = ""
                                    passwordAgain = ""
                                    newPassword = ""
                                    newPasswordAgain = ""
                                }
                                .buttonStyle(MondrianModeButtonStyle())
                            }
                        }
                    }

                    if appwrite.mfaChallengeId != nil || appwrite.mfaInFlight {
                        Divider()
                        VStack(spacing: 12) {
                            Text("MFA가 필요합니다. 이메일로 받은 코드를 입력해 주세요.")
                                .foregroundStyle(.secondary)

                            TextField("OTP code", text: $mfaOtp)
                                .textFieldStyle(MondrianTextFieldStyle())
                                .frame(width: 220)
                                #if os(iOS)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                #endif
                                .onChange(of: mfaOtp) { _, newValue in
                                    let filtered = newValue.filter { $0.isNumber }
                                    if filtered != newValue {
                                        mfaOtp = filtered
                                    }
                                    if mfaOtp.count > 6 {
                                        mfaOtp = String(mfaOtp.prefix(6))
                                    }
                                }

                            HStack(spacing: 10) {
                                Button(appwrite.mfaInFlight ? "확인 중..." : "MFA 확인") {
                                    appwrite.traceDecision("Verify MFA", detail: "otpLen=\(mfaOtp.count)")
                                    Task {
                                        await appwrite.submitMfaOtp(otp: mfaOtp)
                                        if appwrite.currentUser != nil {
                                            appwrite.traceEvidence("MFA ok")
                                        } else if let error = appwrite.lastError, !error.isEmpty {
                                            appwrite.traceBlocked("MFA failed", detail: error)
                                        }
                                    }
                                }
                                .buttonStyle(MondrianPrimaryButtonStyle())
                                .disabled(appwrite.mfaInFlight || appwrite.mfaChallengeId == nil || mfaOtp.count != 6)

                                Button(appwrite.mfaInFlight ? "전송 중..." : "코드 재전송") {
                                    mfaOtp = ""
                                    appwrite.traceDecision("Resend MFA code")
                                    Task { await appwrite.resendMfaCode() }
                                }
                                .buttonStyle(MondrianModeButtonStyle())
                                .disabled(appwrite.mfaInFlight)
                            }
                        }
                    }

                    if let message = appwrite.authMessage {
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if let hint = networkFailureHint {
                        MondrianInlineHint(cause: hint.cause, next: hint.next, alignment: .center)
                            .frame(width: 520)
                    } else if let error = appwrite.lastError {
                        Text(sanitizeErrorText(error))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(26)
            }
        }
        .onChange(of: mode) { _, _ in
            // Avoid leaking OTP across modes.
            mfaOtp = ""
            password = ""
            passwordAgain = ""
            newPassword = ""
            newPasswordAgain = ""
        }
    }
}

// MARK: - Mondrian Auth UI

private struct MondrianBackground: View {
    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let line: CGFloat = 10
                let x1 = size.width * 0.26
                let x2 = size.width * 0.72
                let y1 = size.height * 0.22
                let y2 = size.height * 0.66

                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: "#F7F6F2")))

                // Color blocks
                context.fill(Path(CGRect(x: 0, y: 0, width: x1, height: y1)), with: .color(Color(hex: "#E53935")))
                context.fill(Path(CGRect(x: x2, y: 0, width: size.width - x2, height: y2)), with: .color(Color(hex: "#1E5AA8")))
                context.fill(Path(CGRect(x: 0, y: y2, width: x2, height: size.height - y2)), with: .color(Color(hex: "#F2C94C")))

                // Grid lines
                var grid = Path()
                grid.addRect(CGRect(origin: .zero, size: size))
                grid.move(to: CGPoint(x: x1, y: 0))
                grid.addLine(to: CGPoint(x: x1, y: size.height))
                grid.move(to: CGPoint(x: x2, y: 0))
                grid.addLine(to: CGPoint(x: x2, y: size.height))
                grid.move(to: CGPoint(x: 0, y: y1))
                grid.addLine(to: CGPoint(x: size.width, y: y1))
                grid.move(to: CGPoint(x: 0, y: y2))
                grid.addLine(to: CGPoint(x: size.width, y: y2))
                context.stroke(grid, with: .color(.black), lineWidth: line)
            }
            .ignoresSafeArea()
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

private struct MondrianCard<Content: View>: View {
    let width: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: width)
            .background(Color.white)
            .overlay(
                Rectangle()
                    .stroke(Color.black, lineWidth: 8)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 12)
    }
}

private struct MondrianModePicker: View {
    @Binding var mode: LoginView.AuthMode

    var body: some View {
        HStack(spacing: 0) {
            MondrianModeButton(title: "로그인", isSelected: mode == .login) {
                mode = .login
            }
            MondrianModeButton(title: "가입", isSelected: mode == .signup) {
                mode = .signup
            }
            MondrianModeButton(title: "재설정", isSelected: mode == .reset) {
                mode = .reset
            }
        }
        .frame(width: 520, height: 44)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 6))
    }
}

private struct MondrianTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .font(.system(size: 14, weight: .semibold, design: .monospaced))
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(Color.white)
            .foregroundStyle(.black)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct MondrianModeButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .foregroundStyle(isSelected ? Color.white : Color.black)
                .background(isSelected ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct MondrianPrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .bold, design: .monospaced))
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(configuration.isPressed ? Color.black.opacity(0.85) : Color.black)
            .foregroundStyle(Color.white)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
    }
}

private struct MondrianModeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .monospaced))
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .background(configuration.isPressed ? Color.black.opacity(0.06) : Color.white)
            .foregroundStyle(Color.black)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
            .scaleEffect(configuration.isPressed ? 0.99 : 1.0)
    }
}

struct GitHubOnboardingView: View {
    @EnvironmentObject var appwrite: AppwriteSDK
    @Binding var dismissedPermanently: Bool
    @Environment(\.dismiss) private var dismiss

    private var callbackScheme: String {
        "appwrite-callback-\(appwrite.getProjectInfo().projectId)"
    }

    private var oauthCallbackUrl: String {
        // This is the Appwrite Cloud fixed callback URL that must be registered in GitHub OAuth Apps.
        // Provider = github, projectId = <projectId>
        let projectId = appwrite.getProjectInfo().projectId
        return "https://fra.cloud.appwrite.io/v1/account/sessions/oauth2/callback/github/\(projectId)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("GitHub 연결 (선택) 설정 안내")
                .font(.title2)
                .bold()

            Text("GitHub 연결은 필수가 아닙니다. 다만 GitHub 연동 기능을 켜려면 아래 Appwrite/GitHub 설정이 정확히 맞아야 합니다.")
                .foregroundStyle(.secondary)

            GroupBox("Appwrite Platform (macOS)") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Bundle ID: com.vibeworkplace")
                    Text("URL Scheme: \(callbackScheme)")
                    Text("앱 콜백 예시: \(callbackScheme)://oauth?secret=...&userId=...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("GitHub OAuth App") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Authorization callback URL:")
                    Text(oauthCallbackUrl)
                        .font(.callout)
                        .textSelection(.enabled)
                    Text("주의: GitHub Apps가 아니라 OAuth Apps 설정 화면에서 등록해야 합니다.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox("빠른 링크") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Open GitHub OAuth Apps settings") {
                        openUrl("https://github.com/settings/developers")
                    }
                    .buttonStyle(.link)

                    Button("Open Appwrite Console (select project)") {
                        openUrl("https://cloud.appwrite.io/console")
                    }
                    .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Toggle("다시 보지 않기", isOn: $dismissedPermanently)

            HStack {
                Spacer()
                Button("Close") { dismiss() }
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func openUrl(_ raw: String) {
        guard let url = URL(string: raw) else { return }
#if os(macOS)
        NSWorkspace.shared.open(url)
#endif
    }
}

struct WorkspaceView: View {
    @EnvironmentObject var appwrite: AppwriteSDK
    @Binding var newProjectName: String
    @Binding var newFileName: String
    @Binding var editorText: String
    @Binding var paymentResult: String
    @AppStorage("vwp.github_onboarding_dismissed") private var githubOnboardingDismissed: Bool = false
    @AppStorage("vwp.github_onboarding_shown") private var githubOnboardingShown: Bool = false
    @State private var showGithubOnboarding: Bool = false
    @State private var showPayappRequest: Bool = false
    @State private var oauthLogTail: String = ""
    @State private var baselineFileName: String = ""
    @State private var baselineContent: String = ""
    @State private var isSavingFile: Bool = false
    @State private var saveFailureHint: FailureHint?
    @State private var usageFailureHint: FailureHint?
    @State private var billingFailureHint: FailureHint?

    enum RightTab: String, CaseIterable, Identifiable {
        case integrations = "Integrations"
        case billing = "Billing"
        case usage = "Usage"
        case logs = "Logs"

        var id: String { rawValue }
    }

    @State private var rightTab: RightTab = .integrations

    var body: some View {
        ZStack {
            Color(hex: "#F7F6F2").ignoresSafeArea()

            VStack(spacing: 12) {
                header

                HStack(alignment: .top, spacing: 12) {
                    leftExplorer
                    editorPane
                    rightPane
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(16)
        }
        .onAppear {
            refreshAll()
            refreshOAuthLogTail()
            // Baseline represents "what is saved" for the editor buffer in this session.
            baselineFileName = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            baselineContent = editorText
            if !githubOnboardingDismissed && !githubOnboardingShown {
                githubOnboardingShown = true
                showGithubOnboarding = true
            }
        }
        .onChange(of: appwrite.selectedProject) { _, _ in
            // Switching project changes the meaning of the editor buffer; reset baseline.
            baselineFileName = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
            baselineContent = editorText
            isSavingFile = false
            saveFailureHint = nil
        }
        .onChange(of: appwrite.selectedFile) { _, file in
            // When a file is selected (or cleared), treat the current content as baseline.
            baselineFileName = (file?.name ?? newFileName).trimmingCharacters(in: .whitespacesAndNewlines)
            baselineContent = file?.content ?? editorText
            isSavingFile = false
            saveFailureHint = nil
        }
        .onChange(of: rightTab) { _, newValue in
            if newValue == .logs {
                refreshOAuthLogTail()
            }
        }
        .sheet(isPresented: $showGithubOnboarding) {
            GitHubOnboardingView(dismissedPermanently: $githubOnboardingDismissed)
                .environmentObject(appwrite)
        }
        .sheet(isPresented: $showPayappRequest) {
            PayAppRequestView(
                payUrl: $paymentResult
            )
            .environmentObject(appwrite)
        }
    }

    private var header: some View {
        MondrianPanel(title: "VibeWorkPlace", accent: Color(hex: "#F2C94C")) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(appwrite.currentUser?.name ?? "User")
                        .font(.system(size: 18, weight: .bold, design: .monospaced))
                    Text(appwrite.currentUser?.email ?? "")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let context = workspaceContextLine {
                        Text(context)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    if let build = workspaceBuildLine {
                        Text(build)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer()

                if let badge = workspaceStatusBadge {
                    MondrianStatusBadge(label: badge.label, tone: badge.tone)
                }

                Button("Refresh") {
                    refreshAll()
                }
                .buttonStyle(MondrianToolbarButtonStyle())

                Button("Logout") {
                    Task { await appwrite.logout() }
                }
                .buttonStyle(MondrianToolbarButtonStyle())
            }
            .padding(12)
        }
    }

    private var workspaceBuildLine: String? {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let path = Bundle.main.bundleURL.path

        // Helps detect "wrong app instance" when multiple builds exist in DerivedData.
        // Example: ".../DerivedData/VibeWorkPlaceMac-<hash>/Build/Products/Debug/VibeWorkPlace.app"
        let derivedDataTag = path.split(separator: "/").first(where: { $0.hasPrefix("VibeWorkPlaceMac-") }).map(String.init) ?? ""

        let parts = [
            version.isEmpty ? nil : "v\(version)",
            build.isEmpty ? nil : "(\(build))",
            derivedDataTag.isEmpty ? nil : derivedDataTag
        ].compactMap { $0 }

        guard !parts.isEmpty else { return nil }
        return "Build " + parts.joined(separator: " ")
    }

    private func refreshAll() {
        Task {
            async let a: Void = appwrite.refreshProjects()
            async let b: Void = appwrite.refreshUsageEvents()
            async let c: Void = appwrite.refreshBillingStatus()
            _ = await (a, b, c)
        }
    }

    private var workspaceContextLine: String? {
        let project = appwrite.selectedProject?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let file = (appwrite.selectedFile?.name ?? newFileName).trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [project.isEmpty ? nil : project, file.isEmpty ? nil : file].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "  |  ")
    }

    private typealias StatusBadge = (label: String, tone: MondrianStatusBadge.Tone)
    private var workspaceStatusBadge: StatusBadge? {
        if appwrite.mfaChallengeId != nil || appwrite.mfaInFlight {
            return ("MFA required", .warn)
        }
        if let error = appwrite.lastError, !error.isEmpty {
            return ("Error", .error)
        }
        if isSavingFile {
            return ("Saving", .info)
        }
        if editorIsDirty {
            return ("Dirty", .warn)
        }
        // Forward motion hints (blocked states only).
        if appwrite.currentUser != nil {
            if appwrite.projects.isEmpty {
                return ("Create project", .info)
            }
            if appwrite.selectedProject == nil {
                return ("Select project", .info)
            }
            if appwrite.selectedFile == nil && appwrite.files.isEmpty {
                if newFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return ("Name file", .info)
                }
                return ("Save", .info)
            }
        }
        if hasPersistedFileContext {
            return ("Saved", .info)
        }
        if appwrite.isLoading {
            return ("Syncing", .info)
        }
        return nil
    }

    private var hasPersistedFileContext: Bool {
        appwrite.selectedFile != nil &&
        appwrite.selectedProject != nil &&
        !newFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var editorIsDirty: Bool {
        guard appwrite.selectedProject != nil else { return false }
        let name = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name != baselineFileName || editorText != baselineContent
    }

    private var leftExplorer: some View {
        VStack(spacing: 12) {
            projectsPane
            filesPane
        }
        .frame(minWidth: 260, idealWidth: 320, maxWidth: 380)
        .frame(maxHeight: .infinity)
    }

    private var projectsPane: some View {
        MondrianPanel(title: "Projects", accent: Color(hex: "#F2C94C")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    TextField("New project name", text: $newProjectName)
                        .textFieldStyle(MondrianTextFieldStyle())

                    Button("+") {
                        let name = newProjectName.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return }
                        Task {
                            appwrite.traceDecision("Create project", detail: "nameLen=\(name.count)")
                            await appwrite.createProject(name: name)
                            if let error = appwrite.lastError, !error.isEmpty {
                                appwrite.traceBlocked("Create project failed", detail: error)
                            } else {
                                appwrite.traceEvidence("Project created", detail: "nameLen=\(name.count)")
                            }
                        }
                        newProjectName = ""
                    }
                    .buttonStyle(MondrianToolbarButtonStyle())
                    .disabled(newProjectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if appwrite.projects.isEmpty {
                    MondrianEmptyState(
                        title: "No projects yet.",
                        detail: "왼쪽 입력창에 이름을 적고 + 를 눌러 프로젝트를 만드세요."
                    )
                } else {
                    List(appwrite.projects, id: \.self, selection: Binding(
                        get: { appwrite.selectedProject },
                        set: { project in
                            appwrite.selectedProject = project
                            // Avoid editing stale buffer when switching projects.
                            appwrite.selectedFile = nil
                            newFileName = "untitled.md"
                            editorText = ""
                            baselineFileName = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
                            baselineContent = editorText
                            Task {
                                if let project {
                                    appwrite.traceTransition("Select project", detail: project.name)
                                }
                                await appwrite.refreshFiles(for: project)
                                appwrite.traceEvidence("Files loaded", detail: "count=\(appwrite.files.count)")
                            }
                        }
                    )) { project in
                        Text(project.name)
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(Color.white)
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(12)
        }
        .frame(maxHeight: .infinity)
    }

    private var filesPane: some View {
        MondrianPanel(title: "Files", accent: Color(hex: "#1E5AA8")) {
            VStack(alignment: .leading, spacing: 10) {
                if appwrite.selectedProject == nil {
                    MondrianEmptyState(
                        title: "Select a project.",
                        detail: "프로젝트를 선택하면 파일 목록이 표시됩니다."
                    )
                } else if appwrite.files.isEmpty {
                    MondrianEmptyState(
                        title: "No files yet.",
                        detail: "Editor에서 파일 이름과 내용을 입력하고 Save를 누르세요."
                    )
                } else {
                    List(appwrite.files, id: \.self, selection: Binding(
                        get: { appwrite.selectedFile },
                        set: { file in
                            appwrite.selectedFile = file
                            if let file {
                                appwrite.traceTransition("Select file", detail: file.name)
                            }
                        }
                    )) { file in
                        Text(file.name)
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(Color.white)
                    .frame(maxHeight: .infinity)
                }
            }
            .padding(12)
        }
        .frame(maxHeight: .infinity)
    }

    private var editorPane: some View {
        MondrianPanel(title: "Editor", accent: Color(hex: "#E53935")) {
            VStack(alignment: .leading, spacing: 10) {
                if appwrite.selectedProject == nil {
                    MondrianEmptyState(
                        title: "Select a project to start.",
                        detail: "프로젝트를 먼저 선택해 주세요."
                    )
                } else {
                    TextField("File name", text: $newFileName)
                        .textFieldStyle(MondrianTextFieldStyle())

                    TextEditor(text: $editorText)
                        .font(.system(size: 14, weight: .regular, design: .monospaced))
                        .padding(8)
                        .background(Color.white)
                        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
                        .frame(minHeight: 260)
                        .frame(maxHeight: .infinity)
                        .layoutPriority(1)

                    HStack(spacing: 10) {
                        Button(isSavingFile ? "Saving..." : (editorIsDirty ? "Save" : "Saved")) {
                            let name = newFileName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else {
                                appwrite.traceBlocked("Save blocked", detail: "Missing file name")
                                return
                            }
                            isSavingFile = true
                            saveFailureHint = nil
                            appwrite.traceDecision("Save file", detail: "nameLen=\(name.count)")
                            Task {
                                await appwrite.createOrUpdateFile(name: name, content: editorText)
                                isSavingFile = false
                                if let error = appwrite.lastError, !error.isEmpty {
                                    saveFailureHint = FailureHint(
                                        cause: failureCause(from: error, fallback: "저장에 실패했습니다."),
                                        next: "Save를 다시 눌러 재시도하세요."
                                    )
                                    appwrite.traceBlocked("Save failed", detail: error)
                                } else {
                                    saveFailureHint = nil
                                    baselineFileName = name
                                    baselineContent = editorText
                                    appwrite.traceEvidence("Saved", detail: "name=\(name)")
                                }
                            }
                        }
                        .buttonStyle(MondrianToolbarButtonStyle(isPrimary: true))
                        .disabled(
                            appwrite.selectedProject == nil ||
                            newFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                            isSavingFile ||
                            !editorIsDirty
                        )

                        Spacer()
                    }

                    if let hint = saveFailureHint {
                        MondrianInlineHint(cause: hint.cause, next: hint.next)
                    }
                }
            }
            .padding(12)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 360, idealWidth: 520, maxWidth: .infinity)
        .frame(maxHeight: .infinity)
    }

    private var rightPane: some View {
        MondrianPanel(title: "Panels", accent: Color(hex: "#1E5AA8"), trailing: {
            HStack(spacing: 8) {
                switch rightTab {
                case .integrations:
                    EmptyView()
                case .billing:
                    Button("PayAPP") {
                        appwrite.traceTransition("Open PayAPP")
                        showPayappRequest = true
                    }
                        .buttonStyle(MondrianToolbarButtonStyle())
                    Button("Reload") {
                        appwrite.traceDecision("Reload billing")
                        Task {
                            let hadStatus = appwrite.billingStatus != nil
                            await appwrite.refreshBillingStatus()
                            if let status = appwrite.billingStatus {
                                billingFailureHint = nil
                                appwrite.traceEvidence("Billing updated", detail: "plan=\(status.plan) status=\(status.status)")
                            } else if hadStatus {
                                billingFailureHint = FailureHint(
                                    cause: failureCause(from: appwrite.lastError, fallback: "결제 상태를 불러오지 못했습니다."),
                                    next: "Reload를 다시 눌러 재시도하세요."
                                )
                                appwrite.traceBlocked("Billing not available")
                            }
                        }
                    }
                        .buttonStyle(MondrianToolbarButtonStyle())
                case .usage:
                    Button("Reload") {
                        appwrite.traceDecision("Reload usage")
                        Task {
                            await appwrite.refreshUsageEvents()
                            if let error = appwrite.lastError, !error.isEmpty {
                                usageFailureHint = FailureHint(
                                    cause: failureCause(from: error, fallback: "사용량을 불러오지 못했습니다."),
                                    next: "Reload를 눌러 다시 시도하세요."
                                )
                            } else {
                                usageFailureHint = nil
                            }
                            appwrite.traceEvidence("Usage updated", detail: "count=\(appwrite.usageEvents.count)")
                        }
                    }
                        .buttonStyle(MondrianToolbarButtonStyle())
                case .logs:
                    Button("Reload") { refreshOAuthLogTail() }
                        .buttonStyle(MondrianToolbarButtonStyle())
                    Button("Open") { openFile(appwrite.oauthCaptureLogPath()) }
                        .buttonStyle(MondrianToolbarButtonStyle())
                }
            }
        }) {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Panels", selection: $rightTab) {
                    ForEach(RightTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                switch rightTab {
                case .integrations:
                    integrationsTab
                case .billing:
                    billingTab
                case .usage:
                    usageTab
                case .logs:
                    logsTab
                }
            }
            .padding(12)
        }
        .frame(minWidth: 280, idealWidth: 360, maxWidth: 420)
        .frame(maxHeight: .infinity)
    }

    private var integrationsTab: some View {
        let info = appwrite.getProjectInfo()
        return VStack(alignment: .leading, spacing: 10) {
            MondrianKeyValue(key: "Endpoint", value: info.endpoint, isSecondary: true)
            MondrianKeyValue(key: "Project", value: info.projectId, isSecondary: true)

            Divider()

            Text("GitHub 연결은 선택입니다. 필요할 때만 설정하세요.")
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button("GitHub Setup Guide") { showGithubOnboarding = true }
                    .buttonStyle(MondrianToolbarButtonStyle(isPrimary: true))

                Button("Open Appwrite Console") { openUrl("https://cloud.appwrite.io/console") }
                    .buttonStyle(MondrianToolbarButtonStyle())
            }
        }
    }

    private var billingTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let hint = billingFailureHint {
                MondrianInlineHint(cause: hint.cause, next: hint.next)
            }

            if let status = appwrite.billingStatus {
                MondrianKeyValue(key: "Plan", value: status.plan)
                MondrianKeyValue(key: "Status", value: status.status)
                MondrianKeyValue(key: "Provider", value: status.provider)
                MondrianKeyValue(key: "Price", value: "\(status.price) \(status.currency)")

                if !status.paymentId.isEmpty {
                    MondrianKeyValue(key: "Payment ID", value: status.paymentId, isSecondary: true)
                }
                if !status.updatedAt.isEmpty {
                    MondrianKeyValue(key: "Updated", value: status.updatedAt, isSecondary: true)
                }

                if !paymentResult.isEmpty {
                    Divider()
                    MondrianKeyValue(key: "Pay URL", value: paymentResult, isSecondary: true)
                    Button("Open Pay URL") {
                        openUrl(paymentResult)
                    }
                    .buttonStyle(MondrianToolbarButtonStyle())
                }
            } else {
                MondrianEmptyState(
                    title: "Billing status not available.",
                    detail: "PayAPP 결제 요청 후 Reload로 상태를 확인할 수 있습니다."
                )
            }
        }
    }

    private var usageTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let hint = usageFailureHint {
                MondrianInlineHint(cause: hint.cause, next: hint.next)
            }

            if appwrite.usageEvents.isEmpty {
                MondrianEmptyState(
                    title: "No usage events yet.",
                    detail: "결제/사용 이벤트가 발생하면 여기에 표시됩니다."
                )
            } else {
                List(appwrite.usageEvents) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(event.type) · \(event.action)")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))

                        if !event.meta.isEmpty {
                            Text(event.meta)
                                .font(.system(size: 12, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        if !event.timestamp.isEmpty {
                            Text(event.timestamp)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color.white)
            }
        }
    }

    private var logsTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            MondrianCheckpointCard(
                focus: metacogFocus,
                decision: metacogDecision,
                evidence: metacogEvidence,
                blocked: metacogBlocked,
                next: metacogNext
            )

            MondrianTraceTimeline(events: appwrite.recentTraceEvents(limit: 4))

            Divider()

            MondrianKeyValue(key: "Raw log", value: appwrite.oauthCaptureLogPath(), isSecondary: true)
            ScrollView {
                Text(oauthLogTail.isEmpty ? "No logs yet." : oauthLogTail)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.white)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
        }
    }

    private var metacogFocus: String {
        if appwrite.currentUser == nil { return "Sign in" }
        if appwrite.projects.isEmpty { return "Create project" }
        if appwrite.selectedProject == nil { return "Select project" }
        if appwrite.files.isEmpty { return "Start a file" }
        return "Edit and save"
    }

    private var metacogDecision: String {
        let title = appwrite.latestTraceTitle(kind: .decision)
        return title.isEmpty ? "None" : title
    }

    private var metacogEvidence: String {
        let title = appwrite.latestTraceTitle(kind: .evidence)
        return title.isEmpty ? "None" : title
    }

    private var metacogBlocked: String {
        if appwrite.mfaChallengeId != nil || appwrite.mfaInFlight {
            return "MFA required"
        }
        if let error = appwrite.lastError, !error.isEmpty {
            return error
        }
        let title = appwrite.latestTraceTitle(kind: .blocked)
        return title.isEmpty ? "None" : title
    }

    private var metacogNext: String {
        if appwrite.mfaChallengeId != nil || appwrite.mfaInFlight { return "Verify MFA" }
        if let error = appwrite.lastError, !error.isEmpty { return "Open Logs" }
        if appwrite.projects.isEmpty { return "Create project" }
        if appwrite.selectedProject == nil { return "Select project" }
        if newFileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Name file" }
        if appwrite.selectedFile == nil && appwrite.files.isEmpty { return "Save" }
        if isSavingFile { return "Wait" }
        if editorIsDirty { return "Save" }
        return "Continue"
    }

    private func refreshOAuthLogTail() {
        oauthLogTail = appwrite.readOAuthCaptureTail(maxLines: 120)
    }

    private func openFile(_ path: String) {
        guard !path.isEmpty else { return }
#if os(macOS)
        NSWorkspace.shared.openFile(path)
#endif
    }

    private func openUrl(_ raw: String) {
        guard let url = URL(string: raw) else { return }
#if os(macOS)
        NSWorkspace.shared.open(url)
#endif
    }
}

// MARK: - Mondrian Workspace UI

private struct MondrianPanel<Content: View, Trailing: View>: View {
    let title: String
    let accent: Color
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(title: String, accent: Color, @ViewBuilder content: () -> Content) where Trailing == EmptyView {
        self.title = title
        self.accent = accent
        self.trailing = EmptyView()
        self.content = content()
    }

    init(title: String, accent: Color, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accent = accent
        self.trailing = trailing()
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(accent)
                    .frame(width: 18, height: 18)
                    .overlay(Rectangle().stroke(Color.black, lineWidth: 2))

                Text(title)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)

                Spacer()

                trailing
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Color.black)
                    .frame(height: 4)
            }

            content
                .background(Color.white)
        }
        .background(Color.white)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 6))
        .shadow(color: Color.black.opacity(0.10), radius: 10, x: 0, y: 6)
    }
}

private struct MondrianToolbarButtonStyle: ButtonStyle {
    var isPrimary: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .bold, design: .monospaced))
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .foregroundStyle(isPrimary ? Color.white : Color.black)
            .background(isPrimary ? Color.black : Color.white)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
    }
}

private struct MondrianStatusBadge: View {
    enum Tone {
        case info
        case warn
        case error
    }

    let label: String
    let tone: Tone

    private var background: Color {
        switch tone {
        case .info:
            return Color(hex: "#1E5AA8").opacity(0.14)
        case .warn:
            return Color(hex: "#F2C94C").opacity(0.30)
        case .error:
            return Color(hex: "#E53935").opacity(0.18)
        }
    }

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .foregroundStyle(.black)
            .background(background)
            .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct MondrianEmptyState: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundStyle(.black)
            Text(detail)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color.white)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct MondrianKeyValue: View {
    let key: String
    let value: String
    var isSecondary: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(key):")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.black)
                .frame(width: 92, alignment: .leading)

            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSecondary ? Color.secondary : Color.black)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 0)
        }
    }
}

private struct MondrianInlineHint: View {
    let cause: String
    let next: String
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(cause)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: "#E53935"))
                .fixedSize(horizontal: false, vertical: true)

            Text(next)
                .font(.system(size: 12, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MondrianCheckpointCard: View {
    let focus: String
    let decision: String
    let evidence: String
    let blocked: String
    let next: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Checkpoint")
                .font(.system(size: 12, weight: .bold, design: .monospaced))

            MondrianKeyValue(key: "Focus", value: focus, isSecondary: true)
            MondrianKeyValue(key: "Decision", value: decision, isSecondary: true)
            MondrianKeyValue(key: "Evidence", value: evidence, isSecondary: true)
            MondrianKeyValue(key: "Blocked", value: blocked, isSecondary: true)
            MondrianKeyValue(key: "Next", value: next, isSecondary: false)
        }
        .padding(12)
        .background(Color.white)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct MondrianTraceTimeline: View {
    let events: [TraceEvent]

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent events (4)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))

            if events.isEmpty {
                Text("No events yet.")
                    .font(.system(size: 12, weight: .regular, design: .monospaced))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        let time = MondrianTraceTimeline.timeFormatter.string(from: event.timestamp)
                        Text("\(time) [\(event.kind.rawValue)] \(event.title)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.black)
                            .lineLimit(1)

                        if !event.detail.isEmpty {
                            Text(event.detail)
                                .font(.system(size: 11, weight: .regular, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(12)
        .background(Color.white)
        .overlay(Rectangle().stroke(Color.black, lineWidth: 3))
    }
}

private struct PayAppRequestView: View {
    @EnvironmentObject var appwrite: AppwriteSDK
    @Binding var payUrl: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("vwp.payapp_recvphone") private var recvPhone: String = ""
    @AppStorage("vwp.payapp_plan") private var selectedPlan: String = "basic"

    @State private var isSubmitting: Bool = false
    @State private var lastError: String?

    private var normalizedPhone: String {
        recvPhone.filter { $0.isNumber }
    }

    private var priceForPlan: String {
        switch selectedPlan {
        case "basic":
            return "1000"
        case "pro":
            return "3000"
        default:
            return "1000"
        }
    }

    var body: some View {
        MondrianBackground()
            .overlay(
                MondrianCard(width: 620) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("PayAPP 결제 요청")
                            .font(.system(size: 22, weight: .bold, design: .monospaced))

                        Text("테스트 결제입니다. 전화번호는 하이픈 없이 숫자만 권장합니다.")
                            .font(.system(size: 12, weight: .regular, design: .monospaced))
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Plan")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))

                            Picker("Plan", selection: $selectedPlan) {
                                Text("basic").tag("basic")
                                Text("pro").tag("pro")
                            }
                            .pickerStyle(.segmented)

                            Text("Price: \(priceForPlan) KRW")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)

                            Text("Phone")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                            TextField("01012345678", text: $recvPhone)
                                .textFieldStyle(MondrianTextFieldStyle())
                                .onChange(of: recvPhone) { _, newValue in
                                    let filtered = newValue.filter { $0.isNumber }
                                    if filtered != newValue {
                                        recvPhone = filtered
                                    }
                                    if recvPhone.count > 11 {
                                        recvPhone = String(recvPhone.prefix(11))
                                    }
                                }
                        }

                        if let lastError {
                            Text(lastError)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 10) {
                            Button(isSubmitting ? "요청 중..." : "요청하기") {
                                Task { await submit() }
                            }
                            .buttonStyle(MondrianPrimaryButtonStyle())
                            .disabled(isSubmitting || normalizedPhone.count < 10)

                            Button("Cancel") { dismiss() }
                                .buttonStyle(MondrianModeButtonStyle())

                            Spacer()
                        }
                    }
                    .padding(22)
                }
            )
    }

    private func submit() async {
        lastError = nil
        isSubmitting = true
        defer { isSubmitting = false }

        appwrite.traceDecision("Request PayAPP", detail: "plan=\(selectedPlan) phoneLen=\(normalizedPhone.count)")
        let response = await appwrite.requestPayapp(
            goodname: "VibeWorkPlace Plan",
            price: priceForPlan,
            recvphone: normalizedPhone,
            plan: selectedPlan
        )
        let url = response["payurl"] as? String ?? ""
        if url.isEmpty {
            lastError = "결제 URL을 받지 못했습니다. Functions 로그/응답을 확인해 주세요."
            appwrite.traceBlocked("PayAPP failed", detail: "Missing payurl")
            return
        }
        if let parsed = URL(string: url), let host = parsed.host {
            appwrite.traceEvidence("Pay URL received", detail: "host=\(host)")
        } else {
            appwrite.traceEvidence("Pay URL received")
        }
        payUrl = url
        await appwrite.refreshBillingStatus()
        dismiss()
    }
}

// MARK: - Error Hint Helpers

private func isNetworkError(_ lowered: String) -> Bool {
    // We only have a string here (AppwriteSDK lastError), so use conservative keyword matching.
    let needles = [
        "not connected",
        "offline",
        "timed out",
        "timeout",
        "network",
        "could not connect",
        "connection",
        "dns",
        "host",
        "unsupported url",
        "bad url",
        "cannot find host",
        "server with the specified hostname could not be found"
    ]
    return needles.contains(where: { lowered.contains($0) })
}

private func sanitizeErrorText(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }

    // Keep it single-line to avoid layout jumps.
    var text = trimmed
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\t", with: " ")

    // Defensive redaction (no secrets/OTP/tokens should be displayed).
    let keys = ["secret", "token", "otp", "password", "session", "cookie"]
    for key in keys {
        text = redactQueryValue(for: key, in: text)
    }

    if text.count <= 200 { return text }
    return String(text.prefix(197)) + "..."
}

private func failureCause(from raw: String?, fallback: String) -> String {
    let cleaned = sanitizeErrorText(raw ?? "")
    let lowered = cleaned.lowercased()
    guard !lowered.isEmpty else { return fallback }

    if isNetworkError(lowered) {
        return "네트워크/엔드포인트 오류로 요청이 실패했습니다."
    }
    if lowered.contains("unauthorized") || lowered.contains("401") {
        return "세션이 만료되었거나 권한이 없습니다."
    }
    if lowered.contains("forbidden") || lowered.contains("403") {
        return "권한이 없습니다."
    }
    if lowered.contains("not found") || lowered.contains("404") {
        return "리소스를 찾을 수 없습니다."
    }

    // Default to caller-defined context message.
    return fallback
}

private func redactQueryValue(for key: String, in text: String) -> String {
    var result = text
    let needle = "\(key)="
    while let startRange = result.range(of: needle) {
        let valueStart = startRange.upperBound
        let remainder = result[valueStart...]
        let valueEnd = remainder.firstIndex(where: { ch in
            ch == "&" || ch == " " || ch == "\n" || ch == "\r" || ch == "\t" || ch == "#"
        }) ?? result.endIndex
        result.replaceSubrange(valueStart..<valueEnd, with: "<redacted>")
    }
    return result
}


#Preview {
    ContentView().environmentObject(AppwriteSDK())
}
