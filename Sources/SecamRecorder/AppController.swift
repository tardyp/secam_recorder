import AppKit
import AVFoundation

/// The set alone, without a title bar: dragged by its cabinet, resized by its edges.
private final class BareWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppController: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private enum Phase { case idle, starting, recording, saving }

    private let capture = Capture()
    private let window = BareWindow(contentRect: NSRect(origin: .zero, size: Drawing.size), styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
    private let television = TelevisionView()

    private var state = Capture.State.noAdapter
    private var phase = Phase.idle { didSet { refresh() } }
    private var hasPlayed = false
    private var quitWhenSaved = false
    private var clips = 0                       // played in a loop in test mode, 0 otherwise
    private var clip = 0
    private var timer: Timer?
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        television.settings.onChange = { [capture, television] in
            capture.filters = $0.filters
            capture.saturation = $0.saturation
            capture.isSoundOn = $0.isSoundOn
            capture.isBoostOn = $0.isBoostOn
            television.explain()
        }
        television.settings.restore()
        capture.onFrame = { [monitor = television.monitor] in monitor.show($0, at: $1) }
        capture.onState = { [weak self] in self?.changed($0) }
        capture.onRecordingFailed = { [weak self] in self?.saved($0, $1, interrupted: true) }
        capture.onClip = { [weak self] in self?.clip = $0; self?.refresh() }
        television.onTripleClick = { [weak self] in self?.toggleTest() }
        requestAccess(.video) { self.requestAccess(.audio) { self.capture.start() } }
        refresh()
    }

    /// Plays the raw data of test_data in a loop, to try the settings without a tape.
    private func toggleTest() {
        guard phase == .idle else { return }
        let found = clips == 0 ? RawClip.testData() : []
        television.display.notice = clips > 0 ? nil : found.isEmpty ? "Mode test : rien à lire dans test_data/raw" : "Mode test : trois clics sur l'écran pour en sortir"
        guard clips > 0 || !found.isEmpty else { return }
        clips = found.count
        clip = 0
        capture.play(found)
        refresh()
    }

    // MARK: Recording

    @objc private func toggleRecording() {
        television.display.hint = nil           // the counter matters more than the key under the pointer
        switch phase {
        case .idle: startRecording()
        case .recording: stopRecording()
        case .starting, .saving: break
        }
    }

    private func startRecording() {
        guard state == .live || state == .noPicture else { return }
        phase = .starting
        television.display.notice = capture.isRawOn ? "Avec les données brutes" : nil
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
        box.beginSheetModal(for: window) { _ in
            box.window.orderOut(nil)
            var kept = url
            do { kept = try Library.rename(url, to: field.stringValue) } catch {
                self.alert("La vidéo n'a pas pu être renommée", "Elle est enregistrée sous le nom « \(url.lastPathComponent) ».")
            }
            self.television.display.notice = "Enregistré : \(kept.deletingPathExtension().lastPathComponent)"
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

    // MARK: Interface

    private func changed(_ new: Capture.State) {
        state = new
        television.display.hint = nil           // the news first
        switch state {
        case .noAdapter, .failed: television.display.notice = nil
        case .noPicture, .live: break
        }
        if state == .live, !hasPlayed, clips == 0 {
            hasPlayed = true
            if phase == .idle { television.display.notice = "Les réglages s'appliquent aussi à la vidéo enregistrée" }
        }
        refresh()
    }

    private func refresh() {
        let advice: String
        switch state {
        case .noAdapter: television.cover(.unplugged); advice = "Branchez l'adaptateur vidéo USB"
        case .noPicture: television.cover(.stopped); advice = "Mettez la cassette en lecture"
        case .failed(let reason): television.cover(.dark); advice = reason
        case .live: television.cover(nil); advice = ""
        }

        let ready = state == .live || state == .noPicture, key = television.recordKey, display = television.display
        key.isEnabled = phase == .recording || (phase == .idle && ready)
        key.isHeld = phase == .starting || phase == .recording
        key.rename(phase == .recording ? "Arrêter" : "Enregistrer")
        display.isBrief = phase == .recording
        switch phase {
        case .recording: display.message = capture.recordedSeconds().map { "REC" + counter(Int($0)) } ?? "L'enregistrement démarrera dès la première image"
        case .saving: display.message = "Sauvegarde"
        case .starting, .idle: display.message = clips > 0 ? "Test \(clip + 1)/\(clips)" : state == .live ? "   " + counter(0) : advice
        }
    }

    /// On the right of the display, after three characters.
    private func counter(_ seconds: Int) -> String {
        let time = String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        return String(repeating: " ", count: max(0, LedDisplay.length - 3 - time.count)) + time
    }

    private func buildWindow() {
        window.title = "Magnétoscope SECAM"
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        television.recordKey.target = self
        television.recordKey.action = #selector(toggleRecording)
        television.videosKey.target = self
        television.videosKey.action = #selector(openFolder)
        window.contentView = television
        window.initialFirstResponder = television

        // The picture at its real size, or the largest set that fits a small screen.
        let screen = NSScreen.main?.visibleFrame.size ?? Drawing.size
        let scale = min(1, screen.width / Drawing.size.width, screen.height / Drawing.size.height)
        window.setContentSize(NSSize(width: Drawing.size.width * scale, height: Drawing.size.height * scale))
        window.contentAspectRatio = Drawing.size
        window.contentMinSize = NSSize(width: Drawing.size.width * 0.8, height: Drawing.size.height * 0.8)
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
                let title = "Autorisez l'accès « \(name) »", place = "Préférences Système › Sécurité et confidentialité"
                self.changed(.failed("\(title) dans \(place)"))
                self.alert(title, "Il se règle dans \(place).\nRelancez ensuite l'application.")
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
