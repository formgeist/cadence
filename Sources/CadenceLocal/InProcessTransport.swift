import Foundation
import CadenceRemote
import CadenceServer

/// Answers a `RemoteLibraryClient`'s requests with a `LibraryServer` in the
/// same process: no socket, no TLS, no network.
///
/// This is how a library kept on the device is shown with the screens built
/// for a paired Mac. The server is the Mac's own, so the answers are the same
/// ones a Mac would give for the same store, byte for byte.
///
/// Each `URLRequest` becomes the `HTTPRequest` the listener would have parsed
/// from the wire, and each `HTTPResponse` becomes the `HTTPURLResponse` and
/// body `URLSession` would have returned. A file body is read from disk (for
/// `data`) or copied to a temporary file (for `download`), and the response's
/// `onFinish` is called once that is done, as the listener does, so a
/// streaming slot taken for it is given back.
public struct InProcessTransport: RemoteTransport {

    private let server: LibraryServer
    private let temporaryDirectory: URL

    /// - Parameter temporaryDirectory: Where `download` writes the files it
    ///   hands back. The caller moves or deletes each one.
    public init(server: LibraryServer,
                temporaryDirectory: URL = FileManager.default.temporaryDirectory) {
        self.server = server
        self.temporaryDirectory = temporaryDirectory
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (response, url) = try await respond(to: request)
        defer { response.onFinish?() }
        let body: Data
        if let file = response.file {
            body = try Self.read(file)
        } else {
            body = response.body
        }
        return (body, try Self.urlResponse(response, url: url))
    }

    public func download(for request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        let (response, url) = try await respond(to: request)
        defer { response.onFinish?() }
        let destination = temporaryDirectory
            .appendingPathComponent("cadence-local-\(UUID().uuidString)")
        do {
            if let file = response.file {
                try Self.copy(file, to: destination)
            } else {
                try response.body.write(to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error is CancellationError ? error : RemoteError.invalidResponse
        }
        return (destination, try Self.urlResponse(response, url: url))
    }

    /// Nothing to cancel: every request finishes within its own call.
    public func invalidate() {}

    // MARK: - Pieces

    private func respond(to request: URLRequest) async throws -> (HTTPResponse, URL) {
        try Task.checkCancellation()
        guard let url = request.url, let converted = Self.httpRequest(request) else {
            throw RemoteError.invalidResponse
        }
        let response = await server.respond(to: converted)
        if Task.isCancelled {
            response.onFinish?()
            throw CancellationError()
        }
        return (response, url)
    }

    /// What `HTTPRequestParser` would have made of the same request on the
    /// wire. No remote address: nothing here comes from another machine, so
    /// the server's per-address throttle never applies.
    static func httpRequest(_ request: URLRequest) -> HTTPRequest? {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let method: HTTPRequest.Method
        switch request.httpMethod?.uppercased() ?? "GET" {
        case "GET": method = .get
        case "HEAD": method = .head
        case "POST": method = .post
        default: return nil
        }
        let query = (components.queryItems ?? []).map { (name: $0.name, value: $0.value ?? "") }
        var headers: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] where headers[name.lowercased()] == nil {
            headers[name.lowercased()] = value
        }
        return HTTPRequest(method: method, path: components.path, query: query,
                           headers: headers, body: request.httpBody ?? Data())
    }

    /// The headers `HTTPResponse.serializedHead()` writes, so the client sees
    /// what it would have seen over the network.
    static func urlResponse(_ response: HTTPResponse, url: URL) throws -> HTTPURLResponse {
        var fields: [String: String] = [
            "Content-Length": String(response.contentLength),
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        if let contentType = response.contentType { fields["Content-Type"] = contentType }
        for header in response.headers where fields[header.name] == nil {
            fields[header.name] = header.value
        }
        guard let http = HTTPURLResponse(url: url, statusCode: response.status.code,
                                         httpVersion: "HTTP/1.1", headerFields: fields)
        else { throw RemoteError.invalidResponse }
        return http
    }

    private static func read(_ file: FileBody) throws -> Data {
        do {
            let handle = try FileHandle(forReadingFrom: file.url)
            defer { try? handle.close() }
            try handle.seek(toOffset: file.offset)
            let data = try handle.read(upToCount: Int(file.length)) ?? Data()
            guard data.count == Int(file.length) else { throw RemoteError.invalidResponse }
            return data
        } catch let error as RemoteError {
            throw error
        } catch {
            throw RemoteError.invalidResponse
        }
    }

    /// The whole file is copied, which on APFS is a clone and costs nothing.
    /// A part of one is read across in pieces, so a large track is never
    /// held in memory.
    static func copy(_ file: FileBody, to destination: URL) throws {
        let manager = FileManager.default
        let size = (try? manager.attributesOfItem(atPath: file.url.path)[.size] as? UInt64) ?? nil
        if file.offset == 0, file.length == size {
            try manager.copyItem(at: file.url, to: destination)
            return
        }
        guard manager.createFile(atPath: destination.path, contents: nil) else {
            throw RemoteError.invalidResponse
        }
        let input = try FileHandle(forReadingFrom: file.url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        try input.seek(toOffset: file.offset)
        var remaining = file.length
        let chunk: UInt64 = 1 << 20
        while remaining > 0 {
            try Task.checkCancellation()
            guard let piece = try input.read(upToCount: Int(min(chunk, remaining))), !piece.isEmpty
            else { throw RemoteError.invalidResponse }
            try output.write(contentsOf: piece)
            remaining -= UInt64(piece.count)
        }
    }
}
