import Foundation

public enum PlaybackMode: String, CaseIterable, Hashable, Sendable {
    case singleLoop, listLoop, shuffle
    public var title: String {
        switch self { case .singleLoop: return "单曲循环"; case .listLoop: return "列表循环"; case .shuffle: return "随机播放" }
    }
    public var icon: String {
        switch self { case .singleLoop: return "repeat.1"; case .listLoop: return "repeat"; case .shuffle: return "shuffle" }
    }
}

public struct PlaybackQueue<Element> {
    public private(set) var items: [Element] = []
    public private(set) var index: Int = 0
    public private(set) var mode: PlaybackMode = .listLoop
    private var remaining: [Int] = []
    private var history: [Int] = []
    private var historyIndex = 0
    public init() {}
    public var current: Element? { items.indices.contains(index) ? items[index] : nil }
    public mutating func replace(_ items: [Element]) -> Bool {
        guard !items.isEmpty else { return false }
        self.items = items
        index = 0
        resetShuffle()
        return true
    }
    public mutating func append(_ items: [Element]) {
        guard !items.isEmpty else { return }
        let previousCount = self.items.count
        self.items += items
        if previousCount == 0 { index = 0; resetShuffle() }
        else if mode == .shuffle {
            remaining += Array(previousCount..<self.items.count)
            remaining.shuffle()
        }
    }
    public mutating func select(_ index: Int) -> Bool {
        guard items.indices.contains(index) else { return false }
        if mode == .shuffle && index != self.index {
            history = Array(history.prefix(historyIndex + 1))
            history.append(index); historyIndex = history.count - 1
            remaining.removeAll { $0 == index }
        }
        self.index = index
        return true
    }
    public mutating func remove(at removedIndex: Int) -> Bool {
        guard items.indices.contains(removedIndex) else { return false }
        guard items.count > 1 else { clear(); return true }
        if removedIndex == index { _ = next() }
        items.remove(at: removedIndex)
        if removedIndex < index { index -= 1 }
        remaining = remaining.filter { $0 != removedIndex }.map { $0 > removedIndex ? $0 - 1 : $0 }
        var remappedHistory: [Int] = []
        var remappedHistoryIndex = 0
        for (position, oldIndex) in history.enumerated() where oldIndex != removedIndex {
            let newIndex = oldIndex > removedIndex ? oldIndex - 1 : oldIndex
            if remappedHistory.last != newIndex { remappedHistory.append(newIndex) }
            if position <= historyIndex { remappedHistoryIndex = remappedHistory.count - 1 }
        }
        history = remappedHistory
        historyIndex = remappedHistoryIndex
        return true
    }
    public mutating func setMode(_ mode: PlaybackMode) {
        guard self.mode != mode else { return }
        self.mode = mode
        resetShuffle()
    }
    public mutating func clear() { items = []; index = 0; resetShuffle() }
    public mutating func next(automatic: Bool = false) -> Element? {
        guard !items.isEmpty else { return nil }
        if mode == .singleLoop && automatic { return current }
        if mode == .shuffle {
            if historyIndex + 1 < history.count {
                historyIndex += 1; index = history[historyIndex]
            } else {
                if remaining.isEmpty { remaining = items.indices.filter { $0 != index }.shuffled() }
                guard let next = remaining.popLast() else { return current }
                index = next; history.append(next); historyIndex = history.count - 1
            }
        } else { index = (index + 1) % items.count }
        return current
    }
    public mutating func previous() -> Element? {
        guard !items.isEmpty else { return nil }
        if mode == .shuffle {
            if historyIndex > 0 { historyIndex -= 1; index = history[historyIndex] }
        } else { index = (index + items.count - 1) % items.count }
        return current
    }
    private mutating func resetShuffle() {
        remaining = items.indices.filter { $0 != index }.shuffled()
        history = current == nil ? [] : [index]
        historyIndex = 0
    }
}
