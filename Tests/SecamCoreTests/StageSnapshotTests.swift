import SecamCore
import SecamSnapshot
import XCTest

/// Runs every stage alone on the recorded results of the stages before it, and compares with its own recorded result.
///
/// Run with `swift test -c release`: the snapshots are recorded by a release build, and floating-point results may
/// differ between configurations. After an intended change, record again with scripts/testdata/make_snapshots.sh.
final class StageSnapshotTests: XCTestCase {
    func testStagesMatchSnapshots() throws {
        let failures = TestData.root.appendingPathComponent("snapshot-failures")
        try? FileManager.default.removeItem(at: failures)
        for (chunk, folder) in try TestData.frames() {
            if try Snapshot.read(.input, in: folder).isBlank { continue }
            for stage in StageID.allCases where stage != .input {
                var inputs: [StageID: Snapshot] = [:]
                for id in stage.predecessors { inputs[id] = try Snapshot.read(id, in: folder) }
                let expected = try Snapshot.read(stage, in: folder), actual = try Snapshot.run(stage, on: inputs)
                let differences = try difference(expected, actual)
                if differences.isEmpty { continue }
                let frame = expected.meta["frame"] as? Int ?? 0
                try actual.write(in: failures.appendingPathComponent(chunk).appendingPathComponent(folder.lastPathComponent),
                                 frame: frame, colour: inputs[.colour])
                for text in differences { XCTFail("\(chunk) \(folder.lastPathComponent) \(stage.rawValue): \(text)") }
            }
        }
    }

    private func difference(_ expected: Snapshot, _ actual: Snapshot) throws -> [String] {
        var found: [String] = []
        if expected.arrays.keys.sorted() != actual.arrays.keys.sorted() { found.append("arrays \(actual.arrays.keys.sorted())") }
        for (name, a) in actual.arrays.sorted(by: { $0.key < $1.key }) {
            guard let e = expected.arrays[name] else { continue }
            guard e.kind == a.kind, e.height == a.height, e.width == a.width else { found.append("\(name): shape or type"); continue }
            if a.data == e.data { continue }
            let deltas = a.floats.map { zip($0, e.floats!).map { abs($0 - $1) } } ?? zip(a.data, e.data).map { abs(Float($0) - Float($1)) }
            // Written so that NaN counts as a difference.
            let worst = deltas.indices.max { !(deltas[$0] >= deltas[$1]) && !deltas[$0].isNaN }!
            if !(deltas[worst] <= (a.kind == .float ? 1e-6 : 0)) {
                found.append("\(name) max|Δ|=\(deltas[worst]) at (\(worst / a.width),\(worst % a.width))")
            }
        }
        // Through JSON, so that both sides have the same number types.
        let meta = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: actual.meta)) as! [String: Any]
        for key in Set(meta.keys).union(expected.meta.keys).subtracting(["stage", "frame"]).sorted()
        where !((meta[key] as? NSObject)?.isEqual(expected.meta[key]) ?? false) { found.append("\(key) differs") }
        return found
    }
}
