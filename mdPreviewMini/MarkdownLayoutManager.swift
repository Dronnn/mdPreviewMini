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
        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
        var newProperties = Array(UnsafeBufferPointer(start: properties, count: count))
        var isChanged = false
        var attributes: [NSAttributedString.Key: Any] = [:]
        var range = NSRange()

        for i in 0..<count {
            let index = characterIndexes[i]
            if !NSLocationInRange(index, range) {
                attributes = textStorage.attributes(at: index, effectiveRange: &range)
            }
            if attributes[.marker] != nil {
                newProperties[i] = .controlCharacter
                isChanged = true
            } else if let character = (attributes[.glyph] as? String)?.utf16.first {
                var character = character
                CTFontGetGlyphsForCharacters(font, &character, &newGlyphs[i], 1)
                newProperties[i] = []
                isChanged = true
            }
        }
        guard isChanged else { return 0 }
        setGlyphs(newGlyphs, properties: newProperties, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return count
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt index: Int) -> NSLayoutManager.ControlCharacterAction {
        isReading && textStorage?.attribute(.marker, at: index, effectiveRange: nil) != nil ? .zeroAdvancement : action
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
                NSColor.quaternarySystemFill.setFill()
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
