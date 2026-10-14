import Foundation

final class RemoteAPI {
    let token: String
    let resources: URL
    let execute: (String, String) throws -> [String: Any]
    private var completed: [String: (Data, HTTPResponse)] = [:]
    private var order: [String] = []

    init(token: String, resources: URL, execute: @escaping (String, String) throws -> [String: Any]) {
        self.token = token; self.resources = resources; self.execute = execute
    }

    func handle(_ request: HTTPRequest) -> HTTPResponse {
        if request.method == "GET", request.path == "/health" {
            return .json(["ok": true])
        }
        if request.method == "GET", !request.path.hasPrefix("/api/") {
            let files = ["/": ("Web/index.html", "text/html; charset=utf-8"),
                         "/app.js": ("Web/app.js", "text/javascript; charset=utf-8"),
                         "/style.css": ("Web/style.css", "text/css; charset=utf-8"),
                         "/icon.svg": ("Web/icon.svg", "image/svg+xml"),
                         "/apple-touch-icon.png": ("Web/apple-touch-icon.png", "image/png")]
            guard let (path, type) = files[request.path],
                  let data = try? Data(contentsOf: resources.appendingPathComponent(path)) else {
                return .json(["error": "Страница не найдена"], status: 404)
            }
            return HTTPResponse(type: type, body: data)
        }
        guard request.path == "/api/status" || request.path == "/api/command" else {
            return .json(["error": "Неизвестный адрес"], status: 404)
        }
        guard constantTimeEquals(request.headers["authorization"] ?? "", "Bearer \(token)") else {
            return .json(["error": "Нужна ссылка подключения из приложения на Mac."], status: 401)
        }
        // No CORS and no cookie authentication. Foreign web pages cannot operate the helper.
        if let origin = request.headers["origin"],
           origin != "http://\(request.headers["host"] ?? "")" {
            return .json(["error": "Запрос с другой страницы запрещён"], status: 403)
        }
        guard request.method == "POST" else {
            return .json(["error": "Используйте POST"], status: 405)
        }
        guard request.headers["content-type"]?.lowercased().hasPrefix("application/json") == true,
              let payload = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let service = payload["service"] as? String, PlayerController.services.contains(service) else {
            return .json(["error": "Некорректный запрос"], status: 400)
        }
        let action: String
        var commandID: String?
        if request.path == "/api/status" { action = "status" }
        else {
            guard let value = payload["action"] as? String, value != "status", PlayerController.actions.contains(value),
                  let id = payload["id"] as? String, UUID(uuidString: id) != nil else {
                return .json(["error": "Неизвестная команда или идентификатор"], status: 400)
            }
            action = value; commandID = id
            if let (body, response) = completed[id] {
                guard body == request.body else {
                    return .json(["error": "Этот идентификатор уже использован другой командой"], status: 409)
                }
                return response
            }
        }
        let response: HTTPResponse
        do { response = .json(["ok": true, "state": try execute(service, action)]) }
        catch { response = .json(["error": error.localizedDescription], status: 409) }
        if let id = commandID {
            completed[id] = (request.body, response); order.append(id)
            if order.count > 256 { completed.removeValue(forKey: order.removeFirst()) }
        }
        return response
    }

    private func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let lhs = Array(a.utf8), rhs = Array(b.utf8)
        guard lhs.count == rhs.count else { return false }
        return zip(lhs, rhs).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

