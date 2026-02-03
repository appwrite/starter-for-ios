import Appwrite
import Foundation

struct AppwriteConfig {
    let projectId: String
    let projectName: String
    let endpoint: String

    static func load() -> AppwriteConfig {
        guard let configPath = Bundle.main.path(forResource: "Config", ofType: "plist"),
              let config = NSDictionary(contentsOfFile: configPath) as? [String: Any],
              let projectId = config["APPWRITE_PROJECT_ID"] as? String,
              let projectName = config["APPWRITE_PROJECT_NAME"] as? String,
              let endpoint = config["APPWRITE_PUBLIC_ENDPOINT"] as? String else {
            fatalError("Missing or invalid Config.plist or required keys")
        }
        return AppwriteConfig(projectId: projectId, projectName: projectName, endpoint: endpoint)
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

/// A class that provides convenient access to Appwrite API methods for interacting with the project, account, and databases.
class AppwriteSDK: ObservableObject {
    
    private let client: Client = appwriteClient
    private let account: Account = appwriteAccount
    private let databases: Databases = appwriteDatabases
    
    private let config: AppwriteConfig = appwriteConfig
    
    /// Returns project-related information such as endpoint, project ID, name, and version.
    func getProjectInfo() -> (endpoint: String, projectId: String, projectName: String, version: String) {
        return (
            client.endPoint,
            config.projectId,
            config.projectName,
            client.headers["x-appwrite-response-format"] ?? "1.6.0"
        )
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
        do {
            _ = try await account.createOAuth2Session(provider: .github)
            return Log(
                date: getCurrentDate(),
                status: "200",
                method: "OAUTH",
                path: "/account/sessions/oauth2/github",
                response: "OAuth success"
            )
        } catch {
            return Log(
                date: getCurrentDate(),
                status: "Error",
                method: "OAUTH",
                path: "/account/sessions/oauth2/github",
                response: "OAuth failed: \(error.localizedDescription)"
            )
        }
    }
    
    /// Returns the current date formatted as "MMMM dd, HH:mm".
    /// - Returns: A string representing the current date.
    private func getCurrentDate() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM dd, HH:mm"
        return formatter.string(from: Date())
    }
    
}
