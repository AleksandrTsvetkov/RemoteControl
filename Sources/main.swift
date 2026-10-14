import Cocoa
import CoreImage
import Darwin
import SystemConfiguration
import ServiceManagement

// CLI setup does not start another server or touch the current player's state.
if CommandLine.arguments.contains("--enable-login") || CommandLine.arguments.contains("--disable-login") || CommandLine.arguments.contains("--login-status") {
    do {
        if CommandLine.arguments.contains("--enable-login") { try SMAppService.mainApp.register() }
        if CommandLine.arguments.contains("--disable-login") { try SMAppService.mainApp.unregister() }
        let status = SMAppService.mainApp.status
        let name: String
        switch status {
        case .enabled: name = "enabled"
        case .requiresApproval: name = "requiresApproval"
        case .notRegistered: name = "notRegistered"
        case .notFound: name = "notFound"
        @unknown default: name = "unknown"
        }
        print("Login item: \(name)")
        exit(status == .requiresApproval ? 2 : 0)
    } catch {
        fputs("Автозапуск: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var server: HTTPServer!
    var api: RemoteAPI!
    var panel: NSWindow?
    var token = ""
    var port: UInt16 = 8765
    var testMode = false
    var loginMenuItem: NSMenuItem?
    var testState: [String: Any] = ["service": "vlc", "title": "Тестовый фильм", "playing": false,
                                   "position": 75.0, "duration": 3600.0, "volume": 45, "muted": false]

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            testMode = CommandLine.arguments.contains("--test-server")
            if let index = CommandLine.arguments.firstIndex(of: "--port"), CommandLine.arguments.count > index + 1,
               let value = UInt16(CommandLine.arguments[index + 1]), value > 0 { port = value }
            let resources = Bundle.main.resourceURL!
            // Keep pairing state next to this locally built app, outside its signed bundle.
            let stateDirectory = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".remote-control")
            if testMode { token = "test-token" }
            else {
                try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let file = stateDirectory.appendingPathComponent("pairing-token")
                if let existing = try? String(contentsOf: file, encoding: .utf8), existing.count == 64 { token = existing }
                else {
                    token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
                    try token.write(to: file, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                }
            }
            let player = try PlayerController(resources: resources)
            api = RemoteAPI(token: token, resources: resources) { [unowned self] service, action in
                if self.testMode { return self.mock(service: service, action: action) }
                return try player.execute(service: service, action: action)
            }
            server = HTTPServer { [unowned self] request in self.api.handle(request) }
            server.onReady = { [unowned self] in
                if self.testMode { print("READY http://127.0.0.1:\(self.port)"); fflush(stdout) }
                else if CommandLine.arguments.contains("--pair") { self.showPairing() }
            }
            server.onFailure = { [unowned self] message in
                self.showError("Не удалось открыть порт \(self.port). Возможно, помощник уже запущен.\n\n\(message)")
            }
            if !testMode { setupMenu() }
            try server.start(port: port, loopbackOnly: testMode)
        } catch { showError(error.localizedDescription) }
    }

    private func mock(service: String, action: String) -> [String: Any] {
        if service != "auto" { testState["service"] = service }
        switch action {
        case "toggle": testState["playing"] = !(testState["playing"] as? Bool ?? false)
        case "play": testState["playing"] = true
        case "pause": testState["playing"] = false
        case "seekBack", "seekForward":
            testState["position"] = max(0, min(3600, (testState["position"] as? Double ?? 0) + (action == "seekBack" ? -15 : 15)))
        case "volumeUp", "volumeDown":
            testState["volume"] = max(0, min(100, (testState["volume"] as? Int ?? 0) + (action == "volumeUp" ? 5 : -5)))
        case "mute": testState["muted"] = !(testState["muted"] as? Bool ?? false)
        default: break
        }
        return testState
    }

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Remote Control")
        let menu = NSMenu()
        let connect = NSMenuItem(title: "Подключить iPhone…", action: #selector(showPairing), keyEquivalent: "")
        connect.target = self; menu.addItem(connect)
        let access = NSMenuItem(title: "Настройки универсального доступа…", action: #selector(openAccessibility), keyEquivalent: "")
        access.target = self; menu.addItem(access)
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Запускать при входе", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self; menu.addItem(login); loginMenuItem = login
        menu.delegate = self
        updateLoginMenu()
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Завершить Remote Control", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self; menu.addItem(quit)
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) { updateLoginMenu() }

    private func updateLoginMenu() {
        let status = SMAppService.mainApp.status
        loginMenuItem?.state = status == .enabled ? .on : status == .requiresApproval ? .mixed : .off
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
            updateLoginMenu()
        } catch {
            let alert = NSAlert()
            alert.messageText = "Не удалось изменить автозапуск"
            alert.informativeText = "\(error.localizedDescription)\n\nПриложение можно добавить вручную: Системные настройки → Основные → Объекты входа и расширения → Открывать при входе."
            alert.runModal()
        }
    }

    private func localAddresses() -> [String] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0 else { return [] }
        defer { freeifaddrs(pointer) }
        let store = SCDynamicStoreCreate(nil, "RemoteControl" as CFString, nil, nil)
        let global = store.flatMap { SCDynamicStoreCopyValue($0, "State:/Network/Global/IPv4" as CFString) } as? [String: Any]
        let primary = global?["PrimaryInterface"] as? String
        var addresses: [(name: String, address: String)] = []
        var item = pointer
        while let entry = item {
            defer { item = entry.pointee.ifa_next }
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let value = String(cString: host)
                if !value.hasPrefix("169.254.") { addresses.append((name, value)) }
            }
        }
        addresses.sort {
            if ($0.name == primary) != ($1.name == primary) { return $0.name == primary }
            return $0.address < $1.address
        }
        var seen: Set<String> = []
        return addresses.compactMap { seen.insert($0.address).inserted ? $0.address : nil }
    }

    @objc func showPairing() {
        panel?.close()
        let addresses = localAddresses()
        let host = addresses.first ?? "127.0.0.1"
        let link = "http://\(host):\(port)/#token=\(token)"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 590),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Remote Control — подключение iPhone"
        window.isReleasedWhenClosed = false
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 590))
        func label(_ text: String, y: CGFloat, size: CGFloat, height: CGFloat = 40) {
            let field = NSTextField(wrappingLabelWithString: text)
            field.font = .systemFont(ofSize: size)
            field.alignment = .center
            field.frame = NSRect(x: 24, y: y, width: 432, height: height)
            view.addSubview(field)
        }
        label("Пульт для вашего Mac", y: 530, size: 24)
        label("Подключите iPhone к той же Wi-Fi-сети.\nОтсканируйте код камерой и откройте ссылку в Safari.", y: 473, size: 14, height: 48)
        if let filter = CIFilter(name: "CIQRCodeGenerator") {
            filter.setValue(Data(link.utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            if let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
               let image = CIContext().createCGImage(output, from: output.extent) {
                let imageView = NSImageView(frame: NSRect(x: 112, y: 207, width: 256, height: 256))
                imageView.image = NSImage(cgImage: image, size: NSSize(width: 256, height: 256))
                view.addSubview(imageView)
            }
        }
        label("Адрес Mac: \(host):\(port)", y: 156, size: 16)
        label(addresses.count > 1 ? "Другие адреса: \(addresses.dropFirst().joined(separator: ", "))" : "Добавьте страницу в Safari → На экран «Домой».", y: 124, size: 12, height: 32)
        let openButton = NSButton(title: "Открыть пульт на Mac", target: self, action: #selector(openRemote))
        openButton.frame = NSRect(x: 40, y: 70, width: 200, height: 34); view.addSubview(openButton)
        let copyButton = NSButton(title: "Скопировать ссылку", target: self, action: #selector(copyLink))
        copyButton.frame = NSRect(x: 250, y: 70, width: 190, height: 34); view.addSubview(copyButton)
        label("Если адрес Mac изменится, откройте это окно снова.\nСсылка содержит ключ доступа — используйте её для своих устройств.", y: 15, size: 11, height: 44)
        if addresses.isEmpty { label("Домашняя сеть не найдена: проверьте подключение Mac.", y: 185, size: 12, height: 20) }
        window.contentView = view
        window.center(); window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
        panel = window
    }

    private var link: String {
        "http://\(localAddresses().first ?? "127.0.0.1"):\(port)/#token=\(token)"
    }
    @objc func openRemote() { NSWorkspace.shared.open(URL(string: link)!) }
    @objc func copyLink() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(link, forType: .string) }
    @objc func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc func quitApp() { app.terminate(nil) }
    private func showError(_ message: String) {
        if testMode { fputs("\(message)\n", stderr); exit(1) }
        let alert = NSAlert(); alert.messageText = "Remote Control"; alert.informativeText = message
        alert.runModal(); app.terminate(nil)
    }
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()

