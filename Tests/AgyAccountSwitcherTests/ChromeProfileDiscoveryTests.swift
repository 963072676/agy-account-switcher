import Foundation
import XCTest
@testable import AgyAccountSwitcher

final class ChromeProfileDiscoveryTests: XCTestCase {
    private func data(_ cache: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": cache]])
    }

    func testReadsOnlyProfileCacheAndUsesDirectoryIdentity() throws {
        let input: [String: Any] = [
            "profile": ["info_cache": [
                "Default": ["name": "  Personal  ", "user_name": "  one@example.test  "],
                "Profile 1": ["name": "Work", "user_name": ""],
                "Profile 2": ["user_name": "two@example.test"]
            ]],
            "name": "Unrelated",
            "user_name": "unrelated@example.test"
        ]
        let profiles = try ChromeProfileDiscovery.parse(
            data: JSONSerialization.data(withJSONObject: input)
        )
        let byDirectory = Dictionary(uniqueKeysWithValues: profiles.map { ($0.directory, $0) })

        XCTAssertEqual(profiles.count, 3)
        XCTAssertEqual(byDirectory["Default"]?.id, "Default")
        XCTAssertEqual(byDirectory["Default"]?.displayName, "Personal")
        XCTAssertEqual(byDirectory["Default"]?.email, "one@example.test")
        XCTAssertNil(byDirectory["Profile 1"]?.email)
        XCTAssertEqual(byDirectory["Profile 2"]?.displayName, "Profile 2")
        XCTAssertEqual(byDirectory["Profile 2"]?.email, "two@example.test")
    }

    func testRepeatedNamesAndGeneratedLabelCollisionsRemainDistinct() throws {
        let profiles = try ChromeProfileDiscovery.parse(data: data([
            "Default": ["name": "Shared"],
            "Profile 1": ["name": "shared"],
            "Profile 2": ["name": "Shared (Default)"],
            "Profile 3": ["name": "Shared (Default) (Profile 2)"]
        ]))
        let byDirectory = Dictionary(uniqueKeysWithValues: profiles.map { ($0.directory, $0) })

        XCTAssertEqual(profiles.count, 4)
        XCTAssertEqual(Set(profiles.map(\.id)).count, 4)
        XCTAssertEqual(Set(profiles.map { $0.displayName.lowercased() }).count, 4)
        XCTAssertTrue(byDirectory["Default"]!.displayName.contains("Default"))
        XCTAssertTrue(byDirectory["Profile 1"]!.displayName.contains("Profile 1"))
    }

    func testRejectsUnsafeAndAmbiguousDirectories() throws {
        let unsafe = ["", ".", "..", "../Default", "/absolute", "a/b", "a\\b",
                      " name", "name ", "bad\u{0}name", "bad\nname"]
        var cache: [String: Any] = ["Good": ["name": "Good"]]
        for directory in unsafe {
            cache[directory] = ["name": "Unsafe"]
        }
        // These may alias the same directory on a case-insensitive volume.
        cache["Profile 4"] = ["name": "First"]
        cache["profile 4"] = ["name": "Second"]

        let profiles = try ChromeProfileDiscovery.parse(data: data(cache))
        XCTAssertEqual(profiles.map(\.directory), ["Good"])
    }

    func testExcludesGuestAndSystemWithoutExcludingTheirDisplayNames() throws {
        let profiles = try ChromeProfileDiscovery.parse(data: data([
            "Guest Profile": ["name": "Guest"],
            "gUeSt PrOfIlE": ["name": "Guest"],
            "System Profile": ["name": "System"],
            "Profile 1": ["name": "Guest", "is_guest": false],
            "Profile 2": ["name": "Excluded", "is_guest": true],
            "Profile 3": ["name": "Excluded", "is_system_profile": true],
            "Profile 4": ["name": "Excluded", "is_guest_profile": true],
            "Profile 5": ["name": "Excluded", "is_system": true],
            "Profile 6": ["name": "Unknown", "is_guest": "invalid"],
            "Profile 7": ["name": "Unknown", "is_guest": NSNull()]
        ]))

        XCTAssertEqual(profiles.map(\.directory), ["Profile 1"])
        XCTAssertEqual(profiles.first?.displayName, "Guest")
    }

    func testMalformedEntriesAreSkippedAndBadOptionalFieldsAreNotGuessed() throws {
        let profiles = try ChromeProfileDiscovery.parse(data: data([
            "Default": ["name": 42, "user_name": ["not", "a", "string"]],
            "Profile 1": "not an object",
            "Profile 2": NSNull(),
            "Profile 3": ["name": "  ", "user_name": "\n"],
            "Profile 4": ["name": "bad\nname", "user_name": "bad\u{0}email"]
        ]))
        let byDirectory = Dictionary(uniqueKeysWithValues: profiles.map { ($0.directory, $0) })

        XCTAssertEqual(profiles.count, 3)
        XCTAssertEqual(byDirectory["Default"]?.displayName, "Default")
        XCTAssertNil(byDirectory["Default"]?.email)
        XCTAssertEqual(byDirectory["Profile 3"]?.displayName, "Profile 3")
        XCTAssertNil(byDirectory["Profile 3"]?.email)
        XCTAssertEqual(byDirectory["Profile 4"]?.displayName, "Profile 4")
        XCTAssertNil(byDirectory["Profile 4"]?.email)
    }

    func testInvalidOrMissingCacheThrowsAndEmptyCacheIsValid() throws {
        let invalidDocuments = ["", "{", "null", "[]", "{}", "{\"profile\":{}}",
                                "{\"profile\":{\"info_cache\":[]}}"]
        for document in invalidDocuments {
            XCTAssertThrowsError(try ChromeProfileDiscovery.parse(data: Data(document.utf8)))
        }
        XCTAssertTrue(try ChromeProfileDiscovery.parse(data: data([:])).isEmpty)
    }

    func testFileErrorsAndInvalidFileArePropagated() throws {
        let nonexistent = URL(fileURLWithPath: "/__agy_missing_\(UUID().uuidString)__/Local State")
        XCTAssertThrowsError(try ChromeProfileDiscovery.loadLocalState(at: nonexistent))
        XCTAssertThrowsError(try ChromeProfileDiscovery.loadLocalState(at: URL(fileURLWithPath: "/dev/null")))
    }

    func testResultsAreDeterministicAndIdentityDoesNotDependOnName() throws {
        let original = try ChromeProfileDiscovery.parse(data: data([
            "Profile 1": ["name": "Zebra"],
            "Default": ["name": "Alpha"]
        ]))
        let repeated = try ChromeProfileDiscovery.parse(data: data([
            "Default": ["name": "Alpha"],
            "Profile 1": ["name": "Zebra"]
        ]))
        let renamed = try ChromeProfileDiscovery.parse(data: data([
            "Default": ["name": "Changed"]
        ]))

        XCTAssertEqual(original, repeated)
        XCTAssertEqual(original.first { $0.directory == "Default" }?.id, renamed.first?.id)
    }
}
