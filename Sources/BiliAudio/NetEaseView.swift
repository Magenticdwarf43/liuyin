import BiliCore
import SwiftUI

enum NetEaseSearchScope: String, CaseIterable {
    case songs = "歌曲", albums = "专辑"
}

struct NetEaseSourceView: View {
    @State private var query = ""
    var body: some View {
        NetEaseView(query: $query).navigationTitle("网易云音乐").background { AppBackdrop() }
    }
}

struct NetEaseView: View {
    @Binding var query: String
    @StateObject private var model = NetEaseSearchModel()
    @EnvironmentObject private var account: NetEaseAccountModel
    @State private var showLogin = false
    @State private var scope: NetEaseSearchScope = .songs

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(account.account?.name ?? "网易云账号", systemImage: "person.crop.circle")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if account.account == nil { Button("登录") { showLogin = true }.frame(minHeight: 44) }
                else { Text("已登录").font(.caption).foregroundStyle(.secondary) }
            }.padding(.horizontal, 20)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索网易云歌曲、专辑或歌手", text: $query).textFieldStyle(.plain)
                    .onSubmit(search).accessibilityLabel("搜索网易云音乐")
                Button("搜索", action: search).buttonStyle(.glassProminent)
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(12).glassEffect(in: RoundedRectangle(cornerRadius: 20)).padding()

            Picker("网易云搜索类型", selection: $scope) {
                ForEach(NetEaseSearchScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(maxWidth: 360).padding(.horizontal).padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

            if model.isSearching && model.isEmpty {
                Spacer(); ProgressView("正在搜索网易云音乐"); Spacer()
            } else if let error = model.error, model.isEmpty {
                ContentUnavailableView {
                    Label("暂时无法搜索", systemImage: "wifi.exclamationmark")
                } description: { Text(error) }
                actions: { Button("重试", action: search) }
            } else if model.isEmpty {
                ContentUnavailableView(model.didSearch ? "没有找到\(scope.rawValue)" : "网易云音乐", systemImage: scope == .albums ? "square.stack" : "music.note",
                    description: Text(model.didSearch ? "试试更短的名称，或加上歌手。" : "搜索喜欢的歌曲或专辑，加入同一个播放队列。"))
            } else {
                List {
                    Section {
                        if scope == .songs {
                            ForEach(model.songs) { NetEaseSongRow(song: $0) }
                        } else {
                            ForEach(model.albums) { album in
                                NavigationLink { NetEaseAlbumView(album: album) } label: { NetEaseAlbumLabel(album: album) }
                                    .listRowBackground(Color.clear)
                            }
                        }
                    } footer: {
                        Text(account.account == nil ? "登录可使用账号的播放权益；试听会标注，暂不可播放的歌曲可在网易云音乐中打开。" : "按当前账号获取可用音轨；试听会标注，会员权益与版权限制以网易云音乐为准。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden).contentMargins(.horizontal, 12)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .task { model.searchIfNeeded(query, scope: scope) }
            .onChange(of: scope) { _, _ in search() }
            .onDisappear { model.cancel() }
            .sheet(isPresented: $showLogin) { NetEaseLoginView() }
    }

    private func search() { model.search(query, scope: scope) }
}

struct NetEaseSongRow: View {
    let song: NetEaseSong
    var collection: [NetEaseSong]? = nil
    @EnvironmentObject private var player: AudioPlayer
    @State private var showPlaylist = false
    var body: some View {
        HStack(spacing: 12) {
            Button {
                if let collection, let index = collection.firstIndex(where: { $0.id == song.id }) {
                    player.playPlaylist(collection.map(LocalPlaylistTrack.netEase), startingAt: index)
                } else { player.play(song) }
            } label: {
                HStack(spacing: 12) {
                    CoverView(url: song.cover).frame(width: 64, height: 64).clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(song.title).foregroundStyle(.primary).lineLimit(2)
                        Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(song.album) · \(Self.time(song.duration))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("播放网易云音乐，\(song.title)，\(song.artist)")
            Menu {
                Button("加入本机歌单…", systemImage: "music.note.list") { showPlaylist = true }
                Button("加入队列", systemImage: "text.badge.plus") { player.enqueue(song) }
                Link("在网易云音乐中打开", destination: song.webURL)
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                .menuStyle(.borderlessButton).accessibilityLabel("\(song.title) 的操作")
        }.padding(.vertical, 9).listRowBackground(Color.clear)
            .sheet(isPresented: $showPlaylist) { AddToPlaylistView(track: .netEase(song)) }
    }

    private static func time(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds)) : 0
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

@MainActor
final class NetEaseSearchModel: ObservableObject {
    @Published private(set) var songs: [NetEaseSong] = []
    @Published private(set) var albums: [NetEaseAlbum] = []
    @Published private(set) var scope: NetEaseSearchScope = .songs
    @Published private(set) var isSearching = false
    @Published private(set) var didSearch = false
    @Published private(set) var error: String?
    private let client: NetEaseClient
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var requestedQuery = ""

    init(client: NetEaseClient = NetEaseClient()) { self.client = client }

    var isEmpty: Bool { scope == .songs ? songs.isEmpty : albums.isEmpty }

    func searchIfNeeded(_ query: String, scope: NetEaseSearchScope) {
        guard !didSearch || requestedQuery != query.trimmingCharacters(in: .whitespacesAndNewlines) || self.scope != scope else { return }
        search(query, scope: scope)
    }

    func search(_ query: String, scope: NetEaseSearchScope = .songs) {
        cancel()
        songs = []; albums = []; self.scope = scope; error = nil; didSearch = false
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        requestedQuery = query
        guard !query.isEmpty else { return }
        isSearching = true
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            do {
                if scope == .songs {
                    let songs = try await client.search(query)
                    guard !Task.isCancelled, generation == token else { return }
                    self.songs = songs
                } else {
                    let albums = try await client.searchAlbums(query)
                    guard !Task.isCancelled, generation == token else { return }
                    self.albums = albums
                }
                isSearching = false; didSearch = true
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                self.error = error.localizedDescription; isSearching = false; didSearch = true
            }
        }
    }

    func cancel() {
        task?.cancel(); task = nil; generation = UUID(); isSearching = false
    }
}
