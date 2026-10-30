/// Even entries hold an inline word ID; odd entries refer to a mutable posting list.
struct DeleteIndex {
    private struct Entry {
        private let bits: UInt32
        init(word: UInt32) { bits = word << 1 }
        init(list: Int) { bits = UInt32(list) << 1 | 1 }
        var word: UInt32? { bits & 1 == 0 ? bits >> 1 : nil }
        var list: Int { Int(bits >> 1) }
    }

    // Compact IDs use 31 bits, leaving UInt32.max available for empty slots.
    fileprivate struct List {
        let first: UInt32
        let second: UInt32
        var third = UInt32.max
        var fourth = UInt32.max
        var tail = [UInt32]()

        mutating func append(_ id: UInt32) {
            if third == .max { third = id }
            else if fourth == .max { fourth = id }
            else { tail.append(id) }
        }
        subscript(index: Int) -> UInt32? {
            switch index {
            case 0: return first
            case 1: return second
            case 2: return third == .max ? nil : third
            case 3: return fourth == .max ? nil : fourth
            default: return nil
            }
        }
    }

    private var entries = [Int: Entry]()
    // Blocks of 4096 headers avoid large reallocations during loading.
    private var lists = [[List]]()
    private var listCount = 0
    private var wide: [Int: [Int]]?
    var count: Int { wide?.count ?? entries.count }

    mutating func reserveCapacity(_ count: Int) {
        if wide != nil { wide!.reserveCapacity(count) }
        else { entries.reserveCapacity(count) }
    }

    mutating func append(_ wordID: Int, forHash hash: Int) {
        guard wide == nil else { wide![hash, default: []].append(wordID); return }
        guard let id = UInt32(exactly: wordID), id <= UInt32.max >> 1,
              listCount <= Int(UInt32.max >> 1) else {
            wide = entries.mapValues { entry in
                entry.word.map { [Int($0)] } ?? Array(Postings(.compact(lists[entry.list >> 12][entry.list & 4095])))
            }
            entries.removeAll(); lists.removeAll(); listCount = 0
            wide![hash, default: []].append(wordID)
            return
        }
        if let entry = entries[hash] {
            if let first = entry.word {
                entries[hash] = Entry(list: listCount)
                if listCount & 4095 == 0 {
                    lists.append([])
                    // Keep tiny dictionaries small; later blocks have a known size.
                    if listCount > 0 { lists[lists.count - 1].reserveCapacity(4096) }
                }
                lists[lists.count - 1].append(List(first: first, second: id))
                listCount += 1
            } else { lists[entry.list >> 12][entry.list & 4095].append(id) }
        } else { entries[hash] = Entry(word: id) }
    }

    subscript(hash: Int) -> Postings {
        if let wide { return Postings(.wide(wide[hash] ?? [])) }
        guard let entry = entries[hash] else { return Postings() }
        if let word = entry.word { return Postings(.single(word)) }
        return Postings(.compact(lists[entry.list >> 12][entry.list & 4095]))
    }

    struct Postings: Sequence, IteratorProtocol {
        fileprivate enum Storage {
            case single(UInt32), compact(List), tail([UInt32]), wide([Int])
        }
        private var storage: Storage
        private var index = 0

        fileprivate init(_ storage: Storage = .wide([])) { self.storage = storage }

        mutating func next() -> Int? {
            switch storage {
            case let .single(id):
                guard index == 0 else { return nil }
                index = 1
                return Int(id)
            case let .compact(ids):
                guard let id = ids[index] else { return nil }
                if index == 3 { storage = .tail(ids.tail); index = 0 }
                else { index += 1 }
                return Int(id)
            case let .tail(ids):
                guard index < ids.count else { return nil }
                defer { index += 1 }
                return Int(ids[index])
            case let .wide(ids):
                guard index < ids.count else { return nil }
                defer { index += 1 }
                return ids[index]
            }
        }

    }
}
