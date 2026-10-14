import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() { fputs("FAIL: \(message)\n", stderr); exit(1) }
}
func rejected(_ text: String) -> Bool {
    do { _ = try HTTPParser.parse(Data(text.utf8)); return false } catch { return true }
}
let partial = Data("POST /api/command HTTP/1.1\r\nContent-Length: 4\r\n\r\nab".utf8)
let incomplete = try HTTPParser.parse(partial)
check(incomplete == nil, "wait for full body")
let parsed = try HTTPParser.parse(partial + Data("cd".utf8))!
check(parsed.body == Data("abcd".utf8), "fragmented body")
check(rejected("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n"), "negative length")
check(rejected("POST / HTTP/1.1\r\nContent-Length: 3\r\nContent-Length: 4\r\n\r\n"), "duplicate length")
check(rejected("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"), "unsupported encoding")
check(rejected("GET http://foreign/ HTTP/1.1\r\n\r\n"), "absolute target")
let get = try HTTPParser.parse(Data("GET / HTTP/1.1\r\n\r\n".utf8))
check(get?.path == "/", "plain GET")

var calls = 0
let api = RemoteAPI(token: "secret", resources: URL(fileURLWithPath: ".")) { _, _ in
    calls += 1; return ["playing": true]
}
let payload: [String: Any] = ["service": "vlc", "action": "toggle", "id": UUID().uuidString]
let data = try JSONSerialization.data(withJSONObject: payload)
let headers = ["authorization": "Bearer secret", "content-type": "application/json", "host": "127.0.0.1:8765", "origin": "http://127.0.0.1:8765"]
func request(headers h: [String: String], body: Data = data, method: String = "POST", path: String = "/api/command") -> HTTPRequest {
    HTTPRequest(method: method, path: path, headers: h, body: body)
}
check(api.handle(request(headers: [:])).status == 401, "unauthenticated command rejected")
check(calls == 0, "authentication rejection has no effects")
var foreign = headers; foreign["origin"] = "http://foreign.example"
check(api.handle(request(headers: foreign)).status == 403, "foreign origin rejected")
check(calls == 0, "origin rejection has no effects")
check(api.handle(request(headers: headers, method: "GET")).status == 405, "GET cannot operate player")
let unsafe = try JSONSerialization.data(withJSONObject: ["service": "vlc", "action": "runShell", "id": UUID().uuidString])
check(api.handle(request(headers: headers, body: unsafe)).status == 400, "arbitrary commands rejected")
check(calls == 0, "invalid command has no effects")
check(api.handle(request(headers: headers)).status == 200, "valid command")
check(calls == 1, "valid command executes once")
check(api.handle(request(headers: headers)).status == 200 && calls == 1, "repeated UUID does not toggle twice")
var changed = payload; changed["action"] = "pause"
let changedData = try JSONSerialization.data(withJSONObject: changed)
check(api.handle(request(headers: headers, body: changedData)).status == 409,
      "UUID cannot be reused for a different command")
check(calls == 1, "collision has no effects")
let failed = RemoteAPI(token: "secret", resources: URL(fileURLWithPath: ".")) { _, _ in
    calls += 1; throw RemoteError.message("denied")
}
check(failed.handle(request(headers: headers)).status == 409, "backend error propagated")
let afterError = calls
check(failed.handle(request(headers: headers)).status == 409 && calls == afterError, "uncertain failed command not repeated")
print("Swift: \(checks) checks passed")

let chromeTemplate = try String(contentsOfFile: "Resources/youtube.js", encoding: .utf8)
check(ChromeController.isVideoURL("https://www.youtube.com/watch?v=one"), "YouTube watch URL")
check(ChromeController.isVideoURL("https://www.youtube.com/shorts/one"), "YouTube Shorts URL")
check(!ChromeController.isVideoURL("https://www.youtube.com/"), "home page is not a video")
check(!ChromeController.isVideoURL("https://www.youtube.com.evil.example/watch?v=one"), "exact YouTube hostname")
let targetEvent = NSAppleEventDescriptor.appleEvent(withEventClass: fourCC("core"), eventID: fourCC("getd"),
    targetDescriptor: .init(processIdentifier: 85545), returnID: -1, transactionID: 0)
check(targetEvent.attributeDescriptor(forKeyword: fourCC("addr"))?.descriptorType == fourCC("kpid"), "event addresses a PID")
check(ChromeDescriptors.all("cwin").forKeyword(fourCC("seld"))?.data == NSAppleEventDescriptor(enumCode: fourCC("all ")).data,
      "absolute ordinal uses native OSType byte order")
let window = ChromeDescriptors.object("cwin", form: "ID  ", selection: .init(string: "window-1"))
let tab = ChromeDescriptors.object("CrTb", container: window, form: "ID  ", selection: .init(string: "tab-1"))
let candidates = [ChromeCandidate(pid: 54828, frontmost: true), ChromeCandidate(pid: 85545)]
var currentVideo = "first"
var executingPID: pid_t = 0
var executedCommands = 0
var simulateTimeout = false
let nativeChrome = ChromeController(template: chromeTemplate) { pid, eventClass, eventID, object, js in
    if eventClass == fourCC("CrSu") {
        executingPID = pid; executedCommands += 1
        if simulateTimeout { throw NSError(domain: NSOSStatusErrorDomain, code: -1712) }
        return .init(string: "{\"service\":\"youtube\",\"title\":\"\(currentVideo)\",\"playing\":true}")
    }
    check(eventClass == fourCC("core") && eventID == fourCC("getd") && js == nil, "discovery is read-only")
    let wanted = object.forKeyword(fourCC("want"))?.typeCodeValue
    if wanted == fourCC("cwin") {
        let list = NSAppleEventDescriptor.list()
        if pid == 85545 { list.insert(window, at: 1) }
        return list
    }
    let selected = object.forKeyword(fourCC("seld"))?.typeCodeValue
    if selected == fourCC("acTa") { return tab }
    if selected == fourCC("URL ") { return .init(string: "https://www.youtube.com/watch?v=\(currentVideo)") }
    return .list()
}
let firstState = try nativeChrome.execute(action: "status", candidates: candidates)
check(executingPID == 85545, "skip empty competing Chrome process")
check(firstState["browserPID"] as? pid_t == 85545, "state records selected PID")
currentVideo = "second"
let secondState = try nativeChrome.execute(action: "status", candidates: candidates)
check(secondState["title"] as? String == "second", "fresh lookup after changing video")
check(executedCommands == 2, "one execute per status request")
simulateTimeout = true
let beforeTimeout = executedCommands
do { _ = try nativeChrome.execute(action: "toggle", candidates: candidates); check(false, "must report timeout") }
catch { check(error.localizedDescription.contains("вовремя"), "timeout propagated") }
check(executedCommands == beforeTimeout + 1, "toggle not retried in another process")
print("Chrome PID routing and video transition checks passed")

if CommandLine.arguments.contains("--validate-scripts") {
    let controller = try PlayerController(resources: URL(fileURLWithPath: "Resources"))
    var scripts: [(String, String)] = []
    for action in ["status", "toggle", "play", "pause", "seekBack", "seekForward"] {
        scripts.append(("VLC \(action)", controller.vlcScript(action: action)))
    }
    for action in ["status", "volumeUp", "volumeDown", "mute"] {
        scripts.append(("Volume \(action)", controller.volumeScript(action: action)))
    }
    for (name, source) in scripts {
        var error: NSDictionary?
        let compiled = NSAppleScript(source: source)!.compileAndReturnError(&error)
        if !compiled { fputs("FAIL: \(name): \(String(describing: error))\n", stderr); exit(1) }
    }
    print("AppleScript: \(scripts.count) generated scripts compiled without execution")
}

