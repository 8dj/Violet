import Foundation
import Network

/// Serves one signed IPA to iOS over this device's loopback address only.
final class VioletServer: @unchecked Sendable {
    enum Event: Sendable { case sending(Double), sent, failed }
    private let file: URL
    private let size: UInt64
    private let token = UUID().uuidString
    private let queue = DispatchQueue(label: "com.8dj.Violet.install")
    private var listener: NWListener?
    private var page = Data()
    private let report: @Sendable (Event) -> Void

    init(file: URL, report: @escaping @Sendable (Event) -> Void) throws {
        self.file = file
        self.report = report
        size = UInt64(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size > 0 else { throw VioletError("The signed IPA is missing.") }
    }

    var base = URL(string: "http://127.0.0.1")!
    var package: URL { base.appendingPathComponent(token).appendingPathComponent("app.ipa") }
    var start: URL { base.appendingPathComponent(token).appendingPathComponent("install") }

    /// iOS only accepts the manifest over trusted HTTPS, so a small web service returns it.
    static func manifest(service: String, package: URL, bundle: String, name: String, version: String) throws -> URL {
        guard var parts = URLComponents(string: service), parts.scheme == "https", parts.host?.isEmpty == false else {
            throw VioletError("The install service must be an HTTPS address.")
        }
        parts.queryItems = [URLQueryItem(name: "bundleid", value: bundle), URLQueryItem(name: "name", value: name),
                            URLQueryItem(name: "version", value: version), URLQueryItem(name: "fetchurl", value: package.absoluteString)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw VioletError("The install service address is invalid.") }
        return url
    }

    static func prompt(_ manifest: URL) throws -> String {
        guard let value = manifest.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw VioletError("The install link is invalid.")
        }
        return "itms-services://?action=download-manifest&url=" + value
    }

    func run() async throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: options)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        let once = Once()
        let port: UInt16 = try await withCheckedThrowingContinuation { next in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.take() { next.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error): if once.take() { next.resume(throwing: error) }
                case .cancelled: if once.take() { next.resume(throwing: CancellationError()) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        guard port != 0, let url = URL(string: "http://127.0.0.1:\(port)") else { throw VioletError("Couldn’t start the installer.") }
        base = url
    }

    func setPrompt(_ link: String) {
        let safe = link.replacingOccurrences(of: "&", with: "&amp;")
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body{font:17px -apple-system;background:#712bf3;color:#fff;text-align:center;padding:30vh 24px}
        a{display:inline-block;margin-top:24px;padding:14px 28px;border-radius:14px;background:#fff;color:#712bf3;font-weight:600;text-decoration:none}</style></head>
        <body><h2>Tap Install when iOS asks</h2><a href="\(safe)">Ask again</a><script>location.href="\(link)"</script></body></html>
        """
        queue.sync { page = Data(html.utf8) }
    }

    func stop() { listener?.cancel(); listener = nil }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, Data())
    }

    private func receive(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            let all = buffer + (data ?? Data())
            if let end = all.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(connection, String(decoding: all[..<end.lowerBound], as: UTF8.self))
            } else if done || all.count > 32768 { connection.cancel() } else { self.receive(connection, all) }
        }
    }

    private func answer(_ connection: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let words = lines[0].split(separator: " ")
        guard words.count >= 2, words[0] == "GET" || words[0] == "HEAD" else { return finish(connection, "405 Method Not Allowed") }
        let head = words[0] == "HEAD"
        switch words[1] {
        case "/\(token)/install":
            send(connection, "200 OK", "text/html; charset=utf-8", UInt64(page.count), head ? nil : page)
        case "/\(token)/app.ipa":
            var from: UInt64 = 0, to = size - 1, partial = false
            if let line = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") }) {
                let range = line.dropFirst(13).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                guard range.count == 2, let first = UInt64(range[0]), first < size else { return finish(connection, "416 Range Not Satisfiable") }
                from = first
                to = min(UInt64(range[1]) ?? to, to)
                guard to >= from else { return finish(connection, "416 Range Not Satisfiable") }
                partial = true
            }
            let extra = partial ? "Content-Range: bytes \(from)-\(to)/\(size)\r\n" : ""
            let text = header(partial ? "206 Partial Content" : "200 OK", "application/octet-stream", to - from + 1, extra)
            guard !head else { return close(connection, text) }
            guard let handle = try? FileHandle(forReadingFrom: file), (try? handle.seek(toOffset: from)) != nil else {
                return finish(connection, "404 Not Found")
            }
            connection.send(content: text, completion: .contentProcessed { [weak self] error in
                if error == nil { self?.stream(connection, handle, from, to) } else { connection.cancel() }
            })
        default: finish(connection, "404 Not Found")
        }
    }

    private func stream(_ connection: NWConnection, _ handle: FileHandle, _ at: UInt64, _ end: UInt64) {
        guard at <= end else {
            if end == size - 1 { report(.sent) }
            return close(connection, nil)
        }
        guard let chunk = try? handle.read(upToCount: Int(min(262_144, end - at + 1))), !chunk.isEmpty else {
            report(.failed)
            return connection.cancel()
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { connection.cancel(); return }
            let next = at + UInt64(chunk.count)
            self.report(.sending(Double(next) / Double(self.size)))
            self.stream(connection, handle, next, end)
        })
    }

    private func header(_ status: String, _ type: String, _ length: UInt64, _ extra: String = "") -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\n\(extra)Connection: close\r\n\r\n".utf8)
    }
    private func send(_ connection: NWConnection, _ status: String, _ type: String, _ length: UInt64, _ body: Data?) {
        close(connection, header(status, type, length) + (body ?? Data()))
    }
    private func finish(_ connection: NWConnection, _ status: String) { send(connection, status, "text/plain", 0, nil) }
    private func close(_ connection: NWConnection, _ data: Data?) {
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
    }
}
