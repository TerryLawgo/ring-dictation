import AppKit
import ApplicationServices
import Carbon
import ServiceManagement

let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/RingDictation")

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private let statusRow = NSMenuItem(title: "启动中…", action: nil, keyEquivalent: "")
    private let axRow = NSMenuItem(title: "", action: #selector(fixAX), keyEquivalent: "")
    private let onRow = NSMenuItem(title: "自动输入", action: #selector(toggleOn), keyEquivalent: "")
    private let loginRow = NSMenuItem(title: "开机启动", action: #selector(toggleLogin), keyEquivalent: "")
    private var child: Process?
    private var stdinPipe = Pipe()
    private var buffer = Data()
    private var restarts = 0
    private var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "paused") }
        set { UserDefaults.standard.set(newValue, forKey: "paused") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        let words = NSMenuItem(title: "编辑词表…", action: #selector(editWords), keyEquivalent: "")
        let logs = NSMenuItem(title: "查看日志…", action: #selector(openLog), keyEquivalent: "")
        for r in [axRow, onRow, loginRow, words, logs] { r.target = self }
        menu.items = [statusRow, axRow, .separator(), onRow, words, loginRow, logs, .separator(),
                      NSMenuItem(title: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")]
        item.menu = menu
        icon()
        if !AXIsProcessTrusted() { promptAX() }
        if !UserDefaults.standard.bool(forKey: "loginConfigured") {
            do { try SMAppService.mainApp.register(); UserDefaults.standard.set(true, forKey: "loginConfigured") }
            catch { NSLog("login item: \(error)") }
        }
        startServer()
    }

    func applicationWillTerminate(_ n: Notification) { child?.terminationHandler = nil; child?.terminate() }

    private func icon() {
        item.button?.image = NSImage(systemSymbolName: paused ? "mic.slash" : "mic.circle", accessibilityDescription: "戒指听写")
    }

    private func startServer() {
        let p = Process(), out = Pipe()
        stdinPipe = Pipe()
        p.executableURL = base.appendingPathComponent("venv/bin/python")
        p.arguments = ["-I", base.appendingPathComponent("src/server.py").path]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        p.standardInput = stdinPipe
        p.standardOutput = out
        let err = base.appendingPathComponent("server-stderr.log")
        FileManager.default.createFile(atPath: err.path, contents: nil)
        p.standardError = FileHandle(forWritingAtPath: err.path)
        buffer.removeAll()
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.feed(d) }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.restarts += 1
                if self.restarts > 5 { self.statusRow.title = "已停止，请看日志后重开"; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.startServer() }
            }
        }
        do { try p.run(); child = p } catch { statusRow.title = "无法启动识别服务" }
    }

    private func feed(_ d: Data) {
        buffer.append(d)
        while let i = buffer.firstIndex(of: 10) {
            let line = buffer[buffer.startIndex..<i]
            buffer.removeSubrange(buffer.startIndex...i)
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: String] else { continue }
            if let s = o["status"] { statusRow.title = s; if s == "就绪" { restarts = 0 } }
            if let e = o["error"] { statusRow.title = "⚠️ " + e }
            if let t = o["text"] { insert(t) }
        }
    }

    private func insert(_ text: String) {
        if paused { statusRow.title = "已暂停，未输入"; return }
        guard AXIsProcessTrusted() else { statusRow.title = "⚠️ 缺少辅助功能权限"; return }
        if IsSecureEventInputEnabled() { statusRow.title = "密码框中，未输入"; return }
        let pb = NSPasteboard.general
        let saved = (pb.pasteboardItems ?? []).map { old -> NSPasteboardItem in
            let copy = NSPasteboardItem()
            for t in old.types { if let d = old.data(forType: t) { copy.setData(d, forType: t) } }
            return copy
        }
        let fresh = NSPasteboardItem()
        fresh.setString(text, forType: .string)
        fresh.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pb.clearContents()
        pb.writeObjects([fresh])
        let mark = pb.changeCount
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)   // V
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
        statusRow.title = "已输入 \(text.count) 字"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard pb.changeCount == mark else { return }   // 期间用户复制了别的，就不覆盖
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        axRow.title = AXIsProcessTrusted() ? "辅助功能权限：✓" : "辅助功能权限：✗ 点此打开"
        onRow.state = paused ? .off : .on
        loginRow.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func promptAX() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }
    @objc private func fixAX() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func toggleOn() { paused.toggle(); icon() }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { NSLog("login item: \(error)") }
    }
    @objc private func editWords() { openText("words.txt") }
    @objc private func openLog() { openText("ring.log") }
    private func openText(_ name: String) {
        NSWorkspace.shared.open([base.appendingPathComponent(name)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
