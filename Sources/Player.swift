import Cocoa
import ApplicationServices

enum RemoteError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
    static func appleEvent(number: Int32, detail: String) -> RemoteError {
        if number == -1743 {
            return .message("Разрешите Remote Control управлять приложением: Системные настройки → Конфиденциальность и безопасность → Автоматизация.")
        }
        if number == -1712 { return .message("Плеер не ответил вовремя. Проверьте Mac и повторите действие.") }
        if detail.lowercased().contains("javascript") || detail.contains("Apple Events") {
            return .message("В Chrome включите View → Developer → Allow JavaScript from Apple Events (Вид → Разработчик → Разрешить JavaScript из событий Apple).")
        }
        return .message(detail)
    }
}

final class PlayerController {
    let youtubeTemplate: String
    let chrome: ChromeController
    init(resources: URL) throws {
        youtubeTemplate = try String(contentsOf: resources.appendingPathComponent("youtube.js"), encoding: .utf8)
        chrome = ChromeController(template: youtubeTemplate)
    }

    static let actions: Set<String> = ["status", "toggle", "play", "pause", "seekBack", "seekForward", "volumeUp", "volumeDown", "mute"]
    static let services: Set<String> = ["auto", "vlc", "youtube"]

    func execute(service requested: String, action: String) throws -> [String: Any] {
        guard Self.actions.contains(action), Self.services.contains(requested) else {
            throw RemoteError.message("Неизвестная команда")
        }
        if ["volumeUp", "volumeDown", "mute"].contains(action) {
            return try systemVolume(action: action)
        }
        let service = resolve(requested)
        var result: [String: Any]
        switch service {
        case "vlc": result = try vlc(action: action)
        case "youtube": result = try chrome.execute(action: action)
        default:
            if action == "toggle" { try mediaKey() }
            else if action != "status" {
                throw RemoteError.message("Для точной команды выберите YouTube или VLC.")
            }
            result = ["service": "system", "title": "Системная медиакнопка", "playing": NSNull(), "position": 0, "duration": 0]
        }
        return result.merging(try systemVolume(action: "status")) { old, _ in old }
    }

    private func resolve(_ requested: String) -> String {
        guard requested == "auto" else { return requested }
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if front == "org.videolan.vlc" { return "vlc" }
        if front == "com.google.Chrome" { return "youtube" }
        return "system"
    }

    private func requireRunning(_ id: String, name: String) throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { !$0.isTerminated }) else {
            throw RemoteError.message("Откройте \(name) на Mac и запустите видео.")
        }
    }

    private func script(_ source: String) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: "with timeout of 3 seconds\n\(source)\nend timeout") else {
            throw RemoteError.message("Не удалось подготовить команду")
        }
        var error: NSDictionary?
        let value = script.executeAndReturnError(&error)
        if let error {
            let number = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? 0
            let detail = error[NSAppleScript.errorMessage] as? String ?? "Ошибка автоматизации"
            throw RemoteError.appleEvent(number: Int32(number), detail: detail)
        }
        return value
    }

    private func vlc(action: String) throws -> [String: Any] {
        try requireRunning("org.videolan.vlc", name: "VLC")
        let value = try script(vlcScript(action: action))
        guard value.numberOfItems == 4 else { throw RemoteError.message("VLC не вернул состояние плеера") }
        return ["service": "vlc", "playing": value.atIndex(1)?.booleanValue ?? false,
                "position": value.atIndex(2)?.int32Value ?? 0,
                "duration": value.atIndex(3)?.int32Value ?? 0,
                "title": value.atIndex(4)?.stringValue ?? "VLC"]
    }

    func vlcScript(action: String) -> String {
        let command: String
        switch action {
        case "toggle": command = "play"
        case "play": command = "if not playing then play"
        case "pause": command = "if playing then play"
        case "seekBack", "seekForward":
            let delta = action == "seekBack" ? -15 : 15
            command = """
            set targetTime to (current time + (\(delta)))
            if targetTime < 0 then set targetTime to 0
            if duration of current item > 0 and targetTime > duration of current item then set targetTime to duration of current item
            set current time to targetTime
            """
        default: command = ""
        }
        return """
        tell application id "org.videolan.vlc"
            \(command)
            return {playing, current time, duration of current item, name of current item}
        end tell
        """
    }

    private func systemVolume(action: String) throws -> [String: Any] {
        let value = try script(volumeScript(action: action))
        return ["volume": value.atIndex(1)?.int32Value ?? 0, "muted": value.atIndex(2)?.booleanValue ?? false]
    }

    func volumeScript(action: String) -> String {
        let mutation: String
        switch action {
        case "mute": mutation = "set volume output muted (not output muted of settings)"
        case "volumeUp", "volumeDown":
            let delta = action == "volumeUp" ? 5 : -5
            mutation = """
            set targetVolume to (output volume of settings) + (\(delta))
            if targetVolume < 0 then set targetVolume to 0
            if targetVolume > 100 then set targetVolume to 100
            set volume output volume targetVolume
            """
        default: mutation = ""
        }
        return """
        set settings to get volume settings
        \(mutation)
        set settings to get volume settings
        return {output volume of settings, output muted of settings}
        """
    }

    private func mediaKey() throws {
        guard CGPreflightPostEventAccess() else {
            throw RemoteError.message("Для общей медиакнопки разрешите Remote Control в Системные настройки → Конфиденциальность и безопасность → Универсальный доступ. Или выберите VLC / YouTube.")
        }
        // NX_KEYTYPE_PLAY = 16. Sending down and up is equivalent to a physical media key.
        for down in [true, false] {
            let flags: NSEvent.ModifierFlags = down ? .init(rawValue: 0xA00) : .init(rawValue: 0xB00)
            let data1 = (16 << 16) | (down ? 0xA00 : 0xB00)
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: data1, data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

