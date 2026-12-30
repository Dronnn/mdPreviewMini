import AppKit

extension NSAttributedString.Key {
    /// Markdown syntax: dimmed when editing, hidden when reading.
    static let marker = Self("marker")
    /// Character drawn instead of the real one when reading.
    static let glyph = Self("glyph")
    /// Checkbox state, set on the character between the brackets.
    static let check = Self("check")
    /// Block decoration, see `Markdown.Block`.
    static let block = Self("block")
    /// Code fence that is still open after this line.
    static let fence = Self("fence")
}

extension NSTextStorage {
    /// `string` is backed by the live buffer, this is a real copy.
    var snapshot: String { mutableString.copy() as! String }
}

enum Markdown {
    enum Block: Int {
        case code, quote, rule
    }

    static let bodyFont = NSFont.systemFont(ofSize: 15)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let checkboxWidth: CGFloat = 18
    /// Link target that marks a checkbox as clickable.
    static let checkboxLink = "checkbox:"
    /// Background of code and table headers.
    static let fillColor = NSColor(name: nil) {
        $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.04)
    }
    static let base: [NSAttributedString.Key: Any] = [
        .font: bodyFont, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph(),
    ]

    /// Text files that are not markdown. All letters have the same width, so columns stay aligned.
    static let plain: [NSAttributedString.Key: Any] = [
        .font: codeFont, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph(),
    ]

    /// Lines that are nothing but hidden syntax shrink to a small gap when reading.
    private static let gapFont = NSFont.systemFont(ofSize: 5)
    private static let headingFonts = [28, 23, 19, 17, 15, 14].map { NSFont.boldSystemFont(ofSize: $0) }

    private static let fence = regex(#"^[ \t]*(`{3,}|~{3,}+)[^`]*$"#)
    private static let heading = regex(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
    private static let rule = regex(#"^ {0,3}([-*_])[ \t]*(?:\1[ \t]*){2,}$"#)
    private static let quote = regex(#"^ {0,3}(?:> ?)+"#)
    private static let list = regex(#"^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(?=(\[[ xX]\](?:[ \t]|$))?)"#)
    private static let checkbox = regex(#"(?:^|\|)[ \t]*(\[([ xX])\])(?=[ \t|]|$)"#)
    private static let tableRow = regex(#"^[ \t]*\|"#)
    private static let tableDivider = regex(#"^(?=[^|]*\|)(?=[^-]*-)[ \t:|-]++$"#)
    private static let pipe = regex(#"(?<!\\)\|"#)

    private static let code = regex(#"(?<![\\`])(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let link = regex(#"(?<!\\)(!?\[)([^\[\]]*)(\]\(<?([^)\s>]++)[^)]*\))"#)
    private static let bareLink = regex(#"https?://[^\s<>|)\]]*[^\s<>|)\].,;:!?'"*_]"#)
    private static let escape = regex(#"\\(?=[!-/:-@\[-`{-~])"#)
    /// The length limit keeps very long lines fast.
    private static let emphasis: [(NSRegularExpression, NSFontDescriptor.SymbolicTraits)] = [
        (regex(#"(?<![\\*])(\*{3})(?=[^\s*])(.{1,1000}?)(?<=[^\s\\])(\*{3})(?!\*)"#), [.bold, .italic]),
        (regex(#"(?<![\\*])(\*\*)(?=\S)(.{1,1000}?)(?<=[^\s\\])(\*\*)(?!\*)"#), .bold),
        (regex(#"(?<![\\\w])(__)(?=\S)(.{1,1000}?)(?<=[^\s\\])(__)(?!\w)"#), .bold),
        (regex(#"(?<![\\*])(\*)(?=[^\s*])((?:[^*]|\*\*){1,1000}?)(?<=[^\s\\*])(\*)(?!\*)"#), .italic),
        (regex(#"(?<![\\\w])(_)(?=[^\s_])(.{1,1000}?)(?<=[^\s\\_])(_)(?!\w)"#), .italic),
        (regex(#"(?<![\\~])(~~)(?=\S)(.{1,1000}?)(?<=[^\s\\])(~~)(?!~)"#), []),
    ]

    // MARK: - Styling

    /// Styles the lines touched by `start...end`, then goes on only while the code fence state keeps changing.
    static func style(_ storage: NSTextStorage, from start: Int = 0, to end: Int = .max, reading: Bool) {
        let text = storage.mutableString
        var location = text.lineRange(for: NSRange(location: start, length: 0)).location
        var openFence = location > 0 ? storage.attribute(.fence, at: location - 1, effectiveRange: nil) as? String : nil

        storage.beginEditing()
        while location < text.length {
            var line = NSRange(), next = 0, contentsEnd = 0
            text.getLineStart(nil, end: &next, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            line = NSRange(location: location, length: next - location)
            let content = NSRange(location: location, length: contentsEnd - location)

            let oldFence = storage.attribute(.fence, at: next - 1, effectiveRange: nil) as? String
            autoreleasepool {
                styleLine(storage, line: line, content: content, openFence: &openFence, reading: reading)
            }
            location = next
            if location > end, openFence == oldFence { break }
        }
        storage.endEditing()
    }

    private static func styleLine(_ storage: NSTextStorage, line: NSRange, content: NSRange,
                                  openFence: inout String?, reading: Bool) {
        let text = storage.string
        storage.setAttributes(base, range: line)

        let fenceMatch = fence.firstMatch(in: text, range: content)
        if openFence != nil || fenceMatch != nil {
            let mark = fenceMatch.map { storage.mutableString.substring(with: $0.range(at: 1)) }
            storage.addAttributes([.font: codeFont, .block: Block.code.rawValue, .paragraphStyle: paragraph(indent: 12)], range: line)
            if let open = openFence {
                if let mark, mark.hasPrefix(open), storage.mutableString.substring(with: content).hasSuffix(mark) {
                    openFence = nil
                    dim(storage, content)
                    if reading { storage.addAttribute(.font, value: gapFont, range: line) }
                }
            } else {
                openFence = mark
                dim(storage, content)
                if reading { storage.addAttribute(.font, value: gapFont, range: line) }
            }
            if let openFence { storage.addAttribute(.fence, value: openFence, range: line) }
            return
        }

        var inline = content
        func skip(_ length: Int) {
            inline = NSRange(location: content.location + length, length: content.length - length)
        }

        if let match = heading.firstMatch(in: text, range: content) {
            let level = match.range(at: 1).length
            storage.addAttributes([.font: headingFonts[level - 1], .paragraphStyle: paragraph(before: level < 4 ? 8 : 4)], range: line)
            dim(storage, match.range)
            skip(match.range.length)
        } else if rule.firstMatch(in: text, range: content) != nil {
            storage.addAttribute(.block, value: Block.rule.rawValue, range: line)
            dim(storage, content)
            return
        } else if let match = quote.firstMatch(in: text, range: content) {
            storage.addAttributes([.block: Block.quote.rawValue, .foregroundColor: NSColor.secondaryLabelColor,
                                   .paragraphStyle: paragraph(indent: 16)], range: line)
            dim(storage, match.range)
            skip(match.range.length)
        } else if let match = list.firstMatch(in: text, range: content) {
            styleListItem(storage, line: line, match: match, reading: reading)
            skip(match.range.length)
        } else if !reading, tableRow.firstMatch(in: text, range: content) != nil {
            storage.addAttribute(.font, value: codeFont, range: line)
        }
        styleInline(storage, inline, reading: reading)
    }

    private static func styleListItem(_ storage: NSTextStorage, line: NSRange, match: NSTextCheckingResult, reading: Bool) {
        let text = storage.mutableString
        let bullet = match.range(at: 2)
        let isTask = match.range(at: 3).location != NSNotFound
        let isNumber = bullet.length > 1

        var first: CGFloat = 0
        var prefix = text.substring(with: match.range)
        var checkbox: CGFloat = 0
        if reading {
            let columns = text.substring(with: match.range(at: 1)).reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            first = 10 + CGFloat(columns) * 9
            if isTask { checkbox = checkboxWidth }
            prefix = isTask ? " " : isNumber ? text.substring(with: bullet) + " " : "• "
        }
        let hanging = first + checkbox + (prefix as NSString).size(withAttributes: [.font: bodyFont]).width
        storage.addAttribute(.paragraphStyle, value: paragraph(indent: first, hanging: hanging), range: line)

        dim(storage, match.range(at: 1))
        if isTask {
            dim(storage, NSRange(location: bullet.location, length: NSMaxRange(match.range) - bullet.location))
        } else {
            storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: bullet)
            if !isNumber { storage.addAttribute(.glyph, value: "•", range: bullet) }
        }
    }

    private static func styleInline(_ storage: NSTextStorage, _ range: NSRange, reading: Bool) {
        guard range.length > 0 else { return }
        let text = storage.string
        var literal = IndexSet()
        func isFree(_ range: NSRange) -> Bool {
            !literal.intersects(integersIn: range.lowerBound..<range.upperBound)
        }
        func occupy(_ range: NSRange) { literal.insert(integersIn: range.lowerBound..<range.upperBound) }

        for match in checkbox.matches(in: text, range: range) {
            let box = match.range(at: 1), state = match.range(at: 2)
            dim(storage, NSRange(location: box.location, length: 1))
            dim(storage, NSRange(location: state.location + 1, length: 1))
            storage.addAttribute(.link, value: checkboxLink, range: box)
            storage.addAttribute(.check, value: storage.mutableString.character(at: state.location) != 32, range: state)
            occupy(box)
        }
        for match in code.matches(in: text, range: range) {
            let ticks = match.range(at: 1).length
            let size = (storage.attribute(.font, at: match.range.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 15
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: size - 2, weight: .regular),
                                   .backgroundColor: fillColor], range: match.range(at: 2))
            dim(storage, NSRange(location: match.range.location, length: ticks))
            dim(storage, NSRange(location: NSMaxRange(match.range) - ticks, length: ticks))
            occupy(match.range)
        }

        func addLink(_ target: String, _ range: NSRange) {
            storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: range)
            if reading { storage.addAttribute(.link, value: target, range: range) }
        }
        // Without the last bracket, unfinished links in a long line would be slow.
        let lastBracket = storage.mutableString.range(of: ")", options: .backwards, range: range)
        let links = lastBracket.length == 0 ? [] : link.matches(in: text, range: NSRange(location: range.location, length: NSMaxRange(lastBracket) - range.location))
        for match in links where isFree(match.range(at: 1)) && isFree(match.range(at: 3)) {
            addLink(storage.mutableString.substring(with: match.range(at: 4)), match.range(at: 2))
            dim(storage, match.range(at: 1))
            dim(storage, match.range(at: 3))
            occupy(match.range(at: 1))
            occupy(match.range(at: 3))
        }
        for match in bareLink.matches(in: text, range: range) where isFree(match.range) {
            addLink(storage.mutableString.substring(with: match.range), match.range)
            occupy(match.range)
        }

        for (regex, traits) in emphasis {
            for match in regex.matches(in: text, range: range) where isFree(match.range(at: 1)) && isFree(match.range(at: 3)) {
                if traits.isEmpty {
                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: match.range(at: 2))
                } else {
                    addTraits(traits, storage, match.range(at: 2))
                }
                dim(storage, match.range(at: 1))
                dim(storage, match.range(at: 3))
            }
        }
        for match in escape.matches(in: text, range: range) where isFree(match.range) {
            dim(storage, match.range)
        }
    }

    // MARK: - Tables

    /// Places where the text with rendered tables and the source text match again.
    typealias Anchor = (source: Int, rendered: Int)

    /// Bigger tables stay plain text, every cell costs memory.
    private static let maxCells = 20_000

    /// Replaces the source of every table in the styled text with a real one.
    static func renderTables(_ storage: NSTextStorage, source: String) -> [Anchor] {
        guard source.contains("|") else { return [(0, 0)] }
        let text = source as NSString
        var anchors: [Anchor] = [(0, 0)]
        var shift = 0
        var header: NSRange?
        var location = 0

        func nextLine() -> NSRange? {
            guard location < text.length else { return nil }
            var next = 0, end = 0
            text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: location, length: 0))
            defer { location = next }
            return NSRange(location: location, length: end - location)
        }

        storage.beginEditing()
        while let line = nextLine() {
            guard line.length > 0, storage.attribute(.block, at: line.location + shift, effectiveRange: nil) == nil else {
                header = nil
                continue
            }
            guard let first = header, tableDivider.firstMatch(in: text as String, range: line) != nil,
                  case let dividers = cells(text, line), case let titles = cells(text, first), titles.count == dividers.count else {
                header = line
                continue
            }
            header = nil

            var rows = [titles]
            var end = location
            while let row = nextLine(), pipe.firstMatch(in: text as String, range: row) != nil {
                rows.append(cells(text, row))
                end = location
            }
            location = end
            guard rows.count * titles.count <= maxCells else { continue }

            let alignments = dividers.map { range -> NSTextAlignment in
                let mark = text.substring(with: range)
                return mark.hasSuffix(":") ? (mark.hasPrefix(":") ? .center : .right) : .natural
            }
            let table = NSTextTable()
            table.numberOfColumns = titles.count
            table.collapsesBorders = true
            table.hidesEmptyCells = false

            let widths = columnWidths(storage, rows: rows, shift: shift)
            let start = first.location + shift
            let rendered = NSMutableAttributedString()
            for (row, ranges) in rows.enumerated() {
                for column in titles.indices {
                    let cell = NSMutableAttributedString()
                    if column < ranges.count {
                        let range = ranges[column]
                        anchors.append((range.location, start + rendered.length))
                        cell.append(storage.attributedSubstring(from: NSRange(location: range.location + shift, length: range.length)))
                    }
                    cell.append(NSAttributedString(string: "\n", attributes: base))
                    let style = cellStyle(table, row: row, column: column, width: widths[column], alignment: alignments[column])
                    cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                    if row == 0 { addTraits(.bold, cell, NSRange(location: 0, length: cell.length)) }
                    rendered.append(cell)
                }
            }
            storage.replaceCharacters(in: NSRange(location: start, length: end - first.location), with: rendered)
            shift += rendered.length - (end - first.location)
            anchors.append((end, end + shift))
        }
        storage.endEditing()
        return anchors
    }

    /// Trimmed ranges of the cells in a table row.
    private static func cells(_ text: NSString, _ line: NSRange) -> [NSRange] {
        func trim(_ range: NSRange) -> NSRange {
            var start = range.location, end = NSMaxRange(range)
            while start < end, [9, 32].contains(text.character(at: start)) { start += 1 }
            while end > start, [9, 32].contains(text.character(at: end - 1)) { end -= 1 }
            return NSRange(location: start, length: end - start)
        }
        var row = trim(line)
        let pipes = pipe.matches(in: text as String, range: row).map(\.range.location)
        var inner = pipes[...]
        if inner.first == row.location { inner.removeFirst(); row.location += 1; row.length -= 1 }
        if let last = inner.last, last == NSMaxRange(row) - 1 { inner.removeLast(); row.length -= 1 }
        var start = row.location
        return (inner + [NSMaxRange(row)]).map { end in
            defer { start = end + 1 }
            return trim(NSRange(location: start, length: end - start))
        }
    }

    /// Column widths in percent. Estimated from text length, which is much faster than measuring.
    private static func columnWidths(_ storage: NSTextStorage, rows: [[NSRange]], shift: Int) -> [CGFloat] {
        let text = storage.mutableString
        var word = [CGFloat](repeating: 0, count: rows[0].count), full = word
        for row in rows {
            for (column, range) in row.prefix(word.count).enumerated() {
                var visible = ""
                storage.enumerateAttribute(.marker, in: NSRange(location: range.location + shift, length: range.length)) { value, range, _ in
                    if value == nil { visible += text.substring(with: range) }
                }
                let longest = visible.split(separator: " ").map(\.count).max() ?? 0
                word[column] = max(word[column], min(CGFloat(longest) * 10, 260) + 24)
                full[column] = max(full[column], min(CGFloat(visible.count) * 8, 600) + 24)
            }
        }
        // Longest words fit first, the rest of a typical window width is shared by the amount of text.
        let spare = max(0, 710 - word.reduce(0, +)), total = full.reduce(0, +)
        let widths = zip(word, full).map { $0 + spare * $1 / total }
        let sum = widths.reduce(0, +)
        return widths.map { $0 / sum * 100 }
    }

    private static func cellStyle(_ table: NSTextTable, row: Int, column: Int, width: CGFloat, alignment: NSTextAlignment) -> NSParagraphStyle {
        let block = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
        block.setValue(width, type: .percentageValueType, for: .width)
        block.setWidth(1, type: .absoluteValueType, for: .border)
        block.setBorderColor(.separatorColor)
        block.setWidth(6, type: .absoluteValueType, for: .padding)
        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .minX)
        block.setWidth(10, type: .absoluteValueType, for: .padding, edge: .maxX)
        block.verticalAlignment = .middleAlignment
        if row == 0 { block.backgroundColor = fillColor }
        let style = NSMutableParagraphStyle()
        style.textBlocks = [block]
        style.alignment = alignment
        return style
    }

    // MARK: - Helpers

    private static func dim(_ storage: NSTextStorage, _ range: NSRange) {
        storage.addAttributes([.marker: true, .foregroundColor: NSColor.tertiaryLabelColor], range: range)
    }

    private static func addTraits(_ traits: NSFontDescriptor.SymbolicTraits, _ storage: NSMutableAttributedString, _ range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
            storage.addAttribute(.font, value: NSFont(descriptor: descriptor, size: font.pointSize) ?? font, range: range)
        }
    }

    private static func paragraph(indent: CGFloat = 0, hanging: CGFloat? = nil, before: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.firstLineHeadIndent = indent
        style.headIndent = hanging ?? indent
        style.paragraphSpacingBefore = before
        return style
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }
}
