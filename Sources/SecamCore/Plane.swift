import Foundation

/// One value per sample, row after row.
public struct Plane {
    public var width: Int
    public var height: Int
    public var data: [Float]

    public init(width: Int, height: Int) {
        self.init(width: width, height: height, data: [Float](repeating: 0, count: width * height))
    }

    public init(width: Int, height: Int, data: [Float]) {
        precondition(data.count == width * height)
        self.width = width; self.height = height; self.data = data
    }

    /// `fill` must write every sample.
    private init(width: Int, height: Int, fill: (UnsafeMutablePointer<Float>) -> Void) {
        self.init(width: width, height: height, data: Array(unsafeUninitializedCapacity: width * height) { buffer, count in
            fill(buffer.baseAddress!)
            count = width * height
        })
    }

    /// `row` must fill each row; it runs on several threads.
    init(width: Int, height: Int, row: (Int, UnsafeMutablePointer<Float>) -> Void) {
        self.init(width: width, height: height, fill: { start in
            inParallel(height) { row($0, start + $0 * width) }
        })
    }

    /// Two planes of the same size, given whole to each of the `parts`, which run on several threads and together must fill them.
    static func pair(width: Int, height: Int, parts: Int, part: (Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) -> (Plane, Plane) {
        var second: Plane?
        let first = Plane(width: width, height: height, fill: { p in
            second = Plane(width: width, height: height, fill: { q in
                inParallel(parts) { part($0, p, q) }
            })
        })
        return (first, second!)
    }

    /// Three planes of the same height, filled together row by row.
    static func together(widths a: Int, _ b: Int, _ c: Int, height: Int,
                         row: (Int, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) -> (Plane, Plane, Plane) {
        var second: Plane?, third: Plane?
        let first = Plane(width: a, height: height, fill: { p in
            second = Plane(width: b, height: height, fill: { q in
                third = Plane(width: c, height: height) { row($0, p + $0 * a, q + $0 * b, $1) }
            })
        })
        return (first, second!, third!)
    }

    func read<T>(_ body: (UnsafePointer<Float>) -> T) -> T { data.withUnsafeBufferPointer { body($0.baseAddress!) } }
}

/// Runs `body` for each line. Lines go to the threads in batches, because waking up for each one costs more than some stages.
func inParallel(_ lines: Int, _ body: (Int) -> Void) {
    let batch = 12
    DispatchQueue.concurrentPerform(iterations: (lines + batch - 1) / batch) { b in
        for l in b * batch..<min(lines, (b + 1) * batch) { body(l) }
    }
}

func withUnsafeTemporary(_ count: Int, _ body: (UnsafeMutablePointer<Float>) -> Void) {
    let p = UnsafeMutablePointer<Float>.allocate(capacity: count)
    defer { p.deallocate() }
    body(p)
}

/// The value that sorting would put at index `count / 2`, without sorting. Reorders the values.
func median(_ values: UnsafeMutablePointer<Float>, _ count: Int) -> Float {
    let middle = count / 2
    var first = 0, last = count - 1
    while first < last {
        let pivot = values[(first + last) / 2]
        var i = first, j = last
        while i <= j {
            while values[i] < pivot { i += 1 }
            while values[j] > pivot { j -= 1 }
            if i <= j { (values[i], values[j]) = (values[j], values[i]); i += 1; j -= 1 }
        }
        // From first to j: at most the pivot. From i to last: at least the pivot.
        if middle <= j { last = j } else if middle >= i { first = i } else { break }
    }
    return values[middle]
}
