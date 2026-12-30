import AppKit

/// One window with one file. Opens for reading, Cmd+E switches to editing, changes are saved automatically.
final class Document: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, NSMenuItemValidation {
    let window: NSWindow
    var onClose: (() -> Void)?

    private let file: DocumentFile
    /// Other text files are shown as they are.
    private let isMarkdown: Bool
    private let storage = NSTextStorage()
    private let layout = MarkdownLayoutManager()
    private let textView: NSTextView
    private var anchors: [Markdown.Anchor] = []
    private let undo = UndoManager()
    private var isDirty = false
    private var autosave: Timer?
    /// Edited area as distances from the start and from the end of the text.
    private var pendingEdit: (head: Int, tail: Int)?

    private static let markdownExtensions: Set = ["md", "markdown"]

    init(url: URL) throws {
        file = try DocumentFile(url: url)
        isMarkdown = Self.markdownExtensions.contains(url.pathExtension.lowercased())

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

        if isMarkdown { layout.delegate = layout }
        storage.delegate = self
        configureTextView()
        configureWindow()
        render()
        watchFile()
    }

    private func configureTextView() {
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
    }

    private func configureWindow() {
        let scrollView = NSScrollView(frame: window.contentLayoutRect)
        scrollView.hasVerticalScroller = true
        scrollView.documentView = textView

        window.contentView = scrollView
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.depthLimit = .twentyfourBitRGB // wide color doubles the window memory
        window.title = file.url.lastPathComponent
        window.representedURL = file.url
        window.initialFirstResponder = textView
        if !window.setFrameUsingName("main") { window.center() }
        if let front = NSApp.mainWindow {
            window.setFrameTopLeftPoint(NSPoint(x: front.frame.minX + 24, y: front.frame.maxY - 24))
        }
    }

    // MARK: - Modes

    @objc func toggleEditing(_ sender: Any?) {
        guard textView.isEditable || checkWritable(), save() else { return }
        let top = sourceIndex(firstVisibleCharacter)
        let caret = sourceIndex(textView.selectedRange().location)
        textView.breakUndoCoalescing()
        textView.isEditable.toggle()
        layout.isReading = !textView.isEditable
        if isMarkdown {
            render()
            scroll(toCharacter: renderedIndex(top))
        }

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
        guard checkWritable(), !reloadIfChanged() else { return }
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
        do {
            try file.write((file.text as NSString).replacingCharacters(in: NSRange(location: sourceIndex(state.location), length: 1), with: mark))
        } catch {
            NSAlert(error: error).runModal()
            return
        }
        undo.removeAllActions()
        storage.beginEditing()
        storage.replaceCharacters(in: state, with: mark)
        storage.addAttribute(.check, value: !isDone, range: state)
        storage.endEditing()
        pendingEdit = nil
    }

    private func checkWritable() -> Bool {
        let isWritable = FileManager.default.isWritableFile(atPath: file.url.path)
        window.subtitle = isWritable ? "" : "Read-only file"
        if !isWritable { NSSound.beep() }
        return isWritable
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.state = textView.isEditable ? .on : .off
        return true
    }

    private func render() {
        // The only links while editing are checkboxes, they look like plain brackets.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        if layout.isReading { textView.linkTextAttributes?[.foregroundColor] = NSColor.linkColor }

        anchors = [Markdown.Anchor(source: 0, rendered: 0)]
        storage.mutableString.setString("") // replacing styled text directly is much slower
        if isMarkdown {
            // Styling directly in the text storage is several times slower.
            let text = NSMutableAttributedString(string: file.text, attributes: Markdown.base)
            Markdown.style(text, reading: layout.isReading)
            if layout.isReading { anchors += Markdown.renderTables(text, source: file.text) }
            storage.setAttributedString(text)
        } else {
            storage.setAttributedString(NSAttributedString(string: file.text, attributes: Markdown.plain))
        }
        // Otherwise a part of the work is repeated for every typed letter.
        if textView.isEditable { storage.ensureAttributesAreFixed(in: NSRange(location: 0, length: storage.length)) }
        pendingEdit = nil
        window.subtitle = ""
        updateTypingAttributes()
    }

    private func sourceIndex(_ index: Int) -> Int { mapped(index, from: \.rendered, to: \.source) }
    private func renderedIndex(_ index: Int) -> Int { mapped(index, from: \.source, to: \.rendered) }

    private func mapped(_ index: Int, from: KeyPath<Markdown.Anchor, Int>, to: KeyPath<Markdown.Anchor, Int>) -> Int {
        let next = anchors.firstIndex { $0[keyPath: from] > index } ?? anchors.count
        let anchor = anchors[next - 1]
        let result = anchor[keyPath: to] + index - anchor[keyPath: from]
        return next < anchors.count ? min(result, anchors[next][keyPath: to]) : result
    }

    private func updateTypingAttributes() {
        guard isMarkdown else {
            textView.typingAttributes = Markdown.plain
            return
        }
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

    private func scroll(toCharacter index: Int, offset: CGFloat = 0) {
        guard index > 0, index < storage.length else { return }
        // About a screen of text is enough to find the place, even close to the end.
        layout.ensureLayout(forCharacterRange: NSRange(location: index, length: min(10_000, storage.length - index)))
        textView.scroll(NSPoint(x: 0, y: lineTop(at: index) + offset))
    }

    private func lineTop(at index: Int) -> CGFloat {
        guard index < storage.length else { return 0 }
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minY + textView.textContainerOrigin.y
    }

    // MARK: - Changes made by other apps

    private func watchFile() {
        file.watch { [weak self] in self?.reloadIfChanged() }
    }

    /// Returns true if the text on screen was out of date.
    @discardableResult
    private func reloadIfChanged() -> Bool {
        guard !isDirty, !file.isDamaged, let current = file.diskVersion, current != file.version else { return false }
        let oldText = file.text
        guard (try? file.reload()) != nil else {
            window.subtitle = "The file has changed and cannot be read"
            return true
        }
        let view = textView.visibleRect
        let followsEnd = !textView.isEditable && view.minY > 0 && view.maxY > textView.bounds.maxY - 40
        undo.removeAllActions()

        if !isMarkdown, file.text.utf8.starts(with: oldText.utf8) {
            // A growing log: everything on screen stays, only the new text is added.
            let added = (file.text as NSString).substring(from: storage.length)
            storage.append(NSAttributedString(string: added, attributes: Markdown.plain))
            pendingEdit = nil
            window.subtitle = ""
        } else {
            let hasTables = anchors.count > 1
            renderKeepingPlace(old: hasTables ? storage.snapshot as NSString : oldText as NSString, scrolls: !followsEnd)
        }
        if followsEnd { textView.scrollToEndOfDocument(nil) }
        return true
    }

    private func renderKeepingPlace(old: NSString, scrolls: Bool) {
        let top = firstVisibleCharacter, selection = textView.selectedRange()
        let offset = textView.visibleRect.minY - lineTop(at: top)
        let isScrolled = textView.visibleRect.minY > 0
        render()

        let new = storage.mutableString
        let selected = NSRange(location: Self.moved(selection.location, from: old, to: new), length: selection.length)
        let isSelectionSame = NSMaxRange(selected) <= new.length && new.substring(with: selected) == old.substring(with: selection)
        textView.setSelectedRange(isSelectionSame ? selected : NSRange(location: selected.location, length: 0))
        if scrolls, isScrolled { scroll(toCharacter: Self.moved(top, from: old, to: new), offset: offset) }
    }

    /// Finds the same place in the new text by the text that follows it.
    private static func moved(_ index: Int, from old: NSString, to new: NSString) -> Int {
        if new.hasPrefix(old.substring(to: index)) { return index }
        let size = 80
        for start in stride(from: index, to: index + 10 * size, by: size) where start + size <= old.length {
            let mark = old.substring(with: NSRange(location: start, length: size)), middle = min(start, new.length)
            let found = [new.range(of: mark, options: .literal, range: NSRange(location: middle, length: new.length - middle)),
                         new.range(of: mark, options: [.literal, .backwards], range: NSRange(location: 0, length: middle))]
                .filter { $0.length > 0 }.map(\.location)
            if let nearest = found.min(by: { abs($0 - start) < abs($1 - start) }) { return max(0, nearest - (start - index)) }
        }
        return min(max(0, index + new.length - old.length), new.length)
    }

    // MARK: - Saving

    /// Returns false if the edits are still not saved.
    @discardableResult
    func save() -> Bool {
        autosave?.invalidate()
        autosave = nil
        guard isDirty || file.isDamaged else { return true }
        do {
            guard try resolveConflict() else {
                dropEdits()
                return true
            }
            try file.write(textView.isEditable ? storage.snapshot : file.text)
            isDirty = false
            watchFile() // the file could have been deleted and is new now
            return true
        } catch {
            let alert = NSAlert(error: error)
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: file.isDamaged ? "Give Up This Text" : "Discard Changes")
            if alert.runModal() == .alertFirstButtonReturn { return false }
            file.revert()
            dropEdits()
            return true
        }
    }

    /// Asks what to do if another app has changed the file. Returns false if the edits are not needed.
    private func resolveConflict() throws -> Bool {
        while !file.isDamaged, case let current = file.diskVersion, current != file.version {
            let keepsEdits = shouldKeepEdits(fileExists: current != nil)
            guard file.diskVersion == current else { continue } // changed again while the question was open
            if keepsEdits { break }
            if current != nil { try file.reload() }
            return false
        }
        return true
    }

    private func shouldKeepEdits(fileExists: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = "“\(file.url.lastPathComponent)” was \(fileExists ? "changed by another app" : "moved or deleted")"
        alert.informativeText = "You have edits that are not saved yet."
        alert.addButton(withTitle: fileExists ? "Keep Mine" : "Save Here Again")
        alert.addButton(withTitle: fileExists ? "Load the Other One" : "Discard Changes")
        // The alert can appear while typing, so Return must not pick an answer.
        alert.buttons.forEach { $0.keyEquivalent = "" }
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func dropEdits() {
        isDirty = false
        undo.removeAllActions()
        render()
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
            if isMarkdown { Markdown.style(storage, from: edit.head, to: storage.length - edit.tail, reading: false) }
            updateTypingAttributes()
        }
        isDirty = true
        guard autosave == nil else { return }
        autosave = .scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.save() }
        }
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
              let target = URL(string: link, relativeTo: file.url)?.absoluteURL else { return true }
        if !target.isFileURL {
            if ["http", "https", "mailto"].contains(target.scheme?.lowercased()) { NSWorkspace.shared.open(target) }
        } else if Self.markdownExtensions.contains(target.pathExtension.lowercased()) {
            NSApp.delegate?.application?(NSApp, open: [URL(fileURLWithPath: target.path)])
        } else if target.path != file.url.path {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
        return true
    }

    /// Undo works only while editing.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        textView.isEditable ? undo : nil
    }

    func windowDidBecomeKey(_ notification: Notification) {
        watchFile()
        reloadIfChanged()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        save()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: "main")
        file.stopWatching()
        autosave?.invalidate()
        onClose?()
    }
}
