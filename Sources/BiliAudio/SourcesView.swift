import BiliCore
import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
    @EnvironmentObject private var sources: SourceLibrary
    @EnvironmentObject private var player: AudioPlayer
    @State private var showRadio = false
    @State private var showNAS = false
    @State private var showFiles = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("喜欢的声音，不止一个来源。").font(.title2.bold())
                    Text("网易云音乐、电台、NAS 和自己的音乐，都可以加入同一个播放队列。").font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 12)
            }.listRowBackground(Color.clear)
            Section {
                NavigationLink { NetEaseSourceView() } label: {
                    Label("网易云音乐", systemImage: "music.note").frame(minHeight: 44)
                }
            }
            Section {
                ForEach(sources.radios) { audio in
                    ExternalAudioRow(audio: audio) { do { try sources.removeRadio(audio) } catch { sources.error = error.localizedDescription } }
                }
                Button { showRadio = true } label: { Label("添加互联网电台", systemImage: "plus.circle.fill").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.tint)
            } header: { Label("互联网电台", systemImage: "antenna.radiowaves.left.and.right") }
            Section {
                ForEach(sources.connections) { connection in
                    HStack {
                        NavigationLink { NASDirectoryView(connection: connection, url: connection.baseURL) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 5) { Text(connection.name); Text(connection.baseURL.host ?? "WebDAV").font(.caption).foregroundStyle(.secondary) }
                            } icon: { Image(systemName: "externaldrive.connected.to.line.below.fill").foregroundStyle(.tint) }
                        }
                        Menu {
                            Button("移除连接", systemImage: "trash", role: .destructive) {
                                do {
                                    if case .external(let audio) = player.current, audio.connectionID == connection.id { player.stop() }
                                    try sources.removeConnection(connection)
                                } catch { sources.error = error.localizedDescription }
                            }
                        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.menuStyle(.borderlessButton).accessibilityLabel("\(connection.name) 的操作")
                    }.padding(.vertical, 6)
                }
                Button { showNAS = true } label: { Label("连接 NAS / WebDAV", systemImage: "plus.circle.fill").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.tint)
            } header: { Label("NAS 与云存储", systemImage: "externaldrive.fill") }
            Section {
                ForEach(sources.files) { audio in
                    ExternalAudioRow(audio: audio) {
                        do { if player.current?.id == PlaybackItem.external(audio).id { player.stop() }; try sources.removeFile(audio) }
                        catch { sources.error = error.localizedDescription }
                    }
                }
                Button { showFiles = true } label: { Label("从文件导入音频", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.tint).disabled(sources.isImporting)
                if sources.isImporting { ProgressView("正在导入音频…") }
            } header: { Label("本机与文件", systemImage: "music.note") }
            footer: { Text("可从系统文件选择器访问 SMB 共享和已接入的云盘。导入的音频会复制到本机，移除时不影响原文件。") }
        }
        .listStyle(.inset).scrollContentBackground(.hidden).background { AppBackdrop() }.navigationTitle("音源")
        .sheet(isPresented: $showRadio) { AddSourceView(isNAS: false) }
        .sheet(isPresented: $showNAS) { AddSourceView(isNAS: true) }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.audio, UTType(filenameExtension: "flac") ?? .audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await sources.importFiles(urls) }
            case .failure(let error): sources.error = error.localizedDescription
            }
        }
        .alert("音源", isPresented: Binding(get: { sources.error != nil }, set: { if !$0 { sources.error = nil } })) {
            Button("好") { sources.error = nil }
        } message: { Text(sources.error ?? "") }
    }
}

private struct ExternalAudioRow: View {
    let audio: ExternalAudio
    let remove: (() -> Void)?
    @EnvironmentObject private var player: AudioPlayer
    var body: some View {
        HStack(spacing: 12) {
            Button { player.play(audio) } label: {
                HStack(spacing: 12) {
                    Image(systemName: audio.kind == .radio ? "antenna.radiowaves.left.and.right" : "music.note")
                        .font(.title2).foregroundStyle(.tint).frame(width: 50, height: 50)
                        .background(PlayerStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(audio.title).foregroundStyle(.primary).lineLimit(2)
                        Text(audio.artist.isEmpty ? PlaybackItem.external(audio).sourceTitle : audio.artist).font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("播放\(audio.title)")
            Menu {
                Button("加入队列", systemImage: "text.badge.plus") { player.enqueue(audio) }
                if let remove { Button("移除", systemImage: "trash", role: .destructive, action: remove) }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.menuStyle(.borderlessButton).accessibilityLabel("\(audio.title) 的操作")
        }.padding(.vertical, 6).listRowBackground(Color.clear)
    }
}

private struct AddSourceView: View {
    let isNAS: Bool
    @EnvironmentObject private var sources: SourceLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(isNAS ? "连接名称" : "电台名称", text: $name)
                    TextField(isNAS ? "https://nas.example.com:5006/music/" : "音频播放地址（MP3 / AAC / M3U8）", text: $address).autocorrectionDisabled()
                    if isNAS { TextField("用户名", text: $username).autocorrectionDisabled(); SecureField("密码", text: $password) }
                }
                Section {
                    Text(isNAS ? "支持群晖及提供 WebDAV 的 NAS、云存储。群晖请先启用 WebDAV Server；HTTPS 常用端口为 5006。密码保存在本机钥匙串。" : "填写电台的直接音频播放链接，而不是电台网站地址。实时电台会持续播放，可手动切到队列下一首。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped).scrollContentBackground(.hidden).background { AppBackdrop() }
                .navigationTitle(isNAS ? "连接 NAS" : "添加电台")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("添加") {
                            do {
                                if isNAS { try sources.addConnection(name: name, address: address, username: username, password: password) }
                                else { try sources.addRadio(name: name, address: address) }
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }
        #if os(macOS)
        .frame(width: 520, height: 420)
        #endif
    }
}

private struct NASDirectoryView: View {
    let connection: NASConnection
    let url: URL
    @State private var items: [DAVItem] = []
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        List {
            ForEach(items) { item in
                if item.isDirectory {
                    NavigationLink { NASDirectoryView(connection: connection, url: item.url) } label: { Label(item.name, systemImage: "folder.fill").padding(.vertical, 12) }
                } else if let audio = try? ExternalAudio(title: item.name, artist: connection.name, url: item.url, kind: .webDAV, connectionID: connection.id) {
                    ExternalAudioRow(audio: audio, remove: nil)
                }
            }
            if let error { Text(error).foregroundStyle(.red); Button("重试") { Task { await load() } } }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background { AppBackdrop() }
        .navigationTitle(url == connection.baseURL ? connection.name : url.lastPathComponent)
        .overlay {
            if loading && items.isEmpty { ProgressView("正在读取音乐…") }
            else if items.isEmpty && error == nil { ContentUnavailableView("没有音频文件", systemImage: "music.note", description: Text("这个目录中没有支持的音频文件或子文件夹。")) }
        }
        .toolbar { Button("刷新", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(loading) }
        .task { await load() }.refreshable { await load() }
    }
    private func load() async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let password = try NASCredentialStore.load(for: connection.id)
            let client = WebDAVClient(connection: connection, password: password)
            let result = try await client.list(url)
            try Task.checkCancellation()
            items = result
        } catch { if !(error is CancellationError) { self.error = error.localizedDescription } }
    }
}
