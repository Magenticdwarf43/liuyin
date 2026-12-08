import BiliCore
import SwiftUI

struct NetEaseHomeRecommendations: View {
    @EnvironmentObject private var account: NetEaseAccountModel

    var body: some View {
        NetEaseRecommendationSection(model: account.recommendations)
    }
}

private struct NetEaseRecommendationSection: View {
    @ObservedObject var model: NetEaseRecommendationsModel
    @EnvironmentObject private var account: NetEaseAccountModel
    @EnvironmentObject private var player: AudioPlayer
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var showLogin = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("为你推荐").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text("网易云音乐").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if account.account != nil {
                    Button {
                        Task { await model.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }.buttonStyle(.glass).buttonBorderShape(.circle)
                        .disabled(model.isLoading).accessibilityLabel("刷新每日推荐")
                }
            }

            if account.isRestoring {
                ProgressView("正在恢复网易云账号").frame(maxWidth: .infinity, minHeight: 150)
            } else if account.account == nil {
                ContentUnavailableView {
                    Label("开启每日推荐", systemImage: "sparkles")
                } description: {
                    Text("登录网易云音乐，听为你推荐的歌曲。")
                } actions: {
                    Button("登录网易云") { showLogin = true }.buttonStyle(.glassProminent).frame(minHeight: 44)
                }
            } else {
                if !model.songs.isEmpty {
                    summary
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 24)], spacing: 4) {
                        ForEach(model.songs.prefix(sizeClass == .compact ? 3 : 6)) { song in
                            NetEaseSongRow(song: song, collection: model.songs)
                        }
                    }.id(model.sessionID)
                } else if model.isLoading {
                    ProgressView("正在读取每日推荐").frame(maxWidth: .infinity, minHeight: 180)
                } else if model.didLoad && model.error == nil {
                    ContentUnavailableView("今天暂时没有推荐", systemImage: "music.note",
                        description: Text("稍后刷新，发现新的音乐。"))
                }
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.subheadline).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.refresh() } }.frame(minHeight: 44).disabled(model.isLoading)
                    }
                }
            }
        }
        .task(id: model.sessionID) { await model.loadIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.loadIfNeeded() } }
        }
        .sheet(isPresented: $showLogin) { NetEaseLoginView() }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink {
                NetEaseDailyRecommendationsView(model: model)
            } label: {
                HStack(spacing: 20) {
                    CoverView(url: model.songs.first?.cover)
                        .frame(width: 96, height: 96).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 8) {
                        Text("每日推荐").font(.title2.bold()).foregroundStyle(.primary)
                        Text("每天发现新的好音乐").font(.subheadline).foregroundStyle(.secondary)
                        Text("\(model.songs.count) 首 · 网易云音乐").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }.padding(20).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 20))
            }.buttonStyle(.plain).accessibilityLabel("查看每日推荐，\(model.songs.count) 首歌曲")
            HStack(spacing: 16) {
                Button("播放全部", systemImage: "play.fill") {
                    player.playPlaylist(model.songs.map { .netEase($0) })
                }.buttonStyle(.glassProminent).frame(minHeight: 44)
                Spacer()
                NavigationLink {
                    NetEaseDailyRecommendationsView(model: model)
                } label: {
                    Label("查看全部", systemImage: "chevron.right").labelStyle(.titleOnly).frame(minHeight: 44)
                }.accessibilityLabel("查看全部每日推荐")
            }
        }
    }
}

private struct NetEaseDailyRecommendationsView: View {
    @ObservedObject var model: NetEaseRecommendationsModel
    @EnvironmentObject private var player: AudioPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var openedSessionID: UUID?

    var body: some View {
        Group {
            if model.accountID == nil || (openedSessionID != nil && openedSessionID != model.sessionID) {
                ContentUnavailableView {
                    Label("请重新打开推荐", systemImage: "person.crop.circle")
                } description: {
                    Text("网易云账号已变更，请返回主页查看当前账号的推荐。")
                } actions: {
                    Button("返回主页") { dismiss() }.frame(minHeight: 44)
                }
            } else {
                List {
                    Section {
                        Button("播放全部", systemImage: "play.fill") {
                            player.playPlaylist(model.songs.map { .netEase($0) })
                        }.frame(minHeight: 44).disabled(model.songs.isEmpty)
                        Text("\(model.songs.count) 首 · 网易云每日推荐").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.songs) { NetEaseSongRow(song: $0, collection: model.songs) }
                    if model.isLoading { ProgressView("正在读取每日推荐") }
                    if let error = model.error {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.refresh() } }.frame(minHeight: 44).disabled(model.isLoading)
                    } else if model.didLoad, model.songs.isEmpty, !model.isLoading {
                        Text("今天暂时没有推荐，稍后刷新试试。").foregroundStyle(.secondary)
                    }
                }.id(model.sessionID).listStyle(.plain).scrollContentBackground(.hidden)
            }
        }
        .navigationTitle("每日推荐").background { AppBackdrop() }
        .task(id: model.sessionID) {
            if openedSessionID == nil { openedSessionID = model.sessionID }
            guard openedSessionID == model.sessionID else { return }
            await model.loadIfNeeded()
        }
        .refreshable {
            if openedSessionID == model.sessionID { await model.refresh() }
        }
    }
}
