import Foundation
import XCTest
@testable import BiliCore
@testable import BiliAudio

@MainActor
final class NetEaseAccountTests: XCTestCase {
    func testLoginVerifiesBeforeSavingOnlyNetEaseCookiesAndLogoutClearsOnlyItsSession() async throws {
        var saved: [String: String] = [:]
        var cleared = false
        var changes = 0
        let model = model(handler: { _ in Self.validAccount }, save: { saved = $0 }, clear: { cleared = true })
        model.onSessionChange = { changes += 1 }
        let loggedIn = await model.login(["MUSIC_U": "fixture", "SESSDATA": "bili-private"], attempt: model.beginLogin())
        XCTAssertTrue(loggedIn)
        XCTAssertEqual(model.account?.id, 42)
        XCTAssertEqual(saved, ["MUSIC_U": "fixture"])
        await model.logout()
        XCTAssertNil(model.account)
        XCTAssertTrue(cleared)
        XCTAssertEqual(changes, 2)
    }

    func testPersistenceFailureDoesNotPublishSuccessfulLogin() async {
        let model = model(handler: { _ in Self.validAccount }, save: { _ in throw URLError(.cannotWriteToFile) })
        let loggedIn = await model.login(["MUSIC_U": "fixture"], attempt: model.beginLogin())
        XCTAssertFalse(loggedIn)
        XCTAssertNil(model.account)
        XCTAssertNotNil(model.error)
    }

    func testSavedSessionRestoresOnlyAfterAccountVerification() async {
        let model = model(handler: { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "MUSIC_U=saved")
            return Self.validAccount
        }, load: { ["MUSIC_U": "saved"] })
        await model.restoreSession()
        XCTAssertEqual(model.account?.name, "fixture user")
        XCTAssertFalse(model.isRestoring)
    }

    func testLogoutWhileLoginIsPendingCannotSaveOrRestoreAccount() async {
        let started = expectation(description: "candidate login started")
        let release = DispatchSemaphore(value: 0)
        var saved = false
        let model = model(handler: { _ in
            started.fulfill(); _ = release.wait(timeout: .now() + 3)
            return Self.validAccount
        }, save: { _ in saved = true })
        let login = Task { await model.login(["MUSIC_U": "old"], attempt: model.beginLogin()) }
        await fulfillment(of: [started], timeout: 2)
        await model.logout()
        release.signal()
        let succeeded = await login.value
        XCTAssertFalse(succeeded)
        XCTAssertFalse(saved)
        XCTAssertNil(model.account)
    }

    func testCancelledLoginCannotSaveLateAccount() async {
        let started = expectation(description: "login started")
        let release = DispatchSemaphore(value: 0)
        var saved = false
        let model = model(handler: { _ in
            started.fulfill(); _ = release.wait(timeout: .now() + 3)
            return Self.validAccount
        }, save: { _ in saved = true })
        let attempt = model.beginLogin()
        let login = Task { await model.login(["MUSIC_U": "cancelled"], attempt: attempt) }
        await fulfillment(of: [started], timeout: 2)
        model.cancelLogin(attempt)
        release.signal()
        let succeeded = await login.value
        XCTAssertFalse(succeeded)
        XCTAssertFalse(saved)
        XCTAssertNil(model.account)
    }

    func testFailedCredentialRemovalKeepsAccountAndReportsError() async {
        let model = model(handler: { _ in Self.validAccount }, clear: { throw URLError(.cannotRemoveFile) })
        _ = await model.login(["MUSIC_U": "fixture"], attempt: model.beginLogin())
        await model.logout()
        XCTAssertEqual(model.account?.id, 42)
        XCTAssertNotNil(model.error)
    }

    func testExpiredSavedSessionIsClearedWithoutRestoringAnAccount() async {
        let cleared = expectation(description: "expired NetEase credentials removed")
        let model = model(handler: { _ in #"{"code":301}"# }, load: { ["MUSIC_U": "expired"] }, clear: { cleared.fulfill() })
        await model.restoreSession()
        await fulfillment(of: [cleared], timeout: 2)
        XCTAssertNil(model.account)
        XCTAssertNotNil(model.error)
    }

    func testTemporaryRestoreFailurePreservesSavedCredentials() async throws {
        var cleared = false
        let model = model(handler: { request in
            if request.url?.path == "/api/nuser/account/get" { return #"{"code":500}"# }
            let cookie = request.value(forHTTPHeaderField: "Cookie") ?? ""
            XCTAssertFalse(cookie.contains("MUSIC_U="), "Failed restore must not authenticate playback")
            XCTAssertFalse(cookie.contains("__csrf="))
            return #"{"code":200,"data":[{"id":42,"code":200,"url":"https://m701.music.126.net/fixture.mp3","br":320000,"time":60000}]}"#
        }, load: { ["MUSIC_U": "saved"] }, clear: { cleared = true })
        await model.restoreSession()
        _ = try await model.client.playback(for: 42)
        XCTAssertFalse(cleared)
        XCTAssertNil(model.account)
        XCTAssertNotNil(model.error)
    }

    func testDismissedSheetCannotStartALateCookieCallback() async {
        var saved = false
        let model = model(handler: { _ in XCTFail("Dismissed sheet must not verify cookies"); return Self.validAccount }, save: { _ in saved = true })
        let attempt = model.beginLogin()
        model.cancelLogin(attempt)
        let succeeded = await model.login(["MUSIC_U": "late"], attempt: attempt)
        XCTAssertFalse(succeeded)
        XCTAssertFalse(saved)
        XCTAssertNil(model.account)
    }

    func testDismissingUnsubmittedLoginDoesNotCancelSessionRestore() async {
        let started = expectation(description: "restore verifying account")
        let release = DispatchSemaphore(value: 0)
        let model = model(handler: { _ in
            started.fulfill(); _ = release.wait(timeout: .now() + 3)
            return Self.validAccount
        }, load: { ["MUSIC_U": "saved"] })
        let restore = Task { await model.restoreSession() }
        await fulfillment(of: [started], timeout: 2)
        let attempt = model.beginLogin()
        model.cancelLogin(attempt)
        release.signal()
        await restore.value
        XCTAssertEqual(model.account?.id, 42)
    }

    func testVerifiedSessionCommitCompletesIfSheetClosesDuringPersistence() async {
        var model: NetEaseAccountModel!
        var attempt = UUID()
        var saved = false
        model = self.model(handler: { _ in Self.validAccount }, save: { _ in
            saved = true
            model.cancelLogin(attempt)
        })
        attempt = model.beginLogin()
        let succeeded = await model.login(["MUSIC_U": "verified"], attempt: attempt)
        XCTAssertTrue(succeeded)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.account?.id, 42)
    }

    private static let validAccount = #"{"code":200,"account":{"id":42},"profile":{"userId":42,"nickname":"fixture user"}}"#

    private func model(handler: @escaping (URLRequest) -> String,
                       load: @escaping @Sendable () throws -> [String: String] = { [:] },
                       save: @escaping ([String: String]) throws -> Void = { _ in },
                       clear: @escaping () throws -> Void = {}) -> NetEaseAccountModel {
        NetEaseAccountModel(makeClient: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NetEaseFixtureProtocol.self]
            let identifier = UUID().uuidString
            NetEaseFixtureProtocol.lock.lock()
            NetEaseFixtureProtocol.handlers[identifier] = { (200, [:], Data(handler($0).utf8)) }
            NetEaseFixtureProtocol.lock.unlock()
            configuration.httpAdditionalHeaders = ["X-NetEase-Fixture": identifier]
            return NetEaseClient(session: URLSession(configuration: configuration))
        }, load: load, save: save, clear: clear)
    }
}
