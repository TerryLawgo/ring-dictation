import AppKit
import AVFoundation
import ApplicationServices
import Carbon
import CoreBluetooth

// Ring Live: when the ring's Bluetooth advert says it is recording, listen with the Mac's microphone and type live.
// Recognition runs in RingDictation's local server. Anything missed is filled in from the ring's own recording.

/// Interface text: Chinese when the installer put strings.json in the bundle, English otherwise.
let strings: [String: String] = Bundle.main.url(forResource: "strings", withExtension: "json")
    .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
func L(_ key: String, _ value: String = "") -> String { (strings[key] ?? key).replacingOccurrences(of: "%@", with: value) }

let args = CommandLine.arguments
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let base = option("--base").map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/RingDictation")
let port = option("--port") ?? "8765"
let simulate = option("--simulate")      // testing: a 16 kHz mono WAV stands in for the ring and the mic

let logQueue = DispatchQueue(label: "log")
func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let line = f.string(from: Date()) + " " + s + "\n"
    logQueue.async {
        let url = base.appendingPathComponent("live.log")
        if let n = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, n > 1_000_000 { try? FileManager.default.removeItem(at: url) }
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    }
}

/// Captures audio as 16 kHz mono s16le.
final class Recorder {
    private var engine: AVAudioEngine?
    private let lock = NSLock()
    private var pcm = Data()
    private(set) var floor: Float = 0.02, peak: Float = 0
    private(set) var heardVoice = false
    private(set) var lastVoice = Date()
    private(set) var started = Date()

    func start() throws {
        reset()
        let e = AVAudioEngine(), input = e.inputNode, from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0 else { throw NSError(domain: L("No microphone available"), code: 1) }
        let to = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        guard let conv = AVAudioConverter(from: from, to: to) else { throw NSError(domain: L("Unsupported microphone format"), code: 2) }
        input.installTap(onBus: 0, bufferSize: 2048, format: from) { [weak self] buf, _ in
            let cap = AVAudioFrameCount(Double(buf.frameLength) * 16000 / from.sampleRate) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: cap) else { return }
            var given = false
            conv.convert(to: out, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true; status.pointee = .haveData; return buf
            }
            if let p = out.int16ChannelData, out.frameLength > 0 { self?.append(Data(bytes: p[0], count: Int(out.frameLength) * 2)) }
        }
        try e.start()
        engine = e
    }
    func reset() { lock.lock(); pcm.removeAll(); heardVoice = false; floor = 0.02; peak = 0; started = Date(); lastVoice = started; lock.unlock() }
    func append(_ d: Data) {
        let level: Float = d.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            return s.isEmpty ? 0 : sqrt(s.reduce(Float(0)) { $0 + pow(Float($1) / 32768, 2) } / Float(s.count))
        }
        lock.lock(); defer { lock.unlock() }
        if pcm.isEmpty { started = Date().addingTimeInterval(-Double(d.count) / 32000) }
        pcm.append(d)
        floor = min(floor * 1.002, max(level, 0.0005))
        peak = max(peak * 0.999, level)
        // much quieter than the speech so far counts as silence
        if level > max(0.006, floor * 3, peak * 0.15) { heardVoice = true; lastVoice = Date() }
    }
    func snapshot() -> Data { lock.lock(); defer { lock.unlock() }; return pcm }
    func stop() { engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil }
}

/// Live text at the bottom of the screen; never takes focus or blocks the mouse.
final class Bubble {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.ignoresMouseEvents = true; panel.hidesOnDeactivate = false
        let v = NSVisualEffectView()
        v.material = .hudWindow; v.state = .active; v.wantsLayer = true
        v.layer?.cornerRadius = 16; v.layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 20, weight: .medium); label.textColor = .labelColor
        v.addSubview(label); panel.contentView = v
    }
    func show(_ text: String) {
        label.stringValue = text
        let screen = NSScreen.main?.visibleFrame ?? .zero, maxW = min(720, screen.width - 80)
        let fit = label.sizeThatFits(NSSize(width: maxW - 44, height: 2000))
        let w = max(160, ceil(fit.width) + 44), h = ceil(fit.height) + 28
        label.frame = NSRect(x: 22, y: 14, width: w - 44, height: ceil(fit.height))
        panel.setFrame(NSRect(x: screen.midX - w / 2, y: screen.minY + 60, width: w, height: h), display: true)
        panel.orderFrontRegardless()
    }
    func hide() { panel.orderOut(nil) }
}

/// Types straight into the current field and backspaces when the recognized text changes.
final class Writer {
    private static let mark: Int64 = 0x52494E47      // marks our own key events, to tell them from the user's
    private let fake: Bool                           // testing: write to memory only
    private(set) var written = ""
    private(set) var blocked = false
    private(set) var fakeField = ""
    private(set) var deletions = 0
    private var previous = "", app: pid_t = 0, lastEdit = Date.distantPast
    private var saved: [NSPasteboardItem]?, change = 0, monitor: Any?
    init(fake: Bool) { self.fake = fake }

    static var allowed: Bool { AXIsProcessTrusted() }

    func begin() {
        written = ""; previous = ""; blocked = false; lastEdit = .distantPast; deletions = 0; fakeField = ""
        guard !fake else { return }
        app = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        if monitor == nil {
            // a click or keypress may have moved the cursor: stop at once, never backspace blindly
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] e in
                if e.type == .keyDown, e.cgEvent?.getIntegerValueField(.eventSourceUserData) == Writer.mark { return }
                self?.block()
            }
        }
    }
    func block() { blocked = true }

    /// Interim result: only type what two passes in a row agree on.
    func partial(_ text: String) {
        let agreed = String(zip(text, previous).prefix { $0 == $1 }.map { $0.0 })
        previous = text
        guard Date().timeIntervalSince(lastEdit) > 0.25 else { return }
        if agreed.hasPrefix(written) { if agreed != written { replace(with: agreed) } }
        else if !written.hasPrefix(agreed) { replace(with: agreed) }
    }
    /// Final result. Returns false if the cursor moved and the text is incomplete.
    func finish(_ text: String) -> Bool { replace(with: text); let ok = !blocked && written == text; end(); return ok }

    private func replace(with text: String) {
        guard check() else { return }
        let keep = zip(written, text).prefix { $0 == $1 }.count
        let back = written.count - keep, add = String(text.dropFirst(keep))
        guard back > 0 || !add.isEmpty else { return }
        deletions += back; written = text; lastEdit = Date()
        if fake { fakeField = String(fakeField.dropLast(back)) + add; return }
        for _ in 0..<back { key(51) }
        if !add.isEmpty { paste(add) }
    }
    private func check() -> Bool {
        if fake || blocked { return !blocked }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != app || IsSecureEventInputEnabled() { blocked = true }
        return !blocked
    }
    private func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
            e?.flags = flags
            e?.setIntegerValueField(.eventSourceUserData, value: Writer.mark)
            e?.post(tap: .cghidEventTap)
        }
    }
    private func paste(_ s: String) {
        let pb = NSPasteboard.general
        if saved == nil || pb.changeCount != change {      // first paste, or the user copied something meanwhile
            saved = (pb.pasteboardItems ?? []).map { old in
                let c = NSPasteboardItem()
                for t in old.types { if let d = old.data(forType: t) { c.setData(d, forType: t) } }
                return c
            }
        }
        let item = NSPasteboardItem()
        item.setString(s, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.clearContents(); pb.writeObjects([item]); change = pb.changeCount
        key(9, .maskCommand)
    }
    func end() {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        guard let old = saved else { return }
        saved = nil
        let mark = change
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard self.saved == nil, NSPasteboard.general.changeCount == mark else { return }
            NSPasteboard.general.clearContents()
            if !old.isEmpty { NSPasteboard.general.writeObjects(old) }
        }
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate, CBCentralManagerDelegate {
    private let service = CBUUID(string: "607B5C9B-3700-4E94-F44A-2DF900BCB0C3")
    private var item: NSStatusItem!
    private let row = NSMenuItem(title: L("Starting…"), action: nil, keyEquivalent: "")
    private let toggle = NSMenuItem(title: L("Live typing"), action: #selector(flip), keyEquivalent: "")
    private var central: CBCentralManager?
    private let rec = Recorder(), bubble = Bubble(), writer = Writer(fake: simulate != nil)
    private var direct = false            // type into the field; without Accessibility permission, fall back to the bubble
    private var session: String?          // nil when idle
    private var finishing = false, busy = false
    private var lastText = "", lastChange = Date()
    private var lastAdv = Date.distantPast, lastFlag = false, armed = true, endedCount: UInt8?
    private var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "paused") }
        set { UserDefaults.standard.set(newValue, forKey: "paused") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        toggle.target = self
        let menu = NSMenu(); menu.delegate = self
        menu.items = [row, .separator(), toggle, .separator(),
                      NSMenuItem(title: L("Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")]
        item.menu = menu
        icon()
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.tick() }
        if let path = simulate { return runSimulation(path) }
        if !Writer.allowed { AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary) }
        log("accessibility: \(Writer.allowed)")
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            log("microphone: \(ok)")
            DispatchQueue.main.async {
                if !ok { self.row.title = "⚠️ " + L("Microphone permission needed") }
                self.central = CBCentralManager(delegate: self, queue: nil)
            }
        }
        // macOS throttles long scans; restart regularly to stay responsive
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self, self.session == nil, self.central?.state == .poweredOn else { return }
            self.central?.stopScan(); self.scan()
        }
    }
    private func icon() { item.button?.image = NSImage(systemSymbolName: paused ? "waveform.slash" : "waveform", accessibilityDescription: L("Ring Live")) }
    @objc private func flip() { paused.toggle(); icon(); if paused, session != nil { close("turned off") } }
    func menuNeedsUpdate(_ menu: NSMenu) { toggle.state = paused ? .off : .on }

    // MARK: Ring signal
    private func scan() { central?.scanForPeripherals(withServices: [service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]) }
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("bluetooth state: \(c.state.rawValue)")
        switch c.state {
        case .poweredOn: scan(); if !row.title.hasPrefix("⚠️") { row.title = L("Waiting for the ring") }
        case .unauthorized: row.title = "⚠️ " + L("Bluetooth permission needed")
        case .poweredOff: row.title = "⚠️ " + L("Bluetooth is off")
        default: break
        }
    }
    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        // 2-byte company ID + 4-byte fingerprint + 1-byte recording count + 1-byte flags (0x20 = recording)
        guard let d = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, d.count >= 8 else { return }
        let b = [UInt8](d)
        signal(recording: b[7] & 0x20 != 0, count: b[6], rssi: rssi.intValue)
    }
    private func signal(recording: Bool, count: UInt8, rssi: Int) {
        let gap = Date().timeIntervalSince(lastAdv)
        if recording != lastFlag || gap > 1 { log("ring recording=\(recording) count=\(count) rssi=\(rssi) gap=\(String(format: "%.1f", min(gap, 999)))s") }
        lastAdv = Date(); lastFlag = recording
        if !recording {
            armed = true
            if session != nil { finish("released") }
        } else if session == nil, !paused {
            // macOS may repeat a stale advert after we end; a new press needs a changed count or a "not recording" advert
            if armed || endedCount != count { begin(count) }
        }
        if session != nil { endedCount = count }
    }

    // MARK: One dictation
    private func begin(_ count: UInt8) {
        do { if simulate == nil { try rec.start() } else { rec.reset() } }
        catch { row.title = "⚠️ \((error as NSError).domain)"; log("capture failed: \(error)"); armed = false; endedCount = count; return }
        session = UUID().uuidString; finishing = false; armed = false; lastText = ""; lastChange = Date()
        direct = simulate != nil || Writer.allowed
        log("listening, direct=\(direct)")
        if direct { writer.begin(); item.button?.image = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: L("Listening")) }
        else { bubble.show(L("● Listening…")) }
    }
    private func tick() {
        guard session != nil, !finishing else { return }
        let now = Date(), quiet = now.timeIntervalSince(rec.lastVoice), silentLink = now.timeIntervalSince(lastAdv) > 1
        if now.timeIntervalSince(rec.started) > 120 { return finish("over 2 minutes") }
        // no release signal while the phone is connected to the ring, so go by pauses
        if silentLink, rec.heardVoice, quiet > 0.8 { return finish("pause") }
        // with background noise a pause is not audible; see if the text stopped changing
        if silentLink, !lastText.isEmpty, now.timeIntervalSince(lastChange) > 1.0 { return finish("text settled") }
        if silentLink, rec.heardVoice, lastText.isEmpty, now.timeIntervalSince(lastChange) > 8 { return close("no speech") }
        if silentLink, !rec.heardVoice, quiet > 5 { return close("no sound") }
        if rec.heardVoice, !busy { send(final: false) }
    }
    private func finish(_ why: String) {
        guard session != nil, !finishing else { return }
        finishing = true
        log("end: \(why) floor=\(rec.floor) peak=\(rec.peak) quiet=\(String(format: "%.1f", Date().timeIntervalSince(rec.lastVoice)))s")
        DispatchQueue.main.asyncAfter(deadline: .now() + (why == "released" ? 0.2 : 0)) { [weak self] in
            guard let self, self.session != nil else { return }
            self.rec.stop()
            guard self.rec.heardVoice, self.rec.snapshot().count > 16000 else { return self.close("too short or silent") }
            self.send(final: true)
        }
    }
    /// Closed before finishing: erase the partial text, the ring's own recording will supply the whole sentence
    private func close(_ why: String, completed: Bool = false) {
        if direct, session != nil, !completed, !writer.written.isEmpty { _ = writer.finish("") }
        log("closed: \(why)"); rec.stop(); session = nil; finishing = false; bubble.hide(); icon(); writer.end(); row.title = L("Waiting for the ring") }

    private func send(final: Bool) {
        guard let id = session, let token = try? String(contentsOf: base.appendingPathComponent("token.txt"), encoding: .utf8) else { return close("no token") }
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/live?id=\(id)&start=\(Int(rec.started.timeIntervalSince1970 * 1000))&final=\(final ? 1 : 0)&direct=\(direct ? 1 : 0)")!)
        r.httpMethod = "POST"; r.timeoutInterval = 25
        r.setValue(token.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Ring-Token")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        busy = true
        URLSession.shared.uploadTask(with: r, from: rec.snapshot()) { data, _, error in
            let o = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                self.busy = false
                guard self.session == id else { return }
                if o?["cancel"] as? Bool == true { return self.close("ring recording arrived first and will be typed") }
                if self.direct, let text = o?["text"] as? String, final || o?["done"] as? Bool == true { return self.complete(text) }
                guard let text = o?["text"] as? String else { log("no answer from the recognizer: \(error?.localizedDescription ?? "-")"); return self.close("recognizer problem, waiting for the ring recording") }
                if final { return self.close("done, \(text.count) chars") }
                let bare = text.filter { $0.isLetter || $0.isNumber }
                if bare != self.lastText { self.lastText = bare; self.lastChange = Date() }
                if self.direct { if !self.finishing { self.writer.partial(self.trim(text)) } }
                else if !text.isEmpty, !self.finishing {
                    self.bubble.show(text.hasSuffix("。") ? String(text.dropLast()) : text)
                }
            }
        }.resume()
    }

    /// Closing punctuation often changes midway, so hold it back
    private func trim(_ s: String) -> String { var t = s; while let c = t.last, "。，？！、,.?!".contains(c) { t.removeLast() }; return t }
    private func complete(_ text: String) {
        let ok = writer.finish(text)
        if simulate != nil { print("field: \(writer.fakeField) | backspaces \(writer.deletions)") }
        close("done, \(text.count) chars, \(writer.deletions) backspaces, complete=\(ok)", completed: true)
        guard !ok, !text.isEmpty else { return }
        // the cursor moved: do not force it, put the whole text on the clipboard
        if simulate == nil { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
        bubble.show(L("The cursor moved, so typing stopped. The full text is copied, just paste it"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if self.session == nil { self.bubble.hide() } }
    }

    // MARK: Testing
    private func runSimulation(_ path: String) {
        guard let wav = FileManager.default.contents(atPath: path) else { exit(2) }
        let noRelease = args.contains("--no-release")
        if args.contains("--interrupt") { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.writer.block() } }
        var pos = 44
        signal(recording: true, count: 1, rssi: -50)
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self else { return }
            if self.session == nil { t.invalidate(); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) }; return }
            if pos < wav.count {
                let end = min(pos + 3200, wav.count)
                self.rec.append(wav.subdata(in: pos..<end)); pos = end
                if !noRelease { self.signal(recording: true, count: 1, rssi: -50) }
            } else if noRelease { self.rec.append(Data(count: 3200)) }
            else { self.signal(recording: false, count: 2, rssi: -50) }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
