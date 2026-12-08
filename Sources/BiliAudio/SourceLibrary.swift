import BiliCore
import Combine
import Foundation

@MainActor
final class SourceLibrary: ObservableObject {
    private struct Snapshot: Codable {
        var radios: [ExternalAudio] = []
        var connections: [NASConnection] = []
        var files: [ExternalAudio] = []
    }
    @Published private var snapshot = Snapshot()
    @Published private(set) var isImporting = false
    @Published var error: String?
    private let directory: URL
    private var settings: URL { directory.appendingPathComponent("library.json") }
    var radios: [ExternalAudio] { snapshot.radios }
    var connections: [NASConnection] { snapshot.connections }
    var files: [ExternalAudio] { snapshot.files }

    init(directory: URL = URL.applicationSupportDirectory.appendingPathComponent("BiliAudio/Sources", isDirectory: true)) {
        self.directory = directory
        guard FileManager.default.fileExists(atPath: settings.path) else { return }
        do {
            let stored = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: settings))
            for audio in stored.radios + stored.files {
                _ = try ExternalAudio(title: audio.title, artist: audio.artist, url: audio.url, kind: audio.kind, connectionID: audio.connectionID)
                guard audio.kind == .radio || (audio.kind == .file && audio.url.deletingLastPathComponent().standardizedFileURL == directory.appendingPathComponent("Audio").standardizedFileURL) else { throw BiliError.message("本机音源记录无效。") }
            }
            snapshot = stored
        } catch { self.error = "未能读取本机音源记录：" + error.localizedDescription }
    }

    func connection(_ id: UUID) -> NASConnection? { connections.first { $0.id == id } }

    func addRadio(name: String, address: String) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw BiliError.message("请输入电台的音频播放地址。") }
        let audio = try ExternalAudio(title: name.trimmingCharacters(in: .whitespacesAndNewlines), url: url, kind: .radio)
        var next = snapshot
        guard !next.radios.contains(where: { $0.id == audio.id }) else { throw BiliError.message("这个电台已经添加。") }
        next.radios.append(audio); try save(next)
    }

    func addConnection(name: String, address: String, username: String, password: String) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw BiliError.message("请输入 WebDAV 地址。") }
        let connection = try NASConnection(name: name.trimmingCharacters(in: .whitespacesAndNewlines), baseURL: url, username: username)
        try NASCredentialStore.save(password, for: connection.id)
        do { var next = snapshot; next.connections.append(connection); try save(next) }
        catch { try? NASCredentialStore.delete(for: connection.id); throw error }
    }

    func removeRadio(_ audio: ExternalAudio) throws { var next = snapshot; next.radios.removeAll { $0.id == audio.id }; try save(next) }
    func removeConnection(_ connection: NASConnection) throws {
        var next = snapshot; next.connections.removeAll { $0.id == connection.id }; try save(next)
        try NASCredentialStore.delete(for: connection.id)
    }
    func removeFile(_ audio: ExternalAudio) throws {
        var next = snapshot; next.files.removeAll { $0.id == audio.id }; try save(next)
        // 导入目录只包含应用生成的副本，原 NAS/云盘文件不在此目录。
        if audio.url.deletingLastPathComponent().standardizedFileURL == directory.appendingPathComponent("Audio").standardizedFileURL {
            try FileManager.default.removeItem(at: audio.url)
        }
    }

    func importFiles(_ urls: [URL]) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let target = directory.appendingPathComponent("Audio", isDirectory: true)
        var copied: [ExternalAudio] = []
        do {
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let destination = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    let destination = target.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
                    var coordinatorError: NSError?
                    var copyError: Error?
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readable in
                        do { try FileManager.default.copyItem(at: readable, to: destination) }
                        catch { copyError = error }
                    }
                    if let error = coordinatorError ?? copyError as NSError? { try? FileManager.default.removeItem(at: destination); throw error }
                    return destination
                }.value
                copied.append(try ExternalAudio(title: url.deletingPathExtension().lastPathComponent, url: destination, kind: .file))
            }
            var next = snapshot; next.files += copied; try save(next)
        } catch {
            copied.forEach { try? FileManager.default.removeItem(at: $0.url) }
            self.error = "导入音频失败：" + error.localizedDescription
        }
    }

    private func save(_ next: Snapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: settings, options: .atomic)
        snapshot = next
    }
}
