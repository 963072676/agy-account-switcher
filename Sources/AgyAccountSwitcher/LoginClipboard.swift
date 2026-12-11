import AppKit

/// A complete in-memory snapshot; promised/unavailable or unusually large data is not overwritten.
@MainActor
struct ClipboardSnapshot {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]
    let changeCount: Int

    static func capture() -> ClipboardSnapshot? {
        let pasteboard = NSPasteboard.general
        let count = pasteboard.changeCount
        var saved: [[(NSPasteboard.PasteboardType, Data)]] = []
        var size = 0
        if pasteboard.pasteboardItems == nil, !(pasteboard.types ?? []).isEmpty { return nil }
        for item in pasteboard.pasteboardItems ?? [] {
            var types: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                size += data.count
                guard size <= 16 * 1024 * 1024 else { return nil }
                types.append((type, data))
            }
            saved.append(types)
        }
        guard pasteboard.changeCount == count else { return nil }
        return ClipboardSnapshot(items: saved, changeCount: count)
    }

    func restoreIfUnchanged(changeCount: Int) {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount == changeCount else { return }
        let restored: [NSPasteboardItem] = items.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            return item
        }
        guard pasteboard.changeCount == changeCount else { return }
        pasteboard.clearContents()
        if !restored.isEmpty { pasteboard.writeObjects(restored) }
    }
}


@MainActor
enum LoginClipboard {
    /// Stop at the first new value. Never roll back unrelated clipboard activity.
    static func copy(pid: pid_t, using accessibility: DesktopAccessibility) async -> AuthLink? {
        let before = NSPasteboard.general.changeCount
        if let link = await attempt(pid: pid, using: accessibility) { return link }
        guard !Task.isCancelled, NSPasteboard.general.changeCount == before else { return nil }
        do { try await Task.sleep(nanoseconds: 650_000_000) } catch { return nil }
        guard NSPasteboard.general.changeCount == before else { return nil }
        return await attempt(pid: pid, using: accessibility)
    }

    private static func attempt(pid: pid_t, using accessibility: DesktopAccessibility) async -> AuthLink? {
        guard let snapshot = ClipboardSnapshot.capture(), !Task.isCancelled,
              await accessibility.pressCopyLink(pid: pid, expectedChangeCount: snapshot.changeCount)
        else { return nil }
        let board = NSPasteboard.general
        for _ in 0..<32 {
            let count = board.changeCount
            if count != snapshot.changeCount {
                guard let value = board.string(forType: .string), let link = AuthLink(value),
                      count == board.changeCount else { return nil }
                if CopiedLinkPolicy.shouldRestore(before: snapshot.changeCount, copied: count,
                        current: board.changeCount, copiedValue: value, currentValue: board.string(forType: .string)) {
                    snapshot.restoreIfUnchanged(changeCount: count)
                }
                return link
            }
            if Task.isCancelled { return nil }
            do { try await Task.sleep(nanoseconds: 100_000_000) } catch { return nil }
        }
        return nil
    }
}
