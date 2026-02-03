import Appwrite
import Foundation

extension Client {
    /// Performs a ping request to the Appwrite API and returns the response text.
    func ping() async throws -> String {
        let url = URL(string: endPoint + "/ping")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        headers.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "InvalidResponse", code: 0, userInfo: nil)
        }

        if (200..<400).contains(httpResponse.statusCode) {
            return String(data: data, encoding: .utf8) ?? "OK"
        }

        let responseString = String(data: data, encoding: .utf8) ?? ""
        throw NSError(
            domain: "PingFailed",
            code: httpResponse.statusCode,
            userInfo: [NSLocalizedDescriptionKey: responseString]
        )
    }
}
