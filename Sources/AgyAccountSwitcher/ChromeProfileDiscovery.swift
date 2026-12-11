import Foundation

struct ChromeProfile: Identifiable, Hashable {
    let directory: String
    let displayName: String
    let email: String?

    var id: String { directory }
}

enum ChromeProfileDiscovery {
    enum DiscoveryError: LocalizedError {
        case invalidLocalState

        var errorDescription: String? {
            "Chrome Local State does not contain a valid profile cache."
        }
    }

    /// Reads the default Chrome installation's Local State. File errors are
    /// propagated so an unavailable file is not mistaken for an empty cache.
    static func discover() throws -> [ChromeProfile] {
        let localStateURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Google", isDirectory: true)
            .appendingPathComponent("Chrome", isDirectory: true)
            .appendingPathComponent("Local State", isDirectory: false)
        return try loadLocalState(at: localStateURL)
    }

    // Kept separate from path resolution so file failures can be tested without
    // reading or changing the user's Chrome installation.
    static func loadLocalState(at url: URL) throws -> [ChromeProfile] {
        try parse(data: Data(contentsOf: url))
    }

    static func parse(data: Data) throws -> [ChromeProfile] {
        let state: LocalState
        do {
            state = try JSONDecoder().decode(LocalState.self, from: data)
        } catch {
            // Do not expose decoder details that might contain input data.
            throw DiscoveryError.invalidLocalState
        }

        let cache = state.profile.infoCache
        var directoryCounts: [String: Int] = [:]
        for directory in cache.keys where isSafeDirectory(directory) {
            directoryCounts[comparisonKey(directory), default: 0] += 1
        }

        let candidates: [ChromeProfile] = cache.compactMap { directory, value in
            guard isSafeDirectory(directory),
                  directoryCounts[comparisonKey(directory)] == 1,
                  let entry = value.entry,
                  !entry.isExcluded else {
                return nil
            }
            return ChromeProfile(
                directory: directory,
                displayName: cleaned(entry.name) ?? directory,
                email: cleaned(entry.userName)
            )
        }.sorted { $0.directory < $1.directory }

        let nameCounts = Dictionary(grouping: candidates) {
            comparisonKey($0.displayName)
        }.mapValues(\.count)

        // Names are presentation only. Directory IDs keep identically named
        // profiles distinct; include the directory in their visible labels too.
        var usedLabels = Set<String>()
        let profiles = candidates.map { profile -> ChromeProfile in
            var label = profile.displayName
            if nameCounts[comparisonKey(label), default: 0] > 1 {
                label += " (\(profile.directory))"
            }
            if usedLabels.contains(comparisonKey(label)) {
                label = "\(profile.displayName) (\(profile.directory))"
            }
            let baseLabel = label
            var suffix = 2
            while usedLabels.contains(comparisonKey(label)) {
                label = "\(baseLabel) [\(suffix)]"
                suffix += 1
            }
            usedLabels.insert(comparisonKey(label))
            return ChromeProfile(
                directory: profile.directory,
                displayName: label,
                email: profile.email
            )
        }

        return profiles.sorted {
            let left = comparisonKey($0.displayName)
            let right = comparisonKey($1.displayName)
            return left == right ? $0.directory < $1.directory : left < right
        }
    }

    private static func comparisonKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping.folding(
            options: .caseInsensitive,
            locale: Locale(identifier: "en_US_POSIX")
        )
    }

    private static func isSafeDirectory(_ directory: String) -> Bool {
        ChromeLaunchPolicy.validProfile(directory)
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return value
    }
}

// Decode only the fields used for profile discovery. Other Local State fields
// are ignored, including any credentials or unrelated account information.
private struct LocalState: Decodable {
    let profile: ProfileCache
}

private struct ProfileCache: Decodable {
    let infoCache: [String: PossiblyInvalidProfileEntry]

    enum CodingKeys: String, CodingKey {
        case infoCache = "info_cache"
    }
}

private struct PossiblyInvalidProfileEntry: Decodable {
    let entry: ProfileEntry?

    init(from decoder: Decoder) throws {
        entry = try? ProfileEntry(from: decoder)
    }
}

private struct ProfileEntry: Decodable {
    let name: String?
    let userName: String?
    let isExcluded: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case userName = "user_name"
        case isGuest = "is_guest"
        case isGuestProfile = "is_guest_profile"
        case isSystem = "is_system"
        case isSystemProfile = "is_system_profile"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try? container.decode(String.self, forKey: .name)
        userName = try? container.decode(String.self, forKey: .userName)

        var excluded = false
        for key in [CodingKeys.isGuest, .isGuestProfile, .isSystem, .isSystemProfile] {
            if container.contains(key), try container.decode(Bool.self, forKey: key) {
                excluded = true
            }
        }
        isExcluded = excluded
    }
}
