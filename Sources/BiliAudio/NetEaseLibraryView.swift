import BiliCore
import SwiftUI

struct NetEaseLibraryView: View {
    @EnvironmentObject private var account: NetEaseAccountModel
    @State private var showLogin = false

    var body: some View {
        NetEaseLibrarySection(model: account.library, showLogin: $showLogin)
            .sheet(isPresented: $showLogin) { NetEaseLoginView() }
    }
}

private struct NetEaseLibrarySection: View {
    @ObservedObject var model: NetEaseLibraryModel
    @Binding var showLogin: Bool
    @EnvironmentObject private var account: NetEaseAccountModel

    var body: some View {
        Section("网易云音乐") {
            if account.isRestoring {
                ProgressView("正在恢复网易云账号")
            } else if model.accountID == nil {
                Button { showLogin = true } label: {
                    Label("登录网易云，查看我的歌单", systemImage: "person.crop.circle.badge.plus").frame(minHeight: 44)
                }
            } else {
                NavigationLink { NetEasePlaylistsView() } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("我的网易云歌单", systemImage: "music.note.list")
                        Text(model.didLoadPlaylists ? "已载入 \(model.playlists.count) 个歌单\(model.hasMorePlaylists ? "，可继续加载" : "")" : "我创建和收藏的歌单")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 6)
                }
                ForEach(model.playlists.prefix(3)) { playlist in
                    NavigationLink { NetEasePlaylistView(playlist: playlist, model: model) } label: {
                        NetEasePlaylistLabel(playlist: playlist)
                    }
                }
                if model.isLoadingPlaylists { ProgressView("正在载入歌单") }
                if let error = model.playlistError { Text(error).font(.caption).foregroundStyle(.secondary) }
            }
        }.task(id: model.sessionID) {
            if !model.didLoadPlaylists { await model.loadMorePlaylists() }
        }
    }
}

struct NetEasePlaylistsView: View {
    @EnvironmentObject private var account: NetEaseAccountModel
    @State private var showLogin = false

    var body: some View {
        Group {
            if account.isRestoring { ProgressView("正在恢复网易云账号") }
            else if account.account == nil {
                ContentUnavailableView {
                    Label("登录网易云音乐", systemImage: "music.note.list")
                } description: { Text("查看你创建和收藏的网易云歌单。") }
                actions: { Button("登录网易云") { showLogin = true } }
            } else {
                NetEasePlaylistsContent(model: account.library)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("网易云歌单").background { AppBackdrop() }
            .sheet(isPresented: $showLogin) { NetEaseLoginView() }
    }
}

private struct NetEasePlaylistsContent: View {
    @ObservedObject var model: NetEaseLibraryModel
    @EnvironmentObject private var account: NetEaseAccountModel

    var body: some View {
        List {
            if model.accountID != nil {
                Section {
                    Label(account.account?.name ?? "网易云账号", systemImage: "person.crop.circle").foregroundStyle(.secondary)
                }
                playlistSection("我创建的歌单", playlists: model.playlists.filter { $0.creatorID == model.accountID })
                playlistSection("我收藏的歌单", playlists: model.playlists.filter { $0.creatorID != model.accountID })
                if model.isLoadingPlaylists { ProgressView("正在载入歌单") }
                if let error = model.playlistError {
                    Section {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await model.loadMorePlaylists() } }.frame(minHeight: 44)
                    }
                } else if model.hasMorePlaylists, !model.isLoadingPlaylists {
                    Button("加载更多歌单") { Task { await model.loadMorePlaylists() } }.frame(minHeight: 44)
                } else if model.didLoadPlaylists, model.playlists.isEmpty {
                    ContentUnavailableView("还没有歌单", systemImage: "music.note.list", description: Text("在网易云创建或收藏歌单后，下拉刷新。"))
                }
            }
        }.listStyle(.plain).scrollContentBackground(.hidden)
            .task(id: model.sessionID) { if !model.didLoadPlaylists { await model.loadMorePlaylists() } }
            .refreshable { await model.refreshPlaylists() }
    }

    @ViewBuilder
    private func playlistSection(_ title: String, playlists: [NetEasePlaylist]) -> some View {
        if !playlists.isEmpty {
            Section(title) {
                ForEach(playlists) { playlist in
                    NavigationLink { NetEasePlaylistView(playlist: playlist, model: model) } label: {
                        NetEasePlaylistLabel(playlist: playlist)
                    }.listRowBackground(Color.clear)
                }
            }
        }
    }
}

private struct NetEasePlaylistLabel: View {
    let playlist: NetEasePlaylist
    var body: some View {
        HStack(spacing: 12) {
            CoverView(url: playlist.cover).frame(width: 56, height: 56).clipped().clipShape(RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                Text(playlist.title).foregroundStyle(.primary).lineLimit(2)
                Text("\(playlist.trackCount) 首\(playlist.creatorName.isEmpty ? "" : " · " + playlist.creatorName)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }.padding(.vertical, 6)
    }
}

private struct NetEasePlaylistView: View {
    let playlist: NetEasePlaylist
    @ObservedObject var model: NetEaseLibraryModel
    @EnvironmentObject private var player: AudioPlayer
    @EnvironmentObject private var account: NetEaseAccountModel
    @State private var openedSessionID: UUID?

    var body: some View {
        Group {
            if model.accountID == nil || (openedSessionID != nil && openedSessionID != model.sessionID) {
                ContentUnavailableView("请重新打开歌单", systemImage: "person.crop.circle", description: Text("网易云账号已变更，请返回资料库查看当前账号的歌单。"))
            } else {
                List {
                    if model.selectedPlaylist?.id == playlist.id {
                        Section {
                            NetEasePlaylistLabel(playlist: model.selectedPlaylist ?? playlist)
                            Text("已读取 \(model.processedTrackCount) / \(model.selectedPlaylist?.trackCount ?? playlist.trackCount) 首")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(model.songs) { song in
                            HStack(spacing: 12) {
                                Button {
                                    let client = account.client
                                    player.playPlaylist(startingAt: .netEase(song)) {
                                        try await client.playlistSongs(id: playlist.id).map(LocalPlaylistTrack.netEase)
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        CoverView(url: song.cover).frame(width: 48, height: 48).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(song.title).foregroundStyle(.primary).lineLimit(2)
                                            Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                        }.frame(maxWidth: .infinity, alignment: .leading)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("播放 \(song.title)，\(song.artist)")
                                Menu {
                                    Button("加入队列", systemImage: "text.badge.plus") { player.enqueue(song) }
                                    Button("加入本机歌单…", systemImage: "music.note.list") { model.localPlaylistCandidate = song }
                                    Link("在网易云音乐中打开", destination: song.webURL)
                                } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                    .menuStyle(.borderlessButton).accessibilityLabel("\(song.title) 的操作")
                            }.padding(.vertical, 6).listRowBackground(Color.clear)
                        }
                        if model.unavailableTrackCount > 0 {
                            Text("\(model.unavailableTrackCount) 首歌曲暂未返回资料，已跳过。可在网易云官方页面查看。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if model.isLoadingSongs { ProgressView("正在载入歌曲") }
                        if let error = model.songError {
                            Text(error).foregroundStyle(.secondary)
                            Button("重试") {
                                Task {
                                    if model.processedTrackCount == 0 { await model.select(playlist) }
                                    else { await model.loadMoreSongs() }
                                }
                            }.frame(minHeight: 44)
                        } else if model.hasMoreSongs, !model.isLoadingSongs {
                            Button("加载更多歌曲") { Task { await model.loadMoreSongs() } }.frame(minHeight: 44)
                        } else if !model.isLoadingSongs, model.selectedPlaylist?.trackCount == 0 {
                            Text("这个歌单还没有歌曲。").foregroundStyle(.secondary)
                        }
                        Link("在网易云音乐中打开歌单", destination: playlist.webURL).frame(minHeight: 44)
                    }
                }.listStyle(.plain).scrollContentBackground(.hidden)
            }
        }.navigationTitle(openedSessionID == model.sessionID && model.selectedPlaylist?.id == playlist.id ? model.selectedPlaylist?.title ?? "网易云歌单" : "网易云歌单")
            .background { AppBackdrop() }
            .task(id: model.sessionID) {
                if openedSessionID == nil { openedSessionID = model.sessionID }
                guard model.accountID != nil, openedSessionID == model.sessionID else { return }
                await model.select(playlist)
            }
            .refreshable { if model.accountID != nil, openedSessionID == model.sessionID { await model.select(playlist) } }
            .sheet(item: $model.localPlaylistCandidate) { song in
                if model.accountID != nil, openedSessionID == model.sessionID {
                    AddToPlaylistView(track: .netEase(song))
                }
            }
    }
}
