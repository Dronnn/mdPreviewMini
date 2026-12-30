import AppKit

/// One window with one file. Opens for reading, Cmd+E switches to editing, changes are saved automatically.
final class Document: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, NSMenuItemValidation {
    let window: NSWindow
    var onClose: (() -> Void)?

    private let url: URL
    /// Other text files are shown as they are.
    private let isMarkdown: Bool
    private let storage = NSTextStorage()
    private let layout = MarkdownLayoutManager()
    private let textView: NSTextView
    /// Text of the file on disk. While editing, the text view is ahead of it.
    private var source = ""
    private var anchors: [Markdown.Anchor] = []
    private let undo = UndoManager()
    private var encoding = String.Encoding.utf8
    private var version: Version?
    private var isDirty = false
    /// A failed write has cut the file, the full text is only in this window.
    private var isDamaged = false
    private var isSaveScheduled = false
    private var watcher: DispatchSourceFileSystemObject?
    private var isCheckScheduled = false
    /// Edited area as distances from the start and from the end of the text.
    private var pendingEdit: (head: Int, tail: Int)?

    private static let markdownExtensions: Set = ["md", "markdown"]

    init(url: URL) throws {
        self.url = url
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
        watch()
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
        do {
            try write((source as NSString).replacingCharacters(in: NSRange(location: sourceIndex(state.location), length: 1), with: mark))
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
        if isMarkdown {
            Markdown.style(storage, reading: layout.isReading)
        } else {
            storage.setAttributes(Markdown.plain, range: NSRange(location: 0, length: storage.length))
        }
        anchors = isMarkdown && layout.isReading ? Markdown.renderTables(storage, source: source) : [(0, 0)]
        storage.endEditing()
        pendingEdit = nil
        window.subtitle = ""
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
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        textView.scroll(NSPoint(x: 0, y: lineTop(at: index) + offset))
    }

    private func lineTop(at index: Int) -> CGFloat {
        guard index < storage.length else { return 0 }
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minY + textView.textContainerOrigin.y
    }

    // MARK: - File

    /// Tells whether the file is still the one that was read or written last.
    private struct Version: Equatable {
        let date: Date?, size: Int?
    }

    /// Nil if there is no file.
    private var diskVersion: Version? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return Version(date: attributes[.modificationDate] as? Date, size: attributes[.size] as? Int)
    }

    private func load() throws {
        let current = diskVersion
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
        version = current
        source = text
    }

    /// Picks up changes made by other apps. Returns true if the text on screen was out of date.
    @discardableResult
    private func reloadIfChanged() -> Bool {
        guard !isDirty, !isDamaged, let current = diskVersion, current != version else { return false }
        let view = textView.visibleRect
        let followsEnd = !textView.isEditable && view.minY > 0 && view.maxY > textView.bounds.maxY - 40
        let top = firstVisibleCharacter, selection = textView.selectedRange()
        let offset = view.minY - lineTop(at: top)
        let old = storage.snapshot as NSString
        guard (try? load()) != nil else {
            window.subtitle = "The file has changed and cannot be read"
            return true
        }
        undo.removeAllActions()
        render()

        /// Finds the same place by the text that follows it.
        func moved(_ index: Int) -> Int {
            let new = storage.mutableString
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
        let selected = NSRange(location: moved(selection.location), length: selection.length)
        let isSelectionSame = NSMaxRange(selected) <= storage.length
            && storage.mutableString.substring(with: selected) == old.substring(with: selection)
        textView.setSelectedRange(isSelectionSame ? selected : NSRange(location: selected.location, length: 0))
        if followsEnd {
            textView.scrollToEndOfDocument(nil)
        } else if view.minY > 0 {
            scroll(toCharacter: moved(top), offset: offset)
        }
        return true
    }

    /// Shows changes made by other apps right away.
    private func watch() {
        let file = Darwin.open(url.path, O_EVTONLY)
        guard file >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: file, eventMask: [.write, .extend, .attrib, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let event = watcher?.data else { return }
            if !event.isDisjoint(with: [.delete, .rename]) {
                // Many apps replace the file with a new one, watch that one instead.
                watcher?.cancel()
                watcher = nil
            }
            scheduleCheck()
        }
        source.setCancelHandler { close(file) }
        source.resume()
        watcher = source
    }

    /// Several changes in a row are shown together.
    private func scheduleCheck() {
        guard !isCheckScheduled else { return }
        isCheckScheduled = true
        perform(#selector(checkFile), with: nil, afterDelay: 0.2)
    }

    @objc private func checkFile() {
        isCheckScheduled = false
        if watcher == nil { watch() }
        reloadIfChanged()
    }

    /// Writes in place, so the file keeps its tags, permissions and links.
    private func write(_ text: String) throws {
        let newEncoding = text.canBeConverted(to: encoding) ? encoding : .utf8
        let old = diskVersion
        do {
            try text.write(to: url, atomically: false, encoding: newEncoding)
        } catch {
            // The failed write may have cut the file, put the last good text back.
            if isDamaged || diskVersion != old {
                isDamaged = true
                do { try source.write(to: url, atomically: false, encoding: encoding) } catch { throw DamagedFile() }
                isDamaged = false
                version = diskVersion
            }
            throw error
        }
        isDamaged = false
        version = diskVersion
        source = text
        encoding = newEncoding
    }

    private struct DamagedFile: LocalizedError {
        let errorDescription: String? = "The file could not be saved and is damaged on disk"
        let recoverySuggestion: String? = "This window has the only full copy of the text. Copy it to another place before closing."
    }

    @discardableResult
    @objc func save() -> Bool {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(save), object: nil)
        isSaveScheduled = false
        guard isDirty || isDamaged else { return true }
        do {
            // Asks again if the file changes while the question is open.
            while !isDamaged, case let current = diskVersion, current != version {
                let keepsEdits = shouldKeepEdits(fileExists: current != nil)
                guard diskVersion == current else { continue }
                if keepsEdits { break }
                if current != nil { try load() }
                dropEdits()
                return true
            }
            try write(textView.isEditable ? storage.snapshot : source)
            isDirty = false
            return true
        } catch {
            let alert = NSAlert(error: error)
            alert.addButton(withTitle: "Keep Editing")
            alert.addButton(withTitle: isDamaged ? "Give Up This Text" : "Discard Changes")
            if alert.runModal() == .alertFirstButtonReturn { return false }
            isDamaged = false
            try? load()
            dropEdits()
            return true
        }
    }

    private func shouldKeepEdits(fileExists: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = "“\(url.lastPathComponent)” was \(fileExists ? "changed by another app" : "moved or deleted")"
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
        guard !isSaveScheduled else { return }
        isSaveScheduled = true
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
        } else if Self.markdownExtensions.contains(target.pathExtension.lowercased()) {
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
        checkFile()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        save()
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: "main")
        watcher?.cancel()
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        onClose?()
    }
}
