import BiliCore
import SwiftUI
import WebKit

struct LoginView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var verifying = false
    @State private var error: String?
    @State private var pendingCookies: [String: String]?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("请在下方 B 站官方页面登录，账号信息保存在本机。").font(.callout).foregroundStyle(.secondary).padding()
                OfficialLoginWebView { cookies in
                    pendingCookies = cookies
                    verify(cookies)
                } onError: { error = $0 }
                if verifying { ProgressView("正在确认登录状态").padding() }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red).padding()
                    if let cookies = pendingCookies { Button("重试确认登录") { verify(cookies) }.disabled(verifying).padding(.bottom) }
                }
            }
            .navigationTitle("登录 B 站")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 680, height: 700)
        #endif
    }

    private func verify(_ cookies: [String: String]) {
        guard !verifying else { return }
        verifying = true; error = nil
        Task {
            let succeeded = await model.login(cookies)
            verifying = false
            if succeeded { dismiss() }
            if !succeeded { error = model.error ?? "暂时无法确认登录，请重试。"; model.error = nil }
        }
    }
}

enum OfficialLoginService { case bilibili, netEase }

struct OfficialLoginWebView {
    var service: OfficialLoginService = .bilibili
    let onLogin: ([String: String]) -> Void
    let onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(service: service, onLogin: onLogin, onError: onError) }
    func makeView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.store = configuration.websiteDataStore.httpCookieStore
        configuration.websiteDataStore.httpCookieStore.add(context.coordinator)
        #if os(iOS)
        let address = "https://passport.bilibili.com/h5-app/passport/login"
        #else
        let address = "https://passport.bilibili.com/login"
        #endif
        view.load(URLRequest(url: URL(string: service == .netEase ? "https://music.163.com/#/login" : address)!))
        return view
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKHTTPCookieStoreObserver {
        var store: WKHTTPCookieStore?
        private let service: OfficialLoginService
        private let onLogin: ([String: String]) -> Void
        private let onError: (String) -> Void
        private var lastSession: String?

        init(service: OfficialLoginService, onLogin: @escaping ([String: String]) -> Void, onError: @escaping (String) -> Void) {
            self.service = service; self.onLogin = onLogin; self.onError = onError
        }
        deinit { store?.remove(self) }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) { checkCookies(cookieStore) }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { checkCookies(webView.configuration.websiteDataStore.httpCookieStore) }
        private func checkCookies(_ store: WKHTTPCookieStore) {
            store.getAllCookies { [weak self] cookies in
                guard let self else { return }
                if service == .netEase {
                    let values = NetEaseClient.loginCookies(from: cookies)
                    guard let session = values["MUSIC_U"], lastSession != session else { return }
                    lastSession = session
                    DispatchQueue.main.async { self.onLogin(values) }
                    return
                }
                let valid = cookies.filter {
                    let domain = $0.domain.hasPrefix(".") ? String($0.domain.dropFirst()) : $0.domain
                    return (domain == "bilibili.com" || domain.hasSuffix(".bilibili.com")) && BiliClient.cookieNames.contains($0.name)
                }
                var values: [String: String] = [:]
                valid.forEach { values[$0.name] = $0.value }
                guard let session = values["SESSDATA"], values["bili_jct"] != nil, lastSession != session else { return }
                lastSession = session
                DispatchQueue.main.async { self.onLogin(values) }
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.targetFrame?.isMainFrame != false else { decisionHandler(.allow); return }
            if service == .netEase {
                decisionHandler(navigationAction.request.url.map(NetEaseClient.permitsLoginURL) == true ? .allow : .cancel)
                return
            }
            guard let url = navigationAction.request.url, url.scheme == "https", let host = url.host,
                  host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onError("\(service == .netEase ? "网易云" : "B 站")登录页面暂时无法加载，请检查网络后重新打开。") }
        }
    }
}

#if os(macOS)
extension OfficialLoginWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView { makeView(context: context) }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
extension OfficialLoginWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { makeView(context: context) }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
