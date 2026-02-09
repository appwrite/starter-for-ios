import Appwrite
import AppwriteEnums
import AppwriteModels
import Foundation
import os
import JSONCodable
#if os(macOS)
import AppKit
#endif

struct AppwriteConfig {
    let projectId: String
    let projectName: String
    let endpoint: String
    let databaseId: String
    let projectsCollectionId: String
    let filesCollectionId: String
    let usageEventsCollectionId: String
    let billingStatusCollectionId: String
    let payappFunctionId: String

    static func load() -> AppwriteConfig {
        guard let configPath = Bundle.main.path(forResource: "Config", ofType: "plist"),
              let config = NSDictionary(contentsOfFile: configPath) as? [String: Any],
              let projectId = config["APPWRITE_PROJECT_ID"] as? String,
              let projectName = config["APPWRITE_PROJECT_NAME"] as? String,
              let endpoint = config["APPWRITE_PUBLIC_ENDPOINT"] as? String,
              let databaseId = config["APPWRITE_DATABASE_ID"] as? String,
              let projectsCollectionId = config["APPWRITE_COLLECTION_PROJECTS_ID"] as? String,
              let filesCollectionId = config["APPWRITE_COLLECTION_FILES_ID"] as? String,
              let usageEventsCollectionId = config["APPWRITE_COLLECTION_USAGE_EVENTS_ID"] as? String,
              let billingStatusCollectionId = config["APPWRITE_COLLECTION_BILLING_STATUS_ID"] as? String,
              let payappFunctionId = config["APPWRITE_FUNCTION_ID_PAYAPP"] as? String else {
            fatalError("Missing or invalid Config.plist or required keys")
        }
        return AppwriteConfig(
            projectId: projectId,
            projectName: projectName,
            endpoint: endpoint,
            databaseId: databaseId,
            projectsCollectionId: projectsCollectionId,
            filesCollectionId: filesCollectionId,
            usageEventsCollectionId: usageEventsCollectionId,
            billingStatusCollectionId: billingStatusCollectionId,
            payappFunctionId: payappFunctionId
        )
    }
}

let appwriteConfig = AppwriteConfig.load()
let appwriteClient: Client = {
    Client()
        .setProject(appwriteConfig.projectId)
        .setEndpoint(appwriteConfig.endpoint)
}()
let appwriteAccount = Account(appwriteClient)
let appwriteDatabases = Databases(appwriteClient)
let appwriteFunctions = Functions(appwriteClient)

struct AppwriteUser {
    let id: String
    let email: String
    let name: String
}

struct ProjectItem: Identifiable, Hashable {
    let id: String
    let name: String
    let userId: String
}

struct FileItem: Identifiable, Hashable {
    let id: String
    let projectId: String
    let name: String
    let content: String
    let userId: String
}

struct UsageEvent: Identifiable, Hashable {
    let id: String
    let userId: String
    let projectId: String
    let type: String
    let action: String
    let meta: String
    let timestamp: String
}

struct BillingStatus: Hashable {
    let userId: String
    let plan: String
    let status: String
    let provider: String
    let price: String
    let currency: String
    let paymentId: String
    let updatedAt: String
}

enum TraceKind: String, Hashable {
    case decision = "Decision"
    case evidence = "Evidence"
    case transition = "Transition"
    case blocked = "Blocked"
}

struct TraceEvent: Identifiable, Hashable {
    let id: String
    let timestamp: Date
    let kind: TraceKind
    let title: String
    let detail: String
}

/// A class that provides convenient access to Appwrite API methods for interacting with the project, account, and databases.
@MainActor
class AppwriteSDK: ObservableObject {
    
    private let client: Client = appwriteClient
    private let account: Account = appwriteAccount
    private let databases: Databases = appwriteDatabases
    private let functions: Functions = appwriteFunctions
    
    private let config: AppwriteConfig = appwriteConfig

    @Published var currentUser: AppwriteUser?
    @Published var projects: [ProjectItem] = []
    @Published var files: [FileItem] = []
    @Published var selectedProject: ProjectItem?
    @Published var selectedFile: FileItem?
    @Published var usageEvents: [UsageEvent] = []
    @Published var billingStatus: BillingStatus?
    @Published var isLoading: Bool = false
    @Published var lastError: String?
    @Published var authMessage: String?
    @Published var traceEvents: [TraceEvent] = []
    @Published var oauthInFlight: Bool = false
    @Published var hasAttemptedLogin: Bool = false
    // MFA flow state. Appwrite can require MFA after creating a session (OAuth/email).
    // We keep MFA UI separate from login modes so users can always complete sign-in.
    @Published var mfaChallengeId: String?
    @Published var mfaInFlight: Bool = false
    // Passwordless email OTP login state. We keep the pending userId returned by
    // `/account/tokens/email` and finish login via `/account/sessions/token`.
    @Published var emailOtpInFlight: Bool = false
    @Published var emailOtpPendingEmail: String?
    @Published var emailOtpPendingUserId: String?
    @Published var emailOtpPendingName: String?
    @Published var recoveryUserId: String?
    @Published var recoverySecret: String?
    @Published var recoveryInFlight: Bool = false
    private lazy var oauthCaptureUrl: URL = {
        FileManager.default.temporaryDirectory.appendingPathComponent("vwp_oauth_callback.log")
    }()
    private var pendingOAuthToken: (userId: String, secret: String)?
    // When Appwrite sets both primary + legacy session cookies, we must consistently choose one
    // for outgoing requests. Otherwise the server may apply MFA to one cookie while /account
    // reads the other and stays stuck in `user_more_factors_required`.
    private var activeSessionCookieName: String = ""
    // Some MFA flows require a temporary `X-Appwrite-Session` provided by the server. We keep it
    // isolated to MFA endpoints to avoid overriding the cookie-based session globally.
    private var mfaPendingSessionHeader: String?
    private let traceMaxEvents: Int = 64

    init() {
        activeSessionCookieName = "a_session_\(config.projectId)"
        logRuntimeConfig()
        // Avoid persisting any previously logged OAuth secrets/params across runs.
        try? FileManager.default.removeItem(at: oauthCaptureUrl)
        // Also persist runtime config to the OAuth capture file so we can debug without Xcode logs.
        appendOAuthCapture("runtime endpoint=\(client.endPoint)")
        appendOAuthCapture("runtime projectId=\(config.projectId)")
        appendOAuthCapture("runtime projectName=\(config.projectName)")
        appendOAuthCapture("runtime databaseId=\(config.databaseId)")
    }

    func traceDecision(_ title: String, detail: String = "") {
        appendTrace(kind: .decision, title: title, detail: detail)
    }

    func traceEvidence(_ title: String, detail: String = "") {
        appendTrace(kind: .evidence, title: title, detail: detail)
    }

    func traceTransition(_ title: String, detail: String = "") {
        appendTrace(kind: .transition, title: title, detail: detail)
    }

    func traceBlocked(_ title: String, detail: String = "") {
        appendTrace(kind: .blocked, title: title, detail: detail)
    }

    func recentTraceEvents(limit: Int = 4) -> [TraceEvent] {
        guard limit > 0 else { return [] }
        return Array(traceEvents.suffix(min(limit, traceEvents.count)))
    }

    func latestTraceTitle(kind: TraceKind) -> String {
        return traceEvents.last(where: { $0.kind == kind })?.title ?? ""
    }

    private func appendTrace(kind: TraceKind, title: String, detail: String) {
        let sanitizedTitle = sanitizeTraceText(title)
        guard !sanitizedTitle.isEmpty else { return }
        let sanitizedDetail = sanitizeTraceText(detail)
        let event = TraceEvent(
            id: UUID().uuidString,
            timestamp: Date(),
            kind: kind,
            title: sanitizedTitle,
            detail: sanitizedDetail
        )
        traceEvents.append(event)
        if traceEvents.count > traceMaxEvents {
            traceEvents.removeFirst(traceEvents.count - traceMaxEvents)
        }
    }

    private func sanitizeTraceText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let singleLine = trimmed
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        let redacted = redactSensitiveValues(in: singleLine)
        if redacted.count <= 180 { return redacted }
        return String(redacted.prefix(177)) + "..."
    }

    private func redactSensitiveValues(in text: String) -> String {
        // Defensive: trace should never contain secrets/OTPs/tokens, but redact if it happens.
        let keys = ["secret", "token", "otp", "password", "session", "cookie"]
        return keys.reduce(text) { partial, key in
            redactQueryValue(for: key, in: partial)
        }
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

    private func log(_ message: String) {
        let logger = Logger(subsystem: "com.vibeworkplace", category: "AppwriteSDK")
        logger.info("\(message, privacy: .public)")
        print(message)
    }

    private func describeError(_ error: Error) -> String {
        if let appwriteError = error as? AppwriteError {
            var parts: [String] = [appwriteError.message]
            if let type = appwriteError.type, !type.isEmpty {
                parts.append("type=\(type)")
            }
            if let code = appwriteError.code {
                parts.append("code=\(code)")
            }
            return parts.joined(separator: " ")
        }
        if let apiError = error as? AppwriteApiError {
            var parts: [String] = [apiError.message]
            if let type = apiError.type, !type.isEmpty {
                parts.append("type=\(type)")
            }
            if let code = apiError.code {
                parts.append("code=\(code)")
            }
            return parts.joined(separator: " ")
        }
        return error.localizedDescription
    }

    private func isMfaRequiredError(_ error: Error) -> Bool {
        if let appwriteError = error as? AppwriteError {
            if appwriteError.type == "user_more_factors_required" { return true }
            return appwriteError.message.localizedCaseInsensitiveContains("more factors are required")
        }
        if let apiError = error as? AppwriteApiError {
            if apiError.type == "user_more_factors_required" { return true }
            return apiError.message.localizedCaseInsensitiveContains("more factors are required")
        }
        return false
    }

    private func handleMfaNotSupported(_ error: Error, context: String, reportError: Bool) {
        // MFA is a user-level security setting. Do NOT clear cookies/session here, otherwise
        // MFA endpoints will run as guests and can never complete.
        appendOAuthCapture("\(context) mfa-required error=\(describeError(error)) reportError=\(reportError)")
        currentUser = nil
        hasAttemptedLogin = true

        // Keep any pending OAuth token so we can retry session creation after MFA if needed.
        // Keep OTP sign-up pending name so we can apply it post-MFA.
        authMessage = "MFA가 필요합니다. 인증 코드를 입력해 주세요."
        if reportError {
            lastError = nil
        }

        // Kick off MFA flow once; UI will render OTP input when `mfaChallengeId` is set.
        Task { await beginMfaFlow() }
    }
    
    /// Returns project-related information such as endpoint, project ID, name, and version.
    func getProjectInfo() -> (endpoint: String, projectId: String, projectName: String, version: String) {
        return (
            client.endPoint,
            config.projectId,
            config.projectName,
            client.headers["X-Appwrite-Response-Format"] ?? "1.6.0"
        )
    }

    func oauthCaptureLogPath() -> String {
        oauthCaptureUrl.path
    }

    func readOAuthCaptureTail(maxLines: Int = 120) -> String {
        guard maxLines > 0 else { return "" }
        do {
            let content = try String(contentsOf: oauthCaptureUrl, encoding: .utf8)
            let lines = content.split(whereSeparator: \.isNewline).map(String.init)
            if lines.isEmpty { return "" }
            return lines.suffix(maxLines).joined(separator: "\n")
        } catch {
            return ""
        }
    }

    private func buildUserPermissions(userId: String) -> [String] {
        [
            "read(\"user:\(userId)\")",
            "update(\"user:\(userId)\")",
            "delete(\"user:\(userId)\")"
        ]
    }

    private func oauthCallbackUrl() -> String {
        let base = "appwrite-callback-\(config.projectId)"
        // Use a non-empty host to avoid scheme normalization edge cases.
        return "\(base)://oauth"
    }

    private func clearEmailOtpState() {
        emailOtpPendingEmail = nil
        emailOtpPendingUserId = nil
        emailOtpPendingName = nil
        emailOtpInFlight = false
    }

    private func clearMfaState(reason: String) {
        mfaChallengeId = nil
        mfaInFlight = false
        mfaPendingSessionHeader = nil
        appendOAuthCapture("mfa clear reason=\(reason)")
    }

    private struct EmailTokenStartResult {
        let userId: String
        let tokenId: String
    }

    private func createEmailTokenViaUrlSession(email: String) async throws -> EmailTokenStartResult {
        guard let url = URL(string: client.endPoint + "/account/tokens/email") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        // Appwrite accepts an arbitrary userId here; for existing users it will return
        // the correct `userId` in the response.
        let payload: [String: Any] = [
            "userId": ID.unique(),
            "email": email,
            // Ask Appwrite to send the short OTP phrase in email (passwordless code entry).
            "phrase": true
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "email-otp-token")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "email-otp-token")

        if (200..<300).contains(response.statusCode) {
            let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let userId = (dict["userId"] as? String) ?? (dict["$id"] as? String) ?? (dict["id"] as? String) ?? ""
            let tokenId = (dict["$id"] as? String) ?? (dict["id"] as? String) ?? ""
            guard !userId.isEmpty else {
                throw AppwriteApiError(message: "email token response missing userId", code: response.statusCode, type: nil)
            }
            return EmailTokenStartResult(userId: userId, tokenId: tokenId)
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func updateAccountNameViaUrlSession(name: String) async throws {
        guard let url = URL(string: client.endPoint + "/account/name") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let payload: [String: Any] = ["name": name]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "account-name")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }
        processAppwriteAuthHeaders(from: response, for: url, reason: "account-name")
        if (200..<300).contains(response.statusCode) { return }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    func startEmailOtpLogin(email: String, nameForNewUser: String? = nil) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else {
            lastError = "Email을 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        clearEmailOtpState()
        clearAppwriteAuthState(reason: "email-otp-start")
        hasAttemptedLogin = true
        emailOtpInFlight = true
        defer { emailOtpInFlight = false }

        do {
            let result = try await createEmailTokenViaUrlSession(email: trimmedEmail)
            emailOtpPendingEmail = trimmedEmail
            emailOtpPendingUserId = result.userId
            emailOtpPendingName = nameForNewUser?.trimmingCharacters(in: .whitespacesAndNewlines)
            authMessage = "이메일로 인증 코드를 보냈습니다. 코드를 입력해 주세요."
            appendOAuthCapture("email-otp token ok userIdLen=\(result.userId.count) tokenIdSuffix=\(suffix6(result.tokenId))")
        } catch {
            let message = "OTP 요청 실패: \(describeError(error))"
            lastError = message
            appendOAuthCapture("email-otp token failed error=\(message)")
        }
    }

    func verifyEmailOtpLogin(otp: String) async {
        let trimmedOtp = otp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let userId = emailOtpPendingUserId, !userId.isEmpty else {
            lastError = "먼저 이메일로 코드를 요청해 주세요."
            return
        }
        guard !trimmedOtp.isEmpty else {
            lastError = "인증 코드를 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        emailOtpInFlight = true
        defer { emailOtpInFlight = false }

        do {
            appendOAuthCapture("email-otp session-create start userIdLen=\(userId.count) otpLength=\(trimmedOtp.count)")
            let outcome = try await createSessionFromToken(userId: userId, secret: trimmedOtp)
            switch outcome {
            case .success(let session):
                appendOAuthCapture("email-otp session-create ok sessionIdSuffix=\(suffix6(session.id)) sessionIdLength=\(session.id.count)")
                // Prefer cookie auth for subsequent requests.
                _ = client.setSession("")
                appendOAuthCapture("email-otp auth-mode=cookie")
                await loadCurrentUser(reportError: true)

                // If login succeeded, apply a name for newly created users (optional).
                if currentUser != nil {
                    let pendingName = (emailOtpPendingName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !pendingName.isEmpty {
                        do {
                            try await updateAccountNameViaUrlSession(name: pendingName)
                            appendOAuthCapture("email-otp account-name ok len=\(pendingName.count)")
                            await loadCurrentUser(reportError: false)
                        } catch {
                            appendOAuthCapture("email-otp account-name failed error=\(describeError(error))")
                        }
                    }
                    clearEmailOtpState()
                }
            case .mfaRequired(let error):
                appendOAuthCapture("email-otp session-create mfa-required error=\(describeError(error))")
                handleMfaNotSupported(error, context: "email-otp session-create", reportError: true)
            }
        } catch {
            let message = "OTP 로그인 실패: \(describeError(error))"
            lastError = message
            appendOAuthCapture("email-otp session-create failed error=\(message)")
        }
    }

    func resetLocalAuth() {
        lastError = nil
        authMessage = nil
        clearEmailOtpState()
        clearMfaState(reason: "reset-local-auth")
        clearAppwriteAuthState(reason: "reset-local-auth")
        currentUser = nil
    }

    private func recoveryCallbackUrl() -> String {
        let base = "appwrite-callback-\(config.projectId)"
        return "\(base)://recovery"
    }

    private func billingDocumentId(userId: String) -> String {
        let raw = "billing_\(userId)"
        if raw.count <= 36 { return raw }
        return String(raw.prefix(36))
    }

    private func stringValue(_ value: AnyCodable?) -> String {
        guard let value else { return "" }
        switch value.value {
        case let str as String:
            return str
        case let num as NSNumber:
            return num.stringValue
        default:
            return ""
        }
    }

    private func documentId(_ value: Any?) -> String {
        if let str = value as? String { return str }
        return ""
    }

    private func mapProject(from doc: Document<[String: AnyCodable]>) -> ProjectItem {
        let data = doc.data
        return ProjectItem(
            id: doc.id,
            name: stringValue(data["name"]),
            userId: stringValue(data["userId"])
        )
    }

    private func mapFile(from doc: Document<[String: AnyCodable]>) -> FileItem {
        let data = doc.data
        return FileItem(
            id: doc.id,
            projectId: stringValue(data["projectId"]),
            name: stringValue(data["name"]),
            content: stringValue(data["content"]),
            userId: stringValue(data["userId"])
        )
    }

    private func mapUsageEvent(from doc: Document<[String: AnyCodable]>) -> UsageEvent {
        let data = doc.data
        return UsageEvent(
            id: doc.id,
            userId: stringValue(data["userId"]),
            projectId: stringValue(data["projectId"]),
            type: stringValue(data["type"]),
            action: stringValue(data["action"]),
            meta: stringValue(data["meta"]),
            timestamp: stringValue(data["timestamp"])
        )
    }

    private func mapBillingStatus(from doc: Document<[String: AnyCodable]>) -> BillingStatus {
        let data = doc.data
        return BillingStatus(
            userId: stringValue(data["userId"]),
            plan: stringValue(data["plan"]),
            status: stringValue(data["status"]),
            provider: stringValue(data["provider"]),
            price: stringValue(data["price"]),
            currency: stringValue(data["currency"]),
            paymentId: stringValue(data["paymentId"]),
            updatedAt: stringValue(data["updatedAt"])
        )
    }

    func bootstrap() async {
        lastError = nil
        await loadCurrentUser(reportError: false)
        if currentUser != nil {
            await refreshProjects()
            await refreshBillingStatus()
            await refreshUsageEvents()
        }
    }

    func loadCurrentUser(reportError: Bool = true) async {
        do {
            // Prefer URLSession + cookie auth to avoid Appwrite Apple SDK cookie/session header quirks.
            let dict = try await getAccountViaUrlSession()
            guard let user = mapUser(from: dict) else {
                throw AppwriteApiError(message: "account.get returned no user id", code: nil, type: nil)
            }
            currentUser = user
            lastError = nil
            authMessage = nil
            appendOAuthCapture("account.get ok userId=\(user.id)")
        } catch {
            currentUser = nil
            if isMfaRequiredError(error) {
                handleMfaNotSupported(error, context: "account.get", reportError: reportError)
                return
            }
            if reportError {
                let message = "OAuth session not found: \(describeError(error))"
                lastError = message
                log("[AppwriteSDK] \(message)")
                appendOAuthCapture("account.get failed error=\(message)")
            } else {
                lastError = nil
                log("[AppwriteSDK] OAuth session not found (suppressed): \(describeError(error))")
                appendOAuthCapture("account.get suppressed error=\(describeError(error))")
            }
        }
    }

    /// Performs a ping request to the Appwrite API and returns the response as a `Log`.
    /// - Returns: A `Log` object representing the ping request's result.
    func ping() async -> Log {
        do {
            let response = try await client.ping()
            return Log(
                date: getCurrentDate(),
                status: "200",
                method: "GET",
                path: "/ping",
                response: response
            )
        } catch {
            return Log(
                date: getCurrentDate(),
                status: "Error",
                method: "GET",
                path: "/ping",
                response: "Request failed: \(error.localizedDescription)"
            )
        }
    }

    /// Starts an OAuth session with GitHub and returns the result as a `Log`.
    func loginWithGithub() async -> Log {
        lastError = nil
        authMessage = nil
        clearAppwriteAuthState(reason: "oauth-start")
        isLoading = true
        oauthInFlight = true
        hasAttemptedLogin = true
        defer { isLoading = false }
        do {
            let callback = oauthCallbackUrl()
            // Prefer the OAuth2 *token* flow for desktop apps.
            // Appwrite will append `userId` and `secret` to the callback URL,
            // and we can convert it into a session via `account.createSession(userId:secret:)`.
            //
            // This avoids relying on Appwrite's `domain/key/secret` cookie handoff, which may be absent
            // depending on provider/project configuration and browser behavior.
            if let oauthUrl = buildOAuthTokenUrl(provider: "github", callback: callback) {
                log("[AppwriteSDK] OAuth start url=\(oauthUrl.absoluteString)")
                appendOAuthCapture("oauth-start url=\(oauthUrl.absoluteString)")
            } else {
                log("[AppwriteSDK] OAuth start url=invalid")
                appendOAuthCapture("oauth-start url=invalid")
            }
            #if os(macOS)
            guard let oauthUrl = buildOAuthTokenUrl(provider: "github", callback: callback) else {
                let message = "OAuth URL could not be built"
                lastError = message
                oauthInFlight = false
                log("[AppwriteSDK] \(message)")
                return Log(
                    date: getCurrentDate(),
                    status: "Error",
                    method: "OAUTH",
                    path: "/account/tokens/oauth2/github",
                    response: message
                )
            }
            log("[AppwriteSDK] OAuth open via NSWorkspace")
            let opened = NSWorkspace.shared.open(oauthUrl)
            if !opened {
                let message = "OAuth URL open failed: \(oauthUrl.absoluteString)"
                lastError = message
                oauthInFlight = false
                log("[AppwriteSDK] \(message)")
                return Log(
                    date: getCurrentDate(),
                    status: "Error",
                    method: "OAUTH",
                    path: "/account/tokens/oauth2/github",
                    response: message
                )
            }
            return Log(
                date: getCurrentDate(),
                status: "OPENED",
                method: "OAUTH",
                path: "/account/tokens/oauth2/github",
                response: "OAuth URL opened in browser"
            )
            #else
            _ = try await account.createOAuth2Session(
                provider: .github,
                success: callback,
                failure: callback
            )
            return Log(
                date: getCurrentDate(),
                status: "STARTED",
                method: "OAUTH",
                path: "/account/sessions/oauth2/github",
                response: "OAuth started"
            )
            #endif
        } catch {
            let message = "OAuth failed: \(error.localizedDescription)"
            lastError = message
            oauthInFlight = false
            log("[AppwriteSDK] \(message)")
            return Log(
                date: getCurrentDate(),
                status: "Error",
                method: "OAUTH",
                path: "/account/tokens/oauth2/github",
                response: message
            )
        }
    }

    private enum EmailSessionCreateOutcome {
        case success(AppwriteModels.Session)
        case mfaRequired(AppwriteApiError)
    }

    func loginWithEmail(email: String, password: String) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !trimmedPassword.isEmpty else {
            lastError = "Email과 Password를 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        clearAppwriteAuthState(reason: "email-login-start")
        hasAttemptedLogin = true
        isLoading = true
        defer { isLoading = false }

        do {
            // Use URLSession for email session creation so we can persist cookies even when Appwrite
            // replies with 401 MFA-required. The Appwrite Apple SDK may not store cookies for non-2xx,
            // which makes MFA challenge calls run as `guests`.
            let outcome = try await createEmailPasswordSessionViaUrlSession(email: trimmedEmail, password: trimmedPassword)
            switch outcome {
            case .success(let session):
                appendOAuthCapture("email-session ok sessionIdSuffix=\(suffix6(session.id)) sessionIdLength=\(session.id.count)")
                _ = client.setSession("")
                appendOAuthCapture("email-session auth-mode=cookie")
                await loadCurrentUser(reportError: true)
            case .mfaRequired(let error):
                appendOAuthCapture("email-session mfa-required error=\(describeError(error))")
                handleMfaNotSupported(error, context: "email-session session-create", reportError: true)
            }
        } catch {
            let message = "Login failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("email-login failed error=\(message)")
        }
    }

    func signUpWithEmail(name: String, email: String, password: String) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedName.isEmpty else {
            lastError = "Name을 입력해 주세요."
            return
        }
        guard !trimmedEmail.isEmpty, !trimmedPassword.isEmpty else {
            lastError = "Email과 Password를 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        clearAppwriteAuthState(reason: "email-signup-start")
        hasAttemptedLogin = true
        isLoading = true
        defer { isLoading = false }

        do {
            _ = try await account.create(
                userId: ID.unique(),
                email: trimmedEmail,
                password: trimmedPassword,
                name: trimmedName
            )

            // Auto sign-in after account creation.
            _ = try await account.createEmailPasswordSession(
                email: trimmedEmail,
                password: trimmedPassword
            )

            await loadCurrentUser(reportError: true)
        } catch {
            let message = "Sign up failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("email-signup failed error=\(message)")
        }
    }

    func handleIncomingUrl(url: URL) async {
        // Route deep links by host so recovery links (userId/secret) don't get treated as OAuth callbacks.
        let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host ?? ""
        if host == "recovery" {
            handlePasswordRecoveryCallback(url: url)
            return
        }
        await handleOAuthCallback(url: url)
    }

    func handleOAuthCallback(url: URL) async {
        let result = logOAuthCallback(url: url)
        defer { oauthInFlight = false }
        let safeUrl = redactOAuthUrlString(url.absoluteString)
        if let userId = result.params["userId"], let secret = result.params["secret"] {
            pendingOAuthToken = (userId: userId, secret: secret)
            await completeOAuthTokenLogin(userId: userId, secret: secret)
            return
        }
        if result.hasSessionKeys {
            await loadCurrentUser()
            if currentUser == nil {
                lastError = "OAuth callback received but session not found: \(safeUrl)"
            }
            return
        }
        if let errorMessage = result.errorMessage, oauthInFlight {
            lastError = errorMessage
        } else if oauthInFlight {
            lastError = "OAuth callback missing session keys: \(safeUrl)"
        } else if !result.queryKeys.isEmpty {
            lastError = "OAuth callback missing session keys: \(safeUrl)"
        }
    }

    func requestPasswordReset(email: String) async {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty else {
            lastError = "Email을 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        recoveryInFlight = true
        defer { recoveryInFlight = false }

        // Reset any previous in-app recovery state so the UI doesn't show stale userId/secret.
        recoveryUserId = nil
        recoverySecret = nil

        do {
            guard let url = URL(string: client.endPoint + "/account/recovery") else {
                throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
            }

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            applyClientHeaders(to: &request, includeSessionHeader: false)
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            let payload: [String: Any] = [
                "email": trimmedEmail,
                "url": recoveryCallbackUrl()
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            logRequestAuthMeta(request, reason: "recovery-create")

            let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
            guard let response = rawResponse as? HTTPURLResponse else {
                throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
            }

            if (200..<300).contains(response.statusCode) {
                authMessage = "비밀번호 재설정 이메일을 보냈습니다. 메일의 링크를 눌러 앱으로 돌아오면 계속 진행됩니다."
                appendOAuthCapture("recovery create ok status=\(response.statusCode) bytes=\(data.count)")
                return
            }

            let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            let type = dict["type"] as? String
            let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
            throw AppwriteApiError(message: message, code: code, type: type)
        } catch {
            let message = "Password reset failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("recovery create failed error=\(message)")
        }
    }

    private func handlePasswordRecoveryCallback(url: URL) {
        let result = logOAuthCallback(url: url)
        if let userId = result.params["userId"], let secret = result.params["secret"] {
            recoveryUserId = userId
            recoverySecret = secret
            lastError = nil
            authMessage = "새 비밀번호를 입력해 주세요."
            appendOAuthCapture("recovery callback ok userIdLen=\(userId.count) secretLen=\(secret.count)")
            return
        }

        let message = result.errorMessage ?? "Recovery callback missing userId/secret"
        lastError = message
        appendOAuthCapture("recovery callback failed error=\(message)")
    }

    func submitPasswordReset(password: String, passwordAgain: String) async {
        guard let userId = recoveryUserId, let secret = recoverySecret else {
            lastError = "비밀번호 재설정 링크가 아직 확인되지 않았습니다. 이메일 링크를 먼저 눌러 주세요."
            return
        }

        let trimmedPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAgain = passwordAgain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPassword.isEmpty else {
            lastError = "새 비밀번호를 입력해 주세요."
            return
        }
        guard trimmedPassword == trimmedAgain else {
            lastError = "비밀번호 확인이 일치하지 않습니다."
            return
        }

        lastError = nil
        authMessage = nil
        recoveryInFlight = true
        defer { recoveryInFlight = false }

        do {
            guard let url = URL(string: client.endPoint + "/account/recovery") else {
                throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
            }

            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            applyClientHeaders(to: &request, includeSessionHeader: false)
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            let payload: [String: Any] = [
                "userId": userId,
                "secret": secret,
                "password": trimmedPassword,
                "passwordAgain": trimmedAgain
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            logRequestAuthMeta(request, reason: "recovery-update")

            let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
            guard let response = rawResponse as? HTTPURLResponse else {
                throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
            }

            if (200..<300).contains(response.statusCode) {
                // Recovery completed; clear state and ask the user to sign in.
                recoveryUserId = nil
                recoverySecret = nil
                authMessage = "비밀번호를 변경했습니다. 이제 이메일로 로그인해 주세요."
                appendOAuthCapture("recovery update ok status=\(response.statusCode) bytes=\(data.count)")
                return
            }

            let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            let type = dict["type"] as? String
            let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
            throw AppwriteApiError(message: message, code: code, type: type)
        } catch {
            let message = "Password update failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("recovery update failed error=\(message)")
        }
    }

    private func completeOAuthTokenLogin(userId: String, secret: String) async {
        lastError = nil
        authMessage = nil
        do {
            appendOAuthCapture("oauth-token session-create start")
            let outcome = try await createSessionFromToken(userId: userId, secret: secret)
            switch outcome {
            case .success(let session):
                appendOAuthCapture("oauth-token session-create ok sessionIdSuffix=\(suffix6(session.id)) sessionIdLength=\(session.id.count)")
                // Prefer cookie-based auth. Setting `X-Appwrite-Session` can conflict with cookies and
                // keep sessions stuck in `user_more_factors_required` even after OTP.
                _ = client.setSession("")
                appendOAuthCapture("oauth-token auth-mode=cookie")

                do {
                    appendOAuthCapture("oauth-token account.get start")
                    let dict = try await getAccountViaUrlSession(includeSessionIdHint: false)
                    guard let user = mapUser(from: dict) else {
                        throw AppwriteApiError(message: "account.get returned no user id", code: nil, type: nil)
                    }
                    currentUser = user
                    lastError = nil
                    authMessage = nil
                    pendingOAuthToken = nil
                    appendOAuthCapture("oauth-token account.get ok userId=\(user.id)")
                } catch {
                    currentUser = nil
                    if isMfaRequiredError(error) {
                        handleMfaNotSupported(error, context: "oauth-token account.get", reportError: true)
                        return
                    }
                    let message = "OAuth account.get failed: \(describeError(error))"
                    appendOAuthCapture("oauth-token account.get failed error=\(message)")
                    lastError = message
                }
            case .mfaRequired(let error):
                appendOAuthCapture("oauth-token session-create mfa-required error=\(describeError(error))")
                handleMfaNotSupported(error, context: "oauth-token session-create", reportError: true)
            }
        } catch {
            let message = "OAuth session create failed: \(describeError(error))"
            appendOAuthCapture("oauth-token session-create failed error=\(message)")
            lastError = message
        }
    }

    private func buildOAuthUrl(provider: String, callback: String) -> URL? {
        let endpoint = client.endPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else { return nil }
        var components = URLComponents(string: endpoint + "/account/sessions/oauth2/" + provider)
        components?.queryItems = [
            URLQueryItem(name: "success", value: callback),
            URLQueryItem(name: "failure", value: callback),
            URLQueryItem(name: "project", value: config.projectId)
        ]
        return components?.url
    }

    private func buildOAuthTokenUrl(provider: String, callback: String) -> URL? {
        let endpoint = client.endPoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else { return nil }
        var components = URLComponents(string: endpoint + "/account/tokens/oauth2/" + provider)
        components?.queryItems = [
            URLQueryItem(name: "success", value: callback),
            URLQueryItem(name: "failure", value: callback),
            URLQueryItem(name: "project", value: config.projectId)
        ]
        return components?.url
    }

    func logout() async {
        do {
            _ = try await account.deleteSession(sessionId: "current")
        } catch {
            lastError = error.localizedDescription
        }
        // Also clear any session header and stored cookies to avoid stale MFA-pending sessions.
        clearAppwriteAuthState(reason: "logout")
        clearMfaState(reason: "logout")
        currentUser = nil
        projects = []
        files = []
        selectedProject = nil
        selectedFile = nil
        usageEvents = []
        billingStatus = nil
    }

    private enum TokenSessionCreateOutcome {
        case success(AppwriteModels.Session)
        case mfaRequired(AppwriteApiError)
    }

    private struct AppwriteApiError: Error {
        let message: String
        let code: Int?
        let type: String?
    }

    private func suffix6(_ value: String) -> String {
        if value.count <= 6 { return value }
        return String(value.suffix(6))
    }

    private func looksLikeAppwriteId(_ value: String) -> Bool {
        // Appwrite IDs (projectId/sessionId/userId) are commonly 20 chars of [A-Za-z0-9].
        // Keep it strict to avoid treating cookie payloads or secrets as IDs.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 20 else { return false }
        return trimmed.allSatisfy { $0.isLetter || $0.isNumber }
    }

    private func isSessionHeader(_ key: String) -> Bool {
        key.caseInsensitiveCompare("X-Appwrite-Session") == .orderedSame
    }

    private func currentSessionHeaderValue() -> String? {
        for (key, value) in client.headers where isSessionHeader(key) && !value.isEmpty {
            return value
        }
        return nil
    }

    // Use a dedicated URLSession with cookie handling disabled.
    // We manually persist cookies into UserDefaults (same mechanism Appwrite's Apple SDK uses) and
    // explicitly attach them as a `Cookie` header. Mixing that with URLSession's own cookie jar
    // can lead to inconsistent auth state (stale MFA-pending sessions, duplicate cookies, etc.).
    private lazy var appwriteUrlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private func applyClientHeaders(to request: inout URLRequest, includeSessionHeader: Bool) {
        for (key, value) in client.headers where !value.isEmpty {
            if !includeSessionHeader, isSessionHeader(key) { continue }
            request.setValue(value, forHTTPHeaderField: key)
        }
    }

    private func appwriteEndpointHost() -> String? {
        guard let url = URL(string: client.endPoint) else { return nil }
        return url.host
    }

    private func clearAppwriteAuthState(reason: String) {
        // Clear header-based session.
        _ = client.setSession("")
        activeSessionCookieName = "a_session_\(config.projectId)"
        mfaPendingSessionHeader = nil
        mfaChallengeId = nil
        mfaInFlight = false
        // Clear cookie-based session (Appwrite SDK stores cookies in UserDefaults keyed by host).
        if let host = appwriteEndpointHost() {
            UserDefaults.standard.removeObject(forKey: host)
            appendOAuthCapture("auth-reset reason=\(reason) host=\(host)")
        } else {
            appendOAuthCapture("auth-reset reason=\(reason) host=unknown")
        }
        // Also clear any URLSession-managed cookies that could leak into token/session requests.
        if let host = appwriteEndpointHost(), let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where cookie.domain.contains(host) {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        pendingOAuthToken = nil
        clearEmailOtpState()
    }

    private func storeCookies(from response: HTTPURLResponse, for url: URL, reason: String) {
        guard let host = url.host else { return }
        // URLSession can collapse multiple `Set-Cookie` headers into a single comma-separated value.
        // Prefer Foundation's cookie parser first; if it yields nothing, fall back to a lightweight
        // splitter that is "Expires=" aware.
        let headerFields = response.allHeaderFields.reduce(into: [String: String]()) { acc, item in
            acc[String(describing: item.key)] = String(describing: item.value)
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: url)
        if !cookies.isEmpty {
            let cookieHeaders = cookies.map { "\($0.name)=\($0.value)" }
            mergeCookiePairs(host: host, newPairs: cookieHeaders, reason: "\(reason)-set-cookie")
        }

        // Fallback: attempt to parse the raw Set-Cookie header value (if present).
        if let rawSetCookie = response.value(forHTTPHeaderField: "Set-Cookie"), !rawSetCookie.isEmpty {
            let pairs = parseSetCookieHeaderPairs(rawSetCookie)
            if !pairs.isEmpty {
                mergeCookiePairs(host: host, newPairs: pairs, reason: "\(reason)-set-cookie-raw")
                appendOAuthCapture("cookies set-cookie raw parsed reason=\(reason) host=\(host) rawLen=\(rawSetCookie.count) pairs=\(pairs.count)")
            } else {
                appendOAuthCapture("cookies set-cookie raw parse-empty reason=\(reason) host=\(host) rawLen=\(rawSetCookie.count)")
            }
        }
    }

    private func cookieHeader(for host: String, forceSessionCookieName: String? = nil) -> String? {
        guard let raw = UserDefaults.standard.stringArray(forKey: host), !raw.isEmpty else { return nil }
        // Only include valid `name=value` pairs. We intentionally ignore any legacy/invalid formats
        // (e.g., JSON blobs) because they can corrupt the Cookie header and keep auth stuck in
        // `user_more_factors_required`.
        let pairs = raw.flatMap(expandCookieCandidates)
        guard !pairs.isEmpty else { return nil }

        let primaryName = "a_session_\(config.projectId)"
        let legacyName = "a_session_\(config.projectId)_legacy"

        func nameOf(_ pair: String) -> String {
            if let eq = pair.firstIndex(of: "=") { return String(pair[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines) }
            return pair
        }

        // Deduplicate by cookie name first.
        var byName: [String: String] = [:]
        for pair in pairs {
            byName[nameOf(pair)] = pair
        }

        // For auth-critical endpoints, prefer sending only one session cookie (primary or legacy).
        // In MFA flows Appwrite can rotate only one of them; sending both can keep the server on
        // the stale MFA-pending session.
        var preferred = activeSessionCookieName.isEmpty ? primaryName : activeSessionCookieName
        if let forced = forceSessionCookieName, forced == primaryName || forced == legacyName {
            preferred = forced
        }
        let selectedSessionName: String?
        if preferred == legacyName {
            selectedSessionName = byName[legacyName] != nil ? legacyName : (byName[primaryName] != nil ? primaryName : nil)
        } else {
            selectedSessionName = byName[primaryName] != nil ? primaryName : (byName[legacyName] != nil ? legacyName : nil)
        }
        let selectedSessionPair = selectedSessionName.flatMap { byName[$0] }

        byName.removeValue(forKey: primaryName)
        byName.removeValue(forKey: legacyName)
        if let selectedSessionName, let selectedSessionPair {
            byName[selectedSessionName] = selectedSessionPair
        }

        let ordered = byName.keys.sorted().compactMap { byName[$0] }
        guard !ordered.isEmpty else { return nil }
        return ordered.joined(separator: "; ")
    }

    private func getAccountViaUrlSession(forceSessionCookieName: String, reason: String) async throws -> [String: Any] {
        guard let url = URL(string: client.endPoint + "/account") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host, forceSessionCookieName: forceSessionCookieName) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        logRequestAuthMeta(request, reason: reason)

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: reason)

        if (200..<300).contains(response.statusCode) {
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return obj
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func activeSessionCookieValue(reason: String) -> String? {
        guard let host = appwriteEndpointHost() else { return nil }
        let raw = UserDefaults.standard.stringArray(forKey: host) ?? []
        let pairs = raw.flatMap(expandCookieCandidates)
        guard !pairs.isEmpty else { return nil }

        let primaryName = "a_session_\(config.projectId)"
        let legacyName = "a_session_\(config.projectId)_legacy"

        func valueForCookie(named name: String) -> String? {
            guard let pair = pairs.first(where: { $0.hasPrefix(name + "=") }) else { return nil }
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count != 2 { return nil }
            return String(parts[1])
        }

        let preferred = activeSessionCookieName.isEmpty ? primaryName : activeSessionCookieName
        let selectedValue: String?
        if preferred == legacyName {
            selectedValue = valueForCookie(named: legacyName) ?? valueForCookie(named: primaryName)
        } else {
            selectedValue = valueForCookie(named: primaryName) ?? valueForCookie(named: legacyName)
        }

        if selectedValue == nil {
            appendOAuthCapture("auth-hdr reason=\(reason) active-session-cookie status=missing preferred=\(preferred)")
        } else {
            appendOAuthCapture("auth-hdr reason=\(reason) active-session-cookie status=ok preferred=\(preferred) len=\(selectedValue?.count ?? 0)")
        }
        return selectedValue
    }

    private func normalizeCookiePairCandidate(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Guard against accidentally persisting JSON blobs into the cookie list.
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return nil }

        let pair: String
        if let semi = trimmed.firstIndex(of: ";") {
            pair = String(trimmed[..<semi])
        } else {
            pair = trimmed
        }
        guard let eq = pair.firstIndex(of: "="), eq > pair.startIndex else { return nil }

        // Normalize whitespace around cookie name/value so name matching is reliable.
        // If we keep hidden spaces, we can accidentally send both `a_session_<id>` and
        // `a_session_<id>_legacy`, which breaks MFA completion.
        let name = String(pair[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(pair[pair.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return "\(name)=\(value)"
    }

    private func expandCookieCandidates(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Appwrite (and/or SDKs) can sometimes persist fallback cookies as JSON.
        // Handle both array-of-strings and object map forms.
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else {
                return []
            }
            if let array = json as? [String] {
                return array.compactMap(normalizeCookiePairCandidate)
            }
            if let dict = json as? [String: Any] {
                return dict.compactMap { key, value -> String? in
                    guard let str = value as? String, !str.isEmpty else { return nil }
                    return normalizeCookiePairCandidate("\(key)=\(str)")
                }
            }
            if let str = json as? String {
                return expandCookieCandidates(str)
            }
            return []
        }

        if let pair = normalizeCookiePairCandidate(trimmed) {
            return [pair]
        }
        return []
    }

    private func parseSetCookieHeaderPairs(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var segments: [String] = []
        var current = ""
        var inExpires = false

        var i = trimmed.startIndex
        while i < trimmed.endIndex {
            let ch = trimmed[i]

            if !inExpires {
                // Cheap case-insensitive "expires=" detection at current index.
                let remaining = trimmed[i...]
                if remaining.count >= 8 {
                    let prefix = remaining.prefix(8).lowercased()
                    if prefix == "expires=" {
                        inExpires = true
                    }
                }
            }

            if ch == ";" && inExpires {
                inExpires = false
            }

            if ch == "," && !inExpires {
                let seg = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !seg.isEmpty { segments.append(seg) }
                current = ""
                i = trimmed.index(after: i)
                continue
            }

            current.append(ch)
            i = trimmed.index(after: i)
        }

        let seg = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !seg.isEmpty { segments.append(seg) }

        return segments.compactMap { segment in
            let t = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            if let semi = t.firstIndex(of: ";") { return String(t[..<semi]) }
            return t
        }
    }

    private func parseFallbackCookiePairs(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Appwrite may send fallback cookies as JSON. Support both:
        // 1) JSON array of Set-Cookie strings
        // 2) JSON object mapping cookieName -> cookieValue
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let array = json as? [String] {
                return array.compactMap(normalizeCookiePairCandidate)
            }
            if let dict = json as? [String: Any] {
                return dict.compactMap { key, value -> String? in
                    guard let str = value as? String, !str.isEmpty else { return nil }
                    return normalizeCookiePairCandidate("\(key)=\(str)")
                }
            }
            if let str = json as? String {
                // Sometimes double-encoded JSON gets through; parse again.
                return parseFallbackCookiePairs(str)
            }
        }

        // Fallback: split by newlines. Avoid comma-splitting because Expires can contain commas.
        return trimmed
            .split(whereSeparator: \.isNewline)
            .compactMap { part in normalizeCookiePairCandidate(String(part)) }
    }

    private func decodeAppwriteSessionCookiePayload(from value: String) -> [String: Any]? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let decoded = Data(base64Encoded: trimmed) else { return nil }
        guard let obj = (try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any] else { return nil }

        // Appwrite session cookie payloads include at least an id + secret.
        let id = (obj["id"] as? String) ?? (obj["$id"] as? String) ?? ""
        let secret = (obj["secret"] as? String) ?? ""
        guard !id.isEmpty, !secret.isEmpty else { return nil }
        return obj
    }

    private func looksLikeAppwriteSessionCookieValue(_ value: String) -> Bool {
        decodeAppwriteSessionCookiePayload(from: value) != nil
    }

    private func mergeCookiePairs(host: String, newPairs: [String], reason: String) {
        let existingRaw = UserDefaults.standard.stringArray(forKey: host) ?? []
        let existing = existingRaw.flatMap(expandCookieCandidates)
        let incoming = newPairs.flatMap(expandCookieCandidates)
        guard !incoming.isEmpty else { return }
        var byName: [String: String] = [:]
        var existingByName: [String: String] = [:]

        func nameOf(_ pair: String) -> String {
            if let eq = pair.firstIndex(of: "=") { return String(pair[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines) }
            return pair
        }

        for pair in existing {
            let name = nameOf(pair)
            byName[name] = pair
            existingByName[name] = pair
        }
        for pair in incoming {
            byName[nameOf(pair)] = pair
        }

        // Update which session cookie we should send. Prefer whichever cookie changed in the most
        // recent response, to keep MFA verification and /account reads on the same auth context.
        let primaryName = "a_session_\(config.projectId)"
        let legacyName = "a_session_\(config.projectId)_legacy"
        let prevPrimary = existingByName[primaryName]
        let prevLegacy = existingByName[legacyName]
        let nextPrimary = byName[primaryName]
        let nextLegacy = byName[legacyName]
        let primaryChanged = nextPrimary != nil && nextPrimary != prevPrimary
        let legacyChanged = nextLegacy != nil && nextLegacy != prevLegacy
        if primaryChanged && !legacyChanged {
            activeSessionCookieName = primaryName
            appendOAuthCapture("cookies session-choice reason=\(reason) active=\(primaryName) changed=primary")
        } else if legacyChanged && !primaryChanged {
            activeSessionCookieName = legacyName
            appendOAuthCapture("cookies session-choice reason=\(reason) active=\(legacyName) changed=legacy")
        } else if primaryChanged && legacyChanged {
            // Both changed; prefer primary.
            activeSessionCookieName = primaryName
            appendOAuthCapture("cookies session-choice reason=\(reason) active=\(primaryName) changed=both")
        } else if activeSessionCookieName.isEmpty {
            activeSessionCookieName = primaryName
            appendOAuthCapture("cookies session-choice reason=\(reason) active=\(primaryName) changed=none")
        }

        let merged = byName.keys.sorted().compactMap { byName[$0] }
        UserDefaults.standard.set(merged, forKey: host)
        appendOAuthCapture("cookies merge reason=\(reason) host=\(host) added=\(incoming.count) total=\(merged.count)")
    }

    private func processAppwriteAuthHeaders(from response: HTTPURLResponse, for url: URL, reason: String) {
        // Record presence of key auth headers without leaking values.
        let setCookieLen = response.value(forHTTPHeaderField: "Set-Cookie")?.count ?? 0
        let fallbackLen = response.value(forHTTPHeaderField: "X-Fallback-Cookies")?.count ?? 0
        let sessionLen = response.value(forHTTPHeaderField: "X-Appwrite-Session")?.count ?? 0
        appendOAuthCapture("auth-hdr-meta reason=\(reason) status=\(response.statusCode) setCookieLen=\(setCookieLen) fallbackLen=\(fallbackLen) sessionLen=\(sessionLen)")

        storeCookies(from: response, for: url, reason: reason)

        if let rawSession = response.value(forHTTPHeaderField: "X-Appwrite-Session"), !rawSession.isEmpty {
            let session = rawSession.trimmingCharacters(in: .whitespacesAndNewlines)
            // Do not adopt it globally. It can override cookie auth and keep the client stuck in
            // MFA-required state. Instead, keep it as a temporary override for MFA endpoints.
            appendOAuthCapture("auth-hdr reason=\(reason) x-appwrite-session suffix=\(suffix6(session)) len=\(session.count)")
            if shouldStoreMfaScopedSession(for: reason) {
                // Only keep real Appwrite IDs (20 char alnum). Other shapes (cookie payloads, secrets)
                // will break MFA because they get reused as `X-Appwrite-Session` later.
                if looksLikeAppwriteId(session) {
                    mfaPendingSessionHeader = session
                    appendOAuthCapture("auth-hdr reason=\(reason) x-appwrite-session storedForMfa=true")
                } else {
                    appendOAuthCapture("auth-hdr reason=\(reason) x-appwrite-session storedForMfa=false reason=non-id")
                }
            }
        }

        if let fallback = response.value(forHTTPHeaderField: "X-Fallback-Cookies"), !fallback.isEmpty, let host = url.host {
            let pairs = parseFallbackCookiePairs(fallback)
            // Do not log values; only counts.
            appendOAuthCapture("auth-hdr reason=\(reason) x-fallback-cookies len=\(fallback.count) pairs=\(pairs.count)")
            mergeCookiePairs(host: host, newPairs: pairs, reason: reason)
        }

        normalizeAppwriteCookies(reason: reason)
    }

    private func shouldStoreMfaScopedSession(for reason: String) -> Bool {
        // These flows can legitimately require MFA but still rely on cookies/session headers
        // returned in non-2xx responses. Keep session scoping tight to MFA-related endpoints.
        if reason.hasPrefix("mfa-") { return true }
        if reason.hasPrefix("oauth-token-session") { return true }
        if reason.hasPrefix("email-session") { return true }
        return false
    }

    private func logRequestAuthMeta(_ request: URLRequest, reason: String) {
        let cookieLen = request.value(forHTTPHeaderField: "Cookie")?.count ?? 0
        let sessionLen = request.value(forHTTPHeaderField: "X-Appwrite-Session")?.count ?? 0
        let cookieNames: [String] = (request.value(forHTTPHeaderField: "Cookie") ?? "")
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap { segment -> String? in
                guard let eq = segment.firstIndex(of: "="), eq > segment.startIndex else { return nil }
                return String(segment[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .sorted()
        let namesJoined = cookieNames.joined(separator: ",")
        appendOAuthCapture("req-auth-meta reason=\(reason) cookieLen=\(cookieLen) cookieNames=[\(namesJoined)] sessionLen=\(sessionLen)")
    }

    private func normalizeStoredCookies(for host: String, reason: String) {
        guard let raw = UserDefaults.standard.stringArray(forKey: host), !raw.isEmpty else { return }
        // Normalize any legacy formats (Set-Cookie strings, JSON blobs) into strict `name=value` pairs.
        let expanded = raw.flatMap(expandCookieCandidates)
        guard !expanded.isEmpty else { return }
        var byName: [String: String] = [:]
        func nameOf(_ pair: String) -> String {
            if let eq = pair.firstIndex(of: "=") { return String(pair[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines) }
            return pair
        }
        for pair in expanded {
            byName[nameOf(pair)] = pair
        }
        let normalized = byName.keys.sorted().compactMap { byName[$0] }
        if normalized != raw {
            UserDefaults.standard.set(normalized, forKey: host)
            appendOAuthCapture("cookies normalize reason=\(reason) host=\(host) beforeCount=\(raw.count) afterCount=\(normalized.count)")
        }
    }

    private func normalizeAppwriteCookies(reason: String) {
        guard let host = appwriteEndpointHost() else { return }
        normalizeStoredCookies(for: host, reason: reason)
    }

    private func sessionSecretFromSessionCookie(reason: String) -> String? {
        guard let host = appwriteEndpointHost() else { return nil }
        let raw = UserDefaults.standard.stringArray(forKey: host) ?? []
        let pairs = raw.flatMap(expandCookieCandidates)

        let primaryName = "a_session_\(config.projectId)"
        let legacyName = "a_session_\(config.projectId)_legacy"

        func valueForCookie(named name: String) -> String? {
            guard let pair = pairs.first(where: { $0.hasPrefix(name + "=") }) else { return nil }
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count != 2 { return nil }
            return String(parts[1])
        }

        let preferred = activeSessionCookieName.isEmpty ? primaryName : activeSessionCookieName
        let nameOrder: [String] = preferred == legacyName ? [legacyName, primaryName] : [primaryName, legacyName]

        for name in nameOrder {
            guard let cookieValue = valueForCookie(named: name), !cookieValue.isEmpty else { continue }
            guard let decoded = Data(base64Encoded: cookieValue) else {
                appendOAuthCapture("auth-hdr reason=\(reason) cookie-inner-secret status=decode-failed name=\(name)")
                continue
            }
            guard
                let obj = (try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any],
                let secret = obj["secret"] as? String,
                !secret.isEmpty
            else {
                appendOAuthCapture("auth-hdr reason=\(reason) cookie-inner-secret status=parse-failed name=\(name)")
                continue
            }

            appendOAuthCapture("auth-hdr reason=\(reason) cookie-inner-secret status=ok name=\(name) len=\(secret.count)")
            return secret
        }

        appendOAuthCapture("auth-hdr reason=\(reason) cookie-inner-secret status=missing")
        return nil
    }

    private func sessionIdFromSessionCookie(reason: String) -> String? {
        guard let host = appwriteEndpointHost() else { return nil }
        let raw = UserDefaults.standard.stringArray(forKey: host) ?? []
        let pairs = raw.flatMap(expandCookieCandidates)

        let primaryName = "a_session_\(config.projectId)"
        let legacyName = "a_session_\(config.projectId)_legacy"

        func valueForCookie(named name: String) -> String? {
            guard let pair = pairs.first(where: { $0.hasPrefix(name + "=") }) else { return nil }
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count != 2 { return nil }
            return String(parts[1])
        }

        let preferred = activeSessionCookieName.isEmpty ? primaryName : activeSessionCookieName
        let nameOrder: [String] = preferred == legacyName ? [legacyName, primaryName] : [primaryName, legacyName]

        for name in nameOrder {
            guard let cookieValue = valueForCookie(named: name), !cookieValue.isEmpty else { continue }
            guard let decoded = Data(base64Encoded: cookieValue) else {
                appendOAuthCapture("auth-hdr reason=\(reason) cookie-session-id status=decode-failed name=\(name)")
                continue
            }
            guard let obj = (try? JSONSerialization.jsonObject(with: decoded)) as? [String: Any] else {
                appendOAuthCapture("auth-hdr reason=\(reason) cookie-session-id status=parse-failed name=\(name)")
                continue
            }
            let id = (obj["id"] as? String) ?? (obj["$id"] as? String) ?? ""
            guard !id.isEmpty else {
                appendOAuthCapture("auth-hdr reason=\(reason) cookie-session-id status=empty name=\(name)")
                continue
            }

            appendOAuthCapture("auth-hdr reason=\(reason) cookie-session-id status=ok name=\(name) len=\(id.count)")
            return id
        }

        appendOAuthCapture("auth-hdr reason=\(reason) cookie-session-id status=missing")
        return nil
    }

    private func mfaSessionIdForHeader(reason: String) -> String? {
        // MFA endpoints may require the session *id* in X-Appwrite-Session even if a Cookie is present.
        // Prefer the session id we captured at session creation time, otherwise fall back to cookie payload decode.
        let candidate = (mfaPendingSessionHeader ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if looksLikeAppwriteId(candidate) {
            appendOAuthCapture("mfa session-id-hint source=pending len=\(candidate.count)")
            return candidate
        }
        if let fromCookie = sessionIdFromSessionCookie(reason: "mfa-session-id-hint"), looksLikeAppwriteId(fromCookie) {
            appendOAuthCapture("mfa session-id-hint source=cookie len=\(fromCookie.count)")
            return fromCookie
        }
        appendOAuthCapture("mfa session-id-hint source=none")
        return nil
    }

    private func summarizeAny(_ value: Any) -> String {
        if let dict = value as? [String: Any] {
            let keys = dict.keys.sorted()
            return "dict keys=\(keys)"
        }
        if let array = value as? [Any] {
            return "array count=\(array.count)"
        }
        return "type=\(type(of: value))"
    }

    private func ensureMfaPendingSessionHeader(reason: String) {
        // Intentionally no-op.
        //
        // We use Cookie-based auth for MFA flows to keep the login session consistent:
        // factors -> challenge -> verify -> /account must all operate on the same session cookie.
        //
        // Deriving `X-Appwrite-Session` values from cookies (id or base64 payload) creates
        // mismatches where OTP verifies but `/account` still reports `user_more_factors_required`.
        _ = reason
    }

    /// Create a session from (userId, secret) and persist cookies even when Appwrite returns an error status.
    /// Appwrite SDK v7 stores cookies only for 2xx/3xx responses; MFA-required uses 401 but still needs cookies.
    private func createSessionFromToken(userId: String, secret: String) async throws -> TokenSessionCreateOutcome {
        guard let url = URL(string: client.endPoint + "/account/sessions/token") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        // Mirror the Appwrite SDK headers (project, response format, SDK tags) but do not send
        // `X-Appwrite-Session`. Desktop apps should prefer cookie-based auth.
        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let payload: [String: Any] = [
            "userId": userId,
            "secret": secret
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "oauth-token-session")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "oauth-token-session")

        if (200..<300).contains(response.statusCode) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let session = AppwriteModels.Session.from(map: obj)
            // For MFA flows, Appwrite expects the *session id* in `X-Appwrite-Session`,
            // not the base64 cookie payload. Keep it available for MFA endpoints.
            let sessionId = session.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sessionId.isEmpty {
                mfaPendingSessionHeader = sessionId
                appendOAuthCapture("oauth-token mfa-session-hdr=session-id len=\(sessionId.count)")
            }
            return .success(session)
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        let error = AppwriteApiError(message: message, code: code, type: type)
        if error.type == "user_more_factors_required" {
            return .mfaRequired(error)
        }
        throw error
    }

    /// Create an email/password session and persist cookies even when Appwrite returns an error status.
    /// MFA-required uses 401 but still needs cookies/session header for subsequent MFA challenge calls.
    private func createEmailPasswordSessionViaUrlSession(email: String, password: String) async throws -> EmailSessionCreateOutcome {
        guard let url = URL(string: client.endPoint + "/account/sessions/email") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        let payload: [String: Any] = [
            "email": email,
            "password": password
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "email-session")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "email-session")

        if (200..<300).contains(response.statusCode) {
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let session = AppwriteModels.Session.from(map: obj)
            let sessionId = session.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sessionId.isEmpty {
                mfaPendingSessionHeader = sessionId
                appendOAuthCapture("email-session mfa-session-hdr=session-id len=\(sessionId.count)")
            }
            return .success(session)
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        let error = AppwriteApiError(message: message, code: code, type: type)
        if error.type == "user_more_factors_required" {
            return .mfaRequired(error)
        }
        throw error
    }

    private func getCurrentSessionViaUrlSession(includeSessionIdHint: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: client.endPoint + "/account/sessions/current") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        // Prefer cookie auth. Also attach a session id hint when available (some Appwrite setups
        // require `X-Appwrite-Session` even when cookies exist, especially around MFA flows).
        applyClientHeaders(to: &request, includeSessionHeader: false)
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if includeSessionIdHint, let sessionId = mfaSessionIdForHeader(reason: "session-current"), !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "X-Appwrite-Session")
        }
        logRequestAuthMeta(request, reason: "session-current")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "session-current")

        if (200..<300).contains(response.statusCode) {
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return obj
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func getAccountViaUrlSession(includeSessionIdHint: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: client.endPoint + "/account") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        // Prefer cookie auth. Also attach a session id hint when available (some Appwrite setups
        // require `X-Appwrite-Session` even when cookies exist, especially around MFA flows).
        applyClientHeaders(to: &request, includeSessionHeader: false)
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if includeSessionIdHint, let sessionId = mfaSessionIdForHeader(reason: "account-get"), !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "X-Appwrite-Session")
        }
        logRequestAuthMeta(request, reason: "account-get")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "account-get")

        if (200..<300).contains(response.statusCode) {
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return obj
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func getAccountViaUrlSession(sessionHeaderOverride: String) async throws -> [String: Any] {
        guard let url = URL(string: client.endPoint + "/account") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue(sessionHeaderOverride, forHTTPHeaderField: "X-Appwrite-Session")
        logRequestAuthMeta(request, reason: "account-get-session-hdr")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "account-get-session-hdr")

        if (200..<300).contains(response.statusCode) {
            let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return obj
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func mapUser(from dict: [String: Any]) -> AppwriteUser? {
        let id = (dict["$id"] as? String) ?? (dict["id"] as? String) ?? ""
        guard !id.isEmpty else { return nil }
        let email = dict["email"] as? String ?? ""
        let name = dict["name"] as? String ?? ""
        return AppwriteUser(id: id, email: email, name: name)
    }

    // MARK: - MFA

    private func beginMfaFlow() async {
        if mfaInFlight { return }
        if mfaChallengeId != nil { return }

        mfaInFlight = true
        defer { mfaInFlight = false }

        do {
            let factors = try await listMfaFactorsViaUrlSession()
            let selected: AppwriteEnums.AuthenticationFactor = {
                if factors.contains("email") { return .email }
                if factors.contains("totp") { return .totp }
                if factors.contains("phone") { return .phone }
                // Fallback: email is the most common for Appwrite Cloud.
                return .email
            }()

            appendOAuthCapture("mfa factors=\(factors) selected=\(selected.rawValue)")

            let challengeId = try await createMfaChallengeViaUrlSession(factor: selected)
            mfaChallengeId = challengeId
            authMessage = "MFA가 필요합니다. 이메일로 전송된 코드를 입력해 주세요."
            lastError = nil
            appendOAuthCapture("mfa challenge created challengeIdSuffix=\(suffix6(challengeId))")
        } catch {
            let message = "MFA challenge failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("mfa challenge failed error=\(message)")
        }
    }

    func resendMfaCode() async {
        mfaChallengeId = nil
        await beginMfaFlow()
    }

    func submitMfaOtp(otp: String) async {
        let trimmed = otp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let challengeId = mfaChallengeId, !challengeId.isEmpty else {
            lastError = "먼저 MFA 코드를 요청해 주세요."
            return
        }
        guard !trimmed.isEmpty else {
            lastError = "MFA 코드를 입력해 주세요."
            return
        }

        lastError = nil
        authMessage = nil
        mfaInFlight = true
        defer { mfaInFlight = false }

        do {
            appendOAuthCapture("mfa update start challengeId=\(suffix6(challengeId)) otpLength=\(trimmed.count)")
            _ = try await updateMfaChallengeViaUrlSession(challengeId: challengeId, otp: trimmed)
            appendOAuthCapture("mfa update ok")

            // Verify we can now read /account. If still MFA-required, try forcing session cookie choice.
            do {
                let dict = try await getAccountViaUrlSession(includeSessionIdHint: false)
                if let user = mapUser(from: dict) {
                    currentUser = user
                    pendingOAuthToken = nil
                    clearEmailOtpState()
                    clearMfaState(reason: "mfa-verified")
                    appendOAuthCapture("mfa account.get ok userId=\(user.id)")
                    return
                }
            } catch {
                if !isMfaRequiredError(error) {
                    let message = "MFA 후 로그인 확인 실패: \(describeError(error))"
                    lastError = message
                    appendOAuthCapture("mfa account.get failed error=\(message)")
                    return
                }
                appendOAuthCapture("mfa account.get still mfa-required error=\(describeError(error))")
            }

            let primaryName = "a_session_\(config.projectId)"
            let legacyName = "a_session_\(config.projectId)_legacy"
            for candidate in [primaryName, legacyName] {
                do {
                    appendOAuthCapture("mfa post-update account-get via force-cookie candidate=\(candidate)")
                    let dict = try await getAccountViaUrlSession(forceSessionCookieName: candidate, reason: "mfa-account-force")
                    if let user = mapUser(from: dict) {
                        activeSessionCookieName = candidate
                        appendOAuthCapture("mfa cookie-choice fixed active=\(candidate)")
                        currentUser = user
                        pendingOAuthToken = nil
                        clearEmailOtpState()
                        clearMfaState(reason: "mfa-verified-force-cookie")
                        appendOAuthCapture("mfa account.get ok userId=\(user.id)")
                        return
                    }
                } catch {
                    appendOAuthCapture("mfa post-update account-get force-cookie failed candidate=\(candidate) error=\(describeError(error))")
                }
            }

            // If cookie auth is still MFA-required, try header-based session auth candidates.
            // Some Appwrite configurations require `X-Appwrite-Session` after MFA verify even
            // when cookies exist. We only adopt a candidate if it successfully unlocks /account.
            // IMPORTANT: `X-Appwrite-Session` expects the Appwrite "session id" (20-char alnum in most cases).
            // Do NOT send cookie payloads/secrets (hundreds of chars) as `X-Appwrite-Session`; it breaks MFA.
            let headerCandidates: [(label: String, value: String?)] = [
                ("x-appwrite-session", mfaPendingSessionHeader),
                ("cookie-session-id", sessionIdFromSessionCookie(reason: "mfa-post-update"))
            ]
            for (label, rawValue) in headerCandidates {
                let value = (rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { continue }
                guard looksLikeAppwriteId(value) else {
                    appendOAuthCapture("mfa post-update skip session-header label=\(label) reason=non-id len=\(value.count)")
                    continue
                }
                do {
                    appendOAuthCapture("mfa post-update account-get via session-header label=\(label) len=\(value.count)")
                    let dict = try await getAccountViaUrlSession(sessionHeaderOverride: value)
                    if let user = mapUser(from: dict) {
                        // If header auth works, set it globally so Appwrite SDK database/functions calls succeed.
                        _ = client.setSession(value)
                        appendOAuthCapture("mfa session-header adopted label=\(label) len=\(value.count)")
                        currentUser = user
                        pendingOAuthToken = nil
                        clearEmailOtpState()
                        clearMfaState(reason: "mfa-verified-session-header")
                        appendOAuthCapture("mfa account.get ok userId=\(user.id)")
                        return
                    }
                } catch {
                    appendOAuthCapture("mfa post-update account-get via session-header failed label=\(label) error=\(describeError(error))")
                }
            }

            lastError = "MFA 인증을 완료했지만 세션이 갱신되지 않았습니다. 다시 로그인하거나 MFA 설정을 확인해 주세요."
        } catch {
            let message = "MFA verify failed: \(describeError(error))"
            lastError = message
            appendOAuthCapture("mfa update failed error=\(message)")
        }
    }

    private func updateMfaChallengeViaUrlSession(challengeId: String, otp: String) async throws -> Any {
        // Appwrite API path is singular: `/account/mfa/challenge` (not `/challenges`).
        // Using the wrong path can "succeed" in unexpected ways but won't unlock the session.
        guard let url = URL(string: client.endPoint + "/account/mfa/challenge") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        // MFA endpoints MUST run against the same auth context as `/account`.
        // For this desktop app, we use Cookie auth end-to-end (avoid mixing Cookie + X-Appwrite-Session).
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        // Some Appwrite Cloud configurations require session id hint for MFA endpoints.
        // Keep it scoped to MFA requests (we do NOT set it globally on the Client here).
        if let sessionId = mfaSessionIdForHeader(reason: "mfa-update"), !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "X-Appwrite-Session")
        }

        let payload: [String: Any] = [
            "challengeId": challengeId,
            "otp": otp
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "mfa-update")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "mfa-update")

        if (200..<300).contains(response.statusCode) {
            appendOAuthCapture("mfa update http ok status=\(response.statusCode) bytes=\(data.count)")
            if data.isEmpty { return true }
            let obj = (try? JSONSerialization.jsonObject(with: data)) ?? [:]
            if let dict = obj as? [String: Any] {
                appendOAuthCapture("mfa update body \(summarizeAny(dict))")

                // After MFA verification, Appwrite returns a new Session.
                // We must adopt its id for `X-Appwrite-Session`, otherwise `/account` will remain MFA-required.
                let sessionId =
                    (dict["$id"] as? String) ??
                    (dict["id"] as? String) ??
                    ""
                let trimmedId = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
                if looksLikeAppwriteId(trimmedId) {
                    mfaPendingSessionHeader = trimmedId
                    _ = client.setSession(trimmedId)
                    appendOAuthCapture("mfa update adopted session-id len=\(trimmedId.count)")
                } else if !trimmedId.isEmpty {
                    appendOAuthCapture("mfa update session-id ignored reason=non-id len=\(trimmedId.count)")
                }
            }
            return obj
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        appendOAuthCapture("mfa update http fail status=\(response.statusCode) bytes=\(data.count) \(summarizeAny(dict))")
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func listMfaFactorsViaUrlSession() async throws -> [String] {
        guard let url = URL(string: client.endPoint + "/account/mfa/factors") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let sessionId = mfaSessionIdForHeader(reason: "mfa-factors"), !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "X-Appwrite-Session")
        }
        logRequestAuthMeta(request, reason: "mfa-factors")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "mfa-factors")

        if (200..<300).contains(response.statusCode) {
            let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            var enabled: [String] = []
            for (key, value) in dict {
                if let bool = value as? Bool, bool {
                    enabled.append(key)
                    continue
                }
                if let num = value as? NSNumber, num.boolValue {
                    enabled.append(key)
                    continue
                }
                if let str = value as? String, str == "true" {
                    enabled.append(key)
                }
            }
            return enabled.sorted()
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    private func createMfaChallengeViaUrlSession(factor: AppwriteEnums.AuthenticationFactor) async throws -> String {
        // Appwrite API path is singular: `/account/mfa/challenge` (not `/challenges`).
        guard let url = URL(string: client.endPoint + "/account/mfa/challenge") else {
            throw AppwriteApiError(message: "Invalid Appwrite endpoint URL", code: nil, type: nil)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"

        applyClientHeaders(to: &request, includeSessionHeader: false)
        request.setValue("application/json", forHTTPHeaderField: "content-type")

        if let host = appwriteEndpointHost(), let cookie = cookieHeader(for: host) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let sessionId = mfaSessionIdForHeader(reason: "mfa-challenge"), !sessionId.isEmpty {
            request.setValue(sessionId, forHTTPHeaderField: "X-Appwrite-Session")
        }

        let payload: [String: Any] = [
            "factor": factor.rawValue
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        logRequestAuthMeta(request, reason: "mfa-challenge")

        let (data, rawResponse) = try await appwriteUrlSession.data(for: request)
        guard let response = rawResponse as? HTTPURLResponse else {
            throw AppwriteApiError(message: "Invalid HTTP response", code: nil, type: nil)
        }

        processAppwriteAuthHeaders(from: response, for: url, reason: "mfa-challenge")

        if (200..<300).contains(response.statusCode) {
            let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let challengeId = (dict["$id"] as? String) ?? (dict["id"] as? String) ?? (dict["challengeId"] as? String) ?? ""
            if challengeId.isEmpty {
                throw AppwriteApiError(message: "MFA challenge response missing id", code: response.statusCode, type: nil)
            }
            return challengeId
        }

        let dict = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let message = dict["message"] as? String ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
        let type = dict["type"] as? String
        let code = (dict["code"] as? NSNumber)?.intValue ?? response.statusCode
        throw AppwriteApiError(message: message, code: code, type: type)
    }

    func refreshProjects() async {
        guard let user = currentUser else { return }
        do {
            isLoading = true
            let list = try await databases.listDocuments(
                databaseId: config.databaseId,
                collectionId: config.projectsCollectionId,
                queries: []
            )
            let mapped = list.documents.map(mapProject).filter { $0.userId == user.id }
            projects = mapped.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if let selected = selectedProject, !projects.contains(selected) {
                selectedProject = nil
                files = []
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        isLoading = false
    }

    func createProject(name: String) async {
        guard let user = currentUser else { return }
        let payload: [String: Any] = [
            "name": name,
            "description": "",
            "userId": user.id
        ]
        do {
            isLoading = true
            let doc = try await databases.createDocument(
                databaseId: config.databaseId,
                collectionId: config.projectsCollectionId,
                documentId: ID.unique(),
                data: payload,
                permissions: buildUserPermissions(userId: user.id)
            )
            let project = mapProject(from: doc)
            projects.insert(project, at: 0)
            selectedProject = project
            await refreshFiles(for: project)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        isLoading = false
    }

    func refreshFiles(for project: ProjectItem? = nil) async {
        guard let project = project ?? selectedProject else { return }
        do {
            isLoading = true
            let list = try await databases.listDocuments(
                databaseId: config.databaseId,
                collectionId: config.filesCollectionId,
                queries: []
            )
            let mapped = list.documents.map(mapFile).filter { $0.projectId == project.id }
            files = mapped.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            if let selected = selectedFile, !files.contains(selected) {
                selectedFile = nil
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        isLoading = false
    }

    func refreshUsageEvents(limit: Int = 25) async {
        guard let user = currentUser else { return }
        do {
            isLoading = true
            let list = try await databases.listDocuments(
                databaseId: config.databaseId,
                collectionId: config.usageEventsCollectionId,
                queries: []
            )
            let mapped = list.documents.map(mapUsageEvent).filter { $0.userId == user.id }
            let ordered = mapped.sorted { $0.timestamp > $1.timestamp }
            usageEvents = Array(ordered.prefix(limit))
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        isLoading = false
    }

    func refreshBillingStatus() async {
        guard let user = currentUser else { return }
        do {
            isLoading = true
            let doc = try await databases.getDocument(
                databaseId: config.databaseId,
                collectionId: config.billingStatusCollectionId,
                documentId: billingDocumentId(userId: user.id)
            )
            billingStatus = mapBillingStatus(from: doc)
            lastError = nil
        } catch {
            billingStatus = nil
        }
        isLoading = false
    }

    func createOrUpdateFile(name: String, content: String) async {
        guard let user = currentUser, let project = selectedProject else { return }
        let payload: [String: Any] = [
            "projectId": project.id,
            "name": name,
            "type": "text",
            "content": content,
            "userId": user.id
        ]
        do {
            isLoading = true
            if let selected = selectedFile {
                let doc = try await databases.updateDocument(
                    databaseId: config.databaseId,
                    collectionId: config.filesCollectionId,
                    documentId: selected.id,
                    data: payload
                )
                let updated = mapFile(from: doc)
                selectedFile = updated
            } else {
                let doc = try await databases.createDocument(
                    databaseId: config.databaseId,
                    collectionId: config.filesCollectionId,
                    documentId: ID.unique(),
                    data: payload,
                    permissions: buildUserPermissions(userId: user.id)
                )
                let created = mapFile(from: doc)
                selectedFile = created
            }
            await refreshFiles()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        isLoading = false
    }

    func requestPayapp(goodname: String, price: String, recvphone: String, plan: String) async -> [String: Any] {
        guard let user = currentUser else { return [:] }
        let payload: [String: Any] = [
            "action": "request",
            "goodname": goodname,
            "price": price,
            "recvphone": recvphone,
            "plan": plan,
            "currency": "KRW",
            "userId": user.id
        ]
        do {
            let jsonData = try JSONSerialization.data(withJSONObject: payload)
            let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"
            let exec = try await functions.createExecution(
                functionId: config.payappFunctionId,
                body: jsonString,
                async: false
            )
            if let response = exec.responseBody.data(using: .utf8),
               let json = try JSONSerialization.jsonObject(with: response) as? [String: Any] {
                await refreshBillingStatus()
                return json
            }
        } catch {
            lastError = error.localizedDescription
        }
        return [:]
    }
    
    /// Returns the current date formatted as "MMMM dd, HH:mm".
    /// - Returns: A string representing the current date.
    private func getCurrentDate() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM dd, HH:mm"
        return formatter.string(from: Date())
    }

    private func logRuntimeConfig() {
        let endpoint = client.endPoint
        log("[AppwriteSDK] endpoint=\(endpoint)")
        log("[AppwriteSDK] projectId=\(config.projectId)")
        log("[AppwriteSDK] projectName=\(config.projectName)")
        log("[AppwriteSDK] databaseId=\(config.databaseId)")
    }

    private func logOAuthCallback(url: URL) -> (queryKeys: [String], hasSessionKeys: Bool, errorMessage: String?, params: [String: String]) {
        let rawUrl = url.absoluteString
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            log("[AppwriteSDK] oauth-callback invalid-url")
            appendOAuthCapture("oauth-callback invalid-url raw=\(rawUrl)")
            return ([], false, "OAuth callback invalid URL", [:])
        }
        if (components.queryItems == nil || components.queryItems?.isEmpty == true),
           let fragment = components.fragment,
           fragment.contains("=") {
            components.query = fragment
            components.fragment = nil
        } else if (components.queryItems == nil || components.queryItems?.isEmpty == true) {
            if let queryIndex = rawUrl.firstIndex(of: "?") {
                let query = String(rawUrl[rawUrl.index(after: queryIndex)...])
                components.query = query
            } else if let hashIndex = rawUrl.firstIndex(of: "#") {
                let fragment = String(rawUrl[rawUrl.index(after: hashIndex)...])
                if fragment.contains("=") {
                    components.query = fragment
                }
            }
        }
        let normalizedUrl = components.url?.absoluteString ?? rawUrl
        let items = components.queryItems ?? []
        let params = items.reduce(into: [String: String]()) { acc, item in
            if let value = item.value {
                acc[item.name] = value
            }
        }
        let keys = params.keys.sorted()
        let lengths = params.reduce(into: [String: Int]()) { acc, item in
            acc[item.key] = item.value.count
        }
        let hasSessionKeys = keys.contains("domain") && keys.contains("key") && keys.contains("secret")
        let errorMessage = params["error"] ?? params["message"]
        if let errorMessage {
            log("[AppwriteSDK] oauth-callback error=\(errorMessage)")
            appendOAuthCapture("oauth-callback error=\(errorMessage)")
        }
        // Redact sensitive values (secret/key) before printing or persisting to disk.
        let redactedRawUrl = redactOAuthUrlString(rawUrl)
        let redactedNormalizedUrl = redactOAuthUrlString(normalizedUrl)
        let redactedQuery = redactOAuthQueryString(components.query ?? "")

        log("[AppwriteSDK] oauth-callback raw=\(redactedRawUrl)")
        log("[AppwriteSDK] oauth-callback normalized=\(redactedNormalizedUrl)")
        log("[AppwriteSDK] oauth-callback keys=\(keys)")
        log("[AppwriteSDK] oauth-callback value-lengths=\(lengths)")
        log("[AppwriteSDK] oauth-callback host=\(components.host ?? "") path=\(components.path) query=\(redactedQuery) fragment=\(components.fragment ?? "")")
        appendOAuthCapture("oauth-callback raw=\(redactedRawUrl)")
        appendOAuthCapture("oauth-callback normalized=\(redactedNormalizedUrl)")
        appendOAuthCapture("oauth-callback keys=\(keys)")
        appendOAuthCapture("oauth-callback value-lengths=\(lengths)")
        appendOAuthCapture("oauth-callback host=\(components.host ?? "") path=\(components.path) query=\(redactedQuery) fragment=\(components.fragment ?? "")")
        return (keys, hasSessionKeys, errorMessage, params)
    }

    private func redactOAuthUrlString(_ url: String) -> String {
        // Best-effort redaction without relying on URLComponents parsing (custom schemes can be tricky).
        // Redact sensitive keys in both query and fragment.
        if let qIndex = url.firstIndex(of: "?") {
            let prefix = String(url[..<qIndex])
            let rest = String(url[url.index(after: qIndex)...])
            if let hashIndex = rest.firstIndex(of: "#") {
                let query = String(rest[..<hashIndex])
                let fragment = String(rest[rest.index(after: hashIndex)...])
                let redactedQuery = redactOAuthQueryString(query)
                let redactedFragment = fragment.contains("=") ? redactOAuthQueryString(fragment) : fragment
                return "\(prefix)?\(redactedQuery)#\(redactedFragment)"
            }
            let redactedQuery = redactOAuthQueryString(rest)
            return "\(prefix)?\(redactedQuery)"
        }
        if let hashIndex = url.firstIndex(of: "#") {
            let prefix = String(url[..<hashIndex])
            let fragment = String(url[url.index(after: hashIndex)...])
            if fragment.contains("=") {
                return "\(prefix)#\(redactOAuthQueryString(fragment))"
            }
        }
        return url
    }

    private func redactOAuthQueryString(_ query: String) -> String {
        // Keep structure, redact values for known sensitive keys.
        let parts = query.split(separator: "&").map { String($0) }
        let redacted = parts.map { part -> String in
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { return part }
            let k = kv[0]
            if k == "secret" || k == "key" {
                return "\(k)=<redacted>"
            }
            return part
        }
        return redacted.joined(separator: "&")
    }

    private func appendOAuthCapture(_ message: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = oauthCaptureUrl
        if let handle = try? FileHandle(forWritingTo: url) {
            try? handle.seekToEnd()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
        log("[AppwriteSDK] oauth-callback log=\(url.path)")
    }
    
}
