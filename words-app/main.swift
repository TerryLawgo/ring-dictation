import SwiftUI
import AppKit

let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/RingDictation")

enum Kind: String, CaseIterable, Identifiable {
    case word = "生词", name = "人名", fix = "听错纠正"
    var id: String { rawValue }
    var file: URL { base.appendingPathComponent(["生词": "words.txt", "人名": "names.txt", "听错纠正": "aliases.txt"][rawValue]!) }
    var tip: String {
        switch self {
        case .word: return "产品名、专业词。英文会按你写的大小写输出。"
        case .name: return "说「艾特 + 名字」时，按读音自动写对。"
        case .fix: return "总是听错的词：左边填它写出来的，右边填正确的。"
        }
    }
}

final class Store: ObservableObject {
    @Published var kind: Kind = .word { didSet { search = ""; message = ""; load() } }
    @Published var rows: [String] = []
    @Published var search = ""
    @Published var message = ""
    init() { load() }

    private func lines() throws -> [String] {
        guard FileManager.default.fileExists(atPath: kind.file.path) else { return [] }
        return try String(contentsOf: kind.file, encoding: .utf8).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    func load() {
        do { rows = try lines().filter { !$0.hasPrefix("#") }.reversed() } catch { message = "读取失败：\(error.localizedDescription)" }
    }
    /// 每次都先重读文件再改，避免覆盖别处的修改；读不出来就不写。
    private func change(_ edit: (inout [String]) -> Void) -> Bool {
        do {
            var all = try lines()
            edit(&all)
            try (all.joined(separator: "\n") + "\n").write(to: kind.file, atomically: true, encoding: .utf8)
            load()
            return true
        } catch { message = "保存失败：\(error.localizedDescription)"; return false }
    }
    func add(_ text: String) -> Bool {
        let new = text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !new.isEmpty else { return false }
        let ok = change { all in
            for w in new { all.removeAll { $0.lowercased() == w.lowercased() }; all.append(w) }
        }
        if ok { message = "已添加 \(new.joined(separator: "、"))，立刻生效" }
        return ok
    }
    func addFix(_ wrong: String, _ right: String) -> Bool {
        let w = wrong.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !r.isEmpty, !w.contains("="), !w.hasPrefix("#") else { message = "两边都要填，左边不能有 = 或以 # 开头"; return false }
        let ok = change { all in
            all.removeAll { !$0.hasPrefix("#") && $0.components(separatedBy: "=")[0].trimmingCharacters(in: .whitespaces).lowercased() == w.lowercased() }
            all.append("\(w) = \(r)")
        }
        if ok { message = "已添加：\(w) → \(r)，立刻生效" }
        return ok
    }
    func remove(_ row: String) {
        if change({ $0.removeAll { $0 == row } }) { message = "已删除 \(row)" }
    }
}

struct Main: View {
    @ObservedObject var store: Store
    @State private var text = ""
    @State private var right = ""
    @FocusState private var focused: Bool
    var shown: [String] { store.search.isEmpty ? store.rows : store.rows.filter { $0.localizedCaseInsensitiveContains(store.search) } }

    func submit() {
        if store.kind == .fix ? store.addFix(text, right) : store.add(text) { text = ""; right = "" }
        focused = true
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $store.kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            Text(store.kind.tip).foregroundStyle(.secondary)
            HStack {
                TextField(store.kind == .fix ? "听成了" : "输入新词，多个用逗号隔开", text: $text).focused($focused).onSubmit(submit)
                if store.kind == .fix {
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    TextField("应该是", text: $right).onSubmit(submit)
                }
                Button("添加", action: submit).keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            Text(store.message.isEmpty ? " " : store.message).font(.callout).foregroundStyle(store.message.contains("失败") ? .red : .green).lineLimit(1)
            Divider()
            HStack {
                Text("共 \(store.rows.count) 个").foregroundStyle(.secondary)
                Spacer()
                TextField("搜索", text: $store.search).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            List(shown, id: \.self) { row in
                HStack {
                    Text(store.kind == .fix ? row.replacingOccurrences(of: " = ", with: "  →  ") : row)
                    Spacer()
                    Button { store.remove(row) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("删除").accessibilityLabel("删除 \(row)")
                }
            }
        }
        .padding(20).frame(minWidth: 460, minHeight: 520)
        .onAppear { focused = true }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    let store = Store()
    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu(), appItem = NSMenuItem(), editItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu!.addItem(withTitle: "退出戒指词表", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        menu.items = [appItem, editItem]
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "戒指词表"
        window.contentView = NSHostingView(rootView: Main(store: store))
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationDidBecomeActive(_ n: Notification) { store.load() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = Delegate()
app.delegate = delegate
app.run()
