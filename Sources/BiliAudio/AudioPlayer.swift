import AVFoundation
import BiliCore
import Combine
import MediaPlayer
import Observation
import OSLog

@MainActor @Observable
private final class PlaybackTimeline {
    var elapsed: Double = 0
    var duration: Double = 0
}

@MainActor
final class AudioPlayer: ObservableObject {
    @Published private(set) var queue = PlaybackQueue<PlaybackItem>()
    @Published private(set) var tracks: [AudioTrack] = []
    @Published private(set) var actualTrack: AudioTrack?
    @Published private(set) var preference: QualityPreference
    @Published private(set) var netEasePlayback: NetEasePlayback?
    // Progress changes only invalidate views that read the timeline.
    private let timeline = PlaybackTimeline()
    private(set) var elapsed: Double {
        get { timeline.elapsed }
        set { timeline.elapsed = newValue }
    }
    private(set) var duration: Double {
        get { timeline.duration }
        set { timeline.duration = newValue }
    }
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var isSwitching = false
    @Published private(set) var wantsPlayback = false
    @Published var error: String?

    let client: BiliClient
    let sources: SourceLibrary
    private let netEaseClient: NetEaseClient
    private let engine: AVPlayer
    private var currentSource: NativeAudioSource?
    private var transition: Task<Void, Never>?
    private var enqueueJobs: [UUID: Task<Void, Never>] = [:]
    private var pendingNonBiliItems: [(id: UUID, item: PlaybackItem)] = []
    private var enqueueTail: Task<Void, Never>?
    private var queueRevision = UUID()
    private var biliQueueRevision = UUID()
    private var generation = UUID()
    private var pendingVideoSelection: UUID?
    private var pendingCollectionSelection: LocalPlaylistTrack?
    private var pendingCollectionJobID: UUID?
    private var adaptive = AdaptiveQualityPolicy()
    private var loadedAt = Date.distantPast
    private var monitor: Task<Void, Never>?
    private struct Backup {
        let item: AVPlayerItem
        let source: NativeAudioSource?
        let track: AudioTrack
        let preference: QualityPreference
        let position: CMTime
    }
    private var rollback: Backup?
    private var failedAutomaticIDs: Set<Int> = []
    private var observations: [NSObjectProtocol] = []
    private var statusObservation: NSKeyValueObservation?
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    var current: PlaybackItem? { queue.current }
    var playbackMode: PlaybackMode { queue.mode }
    var qualityText: String {
        if let current, case .external = current { return current.isLive ? "实时音频" : "原始音质" }
        if case .netEase = current {
            guard let stream = netEasePlayback else { return "网易云音乐" }
            return (stream.isPreview ? "试听 · " : "") + (stream.bitrate > 0 ? "\(Int((Double(stream.bitrate) / 1000).rounded())) kbps" : "原始音质")
        }
        let label = actualTrack?.label ?? "等待播放"
        return preference == .automatic ? "自动 · \(label)" : label
    }

    init(client: BiliClient, sources: SourceLibrary, netEaseClient: NetEaseClient = NetEaseClient(), engine: AVPlayer = AVPlayer()) {
        self.client = client
        self.sources = sources
        self.netEaseClient = netEaseClient
        self.engine = engine
        let saved = UserDefaults.standard.integer(forKey: "audioQuality")
        preference = saved == 0 ? .automatic : .manual(saved)
        queue.setMode(PlaybackMode(rawValue: UserDefaults.standard.string(forKey: "playbackMode") ?? "") ?? .listLoop)
        observations.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, self.wantsPlayback, let item = note.object as? AVPlayerItem, item === self.engine.currentItem else { return }
                self.next(automatic: true)
            }
        })
        #if os(iOS)
        observations.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            Task { @MainActor in
                guard let self else { return }
                if kind == AVAudioSession.InterruptionType.began.rawValue { self.engine.pause() }
                else if options & AVAudioSession.InterruptionOptions.shouldResume.rawValue != 0, self.wantsPlayback { self.resume() }
            }
        })
        observations.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { Task { @MainActor in self?.pause() } }
        })
        #endif
        configureRemoteCommands()
    }

    deinit {
        transition?.cancel()
        enqueueJobs.values.forEach { $0.cancel() }
        monitor?.cancel()
        observations.forEach { NotificationCenter.default.removeObserver($0) }
        remoteTargets.forEach { $0.0.removeTarget($0.1) }
    }

    func play(_ video: Video) {
        transition?.cancel()
        invalidateEnqueues()
        let token = UUID(); generation = token
        pendingVideoSelection = token
        pendingCollectionSelection = nil
        wantsPlayback = true
        engine.pause(); engine.replaceCurrentItem(with: nil)
        currentSource?.cancel(); currentSource = nil
        rollback?.source?.cancel(); rollback = nil
        monitor?.cancel(); monitor = nil
        statusObservation = nil; actualTrack = nil; tracks = []
        isSwitching = false; isPlaying = false
        isLoading = true
        error = nil
        transition = Task { [weak self] in
            guard let self else { return }
            defer { if pendingVideoSelection == token { pendingVideoSelection = nil } }
            do {
                let parts = try await client.parts(for: video)
                try Task.checkCancellation()
                guard generation == token else { return }
                _ = queue.replace(parts.map(PlaybackItem.bilibili))
                await loadCurrent(token: token)
            } catch {
                guard generation == token else { return }
                isLoading = false
                pause()
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    func enqueue(_ video: Video) {
        let previous = enqueueTail
        let revision = queueRevision
        let biliRevision = biliQueueRevision
        let id = UUID()
        let task = Task { [weak self] in
            defer { self?.enqueueJobs.removeValue(forKey: id) }
            await previous?.value
            guard let self, queueRevision == revision, biliQueueRevision == biliRevision, !Task.isCancelled else { return }
            do {
                let parts = try await client.parts(for: video)
                try Task.checkCancellation()
                guard queueRevision == revision, biliQueueRevision == biliRevision else { return }
                queue.append(parts.map(PlaybackItem.bilibili))
            } catch {
                guard queueRevision == revision, biliQueueRevision == biliRevision, !Task.isCancelled else { return }
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
        enqueueJobs[id] = task; enqueueTail = task
    }

    func play(_ audio: ExternalAudio) { playItem(.external(audio)) }
    func play(_ song: NetEaseSong) { playItem(.netEase(song)) }

    func playPlaylist(_ entries: [LocalPlaylistTrack], startingAt index: Int = 0) {
        guard entries.indices.contains(index) else { return }
        startPlaylist(Array(entries[index...] + entries[..<index]))
    }

    func playPlaylist(startingAt entry: LocalPlaylistTrack, loadEntries: @escaping @MainActor () async throws -> [LocalPlaylistTrack]) {
        startPlaylist([], selection: entry, loadEntries: loadEntries)
    }

    private func startPlaylist(_ entries: [LocalPlaylistTrack], selection: LocalPlaylistTrack? = nil,
                               loadEntries: (@MainActor () async throws -> [LocalPlaylistTrack])? = nil) {
        stop()
        pendingCollectionSelection = selection
        wantsPlayback = true; isLoading = true; error = nil
        let revision = queueRevision
        let id = UUID()
        pendingCollectionJobID = loadEntries == nil ? nil : id
        var requests = entries.map { (id: UUID(), track: $0) }
        pendingNonBiliItems += requests.compactMap { request -> (id: UUID, item: PlaybackItem)? in
            if case .netEase(let song) = request.track { return (request.id, .netEase(song)) }; return nil
        }
        var pendingIDs = Set(requests.map(\.id))
        let task = Task { [weak self] in
            guard let self else { return }
            var didStart = false
            defer {
                enqueueJobs.removeValue(forKey: id)
                if pendingCollectionJobID == id { pendingCollectionJobID = nil }
                pendingNonBiliItems.removeAll { pendingIDs.contains($0.id) }
                if queueRevision == revision, !didStart { isLoading = false; pause() }
            }
            if let loadEntries, let selection {
                do {
                    let entries = try await loadEntries()
                    try Task.checkCancellation()
                    guard queueRevision == revision else { return }
                    guard let index = entries.firstIndex(where: { $0.id == selection.id }) else {
                        throw BiliError.message("这首歌曲已不在歌单中，请刷新后重试。")
                    }
                    requests = Array(entries[index...] + entries[..<index]).map { (id: UUID(), track: $0) }
                    pendingIDs = Set(requests.map(\.id))
                    pendingNonBiliItems += requests.compactMap { request in
                        if case .netEase(let song) = request.track { return (request.id, .netEase(song)) }; return nil
                    }
                    pendingCollectionSelection = nil
                    pendingCollectionJobID = nil
                } catch {
                    guard queueRevision == revision, !Task.isCancelled else { return }
                    pendingCollectionSelection = nil
                    pendingCollectionJobID = nil
                    if !(error is CancellationError) { self.error = error.localizedDescription }
                    return
                }
            }
            for request in requests {
                guard queueRevision == revision, !Task.isCancelled else { return }
                do {
                    let resolved: [PlaybackItem]
                    switch request.track {
                    case .bilibili(let video): resolved = try await client.parts(for: video).map(PlaybackItem.bilibili)
                    case .netEase(let song): resolved = [.netEase(song)]
                    }
                    try Task.checkCancellation()
                    guard queueRevision == revision else { return }
                    pendingNonBiliItems.removeAll { $0.id == request.id }
                    queue.append(resolved)
                    if !didStart { didStart = true; startCurrent() }
                } catch {
                    guard queueRevision == revision, !Task.isCancelled else { return }
                    if !(error is CancellationError) {
                        self.error = "部分本机歌单条目未能载入（\(request.track.title)）：" + error.localizedDescription
                    }
                }
            }
        }
        enqueueJobs[id] = task; enqueueTail = task
    }

    private func playItem(_ item: PlaybackItem) {
        transition?.cancel(); invalidateEnqueues()
        _ = queue.replace([item])
        wantsPlayback = true
        startCurrent()
    }

    func enqueue(_ audio: ExternalAudio) { enqueueItem(.external(audio)) }
    func enqueue(_ song: NetEaseSong) { enqueueItem(.netEase(song)) }

    private func enqueueItem(_ item: PlaybackItem) {
        let previous = enqueueTail
        let revision = queueRevision
        let id = UUID()
        pendingNonBiliItems.append((id, item))
        let task = Task { [weak self] in
            defer {
                self?.enqueueJobs.removeValue(forKey: id)
                self?.pendingNonBiliItems.removeAll { $0.id == id }
            }
            await previous?.value
            guard let self, queueRevision == revision, !Task.isCancelled else { return }
            queue.append([item])
        }
        enqueueJobs[id] = task; enqueueTail = task
    }

    private func invalidateEnqueues() {
        queueRevision = UUID()
        pendingCollectionSelection = nil
        pendingCollectionJobID = nil
        enqueueJobs.values.forEach { $0.cancel() }
        enqueueJobs.removeAll(); enqueueTail = nil; pendingNonBiliItems.removeAll()
    }

    func selectQueueItem(_ index: Int) {
        guard queue.select(index) else { return }
        wantsPlayback = true
        startCurrent()
    }

    func next(automatic: Bool = false) {
        let previous = current?.id
        guard let selected = queue.next(automatic: automatic) else { pause(); return }
        wantsPlayback = true
        if selected.id == previous, !selected.isLive, !isSwitching, engine.currentItem?.status == .readyToPlay {
            seek(0); resume()
        } else { startCurrent() }
    }

    func choosePlaybackMode(_ mode: PlaybackMode) {
        queue.setMode(mode)
        UserDefaults.standard.set(mode.rawValue, forKey: "playbackMode")
    }

    func previous() {
        if elapsed > 3 && current?.isLive != true { seek(0); return }
        guard queue.previous() != nil else { seek(0); return }
        wantsPlayback = true
        startCurrent()
    }

    func toggle() { wantsPlayback ? pause() : resume() }
    func pause() {
        wantsPlayback = false; engine.pause(); isPlaying = false
        monitor?.cancel(); monitor = nil
        if engine.currentTime().seconds.isFinite { elapsed = max(0, engine.currentTime().seconds) }
        updateNowPlaying()
    }
    func resume() {
        wantsPlayback = true
        if engine.currentItem == nil || engine.currentItem?.status == .failed { if current != nil && !isLoading { startCurrent() }; return }
        if duration > 0 && elapsed >= duration - 0.1 { seek(0) }
        do { try activateSession(); engine.play(); startMonitoring(); updateNowPlaying() }
        catch { self.error = error.localizedDescription }
    }

    func stop() {
        invalidateEnqueues()
        clearPlayback()
    }

    private func clearPlayback() {
        transition?.cancel(); generation = UUID(); pendingVideoSelection = nil; pendingCollectionSelection = nil
        pause(); engine.replaceCurrentItem(with: nil)
        currentSource?.cancel(); currentSource = nil
        rollback?.source?.cancel(); rollback = nil
        statusObservation = nil
        queue.clear(); tracks = []; actualTrack = nil
        netEasePlayback = nil
        elapsed = 0; duration = 0; isLoading = false; isSwitching = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func removeQueueItem(_ index: Int) {
        let removedCurrent = index == queue.index
        guard queue.remove(at: index), pendingVideoSelection == nil else { return }
        if current == nil { clearPlayback() }
        else if removedCurrent { startCurrent() }
    }

    func netEaseSessionChanged() {
        if case .netEase? = pendingCollectionSelection {
            if let id = pendingCollectionJobID { enqueueJobs[id]?.cancel() }
            clearPlayback()
            return
        }
        guard pendingVideoSelection == nil, current?.netEaseSong != nil else { return }
        transition?.cancel(); generation = UUID()
        pause(); engine.replaceCurrentItem(with: nil)
        currentSource?.cancel(); currentSource = nil
        statusObservation = nil; netEasePlayback = nil
        elapsed = 0; duration = current?.duration ?? 0
        isLoading = false; isSwitching = false
        updateNowPlaying()
    }

    func clearBilibili() {
        biliQueueRevision = UUID()
        if case .netEase? = pendingCollectionSelection { return }
        let wasLoading = isLoading
        transition?.cancel(); generation = UUID(); pendingVideoSelection = nil
        let remaining = queue.items.filter { if case .bilibili = $0 { return false }; return true } + pendingNonBiliItems.map(\.item)
        let selected = current
        invalidateEnqueues()
        if case .bilibili = selected { stop(); _ = queue.replace(remaining) }
        else if remaining.isEmpty { stop() }
        else {
            _ = queue.replace(remaining)
            if let selected, let index = remaining.firstIndex(where: { $0.id == selected.id }) { _ = queue.select(index) }
            isLoading = false
            if wasLoading { startCurrent() }
        }
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, duration > 0, !isSwitching, current?.isLive != true else { return }
        let position = min(max(0, seconds), duration)
        engine.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        elapsed = position
        updateNowPlaying()
    }

    func chooseQuality(_ next: QualityPreference) {
        guard !isSwitching else { return }
        let previous = preference
        preference = next
        adaptive = AdaptiveQualityPolicy()
        savePreference()
        guard let actualTrack else { if current != nil && !isLoading { startCurrent() }; return }
        guard let selected = QualityPolicy.select(tracks: tracks, preference: next, throughput: measuredThroughput) else {
            preference = previous; savePreference()
            error = "这个视频没有符合所选音质的音轨，请选择列表中的其他档位。"
            return
        }
        if selected.id != actualTrack.id { switchTrack(selected, rollbackPreference: previous) }
    }

    private func startCurrent() {
        pendingVideoSelection = nil
        transition?.cancel()
        let token = UUID(); generation = token
        isLoading = true; netEasePlayback = nil
        transition = Task { [weak self] in await self?.loadCurrent(token: token) }
    }

    private func loadCurrent(token: UUID) async {
        guard generation == token, !Task.isCancelled else { return }
        guard let part = current else { return }
        isLoading = true; isSwitching = false; error = nil
        engine.pause(); engine.replaceCurrentItem(with: nil)
        currentSource?.cancel(); currentSource = nil
        rollback?.source?.cancel(); rollback = nil
        failedAutomaticIDs = []
        statusObservation = nil; actualTrack = nil; tracks = []
        netEasePlayback = nil
        elapsed = 0; duration = part.duration
        do {
            if case .external(let audio) = part {
                try await loadExternal(audio, token: token)
                return
            }
            if case .netEase(let song) = part {
                let stream = try await netEaseClient.playback(for: song.id)
                try Task.checkCancellation()
                guard generation == token else { return }
                netEasePlayback = stream
                duration = stream.duration > 0 ? stream.duration : song.duration
                let source = try NativeAudioSource(netEaseURL: stream.url)
                try await install(source.asset, source: source, token: token)
                return
            }
            guard case .bilibili(let biliPart) = part else { return }
            let available = try await client.tracks(for: biliPart)
            try Task.checkCancellation()
            guard generation == token else { return }
            tracks = available.filter { $0.codec.isEmpty || AVURLAsset.isPlayableExtendedMIMEType("audio/mp4; codecs=\"\($0.codec)\"") }
            guard let track = QualityPolicy.select(tracks: tracks, preference: preference, throughput: nil) else { throw BiliError.message("当前视频没有符合音质偏好的兼容音轨，请从音质列表重新选择。") }
            let prepared = try await prepare(track)
            let item = prepared.item
            guard generation == token, !Task.isCancelled else { return }
            try activateSession()
            currentSource?.cancel(); currentSource = prepared.source
            engine.replaceCurrentItem(with: item)
            actualTrack = track
            observe(item)
            adaptive = AdaptiveQualityPolicy(); loadedAt = Date()
            if wantsPlayback { engine.play() }
            startMonitoring()
            isLoading = false
            updateNowPlaying()
        } catch {
            guard generation == token else { return }
            isLoading = false
            pause()
            let failure = error as NSError
            Logger(subsystem: "com.local.BiliAudio", category: "Playback").error("Audio load failed: \(failure.domain, privacy: .public) / \(failure.code)")
            if !(error is CancellationError) { self.error = error.localizedDescription }
        }
    }

    private func prepare(_ track: AudioTrack) async throws -> (item: AVPlayerItem, source: NativeAudioSource) {
        let source = track.source
        let asset = source.asset
        do {
            guard try await asset.load(.isPlayable) else { throw BiliError.message("设备无法播放这条音轨，请换一个音质档位。") }
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            try Task.checkCancellation()
            guard !audio.isEmpty, video.isEmpty else { throw BiliError.message("来源没有返回纯音频音轨，已停止播放。") }
            return (AVPlayerItem(asset: asset), source)
        } catch {
            if error is CancellationError { throw error }
            throw source.error ?? error
        }
    }

    private func loadExternal(_ audio: ExternalAudio, token: UUID) async throws {
        if audio.kind == .radio {
            let item = try await NativeRadioSource.prepare(url: audio.url)
            try install(item, source: nil, seconds: nil, token: token)
            return
        }
        let asset: AVURLAsset
        let source: NativeAudioSource?
        if audio.kind == .webDAV {
            guard let id = audio.connectionID, let connection = sources.connection(id) else { throw BiliError.message("NAS 连接已移除，请重新添加。") }
            let password = try NASCredentialStore.load(for: id)
            let authenticated = try NativeAudioSource(url: audio.url, connection: connection, password: password)
            source = authenticated; asset = authenticated.asset
        } else {
            source = nil; asset = AVURLAsset(url: audio.url)
        }
        try await install(asset, source: source, token: token)
    }

    private func install(_ asset: AVURLAsset, source: NativeAudioSource?, token: UUID) async throws {
        do {
            guard try await asset.load(.isPlayable) else { throw BiliError.message("无法播放这条音频，请检查网络、音频格式或换一首重试。") }
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            try Task.checkCancellation()
            guard generation == token else { return }
            guard !audioTracks.isEmpty, videoTracks.isEmpty else { throw BiliError.message("这个地址没有返回可用的纯音频。") }
            let seconds = try? await asset.load(.duration).seconds
            try Task.checkCancellation()
            guard generation == token else { return }
            try install(AVPlayerItem(asset: asset), source: source, seconds: seconds, token: token)
        } catch {
            if error is CancellationError { throw error }
            throw source?.error ?? error
        }
    }

    private func install(_ item: AVPlayerItem, source: NativeAudioSource?, seconds: Double?, token: UUID) throws {
        try Task.checkCancellation()
        guard generation == token else { return }
        try activateSession()
        currentSource = source
        engine.replaceCurrentItem(with: item); observe(item)
        if let seconds, seconds.isFinite, seconds > 0 { duration = seconds }
        guard generation == token, !Task.isCancelled else { return }
        if wantsPlayback { engine.play() }
        isLoading = false; startMonitoring(); updateNowPlaying()
    }

    private func switchTrack(_ track: AudioTrack, rollbackPreference: QualityPreference) {
        guard let original = engine.currentItem, let originalTrack = actualTrack else { return }
        let originalSource = currentSource
        let backup = rollback ?? Backup(item: original, source: originalSource, track: originalTrack, preference: rollbackPreference, position: engine.currentTime())
        transition?.cancel()
        let token = UUID(); generation = token
        isSwitching = true
        transition = Task { [weak self] in
            guard let self else { return }
            var position = engine.currentTime()
            var replaced = false
            do {
                let prepared = try await prepare(track)
                let item = prepared.item
                guard generation == token, !Task.isCancelled else { return }
                position = engine.currentTime()
                statusObservation = nil
                currentSource = prepared.source
                rollback = backup
                replaced = true
                engine.replaceCurrentItem(with: item)
                if originalSource !== backup.source { originalSource?.cancel() }
                let succeeded = await engine.seek(to: position, toleranceBefore: .zero, toleranceAfter: .zero)
                guard generation == token, !Task.isCancelled else { return }
                guard succeeded, item.status != .failed else { throw BiliError.message("音质切换失败，已恢复原音轨。") }
                actualTrack = track; observe(item); loadedAt = Date()
                if wantsPlayback { engine.play() }
                isSwitching = false
                startMonitoring()
                updateNowPlaying()
            } catch {
                guard generation == token else { return }
                failedAutomaticIDs.insert(track.id)
                if replaced { await restore(backup, at: position, token: token) }
                else {
                    preference = rollbackPreference; savePreference(); isSwitching = false
                    self.error = "该音轨暂时无法加载，继续播放原音质。"
                }
            }
        }
    }

    private func restore(_ backup: Backup, at position: CMTime, token: UUID) async {
        rollback = nil; statusObservation = nil; isSwitching = true
        if currentSource !== backup.source { currentSource?.cancel() }
        currentSource = backup.source
        engine.replaceCurrentItem(with: backup.item)
        let target = position.seconds.isFinite ? position : backup.position
        _ = await engine.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        guard generation == token, !Task.isCancelled else { return }
        actualTrack = backup.track; preference = backup.preference; savePreference()
        observe(backup.item); isSwitching = false; loadedAt = Date()
        if wantsPlayback { engine.play(); startMonitoring() }
        error = "音质切换未能完成，已恢复上一次成功播放的音轨。"
        updateNowPlaying()
    }

    private var measuredThroughput: Double? {
        if let measured = currentSource?.throughput { return measured }
        guard let rate = engine.currentItem?.accessLog()?.events.last?.observedBitrate, rate.isFinite, rate > 0 else { return nil }
        return rate
    }

    private func tick(_ time: CMTime) {
        if time.seconds.isFinite { elapsed = max(0, time.seconds) }
        if let seconds = engine.currentItem?.duration.seconds, seconds.isFinite, seconds > 0 { duration = seconds }
        let playing = engine.timeControlStatus == .playing
        if isPlaying != playing { isPlaying = playing }
        if isPlaying && !isSwitching, let backup = rollback {
            if backup.source !== currentSource { backup.source?.cancel() }
            rollback = nil
        }
        updateNowPlaying()
        guard preference == .automatic, wantsPlayback, !isLoading, !isSwitching,
              Date().timeIntervalSince(loadedAt) >= 5, duration - elapsed > 5,
              let item = engine.currentItem, let actualTrack else { return }
        let end = item.loadedTimeRanges.map(\.timeRangeValue).filter { $0.start.seconds <= elapsed + 0.1 && $0.end.seconds >= elapsed }.map { $0.end.seconds }.filter(\.isFinite).max() ?? elapsed
        if let next = adaptive.recommend(tracks: tracks.filter { !failedAutomaticIDs.contains($0.id) }, current: actualTrack, buffered: max(0, end - elapsed), throughput: measuredThroughput, stalled: engine.timeControlStatus == .waitingToPlayAtSpecifiedRate, now: ProcessInfo.processInfo.systemUptime) {
            switchTrack(next, rollbackPreference: preference)
        }
    }

    private func observe(_ item: AVPlayerItem) {
        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, item === self.engine.currentItem, item.status == .failed else { return }
                if let track = self.actualTrack { self.failedAutomaticIDs.insert(track.id) }
                if let backup = self.rollback {
                    self.transition?.cancel()
                    let token = UUID(); self.generation = token
                    let position = self.engine.currentTime()
                    self.transition = Task { [weak self] in await self?.restore(backup, at: position, token: token) }
                } else {
                    self.pause(); self.engine.replaceCurrentItem(with: nil)
                    self.currentSource?.cancel(); self.currentSource = nil; self.actualTrack = nil
                    self.error = "音轨加载失败，请重试播放，或选择其他音质。"
                }
            }
        }
    }

    private func startMonitoring() {
        guard monitor == nil, wantsPlayback else { return }
        // 媒体进度在卡顿时停止，使用单调时钟继续检查缓冲和降档。
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                if let time = self?.engine.currentTime() { self?.tick(time) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func activateSession() throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private func savePreference() {
        if case let .manual(id) = preference { UserDefaults.standard.set(id, forKey: "audioQuality") }
        else { UserDefaults.standard.set(0, forKey: "audioQuality") }
    }

    private func updateNowPlaying() {
        guard let current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: engine.rate,
            MPNowPlayingInfoPropertyIsLiveStream: current.isLive,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        #if os(macOS)
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
        #endif
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Void) {
            let target = command.addTarget { _ in Task { @MainActor in action() }; return .success }
            remoteTargets.append((command, target))
        }
        bind(center.playCommand) { [weak self] in self?.resume() }
        bind(center.pauseCommand) { [weak self] in self?.pause() }
        bind(center.togglePlayPauseCommand) { [weak self] in self?.toggle() }
        bind(center.nextTrackCommand) { [weak self] in self?.next() }
        bind(center.previousTrackCommand) { [weak self] in self?.previous() }
        let target = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(event.positionTime) }
            return .success
        }
        remoteTargets.append((center.changePlaybackPositionCommand, target))
    }
}
