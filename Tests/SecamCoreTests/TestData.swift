import XCTest

/// The folder filled by scripts/testdata/all.sh, or `SECAM_TEST_DATA`.
enum TestData {
    static let root: URL = {
        if let path = ProcessInfo.processInfo.environment["SECAM_TEST_DATA"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("test_data")
    }()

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
