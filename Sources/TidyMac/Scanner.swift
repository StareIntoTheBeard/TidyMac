import Foundation

struct CleanItem: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let size: Int64
    var name: String { url.lastPathComponent }
}

struct CleanCategory: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let detail: String
    let permanent: Bool          // true = deleted for good (Trash), false = moved to Trash
    var selected: Bool
    var items: [CleanItem] = []
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

private let home = FileManager.default.homeDirectoryForCurrentUser

private func children(of url: URL, olderThanDays days: Int? = nil) -> [URL] {
    let fm = FileManager.default
    guard let list = try? fm.contentsOfDirectory(
        at: url,
        includingPropertiesForKeys: [.contentModificationDateKey],
        options: []
    ) else { return [] }
    guard let days else { return list }
    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
    return list.filter {
        let d = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return (d ?? Date()) < cutoff
    }
}

func allocatedSize(of url: URL) -> Int64 {
    let fm = FileManager.default
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey, .isDirectoryKey]
    guard let vals = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
    if vals.isDirectory != true { return Int64(vals.totalFileAllocatedSize ?? 0) }
    var total: Int64 = 0
    if let e = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) {
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true {
                total += Int64(v.totalFileAllocatedSize ?? 0)
            }
        }
    }
    return total
}

private struct Def {
    let id, title, symbol, detail: String
    let permanent: Bool
    let defaultOn: Bool
    let gather: () -> [URL]
}

private let defs: [Def] = [
    Def(id: "caches", title: "App Caches", symbol: "internaldrive",
        detail: "~/Library/Caches — apps rebuild these automatically", permanent: false, defaultOn: true,
        gather: { children(of: home.appendingPathComponent("Library/Caches")) }),
    Def(id: "logs", title: "Logs", symbol: "doc.text",
        detail: "~/Library/Logs and crash reports", permanent: false, defaultOn: true,
        gather: {
            children(of: home.appendingPathComponent("Library/Logs")) +
            children(of: home.appendingPathComponent("Library/Logs/DiagnosticReports"))
        }),
    Def(id: "xcode", title: "Xcode Derived Data", symbol: "hammer",
        detail: "Build products and indexes; regenerated on next build", permanent: false, defaultOn: true,
        gather: { children(of: home.appendingPathComponent("Library/Developer/Xcode/DerivedData")) }),
    Def(id: "simulators", title: "Xcode Device Support", symbol: "iphone",
        detail: "Old iOS/watchOS debug symbols", permanent: false, defaultOn: false,
        gather: {
            children(of: home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport")) +
            children(of: home.appendingPathComponent("Library/Developer/Xcode/watchOS DeviceSupport"))
        }),
    Def(id: "devcaches", title: "Developer Package Caches", symbol: "shippingbox",
        detail: "npm, pip, Hex, Cargo registry caches", permanent: false, defaultOn: false,
        gather: {
            [".npm/_cacache", "Library/Caches/pip", ".hex/packages", ".cache", ".cargo/registry/cache"]
                .map { home.appendingPathComponent($0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
        }),
    Def(id: "downloads", title: "Old Downloads", symbol: "arrow.down.circle",
        detail: "Files in ~/Downloads untouched for 60+ days", permanent: false, defaultOn: false,
        gather: { children(of: home.appendingPathComponent("Downloads"), olderThanDays: 60) }),
    Def(id: "trash", title: "Trash", symbol: "trash",
        detail: "Empties the Trash permanently", permanent: true, defaultOn: false,
        gather: { children(of: home.appendingPathComponent(".Trash")) }),
]

enum Scanner {
    static func scan() async -> [CleanCategory] {
        await withTaskGroup(of: (Int, CleanCategory).self) { group in
            for (i, d) in defs.enumerated() {
                group.addTask {
                    var items = d.gather()
                        .filter { !$0.lastPathComponent.hasPrefix(".DS_Store") }
                        .map { CleanItem(url: $0, size: allocatedSize(of: $0)) }
                        .filter { $0.size > 0 }
                    items.sort { $0.size > $1.size }
                    return (i, CleanCategory(id: d.id, title: d.title, symbol: d.symbol, detail: d.detail,
                                             permanent: d.permanent, selected: d.defaultOn, items: items))
                }
            }
            var out: [(Int, CleanCategory)] = []
            for await r in group { out.append(r) }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
    }

    static func clean(_ cats: [CleanCategory], excluded: Set<URL>) -> (freed: Int64, failures: Int) {
        let fm = FileManager.default
        var freed: Int64 = 0, failures = 0
        for c in cats where c.selected {
            for item in c.items where !excluded.contains(item.url) {
                do {
                    if c.permanent { try fm.removeItem(at: item.url) }
                    else { try fm.trashItem(at: item.url, resultingItemURL: nil) }
                    freed += item.size
                } catch { failures += 1 }
            }
        }
        return (freed, failures)
    }
}

// MARK: - Desktop organizer

enum DesktopOrganizer {
    static let desktop = home.appendingPathComponent("Desktop")

    static func folder(for url: URL) -> String {
        let name = url.lastPathComponent.lowercased()
        let ext = url.pathExtension.lowercased()
        if name.hasPrefix("screenshot") || name.hasPrefix("screen shot") || name.hasPrefix("screen recording") { return "Screenshots" }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "tiff", "raw": return "Images"
        case "pdf", "doc", "docx", "txt", "md", "pages", "rtf", "key", "ppt", "pptx", "numbers", "xls", "xlsx", "csv": return "Documents"
        case "zip", "tar", "gz", "rar", "7z", "tgz": return "Archives"
        case "dmg", "pkg", "iso": return "Installers"
        case "mp4", "mov", "mkv", "avi", "mp3", "wav", "m4a", "aiff": return "Media"
        case "swift", "ex", "exs", "js", "ts", "py", "json", "html", "css", "c", "cpp", "h", "sh": return "Code"
        default: return "Other"
        }
    }

    /// Plan: loose files directly on the Desktop (skips folders, aliases and hidden files).
    static func plan() -> [(URL, String)] {
        children(of: desktop).compactMap { url in
            let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isAliasFileKey, .isHiddenKey])
            if v?.isDirectory == true || v?.isAliasFile == true || v?.isHidden == true { return nil }
            if url.lastPathComponent.hasPrefix(".") { return nil }
            return (url, folder(for: url))
        }
    }

    static func organize(_ plan: [(URL, String)]) -> Int {
        let fm = FileManager.default
        var moved = 0
        for (url, folder) in plan {
            let dir = desktop.appendingPathComponent("Tidy").appendingPathComponent(folder)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var dest = dir.appendingPathComponent(url.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path) {
                let base = url.deletingPathExtension().lastPathComponent
                let ext = url.pathExtension
                dest = dir.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            if (try? fm.moveItem(at: url, to: dest)) != nil { moved += 1 }
        }
        return moved
    }
}

func diskUsage() -> (used: Int64, total: Int64) {
    let url = URL(fileURLWithPath: "/")
    let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
    let total = Int64(v?.volumeTotalCapacity ?? 0)
    let free = v?.volumeAvailableCapacityForImportantUsage ?? 0
    return (total - free, total)
}

func fmt(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
