/// Exact unrestricted Damerau-Levenshtein distance with O(m + n) working space.
/// LS_DL2, Zhao and Sahni (2020), https://doi.org/10.1186/s12859-019-3184-8.
struct LinearSpaceDamerauLevenshtein {
    private var row = [Int]()
    private var previous = [Int]()
    private var transpositions = [Int]()
    private var lastSeenRow = [Character: Int]()

    static func distance(_ source: [Character], _ target: [Character]) -> Int {
        var scratch = Self()
        return scratch.compare(source, target)
    }

    mutating func compare(_ source: [Character], _ target: [Character]) -> Int {
        // Distance is symmetric; keep the row buffers on the shorter dimension.
        let a = source.count >= target.count ? source : target
        let b = source.count >= target.count ? target : source
        guard !b.isEmpty else { return a.count }

        // Offset columns by one to include the recurrence's sentinel column -1.
        let columns = b.count + 2
        let infinity = a.count + b.count
        if row.count < columns {
            row = [Int](repeating: 0, count: columns)
            previous = row
            transpositions = row
        }
        for column in 0..<columns {
            row[column] = column - 1
            previous[column] = infinity
            transpositions[column] = infinity
        }
        row[0] = infinity
        lastSeenRow.removeAll(keepingCapacity: true)

        for i in 1...a.count {
            swap(&row, &previous)
            var lastColumn = -1
            var oldDiagonal = row[1]
            row[1] = i
            var transposeBase = infinity
            let character = a[i - 1]

            for j in 1...b.count {
                let column = j + 1
                let matches = character == b[j - 1]
                var value = min(previous[column - 1] + (matches ? 0 : 1),
                                row[column - 1] + 1, previous[column] + 1)
                if matches {
                    lastColumn = j
                    transpositions[column] = previous[column - 2]
                    transposeBase = oldDiagonal
                } else {
                    let lastRow = lastSeenRow[b[j - 1]] ?? -1
                    if j - lastColumn == 1 {
                        value = min(value, transpositions[column] + i - lastRow)
                    }
                    if i - lastRow == 1 {
                        value = min(value, transposeBase + j - lastColumn)
                    }
                }
                oldDiagonal = row[column]
                row[column] = value
            }
            lastSeenRow[character] = i
        }
        return row[b.count + 1]
    }
}
