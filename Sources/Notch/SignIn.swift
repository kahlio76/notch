import CryptoKit
import Foundation
import NotchCore
import Security

/// A sign-in kept in the Keychain.
struct Tokens: Codable {
    var access: String
    var refresh: String
    /// What the sign-in allows. Missing from ones saved before Notch kept track.
    var scope: String? = nil

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.kahlio76.notch." + service,
         kSecAttrAccount as String: "tokens"]
    }

    static func load(_ service: String) -> Tokens? {
        var result: CFTypeRef?
        let read = query(service).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Tokens.self, from: data)
    }

    static func save(_ tokens: Tokens?, _ service: String) {
        SecItemDelete(query(service) as CFDictionary)
        guard let tokens, let data = try? JSONEncoder().encode(tokens) else { return }
        SecItemAdd(query(service).merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil)
    }
}

/// The parts of OAuth with PKCE that Discord and Spotify share.
enum PKCE {
    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func post(_ url: String, _ fields: [String: String]) -> URLRequest {
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0, value: $1) }
        var request = URLRequest(url: URL(string: url)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return request
    }
}
