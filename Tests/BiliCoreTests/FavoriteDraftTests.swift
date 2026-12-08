import XCTest
@testable import BiliCore

final class FavoriteDraftTests: XCTestCase {
    func testUncertainWriteCannotPretendToBeUnchangedOrBeRetried() throws {
        var draft = FavoriteDraft()
        draft.load([])
        draft.select(100, included: true)
        XCTAssertEqual(try draft.changes().add, [100])
        draft.markUncertain()
        draft.select(100, included: false)
        XCTAssertFalse(draft.canSave)
        XCTAssertThrowsError(try draft.changes())
        draft.load([100])
        draft.select(100, included: false)
        XCTAssertEqual(try draft.changes().remove, [100])
        XCTAssertEqual(try draft.changes().add, [])
    }
}
