import BiliCore
import Observation
import SwiftUI

private enum Destination: String, CaseIterable, Identifiable {
    case listen, search, favorites, sources, queue
    var id: Self { self }
    var title: String {
        switch self { case .listen: return "主页"; case .search: return "搜索"; case .favorites: return "资料库"; case .sources: return "音源"; case .queue: return "播放队列" }
    }
    var icon: String {
        switch self { case .listen: return "house.fill"; case .search: return "magnifyingglass"; case .favorites: return "square.stack.fill"; case .sources: return "antenna.radiowaves.left.and.right"; case .queue: return "music.note.list" }
    }
}

private enum PlayerPanel { case artwork, lyrics, queue }

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: AudioPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: Destination = .listen
    @State private var showPlayer = false
    @State private var playerPanel: PlayerPanel = .artwork
    @State private var showAccount = false
    @State private var query = ""
    #if os(macOS)
    @State private var sidebarVisibility: NavigationSplitViewVisibility = .all
    @State private var sidebarWidth: CGFloat = 220
    #endif

    var body: some View {
        ZStack(alignment: .bottom) {
            navigation
                .disabled(showPlayer)
                .allowsHitTesting(!showPlayer)
                .accessibilityHidden(showPlayer)
            ZStack {
                if showPlayer {
                    NowPlayingView(close: { showPlayer = false }, panel: $playerPanel)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.42, dampingFraction: 0.88), value: showPlayer)
            .zIndex(1)
        }
        .onChange(of: player.current?.id) { _, id in if id == nil { showPlayer = false } }
        .sheet(isPresented: $model.showLogin) { LoginView().environmentObject(model) }
        #if os(iOS)
        .sheet(isPresented: $showAccount) {
            NavigationStack {
                AccountView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showAccount = false } } }
            }
        }
        #endif
        .alert("提示", isPresented: Binding(get: { model.error != nil || player.error != nil }, set: { if !$0 { model.error = nil; player.error = nil } })) {
            Button("好") { model.error = nil; player.error = nil }
        } message: { Text(model.error ?? player.error ?? "") }
        .task { await model.restoreSession() }
        .task { await model.netEase.restoreSession() }
    }

    @ViewBuilder private var navigation: some View {
        #if os(iOS)
        let tabs = TabView(selection: $selection) {
            Tab("主页", systemImage: "house.fill", value: Destination.listen) { page(.listen) }
            Tab("资料库", systemImage: "square.stack.fill", value: Destination.favorites) { page(.favorites) }
            Tab("音源", systemImage: "antenna.radiowaves.left.and.right", value: Destination.sources) { page(.sources) }
            Tab("搜索", systemImage: "magnifyingglass", value: Destination.search, role: .search) { page(.search) }
        }
        if #available(iOS 26.1, *) {
            tabs.tabViewBottomAccessory(isEnabled: player.current != nil) { MiniPlayer(showPlayer: $showPlayer, panel: $playerPanel, inTabBar: true) }
        } else {
            tabs.tabViewBottomAccessory { if player.current != nil { MiniPlayer(showPlayer: $showPlayer, panel: $playerPanel, inTabBar: true) } }
        }
        #else
        NavigationSplitView(columnVisibility: $sidebarVisibility) {
            List(selection: $selection) {
                Section {
                    ForEach([Destination.search, .listen]) { item in
                        NavigationLink(value: item) { Label(item.title, systemImage: item.icon).padding(.vertical, 5) }.tag(item)
                    }
                }
                Section("资料库") {
                    ForEach([Destination.favorites, .sources, .queue]) { item in
                        NavigationLink(value: item) { Label(item.title, systemImage: item.icon).padding(.vertical, 5) }.tag(item)
                    }
                }
            }
            .listStyle(.sidebar).scrollContentBackground(.hidden)
            .navigationTitle("流音")
            .safeAreaInset(edge: .bottom) {
                Button { showAccount.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.fill").font(.system(size: 28)).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(model.account?.name ?? "你的音乐空间").font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("外观与账号").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if sidebarWidth >= 190 {
                            Image(systemName: "chevron.up").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(10).contentShape(RoundedRectangle(cornerRadius: 14))
                        .background(showAccount ? Color.primary.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).padding(.horizontal, 10).padding(.bottom, 10)
                    .help("外观与账号").accessibilityLabel("外观与账号")
                    .accessibilityValue(model.account?.name ?? "未登录 B 站")
                    .popover(isPresented: $showAccount, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                        VStack(spacing: 0) {
                            HStack {
                                Text("外观与账号").font(.headline).accessibilityAddTraits(.isHeader)
                                Spacer()
                                Button { showAccount = false } label: {
                                    Image(systemName: "xmark").frame(width: 32, height: 32)
                                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭设置面板")
                            }.padding(.horizontal, 20).padding(.vertical, 10)
                            Divider()
                            AccountView()
                        }.frame(width: 460, height: 560)
                    }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 260)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
        } detail: {
            page(selection)
        }
        .contentMargins(.bottom, player.current == nil ? 0 : 100, for: .scrollContent)
        .overlay(alignment: .bottom) {
            // Pushed destinations can replace the detail subtree, so the split view owns the bar.
            if player.current != nil {
                HStack(spacing: 0) {
                    if sidebarVisibility != .detailOnly { Spacer().frame(width: sidebarWidth + 1) }
                    MiniPlayer(showPlayer: $showPlayer, panel: $playerPanel)
                        .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 1100).frame(maxWidth: .infinity)
                }
            }
        }
        .background { AppBackdrop() }
        .toolbar(showPlayer ? .hidden : .automatic, for: .windowToolbar)
        #endif
    }

    private func page(_ destination: Destination) -> some View {
        NavigationStack {
            Group {
                switch destination {
                case .listen:
                    HomeView(search: { query = $0; model.search($0); selection = .search }, openPlayer: { showPlayer = true })
                case .search: SearchView(query: $query)
                case .favorites: LibraryView()
                case .sources: SourcesView()
                case .queue: QueueView()
                }
            }
            #if os(iOS)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("外观与账号", systemImage: "person.crop.circle") { showAccount = true } } }
            #endif
        }
    }
}

private struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var query: String
    @State private var searched = false
    @State private var netEase = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("搜索来源", selection: $netEase) {
                Text("B 站").tag(false)
                Text("网易云").tag(true)
            }.pickerStyle(.segmented).frame(maxWidth: 360).padding(.horizontal).padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            if netEase { NetEaseView(query: $query) }
            else { bilibiliSearch }
        }.background { AppBackdrop() }.navigationTitle("搜索")
    }

    private var bilibiliSearch: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索 B 站音乐视频", text: $query).textFieldStyle(.plain).onSubmit(search)
                Button("搜索", action: search).buttonStyle(.glassProminent).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(12).glassEffect(in: RoundedRectangle(cornerRadius: 20)).padding()
            if model.searchResults.isEmpty {
                if model.isSearching { Spacer(); ProgressView("正在搜索"); Spacer() }
                else { ContentUnavailableView(searched ? "没有找到视频" : "听见你喜欢的", systemImage: "music.note", description: Text(searched ? "试试其他关键词。" : "搜索音乐、现场或喜欢的 UP 主。")) }
            } else {
                List {
                    ForEach(model.searchResults) { VideoRow(video: $0) }
                    if model.hasMoreSearch {
                        Button { model.search(query, more: true) } label: { HStack { Text("加载更多"); if model.isSearching { ProgressView().controlSize(.small) } } }.disabled(model.isSearching)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden).contentMargins(.horizontal, 12)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).background { AppBackdrop() }.navigationTitle("搜索")
            .onChange(of: model.isSearching) { _, searching in if searching { searched = true } }
    }
    private func search() { searched = true; model.search(query) }
}

private struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var netEase: NetEaseAccountModel
    @State private var loading = false

    var body: some View {
        List {
            LocalPlaylistsSection()
            Section("B 站收藏夹") {
                if model.account == nil {
                    Button { model.showLogin = true } label: {
                        Label("登录 B 站，查看收藏夹", systemImage: "person.crop.circle.badge.plus").frame(minHeight: 44)
                    }
                } else if loading && model.folders.isEmpty { ProgressView("正在读取收藏夹") }
                else if model.visibleFolders.isEmpty {
                    Text(model.folders.isEmpty ? "还没有收藏夹" : "收藏夹已隐藏，可在“外观与账号”中选择显示。").foregroundStyle(.secondary)
                } else {
                    ForEach(model.visibleFolders) { folder in
                        NavigationLink { FolderVideosView(folder: folder) } label: {
                            HStack(spacing: 12) {
                                CoverView(url: model.folderCovers[folder.id]).frame(width: 56, height: 56).clipped().clipShape(RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(folder.title).foregroundStyle(.primary)
                                    Text("\(folder.count) 首 · B 站收藏").font(.caption).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 5)
                        }
                    }
                }
            }
            NetEaseLibraryView()
        }.listStyle(.inset).scrollContentBackground(.hidden)
            .background { AppBackdrop() }.navigationTitle("资料库")
            .toolbar { Button { Task { await refresh() } } label: { Label("刷新资料库", systemImage: "arrow.clockwise") }.disabled(loading) }
            .refreshable { await refresh() }
            .task { if model.account != nil { await model.loadFolders() } }
    }

    private func refresh() async {
        guard !loading else { return }
        loading = true
        async let bili: Void = model.loadFolders()
        async let playlists: Void = netEase.library.refreshPlaylists()
        _ = await (bili, playlists)
        loading = false
    }
}

struct FolderVideosView: View {
    let folder: FavoriteFolder
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: AudioPlayer
    @State private var videos: [Video] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var loading = false
    @State private var requestID = UUID()

    var body: some View {
        List {
            ForEach(videos) { video in
                VideoRow(video: video, playCollection: {
                    let client = model.client
                    player.playPlaylist(startingAt: .bilibili(video)) {
                        try await client.allFolderVideos(id: folder.id).map(LocalPlaylistTrack.bilibili)
                    }
                })
            }
            if hasMore { Button(loading ? "正在读取…" : "加载更多") { Task { await load(reset: false) } }.disabled(loading) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).contentMargins(.horizontal, 12)
        .background { AppBackdrop() }
        .navigationTitle(folder.title)
        .overlay { if videos.isEmpty && !loading && !hasMore { ContentUnavailableView("收藏夹里没有可播放的视频", systemImage: "music.note.list") } }
        .refreshable { await load(reset: true) }
        .toolbar { Button { Task { await load(reset: true) } } label: { Label("刷新", systemImage: "arrow.clockwise") }.disabled(loading) }
        .task(id: model.favoriteRevision) { await load(reset: true) }
    }
    private func load(reset: Bool) async {
        guard model.account != nil else { videos = []; hasMore = false; loading = false; return }
        if loading && !reset { return }
        let token = UUID(); requestID = token
        let number = reset ? 1 : page + 1
        loading = true
        do {
            let result = try await model.client.folderVideos(id: folder.id, page: number)
            try Task.checkCancellation()
            guard requestID == token else { return }
            if reset { videos = result.videos }
            else { let existing = Set(videos.map(\.id)); videos += result.videos.filter { !existing.contains($0.id) } }
            page = number; hasMore = result.hasMore; loading = false
        } catch {
            guard requestID == token else { return }
            loading = false
            if !(error is CancellationError) { model.error = error.localizedDescription }
        }
    }
}

private struct VideoRow: View {
    let video: Video
    var playCollection: (() -> Void)? = nil
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var player: AudioPlayer
    @State private var showFavorites = false
    @State private var showPlaylist = false
    var body: some View {
        HStack(spacing: 12) {
            Button { if let playCollection { playCollection() } else { player.play(video) } } label: {
                HStack(spacing: 12) {
                    CoverView(url: video.cover).frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(video.title).font(.body).foregroundStyle(.primary).lineLimit(2)
                        Text("\(video.author) · \(timeText(Double(video.duration)))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("播放 \(video.title)，\(video.author)")
            Menu {
                Button("加入队列", systemImage: "text.badge.plus") { player.enqueue(video) }
                Button("加入本机歌单…", systemImage: "music.note.list") { showPlaylist = true }
                Button("收藏到…", systemImage: "star") { if model.account == nil { model.showLogin = true } else { showFavorites = true } }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.menuStyle(.borderlessButton).accessibilityLabel("\(video.title) 的操作")
        }.padding(.vertical, 9).listRowBackground(Color.clear)
        .sheet(isPresented: $showFavorites) { FavoriteEditor(video: video).environmentObject(model) }
        .sheet(isPresented: $showPlaylist) { AddToPlaylistView(track: .bilibili(video)) }
    }
}

private struct FavoriteEditor: View {
    let video: Video
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [FavoriteFolder] = []
    @State private var draft = FavoriteDraft()
    @State private var loading = true
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section { Text(video.title).font(.headline) }
                Section("选择 B 站收藏夹") {
                    ForEach(folders) { folder in
                        Toggle(folder.title, isOn: Binding(get: { draft.selected.contains(folder.id) }, set: { draft.select(folder.id, included: $0) }))
                    }
                }.disabled(loading || saving || !draft.canSave)
                if let error { Section { Text(error).foregroundStyle(.red); Button("重新读取收藏状态") { Task { await load() } } } }
                if loading || saving { ProgressView(saving ? "正在同步到 B 站" : "正在读取收藏夹") }
            }
            .navigationTitle("收藏到")
            .onChange(of: model.account?.id) { _, account in if account == nil { dismiss() } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { Task { await save() } }.disabled(loading || saving || folders.isEmpty || !draft.canSave) }
            }
            .task { await load() }
        }
        #if os(macOS)
        .frame(width: 480, height: 460)
        #endif
    }

    private func load() async {
        loading = true; error = nil; draft.markUncertain()
        do {
            folders = try await model.client.folders(videoAid: video.aid)
            draft.load(Set(folders.filter(\.containsVideo).map(\.id)))
        } catch { self.error = error.localizedDescription }
        loading = false
    }
    private func save() async {
        saving = true; error = nil
        do {
            let changes = try draft.changes()
            try await model.client.setFavorites(aid: video.aid, add: changes.add, remove: changes.remove)
            await model.favoritesChanged()
            saving = false; dismiss()
        } catch { draft.markUncertain(); saving = false; self.error = "未能确认收藏是否同步成功，请重新读取状态后再操作。\n" + error.localizedDescription }
    }
}

private struct QueueView: View {
    @EnvironmentObject private var player: AudioPlayer
    var body: some View {
        List {
            ForEach(Array(player.queue.items.enumerated()), id: \.offset) { index, part in
                HStack(spacing: 8) {
                    Button { player.selectQueueItem(index) } label: {
                        HStack(spacing: 12) {
                            CoverView(url: part.cover).frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(alignment: .bottomTrailing) {
                                    if index == player.queue.index { Image(systemName: "speaker.wave.2.fill").font(.caption2).foregroundStyle(.white).padding(5).background(PlayerStyle.accent, in: Circle()).offset(x: 4, y: 4) }
                                }
                            VStack(alignment: .leading, spacing: 4) { Text(part.title).foregroundStyle(.primary); Text(part.subtitle).font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            Text(part.isLive ? "直播" : (part.duration > 0 ? timeText(part.duration) : "")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Button(role: .destructive) { player.removeQueueItem(index) } label: {
                        Image(systemName: "trash").frame(width: 44, height: 44)
                    }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("从队列移除 \(part.title)")
                }.padding(.vertical, 8).listRowBackground(index == player.queue.index ? PlayerStyle.accent.opacity(0.06) : Color.clear)
            }.onDelete { indices in for index in indices.sorted(by: >) { player.removeQueueItem(index) } }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).contentMargins(.horizontal, 12)
        .background { AppBackdrop() }
        .navigationTitle("播放队列")
        .overlay { if player.queue.items.isEmpty { ContentUnavailableView("队列还是空的", systemImage: "music.note.list", description: Text("从音源中播放或加入歌曲。")) } }
    }
}

private struct AccountView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var netEase: NetEaseAccountModel
    @State private var showAccountLogin = false
    @State private var showNetEaseLogin = false
    var body: some View {
        Form {
            Section("音乐账号") {
                HStack(spacing: 12) {
                    Label("B 站", systemImage: "play.rectangle.fill").frame(minWidth: 90, alignment: .leading)
                    Text(model.account?.name ?? "未登录").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if model.account != nil {
                        Menu {
                            Button("退出 B 站登录", role: .destructive) { Task { await model.logout() } }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                            .menuStyle(.borderlessButton).accessibilityLabel("B 站账号选项")
                    } else { Button("登录 B 站") { showAccountLogin = true }.frame(minHeight: 44) }
                }
                HStack(spacing: 12) {
                    Label("网易云音乐", systemImage: "music.note").frame(minWidth: 90, alignment: .leading)
                    if netEase.isRestoring { ProgressView().controlSize(.small) }
                    else { Text(netEase.account?.name ?? "未登录").foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                    if netEase.account != nil {
                        Menu {
                            Button("退出网易云登录", role: .destructive) { Task { await netEase.logout() } }
                        } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                            .menuStyle(.borderlessButton).accessibilityLabel("网易云账号选项")
                    } else { Button("登录网易云") { showNetEaseLogin = true }.frame(minHeight: 44) }
                }
                HStack {
                    Label("Apple Music", systemImage: "music.note.list").frame(minWidth: 90, alignment: .leading)
                    Spacer()
                    Text("待接入").foregroundStyle(.secondary)
                }.frame(minHeight: 44)
                if let error = netEase.error { Text(error).font(.callout).foregroundStyle(.red) }
            }

            AppearanceSettings()
            if model.account != nil && !model.folders.isEmpty {
                Section {
                    ForEach(model.folders) { folder in
                        Toggle(folder.title, isOn: Binding(get: { !model.hiddenFolderIDs.contains(folder.id) }, set: { model.setFolderVisible($0, id: folder.id) }))
                    }
                } header: { Text("显示的收藏夹") }
                footer: { Text("只影响这台设备的首页和收藏页。B 站收藏保留，随时可以重新显示。") }
            }
            Section("播放") {
                Label("仅播放音频", systemImage: "waveform")
                Text("默认自动选择音质，也可以在播放器中手动选择。登录信息安全保存在本机。").font(.callout).foregroundStyle(.secondary)
            }
            Section("关于流音") {
                LabeledContent("作者", value: "jake")
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")
            }
        }.formStyle(.grouped).scrollContentBackground(.hidden).background { AppBackdrop() }.navigationTitle("外观与账号")
            .sheet(isPresented: $showAccountLogin) { LoginView() }
            .sheet(isPresented: $showNetEaseLogin) { NetEaseLoginView() }
    }
}

struct CoverView: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url) { image in image.resizable().scaledToFill() }
        placeholder: { Rectangle().fill(.quaternary).overlay { Image(systemName: "music.note").foregroundStyle(.secondary) } }
        .accessibilityHidden(true)
    }
}

private struct MiniPlayer: View {
    @EnvironmentObject private var player: AudioPlayer
    @Binding var showPlayer: Bool
    @Binding var panel: PlayerPanel
    var inTabBar = false
    var body: some View {
        Group {
            if inTabBar { controls.padding(.horizontal, 12).padding(.vertical, 6) }
            else {
                VStack(spacing: 0) {
                    controls.padding(10)
                    MiniPlayerProgress()
                }.glassEffect(in: RoundedRectangle(cornerRadius: 24))
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 16).onEnded { value in
            if value.translation.height < -32 && abs(value.translation.height) > abs(value.translation.width) { showPlayer = true }
        })
    }
    private var controls: some View {
        HStack(spacing: 12) {
            #if os(macOS)
            Button { player.previous() } label: { Image(systemName: "backward.end.fill").frame(width: 32, height: 44) }
                .buttonStyle(.plain).accessibilityLabel("上一曲")
            playPause
            next
            Divider().frame(height: 28)
            #endif
            Button { showPlayer = true } label: {
                HStack(spacing: 12) {
                    CoverView(url: player.current?.cover).frame(width: 40, height: 40).clipped().clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.current?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(player.isLoading ? "正在加载音频…" : player.current?.artist ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("展开播放器")
            #if os(iOS)
            playPause
            next
            #else
            Button { panel = .lyrics; showPlayer = true } label: { Image(systemName: "quote.bubble").frame(width: 36, height: 44) }
                .buttonStyle(.plain).accessibilityLabel("显示歌词")
            Button { panel = .queue; showPlayer = true } label: { Image(systemName: "list.bullet").frame(width: 36, height: 44) }
                .buttonStyle(.plain).accessibilityLabel("显示播放队列")
            #endif
        }
    }

    private var playPause: some View {
        Button { player.toggle() } label: { Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill").font(.title3).frame(width: 44, height: 44) }
            .buttonStyle(.plain).accessibilityLabel(player.wantsPlayback ? "暂停" : "播放")
    }

    private var next: some View {
        Button { player.next() } label: { Image(systemName: "forward.end.fill").frame(width: 32, height: 44) }
            .buttonStyle(.plain).disabled(player.queue.items.count <= 1).accessibilityLabel("下一曲")
    }
}

private struct MiniPlayerProgress: View {
    @EnvironmentObject private var player: AudioPlayer
    var body: some View {
        ProgressView(value: min(max(player.elapsed / max(player.duration, 1), 0), 1)).tint(PlayerStyle.accent).accessibilityHidden(true).padding(.horizontal, 22).padding(.bottom, 3)
    }
}

@MainActor @Observable
private final class PlayerDragState {
    var offset: CGFloat = 0
}

private struct PlayerDragOffset: ViewModifier {
    let state: PlayerDragState
    func body(content: Content) -> some View { content.offset(y: state.offset) }
}

private struct NowPlayingView: View {
    let close: () -> Void
    @Binding var panel: PlayerPanel
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var appearance: AppAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var drag = PlayerDragState()
    @State private var retainedPanel: PlayerPanel?

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                header(height: geometry.size.height)
                GeometryReader { stage in
                    if geometry.size.width > geometry.size.height && geometry.size.height < 480 {
                        shortPlayer(size: stage.size)
                    } else if geometry.size.width >= 760 && geometry.size.height >= 480 {
                        widePlayer(size: stage.size)
                    } else {
                        compactPlayer(size: stage.size)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                ZStack {
                    AppBackdrop()
                    if appearance.image == nil, !reduceTransparency, let cover = player.current?.cover {
                        CoverView(url: cover)
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                            .blur(radius: 85).opacity(colorScheme == .dark ? 0.32 : 0.16)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }.ignoresSafeArea()
            }
            .modifier(PlayerDragOffset(state: drag))
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.38, dampingFraction: 0.9), value: panel)
        }
        .accessibilityAddTraits(.isModal)
        .onChange(of: panel, initial: true) { _, panel in
            if panel != .artwork { retainedPanel = panel }
        }
    }

    private func header(height: CGFloat) -> some View {
        VStack(spacing: 4) {
            Capsule().fill(.secondary.opacity(0.35)).frame(width: 38, height: 5).padding(.top, 10).accessibilityHidden(true)
            HStack {
                Button(action: close) { Image(systemName: "chevron.down").frame(width: 44, height: 44) }
                    .buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("收起播放器").keyboardShortcut(.cancelAction)
                Spacer()
                VStack(spacing: 3) {
                    Text("正在播放").font(.caption).foregroundStyle(.secondary)
                    Text(player.current?.sourceTitle ?? "音频").font(.subheadline.weight(.semibold))
                }
                Spacer()
                Button { panel = panel == .lyrics ? .artwork : .lyrics } label: {
                    Image(systemName: "quote.bubble").frame(width: 44, height: 44)
                }
                .buttonStyle(.glass).buttonBorderShape(.circle)
                .accessibilityLabel(panel == .lyrics ? "显示封面" : "显示歌词")
                .accessibilityAddTraits(panel == .lyrics ? .isSelected : [])
                Button { panel = panel == .queue ? .artwork : .queue } label: {
                    Image(systemName: "list.bullet").frame(width: 44, height: 44)
                }.buttonStyle(.glass).buttonBorderShape(.circle)
                    .accessibilityLabel(panel == .queue ? "显示封面" : "显示播放队列")
                    .accessibilityAddTraits(panel == .queue ? .isSelected : [])
            }.padding(.horizontal, 24).padding(.vertical, 8)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .onChanged { value in
                if abs(value.translation.height) > abs(value.translation.width) { drag.offset = max(0, value.translation.height) }
            }
            .onEnded { value in
                if value.translation.height > min(130, height * 0.2) || (value.translation.height > 24 && value.predictedEndTranslation.height > height * 0.4) {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) { drag.offset = 0 }
                }
            })
    }

    private func widePlayer(size: CGSize) -> some View {
        let columnWidth = min(400, (size.width - 112) / 2)
        let coverEdge = min(320, columnWidth * 0.7, max(100, size.height - 390))
        let contentWidth = min(1100, size.width) - 64
        let contentHeight = max(0, size.height - 24)
        return ZStack(alignment: .leading) {
            playbackColumn(edge: coverEdge)
                .frame(width: columnWidth, height: contentHeight)
                .offset(x: panel == .artwork ? (contentWidth - columnWidth) / 2 : 0)
            if panel != .artwork || retainedPanel != nil {
                selectedPanel
                    .frame(width: max(0, contentWidth - columnWidth - 48), height: contentHeight)
                    .opacity(panel == .artwork ? 0 : 1)
                    .offset(x: columnWidth + 48 + (panel == .artwork && !reduceMotion ? 32 : 0))
                    .allowsHitTesting(panel != .artwork)
                    .accessibilityHidden(panel == .artwork)
                    .transition(.opacity)
            }
        }
        .frame(width: contentWidth, height: contentHeight, alignment: .leading)
        .padding(.horizontal, 32).padding(.bottom, 24)
        .frame(maxWidth: .infinity)
    }

    private func playbackColumn(edge: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                artwork(edge: edge)
                trackInfo
                PlayerTransport()
            }.padding(.vertical, 16)
        }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
            .defaultScrollAnchor(.center, for: .alignment)
    }

    private func compactPlayer(size: CGSize) -> some View {
        VStack(spacing: 0) {
            if panel != .artwork {
                selectedPanel.padding(.horizontal, 28).padding(.top, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        artwork(edge: min(350, max(160, size.width - 64), max(180, size.height * 0.46)))
                        trackInfo
                    }.padding(.horizontal, 28).padding(.vertical, 16).frame(maxWidth: 520).frame(maxWidth: .infinity)
                }.frame(maxHeight: .infinity)
            }
            PlayerTransport().padding(.horizontal, 28).padding(.top, 18).padding(.bottom, 20)
                .frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
    }

    private func shortPlayer(size: CGSize) -> some View {
        HStack(spacing: 24) {
            playbackColumn(edge: max(80, min(150, size.height - 220)))
                .frame(width: min(360, (size.width - 80) / 2))
            if panel != .artwork {
                selectedPanel.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
        }.padding(.horizontal, 28).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var selectedPanel: some View {
        if (panel == .artwork ? retainedPanel : panel) == .queue { QueueView() }
        else { PlayerLyrics() }
    }

    private func artwork(edge: CGFloat) -> some View {
        CoverView(url: player.current?.cover).frame(width: edge, height: edge)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.17), radius: 28, y: 16)
            .frame(maxWidth: .infinity).padding(.bottom, 8)
    }

    private var trackInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(player.current?.title ?? "未播放").font(.title2.bold()).lineLimit(3).textSelection(.enabled)
            Text(player.current?.artist ?? "").font(.title3).foregroundStyle(.secondary).lineLimit(2)
            if player.queue.items.count > 1 { Text(player.current?.subtitle ?? "").font(.callout).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

}

private struct PlayerLyrics: View {
    @EnvironmentObject private var player: AudioPlayer
    @ViewBuilder var body: some View {
        if let current = player.current {
            if current.netEaseSong != nil && player.isLoading {
                ProgressView("正在获取歌曲信息…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if current.netEaseSong != nil && player.netEasePlayback == nil {
                ContentUnavailableView {
                    Label("尚未载入音轨", systemImage: "music.note")
                } description: {
                    Text("开始播放后会确认音轨与歌词时间轴。")
                } actions: {
                    Button("播放") { player.resume() }
                    if let song = current.netEaseSong { Link("在网易云音乐中打开", destination: song.webURL) }
                }.frame(maxHeight: .infinity)
            } else if current.netEaseSong != nil && player.netEasePlayback?.isPreview == true {
                ContentUnavailableView {
                    Label("试听片段", systemImage: "music.note")
                } description: {
                    Text("试听片段与完整歌曲的时间轴可能不同，暂不自动同步全长歌词。")
                } actions: {
                    if let song = current.netEaseSong { Link("在网易云音乐中打开", destination: song.webURL) }
                }.frame(maxHeight: .infinity)
            } else if current.isLive {
                ContentUnavailableView("电台正在直播", systemImage: "antenna.radiowaves.left.and.right", description: Text("实时电台没有可同步的歌曲时间轴。"))
                    .frame(maxHeight: .infinity)
            } else {
                LyricsPanel(trackID: current.id, title: current.title, artist: current.artist, elapsed: player.elapsed, duration: player.duration, canSeek: !player.isLoading && !player.isSwitching && player.duration > 0, netEaseSong: player.netEasePlayback?.isPreview == true ? nil : current.netEaseSong, seek: player.seek)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct PlayerTransport: View {
    @EnvironmentObject private var player: AudioPlayer
    @State private var scrubbing: Double?
    var body: some View {
        VStack(spacing: 16) {
            if player.current?.isLive == true {
                HStack { Label("正在直播", systemImage: "dot.radiowaves.left.and.right"); Spacer(); Text("实时音频") }.font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 6) {
                    Slider(value: Binding(get: { scrubbing ?? min(player.elapsed, max(player.duration, 1)) }, set: { scrubbing = $0 }), in: 0...max(player.duration, 1), onEditingChanged: { editing in
                        if !editing, let position = scrubbing { player.seek(position); scrubbing = nil }
                    }).disabled(player.isLoading || player.isSwitching || player.duration <= 0).accessibilityLabel("播放进度")
                    HStack { Text(timeText(scrubbing ?? player.elapsed)); Spacer(); Text("−" + timeText(max(0, player.duration - (scrubbing ?? player.elapsed)))) }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 32) {
                Button { player.previous() } label: { Image(systemName: "backward.end.fill").font(.title2).frame(width: 48, height: 48) }.accessibilityLabel("上一曲")
                Button { player.toggle() } label: { Image(systemName: player.wantsPlayback ? "pause.fill" : "play.fill").font(.system(size: 42)).frame(width: 80, height: 64) }.accessibilityLabel(player.wantsPlayback ? "暂停" : "播放")
                Button { player.next() } label: { Image(systemName: "forward.end.fill").font(.title2).frame(width: 48, height: 48) }.disabled(player.queue.items.count <= 1).accessibilityLabel("下一曲")
            }.buttonStyle(.plain).frame(maxWidth: .infinity)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { PlaybackModeMenu(); quality }
                VStack(spacing: 8) { PlaybackModeMenu(); quality }
            }.frame(maxWidth: .infinity)
            if player.isLoading || player.isSwitching { ProgressView(player.isSwitching ? "正在切换音轨，保留播放位置" : "正在加载音频").font(.caption) }
        }
        .onChange(of: player.current?.id) { _, _ in scrubbing = nil }
    }

    @ViewBuilder private var quality: some View {
        if case .bilibili = player.current { QualityMenu() }
        else { Label(player.qualityText, systemImage: "waveform").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).frame(minHeight: 44) }
    }
}

private struct PlaybackModeMenu: View {
    @EnvironmentObject private var player: AudioPlayer
    var body: some View {
        Menu {
            ForEach(PlaybackMode.allCases, id: \.self) { mode in
                Button { player.choosePlaybackMode(mode) } label: {
                    Label(mode.title, systemImage: player.playbackMode == mode ? "checkmark" : mode.icon)
                }
            }
        } label: { Label(player.playbackMode.title, systemImage: player.playbackMode.icon).padding(.horizontal, 12).padding(.vertical, 8) }
        .buttonStyle(.glass).accessibilityLabel("播放模式，当前\(player.playbackMode.title)")
    }
}

private struct QualityMenu: View {
    @EnvironmentObject private var player: AudioPlayer
    var body: some View {
        Menu {
            Button { player.chooseQuality(.automatic) } label: { Label("自动（推荐）", systemImage: player.preference == .automatic ? "checkmark" : "wifi") }
            Divider()
            ForEach(player.tracks) { track in
                Button { player.chooseQuality(.manual(track.id)) } label: { Label(track.label, systemImage: player.preference == .manual(track.id) ? "checkmark" : "waveform") }
            }
        } label: { Label(player.qualityText, systemImage: "waveform").padding(.horizontal, 12).padding(.vertical, 8) }
        .buttonStyle(.glass).disabled(player.isLoading || player.isSwitching || player.tracks.isEmpty).accessibilityLabel("选择音质，当前\(player.qualityText)")
    }
}

private func timeText(_ seconds: Double) -> String {
    let value = seconds.isFinite ? max(0, Int(seconds)) : 0
    return String(format: "%d:%02d", value / 60, value % 60)
}
