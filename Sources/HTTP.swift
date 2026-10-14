import Foundation
import Network

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
}

enum HTTPParseError: Error { case malformed, tooLarge }

// A deliberately small HTTP/1.1 parser: one request per connection, bounded bodies.
struct HTTPParser {
    static func parse(_ data: Data) throws -> HTTPRequest? {
        guard data.count <= 65536 else { throw HTTPParseError.tooLarge }
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard end.lowerBound < 16384,
              let head = String(data: data[..<end.lowerBound], encoding: .utf8) else {
            throw HTTPParseError.malformed
        }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0",
              first[1].hasPrefix("/") else { throw HTTPParseError.malformed }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw HTTPParseError.malformed }
            let name = line[..<colon].lowercased()
            guard headers[name] == nil else { throw HTTPParseError.malformed }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { throw HTTPParseError.malformed }
        let length: Int
        if let value = headers["content-length"] {
            guard let number = Int(value), number >= 0, number <= 32768 else {
                throw HTTPParseError.malformed
            }
            length = number
        } else { length = 0 }
        let bodyStart = end.upperBound
        guard data.count >= bodyStart + length else { return nil }
        let path = String(first[1]).components(separatedBy: "?")[0]
        return HTTPRequest(method: String(first[0]), path: path, headers: headers,
                           body: Data(data[bodyStart..<(bodyStart + length)]))
    }
}

struct HTTPResponse {
    var status = 200
    var type = "application/json; charset=utf-8"
    var body: Data
    static func json(_ value: [String: Any], status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: value)) ?? Data())
    }
    var wire: Data {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 409: "Conflict",
                      413: "Payload Too Large", 500: "Internal Server Error"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nContent-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'\r\n\r\n"
        return Data(head.utf8) + body
    }
}

final class HTTPServer {
    private let queue = DispatchQueue(label: "remote.http")
    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    private let handler: (HTTPRequest) -> HTTPResponse
    var onReady: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(handler: @escaping (HTTPRequest) -> HTTPResponse) { self.handler = handler }

    func start(port: UInt16, loopbackOnly: Bool = false) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        }
        let listener = try loopbackOnly ? NWListener(using: parameters) : NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port)!)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: DispatchQueue.main.async { self?.onReady?() }
            case .failed(let error): DispatchQueue.main.async { self?.onFailure?(error.localizedDescription) }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
    }

    private func accept(_ connection: NWConnection) {
        let id = UUID()
        clients[id] = connection
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            if let c = self?.clients.removeValue(forKey: id) { c.cancel() }
        }
        receive(connection, id: id, buffer: Data())
    }

    private func receive(_ connection: NWConnection, id: UUID, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, done, error in
            guard let self, self.clients[id] != nil else { return }
            let data = buffer + (chunk ?? Data())
            do {
                if let request = try HTTPParser.parse(data) {
                    // Apple Events and AppKit are used only on the main thread.
                    DispatchQueue.main.async {
                        let response = self.handler(request)
                        self.queue.async { self.send(response, connection: connection, id: id) }
                    }
                } else if done || error != nil {
                    self.clients.removeValue(forKey: id)?.cancel()
                } else { self.receive(connection, id: id, buffer: data) }
            } catch {
                self.send(.json(["error": "Некорректный HTTP-запрос"], status: data.count > 65536 ? 413 : 400),
                          connection: connection, id: id)
            }
        }
    }

    private func send(_ response: HTTPResponse, connection: NWConnection, id: UUID) {
        connection.send(content: response.wire, completion: .contentProcessed { [weak self] _ in
            self?.clients.removeValue(forKey: id)?.cancel()
        })
    }
}

