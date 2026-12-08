import BiliCore
import SwiftUI

struct LocalPlaylistsSection: View {
    @EnvironmentObject private var library: LocalPlaylistLibrary
    @State private var showCreate = false

    var body: some View {
        Section {
            ForEach(library.playlists) { playlist in
                NavigationLink { LocalPlaylistView(id: playlist.id) } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name)
                            Text("\(playlist.tracks.count) 个条目").font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "music.note.list") }
                        .frame(minHeight: 44)
                }
            }
            Button { showCreate = true } label: {
                Label("新建本机歌单", systemImage: "plus.circle").frame(minHeight: 44)
            }.disabled(library.error != nil)
            if let error = library.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("重试读取") { library.reload() }.frame(minHeight: 44)
            }
        } header: { Text("本机混合歌单") }
        footer: { Text("歌单仅保存在当前设备，可混合加入 B 站视频与网易云歌曲。") }
            .sheet(isPresented: $showCreate) {
                LocalPlaylistNameView(title: "新建本机歌单") { name in try library.create(name: name) }
            }
    }
}

struct AddToPlaylistView: View {
    let track: LocalPlaylistTrack
    @EnvironmentObject private var library: LocalPlaylistLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section { LocalPlaylistTrackLabel(track: track) }
                Section("选择歌单") {
                    ForEach(library.playlists) { playlist in
                        let alreadyAdded = playlist.tracks.contains { $0.id == track.id }
                        Button {
                            do { try library.add(track, to: playlist.id); dismiss() }
                            catch { self.error = error.localizedDescription }
                        } label: {
                            HStack {
                                Text(playlist.name).foregroundStyle(.primary)
                                Spacer()
                                Text(alreadyAdded ? "已加入" : "\(playlist.tracks.count) 个条目").font(.caption).foregroundStyle(.secondary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(alreadyAdded || library.error != nil)
                    }
                    if library.playlists.isEmpty { Text("还没有本机歌单，可在下方新建。").foregroundStyle(.secondary) }
                }
                Section {
                    TextField("新歌单名称", text: $name).frame(minHeight: 44).accessibilityLabel("新歌单名称")
                    Button("新建并加入", systemImage: "plus.circle") {
                        do { try library.create(name: name, track: track); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.frame(minHeight: 44).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || library.error != nil)
                } footer: { Text("本机歌单不会在设备间同步。播放时使用当前平台账号获取可用音轨。") }
                if let error = error ?? library.error { Text(error).foregroundStyle(.red) }
                if library.error != nil { Button("重试读取") { library.reload() }.frame(minHeight: 44) }
            }.navigationTitle("加入本机歌单")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.frame(minHeight: 44) } }
        }.frame(minWidth: 320, minHeight: 360)
    }
}

private struct LocalPlaylistView: View {
    let id: UUID
    @EnvironmentObject private var library: LocalPlaylistLibrary
    @EnvironmentObject private var player: AudioPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var showRename = false
    @State private var showDelete = false
    @State private var error: String?
    private var playlist: LocalPlaylist? { library.playlists.first { $0.id == id } }

    var body: some View {
        Group {
            if let playlist {
                List {
                    Section {
                        Button("播放全部", systemImage: "play.fill") { playAll(playlist.tracks) }
                            .frame(minHeight: 44).disabled(playlist.tracks.isEmpty)
                        Text("\(playlist.tracks.count) 个条目 · 仅保存在当前设备").font(.caption).foregroundStyle(.secondary)
                    }
                    if playlist.tracks.isEmpty {
                        ContentUnavailableView("歌单还是空的", systemImage: "music.note.list", description: Text("从 B 站视频或网易云歌曲的操作菜单加入。"))
                    }
                    ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { position, track in
                        HStack(spacing: 8) {
                            Button { player.playPlaylist(playlist.tracks, startingAt: position) } label: { LocalPlaylistTrackLabel(track: track).contentShape(Rectangle()) }
                                .buttonStyle(.plain).accessibilityLabel("播放 \(track.title)，\(track.artist)，\(track.sourceTitle)")
                            Menu {
                                Button("加入队列", systemImage: "text.badge.plus") { enqueue(track) }
                                Button("上移", systemImage: "arrow.up") { perform { try library.moveTracks(in: id, from: IndexSet(integer: position), to: position - 1) } }.disabled(position == 0)
                                Button("下移", systemImage: "arrow.down") { perform { try library.moveTracks(in: id, from: IndexSet(integer: position), to: position + 2) } }.disabled(position + 1 == playlist.tracks.count)
                                Button("从歌单移除", systemImage: "trash", role: .destructive) { perform { try library.removeTracks(from: id, at: IndexSet(integer: position)) } }
                            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                                .menuStyle(.borderlessButton).accessibilityLabel("\(track.title) 的操作")
                        }.padding(.vertical, 4).listRowBackground(Color.clear)
                    }.onDelete { offsets in perform { try library.removeTracks(from: id, at: offsets) } }
                        .onMove { offsets, destination in perform { try library.moveTracks(in: id, from: offsets, to: destination) } }
                }.listStyle(.plain).scrollContentBackground(.hidden)
                    .toolbar {
                        #if os(iOS)
                        ToolbarItem { EditButton() }
                        #endif
                        ToolbarItem {
                            Menu {
                                Button("重命名", systemImage: "pencil") { showRename = true }
                                Button("删除歌单", systemImage: "trash", role: .destructive) { showDelete = true }
                            } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }.accessibilityLabel("歌单操作")
                        }
                    }
            } else {
                ContentUnavailableView("歌单已删除", systemImage: "music.note.list")
            }
        }.navigationTitle(playlist?.name ?? "本机歌单").background { AppBackdrop() }
            .sheet(isPresented: $showRename) {
                LocalPlaylistNameView(title: "重命名歌单", name: playlist?.name ?? "") { name in try library.rename(id, name: name) }
            }
            .confirmationDialog("删除这个本机歌单？", isPresented: $showDelete, titleVisibility: .visible) {
                Button("删除歌单", role: .destructive) { perform { try library.delete(id); dismiss() } }
            } message: { Text("只删除本机歌单，歌曲和视频会保留在原平台。") }
            .alert("本机歌单", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
    }

    private func playAll(_ tracks: [LocalPlaylistTrack]) { player.playPlaylist(tracks) }

    private func enqueue(_ track: LocalPlaylistTrack) {
        switch track { case .bilibili(let video): player.enqueue(video); case .netEase(let song): player.enqueue(song) }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}

private struct LocalPlaylistTrackLabel: View {
    let track: LocalPlaylistTrack
    var body: some View {
        HStack(spacing: 12) {
            CoverView(url: track.cover).frame(width: 48, height: 48).clipped().clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(track.title).foregroundStyle(.primary).lineLimit(2)
                Text([track.artist, track.sourceTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(minHeight: 44)
    }
}

private struct LocalPlaylistNameView: View {
    let title: String
    let save: (String) throws -> Void
    @State private var name: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(title: String, name: String = "", save: @escaping (String) throws -> Void) {
        self.title = title; self.save = save; _name = State(initialValue: name)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("歌单名称", text: $name).frame(minHeight: 44).accessibilityLabel("歌单名称")
                Text("歌单仅保存在当前设备。").font(.caption).foregroundStyle(.secondary)
                if let error { Text(error).foregroundStyle(.red) }
            }.navigationTitle(title)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.frame(minHeight: 44) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            do { try save(name); dismiss() } catch { self.error = error.localizedDescription }
                        }.frame(minHeight: 44).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }.frame(minWidth: 320, minHeight: 220)
    }
}
