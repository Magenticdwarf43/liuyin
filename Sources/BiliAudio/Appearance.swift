import BiliCore
import Combine
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

enum PlayerStyle {
    static let accent = Color(red: 0.86, green: 0.16, blue: 0.29)
}

@MainActor
final class AppAppearance: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var isBusy = false
    @Published var error: String?
    private let store: BackgroundImageStore

    init() {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("BiliAudio/Appearance", isDirectory: true)
        store = BackgroundImageStore(directory: directory)
        image = try? store.load()
    }

    func importFile(_ url: URL) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let store = store
            image = try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= BackgroundImageStore.maximumBytes else { throw BiliError.message("请选择小于 40 MB 的背景图片。") }
                return try store.save(Data(contentsOf: url, options: .mappedIfSafe))
            }.value
        } catch { self.error = error.localizedDescription }
    }

    func importData(_ data: Data) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let store = store
            image = try await Task.detached(priority: .userInitiated) { try store.save(data) }.value
        } catch { self.error = error.localizedDescription }
    }

    func restoreDefault() {
        guard !isBusy else { return }
        do { try store.reset(); image = nil }
        catch { self.error = error.localizedDescription }
    }
}

struct AppBackdrop: View {
    @EnvironmentObject private var appearance: AppAppearance
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(white: scheme == .dark ? 0.08 : 0.99)
                if !reduceTransparency {
                    if let image = appearance.image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                            .overlay(scheme == .dark ? Color.black.opacity(0.70) : Color.white.opacity(0.78))
                    }
                }
            }
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct AppearanceSettings: View {
    @EnvironmentObject private var appearance: AppAppearance
    @State private var showFiles = false
    #if os(iOS)
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    #endif

    var body: some View {
        Section("外观") {
            ZStack(alignment: .bottomLeading) {
                AppBackdrop()
                VStack(alignment: .leading, spacing: 5) {
                    Image(systemName: "music.note").font(.title)
                    Text("让音乐，有你的底色。").font(.headline)
                    Text(appearance.image == nil ? "默认 · 系统外观" : "自定义背景").font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }.frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 18))
            #if os(iOS)
            PhotosPicker(selection: $photo, matching: .images) { Label("从照片选择", systemImage: "photo") }
                .disabled(appearance.isBusy || loadingPhoto)
                .onChange(of: photo) { _, item in
                    guard let item else { return }
                    loadingPhoto = true
                    Task {
                        defer { loadingPhoto = false; photo = nil }
                        do {
                            guard let data = try await item.loadTransferable(type: Data.self) else { throw BiliError.message("未能读取照片，请重试。") }
                            await appearance.importData(data)
                        } catch { appearance.error = error.localizedDescription }
                    }
                }
            #endif
            Button { showFiles = true } label: { Label("选择背景图片", systemImage: "photo.badge.plus") }.disabled(appearance.isBusy)
            Button("恢复默认背景", role: .destructive) { appearance.restoreDefault() }.disabled(appearance.image == nil || appearance.isBusy)
            if appearance.isBusy { ProgressView("正在处理图片…") }
            Text("图片仅保存在这台设备，文字区域会自动柔化背景。").font(.caption).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): Task { await appearance.importFile(url) }
            case .failure(let error): appearance.error = error.localizedDescription
            }
        }
        .alert("背景图片", isPresented: Binding(get: { appearance.error != nil }, set: { if !$0 { appearance.error = nil } })) {
            Button("好") { appearance.error = nil }
        } message: { Text(appearance.error ?? "") }
    }
}
