import Foundation
import Network
import XCTest
@testable import BiliCore

final class WebDAVTests: XCTestCase {
    func testConnectionAllowsHTTPSAndOnlyExplicitLocalHTTPHosts() throws {
        let allowed = ["https://nas.example.com/Music", "http://localhost:5005/Music", "http://diskstation.local/Music", "http://192.168.1.8:5005/Music", "http://10.3.0.1/", "http://172.16.4.2/", "http://127.0.0.1/", "http://[::1]/", "http://[fd12:3456::1]/"]
        for value in allowed {
            let connection = try NASConnection(name: "NAS", baseURL: URL(string: value)!, username: "music")
            XCTAssertTrue(connection.baseURL.absoluteString.hasSuffix("/"), value)
        }
        let rejected = ["http://nas.example.com/Music", "http://192.168.1.8.example.com/", "http://172.32.0.1/", "http://169.254.1.2/", "http://[fe80::1]/", "ftp://192.168.1.2/", "https://user:secret@nas.example.com/", "https://nas.example.com/?token=secret", "https://nas.example.com/#secret", "https://nas.example.com/Music/%2e%2e/", "https://nas.example.com/Music%2fprivate/"]
        for value in rejected {
            XCTAssertThrowsError(try NASConnection(name: "NAS", baseURL: URL(string: value)!, username: "music"), value)
        }
    }

    func testDecodedConnectionCannotBypassURLValidation() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"NAS","baseURL":"http://public.example/Music/","username":"music"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(NASConnection.self, from: Data(json.utf8)))
        let connection = try connection()
        let encoded = try JSONEncoder().encode(connection)
        XCTAssertEqual(try JSONDecoder().decode(NASConnection.self, from: encoded), connection)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("password"))
    }

    func testScopeRequiresSameOriginAndBasePath() throws {
        let connection = try connection()
        for value in ["https://nas.example.com/Music/", "https://nas.example.com:443/Music/Album/", "https://nas.example.com/Music/Piano%20One.mp3"] {
            XCTAssertTrue(connection.permits(URL(string: value)!), value)
        }
        for value in ["http://nas.example.com/Music/", "https://other.example/Music/", "https://nas.example.com:444/Music/", "https://nas.example.com/Music-old/", "https://nas.example.com/Private/", "https://nas.example.com/Music/%2e%2e/Private/", "https://nas.example.com/Music/%252e%252e/Private/", "https://nas.example.com/Music/Album%2f..%2fPrivate/", "https://user:secret@nas.example.com/Music/", "https://nas.example.com/Music/?secret=1", "https://nas.example.com/Music/#secret"] {
            XCTAssertFalse(connection.permits(URL(string: value)!), value)
        }
    }

    func testMultistatusKeepsAudioAndCollectionsAndUsesSuccessfulProperties() throws {
        let connection = try connection()
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <x:multistatus xmlns:x="DAV:">
          <x:response><x:href>/Music/</x:href><x:propstat><x:prop><x:resourcetype><x:collection/></x:resourcetype></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>z-folder/</x:href><x:propstat><x:prop><x:displayname>Zeta folder</x:displayname><x:resourcetype><x:collection/></x:resourcetype></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>Alpha/</x:href><x:propstat><x:prop><x:resourcetype><x:collection/></x:resourcetype></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>Piano%20One.MP3</x:href><x:propstat><x:prop><x:displayname>Wrong name</x:displayname><x:resourcetype><x:collection/></x:resourcetype></x:prop><x:status>HTTP/1.1 404 Not Found</x:status></x:propstat><x:propstat><x:prop><x:displayname>Piano &amp; One</x:displayname><x:resourcetype/></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>https://nas.example.com:443/Music/second.flac</x:href><x:propstat><x:prop><x:resourcetype/></x:prop><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>movie.mp4</x:href><x:propstat><x:prop/><x:status>HTTP/1.1 200 OK</x:status></x:propstat></x:response>
          <x:response><x:href>missing.mp3</x:href><x:propstat><x:prop/><x:status>HTTP/1.1 404 Not Found</x:status></x:propstat></x:response>
        </x:multistatus>
        """
        let items = try WebDAVClient.parse(Data(xml.utf8), requestedURL: connection.baseURL, connection: connection)
        XCTAssertEqual(items.map(\.name), ["Alpha", "Zeta folder", "Piano & One", "second.flac"])
        XCTAssertEqual(items.map(\.isDirectory), [true, true, false, false])
        XCTAssertEqual(items[2].url.absoluteString, "https://nas.example.com/Music/Piano%20One.MP3")
        XCTAssertEqual(items[2].id, "https://nas.example.com/Music/Piano%20One.MP3")
    }

    func testMultistatusFiltersEscapingHrefsAndNonChildren() throws {
        let connection = try connection()
        let hrefs = ["https://evil.example/Music/leak.mp3", "http://nas.example.com/Music/leak.mp3", "https://nas.example.com:444/Music/leak.mp3", "/Music-other/leak.mp3", "../Private/leak.mp3", "%2e%2e/Private/leak.mp3", "https://user:secret@nas.example.com/Music/leak.mp3", "song.mp3?token=secret", "Album/deep.mp3", "okay.opus"]
        let xml = "<multistatus xmlns=\"DAV:\">" + hrefs.map { "<response><href>\($0)</href><propstat><prop/><status>HTTP/1.1 200 OK</status></propstat></response>" }.joined() + "</multistatus>"
        let items = try WebDAVClient.parse(Data(xml.utf8), requestedURL: connection.baseURL, connection: connection)
        XCTAssertEqual(items.map(\.name), ["okay.opus"])
    }

    func testParserRejectsMalformedXMLAndEntityDeclarations() throws {
        let connection = try connection()
        for xml in ["<multistatus xmlns=\"DAV:\"><response>", "<html><body>Login required</body></html>", "<!DOCTYPE multistatus [<!ENTITY secret SYSTEM 'file:///not-a-real-file'>]><multistatus xmlns=\"DAV:\">&secret;</multistatus>"] {
            XCTAssertThrowsError(try WebDAVClient.parse(Data(xml.utf8), requestedURL: connection.baseURL, connection: connection), xml)
        }
        let utf16XML = "<!DOCTYPE multistatus [<!ENTITY secret SYSTEM 'file:///not-a-real-file'>]><multistatus xmlns=\"DAV:\">&secret;</multistatus>"
        XCTAssertThrowsError(try WebDAVClient.parse(utf16XML.data(using: .utf16)!, requestedURL: connection.baseURL, connection: connection))
    }

    func testBrowseRejectsOutOfScopeURLBeforeNetwork() async throws {
        let client = WebDAVClient(connection: try connection(), password: "not-a-real-password")
        do {
            _ = try await client.list(URL(string: "https://evil.example/Music/")!)
            XCTFail("Browsing outside the configured NAS must fail")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("evil.example"))
            XCTAssertTrue(error.localizedDescription.contains("目录"))
        }
    }

    func testBrowseSendsAuthenticatedDepthOnePropfind() async throws {
        let server = try DAVLoopbackServer { request in
            XCTAssertTrue(request.hasPrefix("PROPFIND /Music/ HTTP/1.1\r\n"))
            XCTAssertTrue(request.lowercased().contains("depth: 1\r\n"))
            XCTAssertTrue(request.contains("Authorization: Basic bXVzaWM6Zml4dHVyZQ==\r\n"))
            return (207, [:], "<multistatus xmlns=\"DAV:\"><response><href>song.m4a</href><propstat><prop/><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>")
        }
        defer { server.stop() }
        let connection = try NASConnection(name: "Fixture", baseURL: server.url, username: "music")
        let items = try await WebDAVClient(connection: connection, password: "fixture").list()
        XCTAssertEqual(items.map(\.name), ["song.m4a"])
    }

    func testBrowseRefusesRedirectToAnotherPortWithoutSendingCredentials() async throws {
        let destination = try DAVLoopbackServer { _ in
            XCTFail("A cross-origin redirect must never receive a request")
            return (200, [:], "")
        }
        defer { destination.stop() }
        let origin = try DAVLoopbackServer { _ in (302, ["Location": destination.url.absoluteString], "") }
        defer { origin.stop() }
        let connection = try NASConnection(name: "Fixture", baseURL: origin.url, username: "music")
        do {
            _ = try await WebDAVClient(connection: connection, password: "fixture").list()
            XCTFail("A redirect outside this NAS must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("302"))
            XCTAssertFalse(error.localizedDescription.contains("fixture"))
        }
    }

    func testBrowsePreservesMethodAndCredentialsOnAllowedRedirect() async throws {
        let server = try DAVLoopbackServer { request in
            if request.hasPrefix("PROPFIND /Music/ HTTP/1.1") { return (302, ["Location": "/Music/Album/"], "") }
            XCTAssertTrue(request.hasPrefix("PROPFIND /Music/Album/ HTTP/1.1\r\n"))
            XCTAssertTrue(request.contains("Authorization: Basic bXVzaWM6Zml4dHVyZQ==\r\n"))
            XCTAssertTrue(request.lowercased().contains("depth: 1\r\n"))
            return (207, [:], "<multistatus xmlns=\"DAV:\"><response><href>song.flac</href><propstat><prop/><status>HTTP/1.1 200 OK</status></propstat></response></multistatus>")
        }
        defer { server.stop() }
        let connection = try NASConnection(name: "Fixture", baseURL: server.url, username: "music")
        let items = try await WebDAVClient(connection: connection, password: "fixture").list()
        XCTAssertEqual(items.map(\.name), ["song.flac"])
        XCTAssertTrue(items[0].url.path.hasSuffix("/Music/Album/song.flac"))
    }

    func testParserRejectsOtherwiseValidOversizedXML() throws {
        let connection = try connection()
        var data = Data("<multistatus xmlns=\"DAV:\">".utf8)
        data.append(Data(repeating: 32, count: 4 * 1024 * 1024))
        data.append(Data("</multistatus>".utf8))
        XCTAssertThrowsError(try WebDAVClient.parse(data, requestedURL: connection.baseURL, connection: connection))
    }

    func testBrowseReportsUnauthorizedWithoutExposingServerBody() async throws {
        let server = try DAVLoopbackServer { _ in (401, [:], "private-server-information") }
        defer { server.stop() }
        let connection = try NASConnection(name: "Fixture", baseURL: server.url, username: "music")
        do {
            _ = try await WebDAVClient(connection: connection, password: "fixture").list()
            XCTFail("An unauthorized request must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("密码"))
            XCTAssertFalse(error.localizedDescription.contains("private-server-information"))
        }
    }

    private func connection() throws -> NASConnection {
        try NASConnection(name: "NAS", baseURL: URL(string: "https://nas.example.com/Music")!, username: "music")
    }
}

private final class DAVLoopbackServer {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "WebDAVTests.loopback")
    private(set) var url: URL!

    init(handler: @escaping (String) -> (Int, [String: String], String)) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
            if case .failed = state { ready.signal() }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                guard let data else { connection.cancel(); return }
                let (status, headers, body) = handler(String(decoding: data, as: UTF8.self))
                let reason = [200: "OK", 207: "Multi-Status", 302: "Found", 401: "Unauthorized"][status] ?? "Error"
                var response = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n"
                for (name, value) in headers { response += "\(name): \(value)\r\n" }
                response += "\r\n" + body
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 3) == .success, let port = listener.port else {
            listener.cancel()
            throw URLError(.cannotConnectToHost)
        }
        url = URL(string: "http://127.0.0.1:\(port.rawValue)/Music/")!
    }

    func stop() { listener.cancel(); listener.newConnectionHandler = nil }
}
