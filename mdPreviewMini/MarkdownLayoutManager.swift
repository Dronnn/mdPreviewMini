import AppKit

/// Hides markdown syntax when reading and draws code blocks, quotes and rules.
final class MarkdownLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    var isReading = true

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes: UnsafePointer<Int>,
                       font: NSFont,
                       forGlyphRange glyphRange: NSRange) -> Int {
        guard isReading, let textStorage else { return 0 }
        let count = glyphRange.length
        var newGlyphs: [CGGlyph] = [], newProperties: [NSLayoutManager.GlyphProperty] = []
        var isHidden = false, replacement: UniChar?
        var range = NSRange()

        for i in 0..<count {
            let index = characterIndexes[i]
            if !NSLocationInRange(index, range) {
                let attributes = textStorage.attributes(at: index, effectiveRange: &range)
                isHidden = attributes[.marker] != nil || attributes[.check] != nil
                replacement = (attributes[.glyph] as? String)?.utf16.first
            }
            guard isHidden || replacement != nil else { continue }
            if newGlyphs.isEmpty {
                newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
                newProperties = Array(UnsafeBufferPointer(start: properties, count: count))
            }
            if isHidden {
                newProperties[i] = .controlCharacter
            } else if var character = replacement {
                CTFontGetGlyphsForCharacters(font, &character, &newGlyphs[i], 1)
                newProperties[i] = []
            }
        }
        guard !newGlyphs.isEmpty else { return 0 }
        setGlyphs(newGlyphs, properties: newProperties, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return count
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        guard isReading, let textStorage else { return action }
        if textStorage.attribute(.check, at: index, effectiveRange: nil) != nil { return .whitespace }
        return textStorage.attribute(.marker, at: index, effectiveRange: nil) != nil ? .zeroAdvancement : action
    }

    func layoutManager(_ layoutManager: NSLayoutManager, boundingBoxForControlGlyphAt glyphIndex: Int, for textContainer: NSTextContainer,
                       proposedLineFragment: NSRect, glyphPosition: NSPoint, characterIndex: Int) -> NSRect {
        NSRect(x: glyphPosition.x, y: glyphPosition.y, width: Markdown.checkboxWidth, height: Markdown.checkboxWidth)
    }

    /// Hidden syntax must not split a word from what follows it, like the dot after a link.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt index: Int) -> Bool {
        guard isReading, let textStorage, index > 0, index < textStorage.length else { return true }
        func isHidden(_ index: Int) -> Bool { textStorage.attribute(.marker, at: index, effectiveRange: nil) != nil }
        guard isHidden(index) || isHidden(index - 1) else { return true }
        var previous = index - 1
        while previous > 0, isHidden(previous) { previous -= 1 }
        return [9, 10, 32, 45].contains(textStorage.mutableString.character(at: previous))
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard isReading else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        textStorage?.enumerateAttribute(.check, in: characters) { value, range, _ in
            guard let isDone = value as? Bool else { return }
            let glyph = glyphIndexForCharacter(at: range.location)
            let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let position = location(forGlyphAt: glyph)
            drawCheckbox(NSRect(x: origin.x + line.minX + position.x + 1.5, y: origin.y + line.minY + position.y - 12.5, width: 15, height: 15),
                         isDone: isDone)
        }
    }

    private func drawCheckbox(_ rect: NSRect, isDone: Bool) {
        let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
        box.lineWidth = 1.5
        guard isDone else {
            NSColor.secondaryLabelColor.setStroke()
            box.stroke()
            return
        }
        NSColor.controlAccentColor.set()
        box.fill()
        box.stroke()
        // The text view is flipped, y grows downwards.
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: rect.minX + 3.8, y: rect.minY + 7.8))
        tick.line(to: NSPoint(x: rect.minX + 6.4, y: rect.minY + 10.6))
        tick.line(to: NSPoint(x: rect.minX + 11.2, y: rect.minY + 4.6))
        tick.lineWidth = 2
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        textStorage?.enumerateAttribute(.block, in: characters) { value, range, _ in
            guard let block = (value as? Int).flatMap(Markdown.Block.init) else { return }
            var area = NSRect.null
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { rect, _, _, _, _ in
                area = area.union(rect)
            }
            guard !area.isNull else { return }
            area = area.offsetBy(dx: origin.x, dy: origin.y)

            switch block {
            case .code:
                Markdown.fillColor.setFill()
                area.fill(using: .sourceOver)
            case .quote:
                NSColor.tertiaryLabelColor.setFill()
                NSRect(x: area.minX + 4, y: area.minY, width: 3, height: area.height).fill(using: .sourceOver)
            case .rule where isReading:
                NSColor.separatorColor.setFill()
                NSRect(x: area.minX, y: area.midY, width: area.width, height: 1).fill(using: .sourceOver)
            case .rule:
                break
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}
