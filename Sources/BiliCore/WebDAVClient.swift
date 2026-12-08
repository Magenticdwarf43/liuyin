import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import Darwin

public struct NASConnection: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let baseURL: URL
    public let username: String

    public init(id: UUID = UUID(), name: String, baseURL: URL, username: String) throws {
        guard var components = Self.components(baseURL), let scheme = components.scheme?.lowercased(),
              scheme == "https" || (scheme == "http" && Self.isLocalHost(components.host!)) else {
            throw BiliError.message("请输入有效的 HTTPS WebDAV 地址；HTTP 仅限本机或局域网地址。")
        }
        if !components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath += "/" }
        guard let normalized = components.url else { throw BiliError.message("NAS 目录地址无效。") }
        self.id = id
        self.name = name
        self.baseURL = normalized
        self.username = username
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: values.decode(UUID.self, forKey: .id), name: values.decode(String.self, forKey: .name), baseURL: values.decode(URL.self, forKey: .baseURL), username: values.decode(String.self, forKey: .username))
    }

    public func permits(_ url: URL) -> Bool {
        guard let candidate = Self.components(url), let base = Self.components(baseURL),
              candidate.scheme?.lowercased() == base.scheme?.lowercased(),
              candidate.host?.lowercased() == base.host?.lowercased(),
              Self.port(candidate) == Self.port(base),
              let path = candidate.percentEncodedPath.removingPercentEncoding,
              let basePath = base.percentEncodedPath.removingPercentEncoding else { return false }
        return path == String(basePath.dropLast()) || path.hasPrefix(basePath)
    }

    private enum CodingKeys: String, CodingKey { case id, name, baseURL, username }

    private static func port(_ value: URLComponents) -> Int { value.port ?? (value.scheme?.lowercased() == "https" ? 443 : 80) }

    private static func components(_ url: URL) -> URLComponents? {
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let host = value.host, !host.isEmpty, let scheme = value.scheme, ["http", "https"].contains(scheme.lowercased()),
              value.user == nil, value.password == nil, value.query == nil, value.fragment == nil,
              value.port.map({ (1...65535).contains($0) }) ?? true,
              let path = value.percentEncodedPath.removingPercentEncoding,
              !path.contains("\\"), !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        // Reject ambiguous encodings that servers could decode as a different directory boundary.
        let encoded = value.percentEncodedPath.lowercased()
        let decoded = path.lowercased()
        guard !["%2f", "%5c", "%00"].contains(where: { encoded.contains($0) }),
              !["%2e", "%2f", "%5c", "%00"].contains(where: { decoded.contains($0) }) else { return nil }
        return value
    }

    private static func isLocalHost(_ value: String) -> Bool {
        var host = value.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".local") { return true }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let address = UInt32(bigEndian: ipv4.s_addr)
            return address >> 24 == 10 || address >> 24 == 127 || address >> 20 == 0xAC1 || address >> 16 == 0xC0A8
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, host, &ipv6) == 1 else { return false }
        return withUnsafeBytes(of: &ipv6) { bytes in
            (bytes[0] & 0xFE) == 0xFC || (bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1)
        }
    }
}

public struct DAVItem: Identifiable, Equatable, Sendable {
    public var id: String { url.absoluteString }
    public let url: URL
    public let name: String
    public let isDirectory: Bool

    public init(url: URL, name: String, isDirectory: Bool) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
    }
}

public actor WebDAVClient {
    private let connection: NASConnection
    private let authorization: String
    private let session: URLSession
    private static let maximumXMLSize = 4 * 1024 * 1024
    private static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "aiff", "aif", "ogg", "opus"]

    public init(connection: NASConnection, password: String) {
        self.connection = connection
        authorization = "Basic " + Data("\(connection.username):\(password)".utf8).base64EncodedString()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 45
        session = URLSession(configuration: configuration, delegate: DAVRedirectGuard(connection: connection, authorization: authorization), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func list(_ url: URL? = nil) async throws -> [DAVItem] {
        let requestedURL = url ?? connection.baseURL
        guard connection.permits(requestedURL) else { throw BiliError.message("只能浏览已配置 NAS 的目录。") }
        let directoryURL = requestedURL.hasDirectoryPath ? requestedURL : requestedURL.appendingPathComponent("", isDirectory: true)
        var request = URLRequest(url: directoryURL)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/></d:prop></d:propfind>"#.utf8)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, let finalURL = response.url, connection.permits(finalURL) else {
                throw BiliError.message("NAS 返回了无法识别的响应。")
            }
            if response.statusCode == 401 || response.statusCode == 403 { throw BiliError.message("NAS 账号、密码或目录权限不正确，请检查后重试。") }
            guard response.statusCode == 207 || response.statusCode == 200 else { throw BiliError.message("NAS 目录读取失败（HTTP \(response.statusCode)）。请确认已启用 WebDAV。") }
            guard response.expectedContentLength <= Self.maximumXMLSize else { throw BiliError.message("NAS 目录内容过大，请选择更小的音乐目录。") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < Self.maximumXMLSize else { throw BiliError.message("NAS 目录内容过大，请选择更小的音乐目录。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try Self.parse(data, requestedURL: finalURL, connection: connection)
        } catch is CancellationError { throw CancellationError() }
        catch let error as BiliError { throw error }
        catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw BiliError.message("无法连接 NAS，请检查网络、WebDAV 地址及服务器证书。")
        }
    }

    static func parse(_ data: Data, requestedURL: URL, connection: NASConnection) throws -> [DAVItem] {
        guard data.count <= maximumXMLSize, connection.permits(requestedURL) else { throw BiliError.message("NAS 目录内容无效或过大。") }
        // XMLParser skips declaration callbacks when entity resolution is disabled; reject DTDs before parsing, including UTF-16/32.
        guard data.filter({ $0 != 0 }).range(of: Data("<!DOCTYPE".utf8)) == nil else { throw BiliError.message("NAS 目录 XML 不能包含实体声明。") }
        let delegate = DAVXMLParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), delegate.isMultistatus, !delegate.hasEntityDeclaration else { throw BiliError.message("NAS 返回的 WebDAV 目录格式无效。") }
        let requestedPath = requestedURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var seen = Set<String>()
        return delegate.responses.compactMap { response -> DAVItem? in
            guard response.succeeded, let href = response.href,
                  let url = URL(string: href, relativeTo: requestedURL)?.absoluteURL, connection.permits(url) else { return nil }
            let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard path != requestedPath,
                  url.deletingLastPathComponent().path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == requestedPath,
                  response.isDirectory || audioExtensions.contains(url.pathExtension.lowercased()),
                  seen.insert(url.absoluteString).inserted else { return nil }
            let name = response.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return DAVItem(url: url, name: name?.isEmpty == false ? name! : url.lastPathComponent, isDirectory: response.isDirectory)
        }.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

private final class DAVRedirectGuard: NSObject, URLSessionTaskDelegate {
    let connection: NASConnection
    let authorization: String
    init(connection: NASConnection, authorization: String) { self.connection = connection; self.authorization = authorization }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, connection.permits(url) else { completionHandler(nil); return }
        var next = request
        next.httpMethod = "PROPFIND"
        next.httpBody = task.originalRequest?.httpBody
        next.setValue("1", forHTTPHeaderField: "Depth")
        next.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        next.setValue(authorization, forHTTPHeaderField: "Authorization")
        completionHandler(next)
    }
}

private final class DAVXMLParser: NSObject, XMLParserDelegate {
    struct Response {
        var href: String?
        var name: String?
        var isDirectory = false
        var succeeded = false
    }
    var responses: [Response] = []
    var isMultistatus = false
    var hasEntityDeclaration = false
    private var response: Response?
    private var propertyName: String?
    private var propertyDirectory = false
    private var propertyStatus = false
    private var stack: [(name: String, namespace: String)] = []
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        stack.append((elementName, namespaceURI ?? ""))
        text = ""
        guard namespaceURI == "DAV:" else { return }
        if stack.count == 1 { isMultistatus = elementName == "multistatus" }
        if elementName == "response", stack.count == 2 { response = Response() }
        if elementName == "propstat", response != nil { propertyName = nil; propertyDirectory = false; propertyStatus = false }
        if elementName == "collection", stack.contains(where: { $0.name == "resourcetype" && $0.namespace == "DAV:" }) { propertyDirectory = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        defer { stack.removeLast(); text = "" }
        guard namespaceURI == "DAV:", response != nil else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if elementName == "href", stack.count == 3 { response?.href = value }
        if elementName == "displayname", stack.contains(where: { $0.name == "propstat" && $0.namespace == "DAV:" }) { propertyName = value }
        if elementName == "status", stack.last?.name == "status", stack.dropLast().last?.name == "propstat" { propertyStatus = value.split(whereSeparator: { $0.isWhitespace }).dropFirst().first == "200" }
        if elementName == "propstat", propertyStatus {
            response?.succeeded = true
            if let propertyName { response?.name = propertyName }
            if propertyDirectory { response?.isDirectory = true }
        }
        if elementName == "response", stack.count == 2, let completed = response { responses.append(completed); response = nil }
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { rejectEntities(parser) }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { rejectEntities(parser) }
    private func rejectEntities(_ parser: XMLParser) { hasEntityDeclaration = true; parser.abortParsing() }
}
