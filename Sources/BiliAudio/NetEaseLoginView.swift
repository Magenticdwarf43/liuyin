import SwiftUI

struct NetEaseLoginView: View {
    @EnvironmentObject private var model: NetEaseAccountModel
    @Environment(\.dismiss) private var dismiss
    @State private var verifying = false
    @State private var attempt: UUID?
    @State private var error: String?
    @State private var pendingCookies: [String: String]?
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(iOS)
                Text("请在网易云官方页面使用手机号等方式登录，登录信息安全保存在本机。")
                    .font(.callout).foregroundStyle(.secondary).padding()
                #else
                Text("请在网易云官方页面扫码登录；也可点网页顶部“登录”选择其他方式。登录信息安全保存在本机。")
                    .font(.callout).foregroundStyle(.secondary).padding()
                #endif
                OfficialLoginWebView(service: .netEase) { cookies in
                    pendingCookies = cookies
                    verify(cookies)
                } onError: { error = $0 }
                if verifying { ProgressView("正在确认网易云账号").padding() }
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red).padding()
                    if let cookies = pendingCookies {
                        Button("重试确认登录") { verify(cookies) }.disabled(verifying).padding(.bottom)
                    }
                }
            }
            .navigationTitle("登录网易云音乐")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 780, height: 740)
        #endif
        .onAppear { attempt = model.beginLogin() }
        .onDisappear { loginTask?.cancel(); if let attempt { model.cancelLogin(attempt) } }
    }

    private func verify(_ cookies: [String: String]) {
        guard !verifying, let attempt else { return }
        verifying = true; error = nil
        loginTask = Task {
            let succeeded = await model.login(cookies, attempt: attempt)
            guard !Task.isCancelled else { return }
            verifying = false
            if succeeded { dismiss() }
            else { error = model.error ?? "暂时无法确认网易云登录，请重试。"; model.error = nil }
        }
    }
}
