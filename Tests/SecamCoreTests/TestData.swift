import SecamCore
import XCTest

/// The folder filled by scripts/testdata, or `SECAM_TEST_DATA`.
enum TestData {
    private static let chosen = ProcessInfo.processInfo.environment["SECAM_TEST_DATA"].map { URL(fileURLWithPath: $0) }
    static let root = chosen ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("test_data")

    /// Folders of scripts/testdata/fetch_vectors.sh. Without them the test is skipped, but fails if `SECAM_TEST_DATA` promised them.
    static func vectors(_ prefix: String = "") throws -> [URL] {
        let vectors = root.appendingPathComponent("vectors")
        if chosen == nil, !FileManager.default.fileExists(atPath: vectors.path) { throw XCTSkip("run scripts/testdata/fetch_vectors.sh") }
        let found = try folders(in: vectors, prefix: prefix)
        XCTAssertFalse(found.isEmpty, "no \(prefix)* in \(vectors.path)")
        return found
    }

    /// The 720x576 4:2:2 frames of a file.
    static func pictures(_ url: URL) throws -> [[UInt8]] {
        let data = try Data(contentsOf: url), size = 2 * Decoder.width * Decoder.rows
        XCTAssert(!data.isEmpty && data.count % size == 0, "\(url.path) is incomplete")
        return (0..<data.count / size).map { [UInt8](data[$0 * size..<($0 + 1) * size]) }
    }

    static func folders(in folder: URL, prefix: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.hasDirectoryPath && $0.lastPathComponent.hasPrefix(prefix) }
            .sorted { $0.path < $1.path }
    }

    /// Recorded frames of the chunks whose name starts with `prefix`. Skips the test if nothing was recorded.
    static func frames(ofChunks prefix: String = "") throws -> [(chunk: String, folder: URL)] {
        let snapshots = root.appendingPathComponent("snapshots")
        guard FileManager.default.fileExists(atPath: snapshots.path) else { throw XCTSkip("run scripts/testdata/make_snapshots.sh") }
        let frames = try folders(in: snapshots, prefix: prefix).flatMap { chunk in
            try folders(in: chunk, prefix: "frame-").map { (chunk.lastPathComponent, $0) }
        }
        XCTAssertFalse(frames.isEmpty, "no snapshot in \(snapshots.path)")
        return frames
    }
}
