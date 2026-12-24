import AppKit
import AVFoundation

final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private enum Phase { case idle, starting, recording, saving }

    private static let smallest = NSSize(width: 640, height: 544)

    private let capture = Capture()
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 768, height: 640),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    private let monitor = MonitorView(frame: .zero)
    private let message = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let recordButton = NSButton(title: "", target: nil, action: nil)
    private let settings = SettingsPanel()
    private let settingsButton = NSButton(title: "Réglages", target: nil, action: nil)
    private var settingsWidth: NSLayoutConstraint!
    private var widening: CGFloat = 0           // of the window, when the settings were opened
    private let folderButton = NSButton(title: "Mes vidéos", target: nil, action: nil)

    private var state = Capture.State.noAdapter
    private var phase = Phase.idle { didSet { refresh() } }
    private var lastSaved: String?
    private var quitWhenSaved = false
    private var timer: Timer?
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        settings.onChange = { [capture] in
            capture.filters = $0.filters
            capture.isSoundOn = $0.isSoundOn
            capture.isBoostOn = $0.isBoostOn
        }
        settings.restore()
        capture.onFrame = { [monitor] in monitor.show($0, at: $1) }
        capture.onState = { [weak self] in self?.state = $0; self?.refresh() }
        capture.onRecordingFailed = { [weak self] in self?.saved($0, $1, interrupted: true) }
        requestAccess(.video) { self.requestAccess(.audio) { self.capture.start() } }
        refresh()
    }

    // MARK: Recording

    @objc private func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .saving: break
        }
    }

    private func startRecording() {
        guard state == .live || state == .noPicture else { return }
        phase = .starting
        lastSaved = nil
        capture.startRecording(to: Library.temporaryURL()) { result in
            switch result {
            case .success:
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled], reason: "Enregistrement d'une cassette")
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh() }
                self.phase = .recording
                if self.quitWhenSaved { self.stopRecording() }
            case .failure(let error):
                self.phase = .idle
                self.alert("Impossible de démarrer l'enregistrement", error.localizedDescription)
            }
        }
    }

    private func stopRecording() {
        phase = .saving
        capture.stopRecording { self.saved($0, $1, interrupted: false) }
    }

    private func saved(_ recording: Recording, _ error: Error?, interrupted: Bool) {
        timer?.invalidate(); timer = nil
        activity.map(ProcessInfo.processInfo.endActivity); activity = nil
        phase = .saving
        NSLog("%@: %d images, %d perdues", recording.url.lastPathComponent, recording.frames, recording.dropped)
        if let error = recording.raw?.error { alert("Les données brutes sont incomplètes", error.localizedDescription) }
        if let error = error {
            alert("L'enregistrement s'est arrêté", "\(error.localizedDescription)\nLe début est peut-être lisible : \(recording.url.lastPathComponent)")
        } else if recording.start != nil {
            if interrupted { alert("L'adaptateur a été débranché", "Ce qui a été enregistré jusque-là est conservé.") }
            return askTitle(recording.url)
        }
        finished()
    }

    private func finished() {
        phase = .idle
        if quitWhenSaved { NSApp.terminate(nil) }
    }

    private func askTitle(_ url: URL) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = url.deletingPathExtension().lastPathComponent
        let box = NSAlert()
        box.messageText = "Quel titre donner à cette vidéo ?"
        box.informativeText = "Elle est enregistrée dans le dossier Vidéos."
        box.accessoryView = field
        box.addButton(withTitle: "OK")
        box.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        window.deminiaturize(nil)
        box.beginSheetModal(for: window) { _ in
            box.window.orderOut(nil)
            do { self.lastSaved = try Library.rename(url, to: field.stringValue).lastPathComponent } catch {
                self.lastSaved = url.lastPathComponent
                self.alert("La vidéo n'a pas pu être renommée", "Elle est enregistrée sous le nom « \(url.lastPathComponent) ».")
            }
            self.finished()
        }
    }

    // MARK: Quitting

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard phase != .idle else { return .terminateNow }
        quitWhenSaved = true
        if phase == .recording { stopRecording() }
        return .terminateCancel
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    // MARK: Interface

    private func refresh() {
        switch state {
        case .noAdapter: message.stringValue = "Branchez l'adaptateur vidéo USB"
        case .noPicture: message.stringValue = "Mettez la cassette en lecture"
        case .failed(let reason): message.stringValue = reason
        case .live: message.stringValue = ""
        }
        message.isHidden = state == .live

        let ready = state == .live || state == .noPicture
        recordButton.isEnabled = phase == .recording || (phase == .idle && ready)
        let title = NSMutableAttributedString(string: phase == .recording ? "■  Arrêter" : "●  Enregistrer", attributes: [
            .font: recordButton.font!, .foregroundColor: recordButton.isEnabled ? NSColor.labelColor : .disabledControlTextColor])
        if recordButton.isEnabled { title.addAttribute(.foregroundColor, value: NSColor.systemRed, range: NSRange(location: 0, length: 1)) }
        recordButton.attributedTitle = title
        switch phase {
        case .recording:
            if let seconds = capture.recordedSeconds().map({ Int($0) }) {
                status.stringValue = String(format: "Enregistrement  %d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                    + (capture.isRawOn ? "  + données brutes" : "")
            } else {
                status.stringValue = "L'enregistrement démarrera dès la première image"
            }
        case .saving: status.stringValue = "Sauvegarde…"
        case .starting: status.stringValue = ""
        case .idle: status.stringValue = lastSaved.map { "Enregistré : \($0)" } ?? ""
        }
    }

    private func buildWindow() {
        window.title = "Magnétoscope SECAM"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = Self.smallest

        message.font = .systemFont(ofSize: 24, weight: .medium)
        message.textColor = .white
        message.alignment = .center
        message.maximumNumberOfLines = 0
        status.font = .monospacedDigitSystemFont(ofSize: 14, weight: .regular)
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recordButton.bezelStyle = .rounded
        if #available(macOS 11, *) { recordButton.controlSize = .large }
        recordButton.font = .systemFont(ofSize: 16, weight: .semibold)
        recordButton.target = self
        recordButton.action = #selector(toggleRecording)
        folderButton.bezelStyle = .rounded
        folderButton.target = self
        folderButton.action = #selector(openFolder)
        settingsButton.setButtonType(.pushOnPushOff)
        settingsButton.bezelStyle = .rounded
        settingsButton.toolTip = "Réglages de l'image et du son"
        settingsButton.target = self
        settingsButton.action = #selector(toggleSettings)

        let content = window.contentView!, spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [recordButton, status, spacer, folderButton, settingsButton])
        bar.spacing = 14
        let line = NSBox()
        line.boxType = .separator
        settings.wantsLayer = true
        settings.layer?.masksToBounds = true
        settings.isHidden = true                // so that the keyboard does not reach it either
        settingsWidth = settings.widthAnchor.constraint(equalToConstant: 0)
        for view in [monitor, message, bar, settings, line] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            monitor.topAnchor.constraint(equalTo: content.topAnchor),
            monitor.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            monitor.trailingAnchor.constraint(equalTo: settings.leadingAnchor),
            settings.topAnchor.constraint(equalTo: content.topAnchor),
            settings.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            settings.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            settingsWidth,
            line.topAnchor.constraint(equalTo: content.topAnchor),
            line.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: settings.leadingAnchor),
            line.widthAnchor.constraint(equalToConstant: 1),
            monitor.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -64),
            message.centerXAnchor.constraint(equalTo: monitor.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: monitor.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: monitor.widthAnchor, constant: -40),
            bar.centerYAnchor.constraint(equalTo: content.bottomAnchor, constant: -32),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: settings.leadingAnchor, constant: -20),
            recordButton.widthAnchor.constraint(equalToConstant: 160)
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildMenu() {
        let bar = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            for (title, action, key) in items { menu.addItem(withTitle: title, action: action, keyEquivalent: key) }
            item.submenu = menu
            bar.addItem(item)
        }
        add("Magnétoscope SECAM", [("Quitter", #selector(NSApplication.terminate(_:)), "q")])
        add("Édition", [("Couper", #selector(NSText.cut(_:)), "x"), ("Copier", #selector(NSText.copy(_:)), "c"),
                        ("Coller", #selector(NSText.paste(_:)), "v"), ("Tout sélectionner", #selector(NSText.selectAll(_:)), "a")])
        add("Enregistrement", [("Enregistrer aussi les données brutes (1,2 Go par minute)", #selector(toggleRaw), "")])
        NSApp.mainMenu = bar
    }

    /// Widens the window rather than shrinking the picture, as far as the screen allows.
    @objc private func toggleSettings() {
        let isOpen = settingsButton.state == .on, width = isOpen ? SettingsPanel.width : 0
        var frame = window.frame
        if !isOpen { frame.size.width -= widening; widening = 0 } else if !window.styleMask.contains(.fullScreen), let screen = window.screen?.visibleFrame {
            widening = max(0, min(width, screen.width - frame.width))
            frame.size.width += widening
            frame.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
        }
        window.contentMinSize = NSSize(width: Self.smallest.width + width, height: Self.smallest.height)
        frame.size.width = max(frame.width, window.contentMinSize.width)
        settingsWidth.constant = width
        settings.isHidden = !isOpen
        if !window.styleMask.contains(.fullScreen) { window.setFrame(frame, display: true) }
    }
    @objc private func toggleRaw() { capture.isRawOn.toggle() }
    @objc private func openFolder() { NSWorkspace.shared.open(Library.folder) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard item.action == #selector(toggleRaw) else { return true }
        item.state = capture.isRawOn ? .on : .off
        return phase == .idle
    }

    private func requestAccess(_ type: AVMediaType, then next: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for: type) { granted in
            DispatchQueue.main.async {
                if granted { return next() }
                let name = type == .video ? "Appareil photo" : "Microphone"
                self.state = .failed("Autorisez l'accès « \(name) » dans\nPréférences Système › Sécurité et confidentialité,\npuis relancez l'application.")
                self.refresh()
            }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        box.runModal()
    }
}
