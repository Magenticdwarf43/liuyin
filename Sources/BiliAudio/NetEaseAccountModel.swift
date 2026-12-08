import BiliCore
import Combine
import Foundation

@MainActor
final class NetEaseAccountModel: ObservableObject {
    let client: NetEaseClient
    let library: NetEaseLibraryModel
    let recommendations: NetEaseRecommendationsModel
    @Published private(set) var account: NetEaseAccount?
    @Published private(set) var isRestoring = false
    @Published private(set) var isAuthenticating = false
    @Published var error: String?
    var onSessionChange: (() -> Void)?
    private let makeClient: () -> NetEaseClient
    private let load: @Sendable () throws -> [String: String]
    private let save: ([String: String]) throws -> Void
    private let clear: () throws -> Void
    private var restored = false
    private var generation = UUID()
    private var activeSessionID: UUID?
    private var loginAttempt: UUID?
    private var isCommitting = false

    init(makeClient: @escaping () -> NetEaseClient = { NetEaseClient() },
         load: @escaping @Sendable () throws -> [String: String] = { try SessionStore.load(account: "netease-session") },
         save: @escaping ([String: String]) throws -> Void = { try SessionStore.save($0, account: "netease-session") },
         clear: @escaping () throws -> Void = { try SessionStore.clear(account: "netease-session") }) {
        let client = makeClient()
        self.client = client; library = NetEaseLibraryModel(client: client)
        recommendations = NetEaseRecommendationsModel(client: client)
        self.makeClient = makeClient; self.load = load; self.save = save; self.clear = clear
    }

    func restoreSession() async {
        guard !restored else { return }
        restored = true; isRestoring = true
        let token = generation
        defer { if generation == token { isRestoring = false; if Task.isCancelled { restored = false } } }
        await installExpiryHandler()
        do {
            let load = load
            let cookies = try await Task.detached(priority: .userInitiated) { try load() }.value
            try Task.checkCancellation()
            guard generation == token, NetEaseClient.validCookies(cookies)["MUSIC_U"] != nil else { return }
            let candidate = makeClient()
            await candidate.updateCookies(cookies)
            let verified = try await candidate.account()
            try Task.checkCancellation()
            guard generation == token else { return }
            let session = await client.updateCookies(cookies)
            guard generation == token else { return }
            activeSessionID = session
            account = verified
            library.setAccount(verified)
            recommendations.setAccount(verified)
        } catch {
            if generation == token && !(error is CancellationError) {
                if error is NetEaseAuthenticationError { do { try clear() } catch { self.error = error.localizedDescription; return } }
                self.error = error.localizedDescription
            }
        }
    }

    func beginLogin() -> UUID {
        let attempt = UUID(); loginAttempt = attempt
        return attempt
    }

    func login(_ cookies: [String: String], attempt: UUID) async -> Bool {
        guard loginAttempt == attempt, !isCommitting else { return false }
        let token = UUID(); generation = token
        isAuthenticating = true; isRestoring = false; error = nil
        defer { if generation == token { isAuthenticating = false; isCommitting = false } }
        let valid = NetEaseClient.validCookies(cookies)
        do {
            guard valid["MUSIC_U"] != nil else { throw NetEaseAuthenticationError.signedOut }
            let candidate = makeClient()
            await candidate.updateCookies(valid)
            let verified = try await candidate.account()
            try Task.checkCancellation()
            guard generation == token, loginAttempt == attempt else { return false }
            // Once verified persistence begins, sheet dismissal cannot leave a half-published session.
            isCommitting = true
            try save(valid)
            library.setAccount(nil)
            recommendations.setAccount(nil)
            onSessionChange?()
            activeSessionID = await client.updateCookies(valid)
            guard generation == token else { return false }
            account = verified
            library.setAccount(verified)
            recommendations.setAccount(verified)
            await installExpiryHandler()
            guard generation == token else { return false }
            return true
        } catch { if generation == token && !(error is CancellationError) { self.error = error.localizedDescription } }
        return false
    }

    func cancelLogin(_ attempt: UUID) {
        guard loginAttempt == attempt else { return }
        loginAttempt = nil
        guard isAuthenticating, !isCommitting else { return }
        generation = UUID(); isAuthenticating = false
    }

    func logout() async {
        do {
            try clear()
            generation = UUID(); activeSessionID = nil
            library.setAccount(nil)
            recommendations.setAccount(nil)
            account = nil; error = nil; isRestoring = false; isAuthenticating = false; isCommitting = false
            loginAttempt = nil
            onSessionChange?()
            await client.updateCookies([:])
        } catch { self.error = error.localizedDescription }
    }

    private func installExpiryHandler() async {
        await client.setExpiryHandler { [weak self] session in
            Task { @MainActor in await self?.expireSession(session) }
        }
    }

    private func expireSession(_ session: UUID) async {
        guard activeSessionID == session else { return }
        generation = UUID(); activeSessionID = nil
        let token = generation
        library.setAccount(nil)
        recommendations.setAccount(nil)
        account = nil; isRestoring = false; isAuthenticating = false; isCommitting = false
        loginAttempt = nil
        onSessionChange?()
        await client.updateCookies([:])
        guard generation == token else { return }
        do { try clear(); error = NetEaseAuthenticationError.signedOut.localizedDescription }
        catch { self.error = "网易云登录已失效，本机记录清理失败，请重新登录。" }
    }
}
