import AVFoundation
import Foundation
import UniformTypeIdentifiers

public extension AudioTrack {
    @MainActor var source: NativeAudioSource { NativeAudioSource(track: self) }
}

@MainActor
public final class NativeAudioSource {
    public let asset: AVURLAsset
    private let loader: AudioResourceLoader
    public var throughput: Double? { loader.throughput }
    public var error: Error? { loader.error }

    public convenience init(track: AudioTrack) {
        self.init(origin: track.url, type: .mpeg4Audio, headers: ["Referer": "https://www.bilibili.com/"], connection: nil)
    }
    public convenience init(url: URL, connection: NASConnection, password: String) throws {
        guard connection.permits(url) else { throw BiliError.message("音频地址不属于所选 NAS。") }
        let token = Data("\(connection.username):\(password)".utf8).base64EncodedString()
        self.init(origin: url, type: UTType(filenameExtension: url.pathExtension) ?? .audio, headers: ["Authorization": "Basic \(token)"], connection: connection)
    }
    public convenience init(netEaseURL: URL) throws {
        try self.init(netEaseURL: netEaseURL, configuration: .ephemeral)
    }
    convenience init(netEaseURL: URL, configuration: URLSessionConfiguration) throws {
        guard NetEaseClient.permitsMediaURL(netEaseURL) else { throw BiliError.message("网易云音频地址无效。") }
        self.init(origin: netEaseURL, type: UTType(filenameExtension: netEaseURL.pathExtension) ?? .audio,
                  headers: [:], connection: nil, netEase: true, configuration: configuration)
    }
    private init(origin: URL, type: UTType, headers: [String: String], connection: NASConnection?, netEase: Bool = false, configuration: URLSessionConfiguration = .ephemeral) {
        loader = AudioResourceLoader(origin: origin, type: type, headers: headers, connection: connection, netEase: netEase, configuration: configuration)
        let virtual = URL(string: "biliaudio://\(UUID().uuidString)/audio")!.appendingPathExtension(origin.pathExtension.isEmpty ? "m4a" : origin.pathExtension)
        let options = type.preferredMIMEType.map { [AVURLAssetOverrideMIMETypeKey: $0] }
        asset = AVURLAsset(url: virtual, options: options)
        asset.resourceLoader.setDelegate(loader, queue: .main)
    }
    public func cancel() { loader.cancel() }
}

private final class AudioResourceLoader: NSObject, AVAssetResourceLoaderDelegate {
    private final class Transfer {
        let loading: AVAssetResourceLoadingRequest
        let task: URLSessionDataTask
        let requestedOffset: Int64
        var remaining: Int64?
        var responseOffset: Int64 = 0
        var received: Int64 = 0
        let started = ProcessInfo.processInfo.systemUptime
        init(loading: AVAssetResourceLoadingRequest, task: URLSessionDataTask, offset: Int64, remaining: Int64?) {
            self.loading = loading; self.task = task; requestedOffset = offset; self.remaining = remaining
        }
    }

    private let origin: URL
    private let type: UTType
    private let headers: [String: String]
    private let connection: NASConnection?
    private let netEase: Bool
    private var session: URLSession!
    private var transfers: [Int: Transfer] = [:]
    private(set) var throughput: Double?
    private(set) var error: Error?

    init(origin: URL, type: UTType, headers: [String: String], connection: NASConnection?, netEase: Bool, configuration: URLSessionConfiguration) {
        self.origin = origin
        self.type = type; self.headers = headers; self.connection = connection; self.netEase = netEase
        super.init()
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.allowsCellularAccess = true
        configuration.timeoutIntervalForRequest = 20
        session = URLSession(configuration: configuration, delegate: AudioNetworkDelegate(owner: self), delegateQueue: .main)
    }
    deinit { session.invalidateAndCancel() }

    func cancel() {
        for transfer in transfers.values {
            transfer.task.cancel()
            if !transfer.loading.isCancelled { transfer.loading.finishLoading(with: URLError(.cancelled)) }
        }
        transfers.removeAll()
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let dataRequest = loadingRequest.dataRequest
        let offset = max(dataRequest?.currentOffset ?? 0, dataRequest?.requestedOffset ?? 0)
        let length = Int64(dataRequest?.requestedLength ?? 2)
        guard offset >= 0, length > 0, !offset.addingReportingOverflow(length).overflow else {
            loadingRequest.finishLoading(with: BiliError.message("无效的音频读取范围。")); return true
        }
        var request = URLRequest(url: origin)
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let all = dataRequest?.requestsAllDataToEndOfResource == true
        request.setValue(all ? "bytes=\(offset)-" : "bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        transfers[task.taskIdentifier] = Transfer(loading: loadingRequest, task: task, offset: offset, remaining: all ? nil : length)
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        let identifiers = transfers.filter { $0.value.loading === loadingRequest }.map(\.key)
        for id in identifiers { transfers.removeValue(forKey: id)?.task.cancel() }
    }

    func received(_ response: URLResponse, task: URLSessionDataTask) -> Bool {
        guard let transfer = transfers[task.taskIdentifier], let http = response as? HTTPURLResponse else { return false }
        do {
            if netEase, response.url.map(NetEaseClient.permitsMediaURL) != true { throw BiliError.message("网易云音频来源发生变化，已停止读取。") }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw BiliError.message("音频服务器拒绝访问（HTTP \(http.statusCode)）。请在来源平台确认播放权限，或稍后重试。")
            }
            let range = try AudioHTTPRange(status: http.statusCode, contentRange: http.value(forHTTPHeaderField: "Content-Range"), contentLength: http.expectedContentLength)
            guard http.statusCode != 206 || range.offset == transfer.requestedOffset else { throw BiliError.message("音频分段起点不匹配。") }
            transfer.responseOffset = range.offset
            if let information = transfer.loading.contentInformationRequest {
                let type = self.type.identifier
                let allowed = information.allowedContentTypes ?? []
                information.contentType = allowed.isEmpty || allowed.contains(type) ? type : allowed.first
                information.contentLength = range.totalLength
                information.isByteRangeAccessSupported = http.statusCode == 206
            }
            if transfer.loading.dataRequest == nil { finish(task: task, error: nil); task.cancel(); return false }
            return true
        } catch { finish(task: task, error: error); return false }
    }

    func received(_ data: Data, task: URLSessionDataTask) {
        guard let transfer = transfers[task.taskIdentifier], !transfer.loading.isCancelled else { task.cancel(); return }
        let chunkOffset = transfer.responseOffset + transfer.received
        let wanted = transfer.loading.dataRequest?.currentOffset ?? transfer.requestedOffset
        let output = AudioHTTPRange.bytesToSend(data, offset: chunkOffset, requestedOffset: max(wanted, transfer.requestedOffset), remaining: transfer.remaining)
        transfer.received += Int64(data.count)
        if !output.isEmpty {
            transfer.loading.dataRequest?.respond(with: output)
            if let remaining = transfer.remaining { transfer.remaining = remaining - Int64(output.count) }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - transfer.started
        if transfer.received >= 32768 && elapsed >= 0.1 {
            let measured = Double(transfer.received) * 8 / elapsed
            throughput = throughput.map { $0 * 0.7 + measured * 0.3 } ?? measured
        }
        if transfer.remaining == 0 { finish(task: task, error: nil); task.cancel() }
    }

    func finish(task: URLSessionTask, error: Error?) {
        guard let transfer = transfers.removeValue(forKey: task.taskIdentifier), !transfer.loading.isCancelled else { return }
        if let error {
            let failure = error as NSError
            let reported = error as? BiliError ?? BiliError.message("音频读取失败（\(failure.domain)，\(failure.code)），请重试。")
            self.error = reported
            transfer.loading.finishLoading(with: reported)
        } else if transfer.loading.dataRequest != nil, let remaining = transfer.remaining, remaining > 0 {
            let reported = BiliError.message("音频分段提前结束，请重试。")
            self.error = reported
            transfer.loading.finishLoading(with: reported)
        } else { transfer.loading.finishLoading() }
    }

    // 两种回调都固定在主队列，避免跨线程操作 loading request。
    private final class AudioNetworkDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        weak var owner: AudioResourceLoader?
        init(owner: AudioResourceLoader) { self.owner = owner }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            completionHandler(owner?.received(response, task: dataTask) == true ? .allow : .cancel)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { owner?.received(data, task: dataTask) }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { owner?.finish(task: task, error: error) }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let owner, let url = request.url,
                  owner.connection.map({ $0.permits(url) }) ?? (owner.netEase ? NetEaseClient.permitsMediaURL(url) : url.scheme == "https") else {
                self.owner?.finish(task: task, error: BiliError.message("音频重定向超出允许的来源。"))
                task.cancel(); completionHandler(nil); return
            }
            var clean = URLRequest(url: url)
            clean.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            for (name, value) in owner.headers { clean.setValue(value, forHTTPHeaderField: name) }
            clean.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            clean.setValue(task.originalRequest?.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
            completionHandler(clean)
        }
    }
}
