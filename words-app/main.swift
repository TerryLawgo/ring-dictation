import SwiftUI
import AppKit

let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/RingDictation")

/// Interface text: Chinese when the installer put strings.json in the bundle, English otherwise.
let strings: [String: String] = Bundle.main.url(forResource: "strings", withExtension: "json")
    .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
func L(_ key: String, _ value: String = "") -> String { (strings[key] ?? key).replacingOccurrences(of: "%@", with: value) }

enum Kind: String, CaseIterable, Identifiable {
    case word, name, fix
    var id: String { rawValue }
    var file: URL { base.appendingPathComponent(["word": "words.txt", "name": "names.txt", "fix": "aliases.txt"][rawValue]!) }
    var title: String { [Kind.word: L("Words"), .name: L("Names"), .fix: L("Corrections")][self]! }
    var tip: String {
        switch self {
        case .word: return L("Tools, products and jargon. Typed with the casing you enter here.")
        case .name: return L("Say “at sign” plus the name to get an @mention.")
        case .fix: return L("For words it keeps getting wrong: what it types on the left, what you want on the right.")
        }
    }
}

final class Store: ObservableObject {
    @Published var kind: Kind = .word { didSet { search = ""; message = ""; load() } }
    @Published var rows: [String] = []
    @Published var search = ""
    @Published var message = ""
    @Published var failed = false
    init() { load() }

    private func lines() throws -> [String] {
        guard FileManager.default.fileExists(atPath: kind.file.path) else { return [] }
        return try String(contentsOf: kind.file, encoding: .utf8).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    func load() {
        do { rows = try lines().filter { !$0.hasPrefix("#") }.reversed() } catch { message = L("Failed to read: %@", error.localizedDescription); failed = true }
    }
    /// Re-read the file before every change so edits made elsewhere survive; never write if it cannot be read.
    private func change(_ edit: (inout [String]) -> Void) -> Bool {
        do {
            var all = try lines()
            edit(&all)
            try (all.joined(separator: "\n") + "\n").write(to: kind.file, atomically: true, encoding: .utf8)
            load()
            return true
        } catch { message = L("Failed to save: %@", error.localizedDescription); failed = true; return false }
    }
    func add(_ text: String) -> Bool {
        let new = text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard !new.isEmpty else { return false }
        let ok = change { all in
            for w in new { all.removeAll { $0.lowercased() == w.lowercased() }; all.append(w) }
        }
        if ok { message = L("Added %@. Active now", new.joined(separator: ", ")); failed = false }
        return ok
    }
    func addFix(_ wrong: String, _ right: String) -> Bool {
        let w = wrong.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !r.isEmpty, !w.contains("="), !w.hasPrefix("#") else { message = L("Fill in both sides. The left one cannot contain = or start with #"); return false }
        let ok = change { all in
            all.removeAll { !$0.hasPrefix("#") && $0.components(separatedBy: "=")[0].trimmingCharacters(in: .whitespaces).lowercased() == w.lowercased() }
            all.append("\(w) = \(r)")
        }
        if ok { message = L("Added %@. Active now", "\(w) → \(r)"); failed = false }
        return ok
    }
    func remove(_ row: String) {
        if change({ $0.removeAll { $0 == row } }) { message = L("Removed %@", row); failed = false }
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
            Picker("", selection: $store.kind) { ForEach(Kind.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented).labelsHidden()
            Text(store.kind.tip).foregroundStyle(.secondary)
            HStack {
                TextField(store.kind == .fix ? L("Heard as") : L("New words, separated by commas"), text: $text).focused($focused).onSubmit(submit)
                if store.kind == .fix {
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                    TextField(L("Should be"), text: $right).onSubmit(submit)
                }
                Button(L("Add"), action: submit).keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }.textFieldStyle(.roundedBorder).controlSize(.large)
            Text(store.message.isEmpty ? " " : store.message).font(.callout).foregroundStyle(store.failed ? .red : .green).lineLimit(1)
            Divider()
            HStack {
                Text(L("%@ entries", "\(store.rows.count)")).foregroundStyle(.secondary)
                Spacer()
                TextField(L("Search"), text: $store.search).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            List(shown, id: \.self) { row in
                HStack {
                    Text(store.kind == .fix ? row.replacingOccurrences(of: " = ", with: "  →  ") : row)
                    Spacer()
                    Button { store.remove(row) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help(L("Remove")).accessibilityLabel(L("Remove") + " " + row)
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
        appItem.submenu!.addItem(withTitle: L("Quit Ring Words"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: L("Edit"))
        edit.addItem(withTitle: L("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        menu.items = [appItem, editItem]
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L("Ring Words")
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
