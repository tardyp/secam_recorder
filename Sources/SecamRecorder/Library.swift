import Foundation

/// File names in the user's Movies folder ("Vidéos" in a French Finder).
enum Library {
    static let folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]

    static func temporaryURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.dateFormat = "yyyy-MM-dd 'à' HH'h'mm"
        return available("Cassette du " + formatter.string(from: Date()))
    }

    /// Where the raw data of a recording goes, if it is kept.
    static func rawFolder(for url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent().appendingPathComponent(name + " (données brutes)", isDirectory: true)
    }

    /// Renames a finished recording and its raw data. A blank title keeps the current name.
    static func rename(_ url: URL, to title: String) throws -> URL {
        var name = title.components(separatedBy: CharacterSet(charactersIn: "/:").union(.newlines)).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 200 { name.removeLast() }
        if name.isEmpty || name == url.deletingPathExtension().lastPathComponent { return url }
        let target = available(name)
        let raw = rawFolder(for: url), hasRaw = FileManager.default.fileExists(atPath: raw.path)
        if hasRaw { try FileManager.default.moveItem(at: raw, to: rawFolder(for: target)) }
        do { try FileManager.default.moveItem(at: url, to: target) } catch {
            if hasRaw { try? FileManager.default.moveItem(at: rawFolder(for: target), to: raw) }
            throw error
        }
        return target
    }

    /// Never overwrites: "Noël", then "Noël 2", "Noël 3"...
    private static func available(_ name: String) -> URL {
        var url = folder.appendingPathComponent(name + ".mov"), n = 2
        while [url, rawFolder(for: url)].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            url = folder.appendingPathComponent("\(name) \(n).mov"); n += 1
        }
        return url
    }
}
