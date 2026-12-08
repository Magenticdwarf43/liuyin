import XCTest
@testable import BiliCore

final class LyricsTests: XCTestCase {
    func testParsesFractionalAndHourTimestampsInStableTimeOrder() throws {
        let document = try LyricsDocument(lrc: "[01:02.345]Third\r\n[00:01.5]First\r\n[01:00:00.01]Last\n[00:02]Second")
        XCTAssertEqual(document.lines.map(\.timestamp), [1.5, 2, 62.345, 3600.01])
        XCTAssertEqual(document.lines.map(\.text), ["First", "Second", "Third", "Last"])
        XCTAssertEqual(Set(document.lines.map(\.id)).count, 4)
    }

    func testExpandsMultipleTagsAndCombinesTranslationsAtTheSameTime() throws {
        let document = try LyricsDocument(lrc: "[00:02.00][00:04.00]Again\n[00:02.00]再一次\n[offset:500]")
        // LRC's positive offset advances the words by 500 ms.
        XCTAssertEqual(document.lines.map(\.timestamp), [1.5, 3.5])
        XCTAssertEqual(document.lines.map(\.text), ["Again\n再一次", "Again"])
    }

    func testNegativeOffsetDelaysAndPositiveOffsetClampsBeforeZero() throws {
        XCTAssertEqual(try LyricsDocument(lrc: "[offset:-250]\n[00:01]One").lines.first?.timestamp, 1.25)
        XCTAssertEqual(try LyricsDocument(lrc: "[offset:2000]\n[00:01]One").lines.first?.timestamp, 0)
    }

    func testIgnoresMetadataAndMalformedTimeTagsWithoutInventingLines() throws {
        let document = try LyricsDocument(lrc: "[ar:Someone]\n[ti:Example]\n[00:99]Invalid\n[NaN:01]Invalid\n[00:02.1234]Invalid\n[99:00:00]Invalid\n[00:03]Real\n[00:05]")
        XCTAssertEqual(document.lines.map(\.timestamp), [3, 5])
        XCTAssertEqual(document.lines.map(\.text), ["Real", ""])
        XCTAssertNil(document.plainText)
    }

    func testActiveLineUsesExactBoundaryAndRejectsNonfinitePlaybackTime() throws {
        let document = try LyricsDocument(lrc: "[00:01]One\n[00:03]Two\n[00:05]Three")
        XCTAssertNil(document.activeIndex(at: 0.999))
        XCTAssertEqual(document.activeIndex(at: 1), 0)
        XCTAssertEqual(document.activeIndex(at: 2.999), 0)
        XCTAssertEqual(document.activeIndex(at: 3), 1)
        XCTAssertEqual(document.activeIndex(at: 9999), 2)
        for value in [-1, Double.nan, .infinity, -.infinity] { XCTAssertNil(document.activeIndex(at: value)) }
    }

    func testPlainLyricsRemainUnsynchronized() throws {
        let document = try LyricsDocument(lrc: "[ar:Someone]\n A plain first line\r\nSecond line ")
        XCTAssertTrue(document.lines.isEmpty)
        XCTAssertEqual(document.plainText, "A plain first line\nSecond line")
        XCTAssertNil(document.activeIndex(at: 20))
    }

    func testEmptyOrOnlyMalformedInputIsRejected() {
        for input in ["", "  \n", "[ar:Someone]", "[00:99]Invalid", "[offset:NaN]"] {
            XCTAssertThrowsError(try LyricsDocument(lrc: input))
        }
    }

    func testImportAcceptsUTF8AndUTF16ButRejectsBinaryAndOversizedFiles() throws {
        let fixture = "[00:01.25]导入测试"
        XCTAssertEqual(try LyricsDocument(data: Data(fixture.utf8)).lines.first?.text, "导入测试")
        XCTAssertEqual(try LyricsDocument(data: XCTUnwrap(fixture.data(using: .utf16))).lines.first?.timestamp, 1.25)
        XCTAssertThrowsError(try LyricsDocument(data: Data([0xFF, 0xFE, 0x00])))
        XCTAssertThrowsError(try LyricsDocument(data: Data(repeating: 65, count: 1_048_577)))
    }
}
