import Cocoa
import Carbon

func fourCC(_ value: String) -> OSType {
    precondition(value.utf8.count == 4)
    return value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
}

enum ChromeDescriptors {
    static func object(_ desired: String, container: NSAppleEventDescriptor = .null(),
                       form: String, selection: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: fourCC(desired)), forKeyword: fourCC("want"))
        record.setDescriptor(container, forKeyword: fourCC("from"))
        record.setDescriptor(.init(enumCode: fourCC(form)), forKeyword: fourCC("form"))
        record.setDescriptor(selection, forKeyword: fourCC("seld"))
        return record.coerce(toDescriptorType: fourCC("obj "))!
    }

    static func all(_ desired: String, container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        // AEDesc stores OSType values in native byte order, like init(enumCode:).
        var ordinal = fourCC("all ")
        let selection = withUnsafeBytes(of: &ordinal) {
            NSAppleEventDescriptor(descriptorType: fourCC("abso"), data: Data($0))!
        }
        return object(desired, container: container, form: "indx", selection: selection)
    }

    static func property(_ name: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        object("prop", container: container, form: "prop", selection: .init(typeCode: fourCC(name)))
    }
}

struct ChromeCandidate {
    let pid: pid_t
    var frontmost = false
    var visible = true
    var regular = true
}

// Chrome can have several independent processes with the SAME bundle identifier.
// All events below address the chosen PID, not Launch Services' ambiguous bundle lookup.
final class ChromeController {
    typealias Sender = (pid_t, OSType, OSType, NSAppleEventDescriptor, String?) throws -> NSAppleEventDescriptor
    private let template: String
    private let sender: Sender
    private var preferredPID: pid_t?

    init(template: String, sender: @escaping Sender = ChromeController.send) {
        self.template = template; self.sender = sender
    }

    static func isVideoURL(_ text: String) -> Bool {
        guard let url = URL(string: text), url.scheme == "https",
              ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(url.host?.lowercased() ?? "") else { return false }
        return url.path == "/watch" || ["/shorts/", "/live/", "/embed/"].contains(where: { url.path.hasPrefix($0) })
    }

    func execute(action: String, candidates supplied: [ChromeCandidate]? = nil) throws -> [String: Any] {
        let candidates: [ChromeCandidate]
        if let supplied { candidates = supplied }
        else {
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            candidates = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
                .filter { !$0.isTerminated }
                .map { ChromeCandidate(pid: $0.processIdentifier, frontmost: $0.processIdentifier == frontPID,
                                       visible: !$0.isHidden, regular: $0.activationPolicy == .regular) }
        }
        guard !candidates.isEmpty else { throw RemoteError.message("Откройте Google Chrome на Mac и запустите видео.") }
        let ranked = candidates.sorted { a, b in
            let score: (ChromeCandidate) -> Int = {
                ($0.frontmost ? 100 : 0) + ($0.pid == self.preferredPID ? 50 : 0) + ($0.visible ? 10 : 0) + ($0.regular ? 5 : 0)
            }
            if score(a) != score(b) { return score(a) > score(b) }
            return a.pid < b.pid
        }

        var target: (pid_t, NSAppleEventDescriptor)?
        var lastFailure: Error?
        for candidate in ranked {
            do {
                if let tab = try findVideo(pid: candidate.pid) { target = (candidate.pid, tab); break }
            } catch {
                if (error as NSError).code == -1743 { throw RemoteError.appleEvent(number: -1743, detail: error.localizedDescription) }
                lastFailure = error
            }
        }
        guard let (pid, tab) = target else {
            if let error = lastFailure { throw RemoteError.appleEvent(number: Int32((error as NSError).code), detail: error.localizedDescription) }
            throw RemoteError.message("В открытых окнах Chrome нет вкладки с роликом YouTube. Откройте видео, а не главную страницу сайта.")
        }
        let argument = String(data: try JSONSerialization.data(withJSONObject: ["action": action]), encoding: .utf8)!
        let js = template.replacingOccurrences(of: "/*REQUEST*/", with: argument)
        let result: NSAppleEventDescriptor
        do {
            // Discovery is read-only. The actual command is sent exactly once, to one PID/tab.
            // In particular a timed-out toggle is never retried in another Chrome process.
            result = try sender(pid, fourCC("CrSu"), fourCC("ExJa"), tab, js)
        } catch {
            throw RemoteError.appleEvent(number: Int32((error as NSError).code), detail: error.localizedDescription)
        }
        guard let text = result.stringValue, let data = text.data(using: .utf8),
              var state = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RemoteError.message("Chrome не вернул состояние видео")
        }
        if let error = state["error"] as? String { throw RemoteError.message(error) }
        preferredPID = pid
        state["browserPID"] = pid
        return state
    }

    private func get(_ object: NSAppleEventDescriptor, pid: pid_t) throws -> NSAppleEventDescriptor {
        try sender(pid, fourCC("core"), fourCC("getd"), object, nil)
    }

    private func findVideo(pid: pid_t) throws -> NSAppleEventDescriptor? {
        let windows = try get(ChromeDescriptors.all("cwin"), pid: pid)
        guard windows.numberOfItems > 0 else { return nil }
        var orderedWindows: [NSAppleEventDescriptor] = []
        for i in 1...windows.numberOfItems {
            guard let window = windows.atIndex(i) else { continue }
            orderedWindows.append(window)
            let tab = try get(ChromeDescriptors.property("acTa", of: window), pid: pid)
            let url = try get(ChromeDescriptors.property("URL ", of: tab), pid: pid).stringValue ?? ""
            if Self.isVideoURL(url) { return tab }
        }
        for window in orderedWindows {
            let tabs = try get(ChromeDescriptors.all("CrTb", container: window), pid: pid)
            guard tabs.numberOfItems > 0 else { continue }
            for i in 1...tabs.numberOfItems {
                guard let tab = tabs.atIndex(i) else { continue }
                let url = try get(ChromeDescriptors.property("URL ", of: tab), pid: pid).stringValue ?? ""
                if Self.isVideoURL(url) { return tab }
            }
        }
        return nil
    }

    static func send(pid: pid_t, eventClass: OSType, eventID: OSType,
                     object: NSAppleEventDescriptor, javascript: String?) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: eventClass, eventID: eventID,
            targetDescriptor: .init(processIdentifier: pid), returnID: -1, transactionID: 0)
        event.setParam(object, forKeyword: fourCC("----"))
        if let javascript { event.setParam(.init(string: javascript), forKeyword: fourCC("JvSc")) }
        let reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 3)
        if let error = reply.paramDescriptor(forKeyword: fourCC("errn")), error.int32Value != 0 {
            let text = reply.paramDescriptor(forKeyword: fourCC("errs"))?.stringValue ?? "Chrome не выполнил запрос (код \(error.int32Value))"
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(error.int32Value), userInfo: [NSLocalizedDescriptionKey: text])
        }
        return reply.paramDescriptor(forKeyword: fourCC("----")) ?? .null()
    }
}

