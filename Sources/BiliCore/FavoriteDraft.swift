import Foundation

public struct FavoriteDraft {
    public private(set) var selected: Set<Int> = []
    private var confirmed: Set<Int>?
    public var canSave: Bool { confirmed != nil }
    public init() {}
    public mutating func load(_ selected: Set<Int>) { self.selected = selected; confirmed = selected }
    public mutating func select(_ id: Int, included: Bool) { if included { selected.insert(id) } else { selected.remove(id) } }
    public mutating func markUncertain() { confirmed = nil }
    public func changes() throws -> (add: [Int], remove: [Int]) {
        guard let confirmed else { throw BiliError.message("收藏状态尚未确认，请先重新读取。") }
        return (selected.subtracting(confirmed).sorted(), confirmed.subtracting(selected).sorted())
    }
}
