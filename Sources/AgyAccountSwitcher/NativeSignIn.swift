import Foundation
import Security
import CryptoKit

/// The download confirmation uses a different URL from the account chooser.
/// URL shape alone never establishes continuity with the original OAuth request.
enum NativeSignIn {
    private static let desktopClientHash = "bf00c418024ba6bf606ccdc37120976e41bc429dd1d46ecf16a729aa532626ea"
    private static let desktopScopes: Set<String> = Set([
        "cloud-platform", "userinfo.email", "userinfo.profile", "cclog", "experimentsandconfigs", "aicode"
    ].map { "https://www.googleapis.com/auth/" + $0 })

    static func knownClient(_ id: String) -> Bool {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() == desktopClientHash
    }

    static func matchesRequest(scopes: Set<String>, destination: URLComponents, challenge: String?, method: String?) -> Bool {
        guard scopes == desktopScopes, destination.scheme == "http", destination.host == "localhost",
              let port = destination.port, (1...65535).contains(port), destination.path == "/auth/callback",
              destination.query == nil, destination.fragment == nil, method == "S256", let challenge,
              challenge.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil else { return false }
        return true
    }

    static func matchesURL(_ raw: String, clientID: String) -> Bool {
        guard GoogleOAuthBinding.isTrustedPage(raw), let parts = URLComponents(string: raw),
              parts.percentEncodedPath == "/signin/oauth/v3/firstparty/nativeapp", (parts.fragment ?? "").isEmpty,
              let items = parts.queryItems else { return false }
        let expected: Set<String> = ["client_id", "flowName", "authuser", "part", "as", "requestPath"]
        guard items.count == expected.count, Set(items.map(\.name)) == expected else { return false }
        let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        return fields["client_id"] == clientID && fields["flowName"] == "GeneralOAuthFlow"
            && fields["requestPath"] == "/signin/oauth/v3/consent"
            && !(fields["part"] ?? "").isEmpty && !(fields["as"] ?? "").isEmpty
            && UInt(fields["authuser"] ?? "") != nil
    }

    static func matchesContent(headings: [String], labels: [String], emails: Set<String>, target: String) -> Bool {
        let headingsAllowed: Set<String> = [
            "确定您是从 google 下载了此应用", "make sure you downloaded this app from google",
            "確認您是從 google 下載這個應用程式"
        ]
        let normalized = labels.map { $0.lowercased() }
        guard headings.count == 1, headingsAllowed.contains(headings[0].lowercased()),
              emails == [target.lowercased()], normalized.contains("google antigravity"),
              !GoogleChooserPolicy.requiresHumanVerification(labels) else { return false }
        let unexpected = ["allow", "允许", "允許", "同意", "agree", "permission", "access to", "访问权限", "存取權"]
        return !normalized.contains { label in unexpected.contains(where: label.contains) }
    }

    static func signedByGoogle(pid: pid_t, bundle: String) -> Bool {
        guard ["com.google.antigravity", "com.google.Chrome"].contains(bundle) else { return false }
        let attrs = [kSecGuestAttributePid as String: NSNumber(value: pid)] as CFDictionary
        let rule = "anchor apple generic and identifier \"\(bundle)\" and certificate leaf[subject.OU] = \"EQHXZ8M8AV\""
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
