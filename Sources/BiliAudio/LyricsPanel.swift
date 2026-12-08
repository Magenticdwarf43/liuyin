import BiliCore
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct LyricsPanel: View {
    let trackID: String
    let title: String
    let artist: String
    let elapsed: Double
    let duration: Double
    let canSeek: Bool
    let netEaseSong: NetEaseSong?
    let seek: (Double) -> Void

    init(trackID: String, title: String, artist: String, elapsed: Double, duration: Double,
         canSeek: Bool, netEaseSong: NetEaseSong? = nil, seek: @escaping (Double) -> Void) {
        self.trackID = trackID; self.title = title; self.artist = artist
        self.elapsed = elapsed; self.duration = duration; self.canSeek = canSeek
        self.netEaseSong = netEaseSong; self.seek = seek
    }

    @StateObject private var model = LyricsModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importing = false
    @State private var importingTrackID: String?
    @State private var choosingVersion = false
    @State private var manualScrollUntil = Date.distantPast
    @State private var lastScrolledLine: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("歌词", systemImage: "quote.bubble").font(.headline)
                Spacer()
                if model.hasSelection {
                    Button(choosingVersion ? "完成" : "版本") { choosingVersion.toggle() }.frame(minHeight: 44)
                }
                Menu {
                    Button("导入 LRC / 文本歌词", systemImage: "doc.badge.plus", action: beginImport)
                    if model.hasSelection {
                        Button("移除这首的歌词", systemImage: "trash", role: .destructive) { model.removeSelection() }
                    }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                    .menuStyle(.borderlessButton)
                    .accessibilityLabel("歌词选项")
            }

            if choosingVersion || !model.hasSelection { searchView }
            else if model.instrumental {
                ContentUnavailableView("纯音乐", systemImage: "pianokeys", description: Text("所选版本在\(model.sourceName)中标记为纯音乐。"))
            } else if let document = model.document {
                if document.lines.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Label("此版本只有文本歌词，暂无逐行时间。", systemImage: "text.alignleft")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(document.plainText ?? "").font(.title2.weight(.semibold)).lineSpacing(12)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }.padding(.vertical, 20)
                    }
                } else { synchronizedLyrics(document) }
            }

            if model.hasSelection {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.selectionLabel).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    if let url = model.sourceURL {
                        Link("歌词来源 · \(model.sourceName)", destination: url).font(.caption)
                    } else { Text("\(model.sourceName) · 仅保存在这台设备").font(.caption).foregroundStyle(.secondary) }
                    if let error = model.error { Text(error).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .task(id: trackID) {
            importing = false
            importingTrackID = nil
            manualScrollUntil = .distantPast
            lastScrolledLine = nil
            choosingVersion = false
            model.open(trackID: trackID, title: title, netEaseSong: netEaseSong)
        }
        .onDisappear { model.cancel() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "lrc") ?? .plainText, .plainText]) { result in
            switch result {
            case .success(let url):
                if let expected = importingTrackID, model.importFile(url, expectedTrackID: expected) { choosingVersion = false }
                importingTrackID = nil
            case .failure(let error):
                if importingTrackID == trackID { model.error = error.localizedDescription }
                importingTrackID = nil
            }
        }
    }

    private func beginImport() { importingTrackID = trackID; importing = true }

    private func synchronizedLyrics(_ document: LyricsDocument) -> some View {
        let activeLine = document.activeIndex(at: elapsed)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(document.lines) { line in
                        let active = activeLine == line.id
                        Button {
                            manualScrollUntil = .distantPast
                            lastScrolledLine = nil
                            seek(line.timestamp)
                        } label: {
                            Text(line.text.isEmpty ? " " : line.text)
                                .font(.largeTitle.weight(.bold)).multilineTextAlignment(.leading)
                                .foregroundStyle(.primary.opacity(active ? 1 : 0.57))
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: active)
                        }
                        .buttonStyle(.plain).disabled(!canSeek || line.text.isEmpty)
                        .accessibilityLabel("\(line.text)，\(Self.time(line.timestamp))")
                        .accessibilityHint(canSeek ? "跳转到这句歌词" : "当前音频暂时无法跳转")
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(line.id)
                    }
                }.padding(.vertical, 64).padding(.horizontal, 4)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    manualScrollUntil = Date().addingTimeInterval(8)
                    lastScrolledLine = nil
                }
            }
            .onChange(of: elapsed) { _, _ in followPlayback(proxy, document: document) }
            .onChange(of: document, initial: true) { _, _ in
                lastScrolledLine = nil
                followPlayback(proxy, document: document)
            }
            .overlay(alignment: .bottomTrailing) {
                if Date() < manualScrollUntil {
                    Button("跟随播放", systemImage: "arrow.down.to.line") {
                        manualScrollUntil = .distantPast
                        followPlayback(proxy, document: document)
                    }.buttonStyle(.glass).padding(8)
                }
            }
        }
    }

    private func followPlayback(_ proxy: ScrollViewProxy, document: LyricsDocument) {
        guard Date() >= manualScrollUntil, let line = document.activeIndex(at: elapsed) ?? document.lines.first?.id,
              lastScrolledLine != line else { return }
        lastScrolledLine = line
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { proxy.scrollTo(line, anchor: .center) }
    }

    private var searchView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("歌词来源", selection: Binding(get: { model.provider }, set: model.setProvider)) {
                    ForEach(LyricsProvider.allCases) { provider in Text(provider.title).tag(provider) }
                }.pickerStyle(.segmented)
                HStack(spacing: 8) {
                    TextField("歌曲名或歌手", text: $model.query).textFieldStyle(.roundedBorder)
                        .onSubmit { model.search() }.accessibilityLabel("搜索歌词")
                    Button("搜索") { model.search() }.disabled(
                        model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                    .frame(minHeight: 44)
                }
                Text("请核对歌手、专辑和时长，现场、翻唱与录音室版本的时间可能不同。B 站 UP 主不一定是演唱者。")
                    .font(.caption).foregroundStyle(.secondary)
                if model.isSelecting { ProgressView("正在读取所选版本的歌词…") }
                else if model.isLoading { ProgressView("正在搜索歌词…") }
                if let error = model.error {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.subheadline).foregroundStyle(.secondary)
                        Button("重试") { model.retry() }.frame(minHeight: 44)
                    }
                }
                if !model.isLoading && !model.isSelecting && model.didSearch && model.candidates.isEmpty && model.error == nil {
                    ContentUnavailableView(
                        "没有找到合适的歌词", systemImage: "text.magnifyingglass",
                        description: Text("试试更短的歌名、加上歌手，或导入自己的 LRC 文件。"))
                } else {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(model.candidates) { candidate in
                            Button {
                                Task { [trackID] in
                                    if await model.choose(candidate, expectedTrackID: trackID) { choosingVersion = false }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(candidate.title).font(.headline).foregroundStyle(.primary)
                                    Text(candidate.artist).font(.subheadline).foregroundStyle(.primary)
                                    Text(
                                        "\(candidate.album.isEmpty ? "未知专辑" : candidate.album) · \(Self.time(candidate.duration))"
                                    )
                                    .font(.caption).foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        Text(candidate.availability)
                                        if duration.isFinite && duration > 0 && abs(candidate.duration - duration) > 2 {
                                            Text("与当前音频时长不同")
                                        }
                                    }.font(.caption).foregroundStyle(.tint)
                                }.frame(maxWidth: .infinity, minHeight: 80, alignment: .leading).padding(12)
                                    .background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain).disabled(model.isSelecting)
                        }
                    }
                }
                HStack {
                    Button("导入歌词", systemImage: "doc.badge.plus", action: beginImport).frame(minHeight: 44)
                    Spacer()
                    Link("搜索来源 · \(model.provider.title)", destination: model.provider.webURL).font(.caption)
                }
            }
        }
    }

    private static func time(_ value: Double) -> String {
        guard value.isFinite, (0..<86_400).contains(value) else { return "—" }
        let seconds = Int(value)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

enum LyricsProvider: String, CaseIterable, Identifiable {
    case netEase, lrclib
    var id: String { rawValue }
    var title: String { self == .lrclib ? "LRCLIB" : "网易云音乐" }
    var webURL: URL { URL(string: self == .lrclib ? "https://lrclib.net" : "https://music.163.com")! }
}

enum LyricsSearchCandidate: Identifiable {
    case lrclib(LyricCandidate), netEase(NetEaseSong)
    var provider: LyricsProvider { if case .lrclib = self { return .lrclib }; return .netEase }
    var sourceID: Int { switch self { case .lrclib(let song): song.id; case .netEase(let song): song.id } }
    var id: String { "\(provider.rawValue):\(sourceID)" }
    var title: String { switch self { case .lrclib(let song): song.trackName; case .netEase(let song): song.title } }
    var artist: String { switch self { case .lrclib(let song): song.artistName; case .netEase(let song): song.artist } }
    var album: String { switch self { case .lrclib(let song): song.albumName; case .netEase(let song): song.album } }
    var duration: Double { switch self { case .lrclib(let song): song.duration; case .netEase(let song): song.duration } }
    var webURL: URL {
        switch self {
        case .lrclib(let song): URL(string: "https://lrclib.net/api/get/\(song.id)")!
        case .netEase(let song): song.webURL
        }
    }
    var availability: String {
        switch self {
        case .lrclib(let song): song.instrumental ? "纯音乐" : song.syncedLyrics?.isEmpty == false ? "逐行歌词" : "文本歌词"
        case .netEase: "选择后读取歌词"
        }
    }
}

@MainActor
final class LyricsModel: ObservableObject {
    @Published var document: LyricsDocument?
    @Published var instrumental = false
    @Published var query = ""
    @Published private(set) var provider: LyricsProvider = .netEase
    @Published var candidates: [LyricsSearchCandidate] = []
    @Published var isLoading = false
    @Published var isSelecting = false
    @Published var didSearch = false
    @Published var error: String?
    @Published private var selection: SavedLyrics?
    private var trackID = ""
    private let client: LyricsClient
    private let netEaseClient: NetEaseClient
    private var searchTask: Task<Void, Never>?
    private var selectionTask: Task<Bool, Never>?
    private var requestID = UUID()
    private var lastAttempt: LyricsSearchCandidate?
    private let storageDirectory: URL

    init(storageDirectory: URL = URL.applicationSupportDirectory.appendingPathComponent("BiliAudio/Lyrics", isDirectory: true),
         client: LyricsClient = LyricsClient(), netEaseClient: NetEaseClient = NetEaseClient()) {
        self.storageDirectory = storageDirectory
        self.client = client
        self.netEaseClient = netEaseClient
    }

    var hasSelection: Bool { selection != nil }
    var selectionLabel: String { selection?.label ?? "" }
    private var selectedProvider: LyricsProvider? {
        guard let selection else { return nil }
        if let provider = selection.provider { return LyricsProvider(rawValue: provider) }
        return selection.sourceID == nil ? nil : .lrclib
    }
    var fromLRCLIB: Bool { selectedProvider == .lrclib }
    var sourceName: String {
        selectedProvider?.title ?? (selection?.sourceID == nil ? "本地导入" : "已保存歌词")
    }
    var sourceURL: URL? {
        guard let provider = selectedProvider else { return nil }
        guard let id = selection?.sourceID, id > 0 else { return provider.webURL }
        // Derive official links from provider and ID instead of trusting a cached arbitrary URL.
        return URL(string: provider == .lrclib ? "https://lrclib.net/api/get/\(id)" : "https://music.163.com/#/song?id=\(id)")
    }

    func open(trackID: String, title: String, netEaseSong: NetEaseSong? = nil) {
        cancel()
        self.trackID = trackID
        query = title
        provider = .netEase
        document = nil
        selection = nil
        instrumental = false
        candidates = []
        didSearch = false
        error = nil
        do {
            let file = selectionURL()
            if FileManager.default.fileExists(atPath: file.path) {
                let data = try Self.read(file, maximum: LyricsDocument.maximumBytes * 8)
                try apply(JSONDecoder().decode(SavedLyrics.self, from: data))
                if let selectedProvider { provider = selectedProvider }
                return
            }
        } catch { self.error = "已保存的歌词无法读取，请重新选择或导入。"; return }
        if let netEaseSong { _ = beginSelection(.netEase(netEaseSong)) }
        else { search() }
    }

    func setProvider(_ provider: LyricsProvider) {
        guard self.provider != provider else { return }
        self.provider = provider
        search()
    }

    func search() {
        cancel()
        let generation = requestID
        let expectedTrackID = trackID
        let expectedProvider = provider
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        error = nil
        candidates = []
        didSearch = false
        guard !query.isEmpty else { return }
        isLoading = true
        searchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let results: [LyricsSearchCandidate]
                switch expectedProvider {
                case .lrclib: results = try await client.search(query).map(LyricsSearchCandidate.lrclib)
                case .netEase: results = try await netEaseClient.search(query).map(LyricsSearchCandidate.netEase)
                }
                guard accepts(generation, trackID: expectedTrackID, provider: expectedProvider) else { return }
                candidates = results
                didSearch = true
                isLoading = false
            } catch {
                guard accepts(generation, trackID: expectedTrackID, provider: expectedProvider) else { return }
                isLoading = false
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() {
        searchTask?.cancel()
        searchTask = nil
        selectionTask?.cancel()
        selectionTask = nil
        requestID = UUID()
        lastAttempt = nil
        isLoading = false
        isSelecting = false
    }

    func retry() {
        if let lastAttempt { _ = beginSelection(lastAttempt) }
        else { search() }
    }

    func choose(_ candidate: LyricsSearchCandidate, expectedTrackID: String? = nil) async -> Bool {
        guard expectedTrackID == nil || expectedTrackID == trackID else { return false }
        guard candidate.provider == provider else { return false }
        return await beginSelection(candidate).value
    }

    private func beginSelection(_ candidate: LyricsSearchCandidate) -> Task<Bool, Never> {
        cancel()
        let generation = requestID
        let expectedTrackID = trackID
        let expectedProvider = provider
        lastAttempt = candidate
        error = nil
        isSelecting = true
        let task = Task { [weak self] in
            guard let self else { return false }
            do {
                let text: String?
                let instrumental: Bool
                switch candidate {
                case .lrclib(let song):
                    instrumental = song.instrumental
                    if let synced = song.syncedLyrics, (try? LyricsDocument(lrc: synced)) != nil { text = synced }
                    else { text = song.plainLyrics }
                case .netEase(let song):
                    let lyrics = try await netEaseClient.lyrics(for: song.id)
                    instrumental = lyrics.instrumental
                    text = Self.mergedText(lyrics)
                }
                guard accepts(generation, trackID: expectedTrackID, provider: expectedProvider) else { return false }
                if !instrumental && text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    throw BiliError.message("这个版本暂无可读取的歌词，可选择其他版本或导入 LRC。")
                }
                let label = [candidate.title, candidate.artist, candidate.album].filter { !$0.isEmpty }.joined(separator: " · ")
                try save(SavedLyrics(text: instrumental ? nil : text, instrumental: instrumental, label: label,
                                     sourceID: candidate.sourceID, provider: candidate.provider.rawValue, sourceURL: candidate.webURL))
                return true
            } catch {
                guard accepts(generation, trackID: expectedTrackID, provider: expectedProvider) else { return false }
                isSelecting = false
                self.error = error.localizedDescription
                return false
            }
        }
        selectionTask = task
        return task
    }

    private func accepts(_ generation: UUID, trackID: String, provider: LyricsProvider) -> Bool {
        !Task.isCancelled && requestID == generation && self.trackID == trackID && self.provider == provider
    }

    private static func mergedText(_ lyrics: NetEaseLyrics) -> String? {
        guard let original = lyrics.text, !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return lyrics.translation }
        guard let translation = lyrics.translation, translation != original,
              let translated = try? LyricsDocument(lrc: translation), let base = try? LyricsDocument(lrc: original) else { return original }
        if base.lines.isEmpty && translated.lines.isEmpty { return original + "\n\n" + translation }
        guard !base.lines.isEmpty, !translated.lines.isEmpty else { return original }
        // Normalize each source separately so translation offset metadata cannot retime the original.
        let combined = (base.lines + translated.lines).flatMap { line in
            line.text.components(separatedBy: "\n").map { text in
                String(format: "[%02d:%06.3f]", Int(line.timestamp) / 60, line.timestamp.truncatingRemainder(dividingBy: 60)) + text
            }
        }.joined(separator: "\n")
        return (try? LyricsDocument(lrc: combined)) == nil ? original : combined
    }

    func importFile(_ url: URL, expectedTrackID: String) -> Bool {
        guard trackID == expectedTrackID else { error = "歌曲已切换，请为当前歌曲重新选择歌词。"; return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Self.read(url, maximum: LyricsDocument.maximumBytes)
            let parsed = try LyricsDocument(data: data)
            let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { throw LyricsError.invalidEncoding }
            guard !parsed.lines.isEmpty || parsed.plainText != nil else { throw LyricsError.noLyrics }
            try save(SavedLyrics(text: text, instrumental: false, label: url.lastPathComponent, sourceID: nil, provider: nil, sourceURL: nil))
            return true
        } catch { self.error = error.localizedDescription; return false }
    }

    func removeSelection() {
        cancel()
        do {
            let file = selectionURL()
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            selection = nil
            document = nil
            instrumental = false
            error = nil
            search()
        } catch { self.error = "无法移除已保存的歌词，请重试。" }
    }

    private func apply(_ saved: SavedLyrics) throws {
        let parsed = saved.instrumental ? nil : try LyricsDocument(lrc: saved.text ?? "")
        selection = saved
        document = parsed
        instrumental = saved.instrumental
    }

    private func save(_ saved: SavedLyrics) throws {
        if !saved.instrumental { _ = try LyricsDocument(lrc: saved.text ?? "") }
        let file = selectionURL()
        let data = try JSONEncoder().encode(saved)
        guard data.count <= LyricsDocument.maximumBytes * 8 else { throw LyricsError.tooLarge }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        cancel()
        try apply(saved)
        error = nil
    }

    private func selectionURL() -> URL {
        let key = SHA256.hash(data: Data(trackID.utf8)).map { String(format: "%02x", $0) }.joined()
        return storageDirectory.appendingPathComponent(key + ".json")
    }

    private static func read(_ url: URL, maximum: Int) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw LyricsError.invalidEncoding }
        guard (values.fileSize ?? 0) <= maximum else { throw LyricsError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximum + 1) ?? Data()
        guard data.count <= maximum else { throw LyricsError.tooLarge }
        return data
    }
}

private struct SavedLyrics: Codable {
    let text: String?
    let instrumental: Bool
    let label: String
    let sourceID: Int?
    let provider: String?
    let sourceURL: URL?
}
