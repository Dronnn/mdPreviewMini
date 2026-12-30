import AppKit
import UniformTypeIdentifiers

@main
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var documents: [URL: Document] = [:]

    static func main() {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = makeMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if documents.isEmpty { openDocument(nil) }
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach(open)
        if documents.isEmpty { NSApp.terminate(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        documents.values.allSatisfy { $0.save() } ? .terminateNow : .terminateCancel
    }

    @objc func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType("net.daringfireball.markdown"), .plainText, .json, .yaml].compactMap(\.self)
        if panel.runModal() == .OK { panel.urls.forEach(open) }
        if documents.isEmpty { NSApp.terminate(nil) }
    }

    private func open(_ url: URL) {
        let url = url.resolvingSymlinksInPath()
        if let document = documents[url] {
            document.window.makeKeyAndOrderFront(nil)
            return
        }
        do {
            let document = try Document(url: url)
            document.onClose = { [weak self] in self?.documents[url] = nil }
            documents[url] = document
            document.window.makeKeyAndOrderFront(nil)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func makeMenu() -> NSMenu {
        let name = ProcessInfo.processInfo.processName
        let main = NSMenu()

        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            menu.items = items
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
        }
        func item(_ title: String, _ action: Selector, _ key: String, tag: Int = 0) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.tag = tag
            return item
        }

        add(name, [
            item("Hide \(name)", #selector(NSApplication.hide), "h"),
            .separator(),
            item("Quit \(name)", #selector(NSApplication.terminate), "q"),
        ])
        add("File", [
            item("Open…", #selector(openDocument), "o"),
            item("Close", #selector(NSWindow.performClose), "w"),
        ])
        add("Edit", [
            item("Edit Mode", #selector(Document.toggleEditing), "e"),
            .separator(),
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            .separator(),
            item("Cut", #selector(NSText.cut), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste), "v"),
            item("Select All", #selector(NSText.selectAll), "a"),
            .separator(),
            item("Find…", #selector(NSTextView.performFindPanelAction), "f", tag: NSTextFinder.Action.showFindInterface.rawValue),
            item("Find Next", #selector(NSTextView.performFindPanelAction), "g", tag: NSTextFinder.Action.nextMatch.rawValue),
            item("Find Previous", #selector(NSTextView.performFindPanelAction), "G", tag: NSTextFinder.Action.previousMatch.rawValue),
        ])
        return main
    }
}
