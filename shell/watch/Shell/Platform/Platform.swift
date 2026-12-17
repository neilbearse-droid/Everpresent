import Foundation
import Security
import ShellCore

/// Device token in the watch Keychain, this device only.
enum Keychain {
    private static let service = "shell.device-token"

    static func save(_ token: String) {
        delete()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(token.utf8),
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(query as CFDictionary)
    }
}

/// Non-secret settings.
enum Preferences {
    private static let d = UserDefaults.standard

    static var serviceURL: URL? {
        get { d.string(forKey: "serviceURL").flatMap(URL.init(string:)) }
        set { d.set(newValue?.absoluteString, forKey: "serviceURL") }
    }

    static var workspace: String? {
        get { d.string(forKey: "workspace") }
        set { d.set(newValue, forKey: "workspace") }
    }
}

/// HTTPS through URLSession with default trust evaluation. There is no
/// delegate that relaxes certificate checks, and none must be added.
final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    let baseURL: URL
    let session: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.waitsForConnectivity = false
        config.allowsExpensiveNetworkAccess = true
        self.session = URLSession(configuration: config)
    }

    func urlRequest(_ r: HTTPRequest) -> URLRequest {
        var comps = URLComponents(url: baseURL.appendingPathComponent(r.path), resolvingAgainstBaseURL: false)!
        if !r.query.isEmpty {
            comps.queryItems = r.query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = r.method
        for (k, v) in r.headers { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    func send(_ r: HTTPRequest) async throws -> HTTPResponse {
        var req = urlRequest(r)
        req.httpBody = r.body
        do {
            let (data, resp) = try await session.data(for: req)
            return HTTPResponse(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, body: data)
        } catch {
            throw TransportUnreachable()
        }
    }
}
