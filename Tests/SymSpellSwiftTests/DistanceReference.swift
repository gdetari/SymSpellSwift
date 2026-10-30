// Independent full-matrix oracle for tests; never linked into the library.
enum DistanceReference {
    static func distance(_ source: String, _ target: String) -> Int {
        distance(Array(source), Array(target))
    }

    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        let width = b.count + 2, infinity = a.count + b.count
        var matrix = [Int](repeating: 0, count: (a.count + 2) * width)
        matrix[0] = infinity
        for i in 0...a.count { matrix[(i + 1) * width] = infinity; matrix[(i + 1) * width + 1] = i }
        for j in 0...b.count { matrix[j + 1] = infinity; matrix[width + j + 1] = j }
        var lastOccurrence = [Character: Int]()
        for i in a.indices {
            var lastMatch = 0
            for j in b.indices {
                let row = lastOccurrence[b[j], default: 0], column = lastMatch
                let cost = a[i] == b[j] ? 0 : 1
                if cost == 0 { lastMatch = j + 1 }
                matrix[(i + 2) * width + j + 2] = min(
                    matrix[(i + 1) * width + j + 1] + cost,
                    matrix[(i + 2) * width + j + 1] + 1,
                    matrix[(i + 1) * width + j + 2] + 1,
                    matrix[row * width + column] + i - row + j - column + 1)
            }
            lastOccurrence[a[i]] = i + 1
        }
        return matrix[(a.count + 1) * width + b.count + 1]
    }
}
