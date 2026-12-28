import AppKit

/// One window with one file. Opens for reading, Cmd+E switches to editing, changes are saved automatically.
final class Document: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, NSMenuItemValidation {
    let window: NSWindow
    var onClose: (() -> Void)?

    private let url: URL
    private let storage = NSTextStorage()
    private let layout = MarkdownLayoutManager()
    private let textView: NSTextView
    /// Text of the file. While editing, the text view is ahead of it.
    private var source = ""
    private var anchors: [Markdown.Anchor] = []
    private let undo = UndoManager()
    private var encoding = String.Encoding.utf8
    private var modified: Date?
    private var isDirty = false
    /// Edited area as distances from the start and from the end of the text.
    private var pendingEdit: (head: Int, tail: Int)?

    init(url: URL) throws {
        self.url = url

        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.allowsNonContiguousLayout = true
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: true)
        textView = NSTextView(frame: window.contentLayoutRect, textContainer: container)
        super.init()

        try load()

        layout.delegate = layout
        storage.delegate = self

        textView.delegate = self
        textView.isEditable = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = .width
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 28, height: 24)

        let scrollView = NSScrollView(frame: window.contentLayoutRect)
        scrollView.hasVerticalScroller = true
        scrollView.documentView = textView

        window.contentView = scrollView
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.depthLimit = .twentyfourBitRGB // wide color doubles the window memory
        window.title = url.lastPathComponent
        window.representedURL = url
        window.initialFirstResponder = textView
        if !window.setFrameUsingName("main") { window.center() }
        if let front = NSApp.mainWindow {
            window.setFrameTopLeftPoint(NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24))
        }

        render()
    }

    // MARK: - Modes

    @objc func toggleEditing(_ sender: Any?) {
        guard textView.isEditable || isWritable, save() else { return }
        let top = sourceIndex(firstVisibleCharacter)
        let caret = sourceIndex(textView.selectedRange().location)
        textView.breakUndoCoalescing()
        textView.isEditable.toggle()
        layout.isReading = !textView.isEditable
        render()
        scroll(toCharacter: renderedIndex(top))

        if textView.isEditable {
            let visible = layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
            let isVisible = caret >= visible.location && caret <= NSMaxRange(visible)
            textView.setSelectedRange(NSRange(location: isVisible ? caret : top, length: 0))
            window.makeFirstResponder(textView)
        } else {
            textView.setSelectedRange(NSRange(location: renderedIndex(caret), length: 0))
        }
    }

    /// Works in both modes. The text length stays the same, so the anchors do too.
    private func toggleCheckbox(near index: Int) {
        guard isWritable, !reloadIfChanged() else { return }
        var box = NSRange()
        _ = storage.attribute(.link, at: index, longestEffectiveRange: &box, in: NSRange(location: 0, length: storage.length))
        let state = NSRange(location: box.location + 1, length: 1)
        guard box.length == 3, let isDone = storage.attribute(.check, at: state.location, effectiveRange: nil) as? Bool else { return }
        let mark = isDone ? " " : "x"

        if textView.isEditable {
            let selection = textView.selectedRange()
            textView.insertText(mark, replacementRange: state)
            textView.setSelectedRange(selection)
            return
        }
        source = (source as NSString).replacingCharacters(in: NSRange(location: sourceIndex(state.location), length: 1), with: mark)
        storage.beginEditing()
        storage.replaceCharacters(in: state, with: mark)
        storage.addAttribute(.check, value: !isDone, range: state)
        storage.endEditing()
        pendingEdit = nil
        isDirty = true
        save()
    }

    private var isWritable: Bool {
        if FileManager.default.isWritableFile(atPath: url.path) { return true }
        window.subtitle = "Read-only file"
        NSSound.beep()
        return false
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.state = textView.isEditable ? .on : .off
        return true
    }

    private func render() {
        // The only links while editing are checkboxes, they look like plain brackets.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        if layout.isReading { textView.linkTextAttributes?[.foregroundColor] = NSColor.linkColor }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: source)
        Markdown.style(storage, reading: layout.isReading)
        anchors = layout.isReading ? Markdown.renderTables(storage) : [(0, 0)]
        storage.endEditing()
        pendingEdit = nil
        updateTypingAttributes()
    }

    private func sourceIndex(_ index: Int) -> Int {
        let next = anchors.firstIndex { $0.rendered > index } ?? anchors.count
        let anchor = anchors[next - 1]
        return min(anchor.source + index - anchor.rendered, next < anchors.count ? anchors[next].source : .max)
    }

    private func renderedIndex(_ index: Int) -> Int {
        let next = anchors.firstIndex { $0.source > index } ?? anchors.count
        let anchor = anchors[next - 1]
        return min(anchor.rendered + index - anchor.source, next < anchors.count ? anchors[next].rendered : .max)
    }

    private func updateTypingAttributes() {
        let caret = textView.selectedRange().location
        let isLineStart = caret == 0 || caret > storage.length || storage.mutableString.character(at: caret - 1) == 10
        textView.typingAttributes = isLineStart ? Markdown.base : storage.attributes(at: caret - 1, effectiveRange: nil)
    }

    private var visibleGlyphs: NSRange {
        guard let container = textView.textContainer else { return NSRange() }
        let origin = textView.textContainerOrigin
        return layout.glyphRange(forBoundingRect: textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
    }

    private var firstVisibleCharacter: Int {
        textView.visibleRect.minY <= 0 ? 0 : layout.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil).location
    }

    private func scroll(toCharacter index: Int) {
        guard index > 0, index < storage.length else { return }
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        let rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil)
        textView.scroll(NSPoint(x: 0, y: rect.minY + textView.textContainerOrigin.y))
    }

    // MARK: - File

    private var modificationDate: Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private func load() throws {
        let date = modificationDate
        let data = try Data(contentsOf: url)
        var text = String(data: data, encoding: .utf8)
        encoding = .utf8
        if text == nil {
            var converted: NSString?
            encoding = .init(rawValue: NSString.stringEncoding(for: data, encodingOptions: [.allowLossyKey: false],
                                                               convertedString: &converted, usedLossyConversion: nil))
            text = converted as String?
        }
        guard let text else { throw CocoaError(.fileReadUnknownStringEncoding, userInfo: [NSURLErrorKey: url]) }
        modified = date
        source = text
    }

    /// Picks up changes made by other apps. Returns true if the text was replaced.
    @discardableResult
    private func reloadIfChanged() -> Bool {
        guard !isDirty, let date = modificationDate, date != modified else { return false }
        let top = firstVisibleCharacter
        guard (try? load()) != nil else { return false }
        undo.removeAllActions()
        render()
        scroll(toCharacter: top)
        return true
    }

    /// Writes in place, so the file keeps its tags, permissions and links.
    @discardableResult
    @objc func save() -> Bool {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(save), object: nil)
        guard isDirty else { return true }
        if textView.isEditable { source = storage.snapshot }
        do {
            if !source.canBeConverted(to: encoding) { encoding = .utf8 }
            try source.write(to: url, atomically: false, encoding: encoding)
            modified = modificationDate
            isDirty = false
            return true
        } catch {
            let alert = NSAlert(error: error)
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: "Discard Changes")
            if alert.runModal() == .alertFirstButtonReturn { return false }
            isDirty = false
            try? load()
            render()
            return true
        }
    }

    // MARK: - Delegates

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let tail = textStorage.length - NSMaxRange(editedRange)
        pendingEdit = (min(pendingEdit?.head ?? .max, editedRange.location), min(pendingEdit?.tail ?? .max, tail))
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        !reloadIfChanged()
    }

    func textDidChange(_ notification: Notification) {
        if let edit = pendingEdit {
            pendingEdit = nil
            Markdown.style(storage, from: edit.head, to: storage.length - edit.tail, reading: false)
            updateTypingAttributes()
        }
        isDirty = true
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(save), object: nil)
        perform(#selector(save), with: nil, afterDelay: 0.5)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard textView.isEditable, selector == #selector(NSResponder.cancelOperation) || selector == #selector(NSTextView.complete)
        else { return false }
        toggleEditing(nil)
        return true
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if link as? String == Markdown.checkboxLink {
            toggleCheckbox(near: charIndex)
            return true
        }
        guard let link = link as? String,
              let target = URL(string: link, relativeTo: url)?.absoluteURL else { return true }
        if !target.isFileURL {
            if ["http", "https", "mailto"].contains(target.scheme?.lowercased()) { NSWorkspace.shared.open(target) }
        } else if ["md", "markdown"].contains(target.pathExtension.lowercased()) {
            NSApp.delegate?.application?(NSApp, open: [URL(fileURLWithPath: target.path)])
        } else if target.path != url.path {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
        return true
    }

    /// Undo works only while editing.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        textView.isEditable ? undo : nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        reloadIfChanged()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        save()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: "main")
        onClose?()
    }
}
