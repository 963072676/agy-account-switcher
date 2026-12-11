import Foundation
import Combine

struct SavedAccount: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var email: String
    var chromeProfileDirectory: String

    init(id: UUID = UUID(), name: String, email: String, chromeProfileDirectory: String) {
        self.id = id
        self.name = name
        self.email = email
        self.chromeProfileDirectory = chromeProfileDirectory
    }
}

enum AccountStoreError: LocalizedError {
    case invalidName
    case invalidEmail
    case invalidProfile
    case duplicateEmail
    case cannotReadExistingData

    var errorDescription: String? {
        switch self {
        case .invalidName: return "请输入账号名称。"
        case .invalidEmail: return "请输入有效的 Google 账号邮箱。"
        case .invalidProfile: return "请选择有效的 Chrome 个人资料。"
        case .duplicateEmail: return "这个邮箱已添加，请编辑已有账号。"
        case .cannotReadExistingData: return "无法读取已有账号列表，已暂停修改以保护原有数据。"
        }
    }
}

enum AccountValidation {
    static func validEmail(_ value: String) -> Bool {
        let emailPattern = #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+$"#
        return value.range(of: emailPattern, options: .regularExpression) != nil
    }
}

@MainActor
final class AccountStore: ObservableObject {
    @Published private(set) var accounts: [SavedAccount] = []
    @Published private(set) var loadError: String?
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        load()
    }

    static var defaultFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AgyAccountSwitcher", isDirectory: true)
            .appendingPathComponent("accounts.json", isDirectory: false)
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            accounts = try JSONDecoder().decode([SavedAccount].self, from: Data(contentsOf: fileURL))
        } catch {
            loadError = "无法读取保存的账号映射。为避免覆盖原数据，暂时不能编辑。"
        }
    }

    func save(_ account: SavedAccount) throws {
        guard loadError == nil else { throw AccountStoreError.cannotReadExistingData }
        let name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = account.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = account.chromeProfileDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AccountStoreError.invalidName }
        guard AccountValidation.validEmail(email) else {
            throw AccountStoreError.invalidEmail
        }
        guard Self.isSafeProfileDirectory(directory) else { throw AccountStoreError.invalidProfile }
        guard !accounts.contains(where: { $0.id != account.id && $0.email.caseInsensitiveCompare(email) == .orderedSame }) else {
            throw AccountStoreError.duplicateEmail
        }

        var updated = accounts
        let normalized = SavedAccount(id: account.id, name: name, email: email, chromeProfileDirectory: directory)
        if let index = updated.firstIndex(where: { $0.id == account.id }) {
            updated[index] = normalized
        } else {
            updated.append(normalized)
        }
        try persist(updated)
        accounts = updated
    }

    func remove(id: UUID) throws {
        guard loadError == nil else { throw AccountStoreError.cannotReadExistingData }
        let updated = accounts.filter { $0.id != id }
        try persist(updated)
        accounts = updated
    }

    static func isSafeProfileDirectory(_ value: String) -> Bool {
        ChromeLaunchPolicy.validProfile(value)
    }

    private func persist(_ accounts: [SavedAccount]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(accounts).write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
