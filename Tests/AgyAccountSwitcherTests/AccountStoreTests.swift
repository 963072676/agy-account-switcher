import XCTest
@testable import AgyAccountSwitcher

final class AccountStoreTests: XCTestCase {
    func testMappingPersistsAndRejectsDuplicateEmailAndUnsafeProfile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("accounts.json")
        try await MainActor.run {
            let store = AccountStore(fileURL: file)
            let account = SavedAccount(name: "Work", email: "person@example.com", chromeProfileDirectory: "Profile 1")
            try store.save(account)
            XCTAssertEqual(AccountStore(fileURL: file).accounts, [account])

            XCTAssertThrowsError(try store.save(SavedAccount(name: "Duplicate", email: "PERSON@example.com", chromeProfileDirectory: "Default")))
            XCTAssertThrowsError(try store.save(SavedAccount(name: "Traversal", email: "other@example.com", chromeProfileDirectory: "../other")))
            XCTAssertEqual(store.accounts, [account])
            XCTAssertEqual(AccountStore(fileURL: file).accounts, [account])
        }
    }

    func testUnreadableMappingsAreNotOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("accounts.json")
        let original = Data("not-json".utf8)
        try original.write(to: file)
        try await MainActor.run {
            let store = AccountStore(fileURL: file)
            XCTAssertNotNil(store.loadError)
            XCTAssertThrowsError(try store.save(SavedAccount(name: "New", email: "a@example.com", chromeProfileDirectory: "Default")))
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
    }
}
