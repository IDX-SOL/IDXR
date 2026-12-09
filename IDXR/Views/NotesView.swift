import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct NoteFile: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var title: String
    /// A name chosen with Rename. Nil means the title still follows the first line.
    var customTitle: String?
    var pinned: Bool
    var modified: Date
    var preview: String
    /// True when the note was opened from a CSV file and should stay in columns.
    var isCSV = false
    /// True when the note was opened from a PEM key/cert file.
    var isPEM = false
    /// Color behind the note row. Nil means no highlight.
    var tint: NoteRowTint? = nil
}

enum NoteRowTint: String, CaseIterable, Identifiable {
    case yellow, green, pink, blue

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yellow: "Yellow"
        case .green: "Green"
        case .pink: "Pink"
        case .blue: "Blue"
        }
    }

    var keyword: String { "idxr-note-tint-\(rawValue)" }

    var swatch: Color {
        switch self {
        case .yellow: Color(nsColor: NoteHighlight.yellow)
        case .green: Color(nsColor: NoteHighlight.green)
        case .pink: Color(nsColor: NoteHighlight.pink)
        case .blue: Color(nsColor: NoteHighlight.blue)
        }
    }

    var fill: Color { swatch.opacity(0.42) }

    var cocoa: NSColor {
        switch self {
        case .yellow: NoteHighlight.yellow
        case .green: NoteHighlight.green
        case .pink: NoteHighlight.pink
        case .blue: NoteHighlight.blue
        }
    }

    static func matching(_ keywords: [String]) -> NoteRowTint? {
        allCases.first { keywords.contains($0.keyword) }
    }
}

@MainActor
final class EditorBridge: ObservableObject {
    weak var textView: NSTextView?
    var savedRange = NSRange(location: 0, length: 0)
    /// Highlight shown on the circle. Nil means no highlight.
    @Published var highlightColor: NSColor?
    /// Text color shown on the pencil. Nil means the system text color.
    @Published var inkColor: NSColor?
    /// Left, center, or right. Arabic paragraphs use right until another alignment is chosen.
    @Published var alignment: NSTextAlignment = .left
    /// Keeps a chosen highlight on the caret until the insertion point moves.
    private var forcedHighlight: (color: NSColor?, location: Int)?

    func bold() { toggleTrait(.boldFontMask) }
    func italic() { toggleTrait(.italicFontMask) }
    func underline() { toggleUnderline() }
    func highlight(_ color: NSColor?) {
        if NoteHighlight.same(highlightColor, color) {
            applyHighlight(nil)
        } else {
            applyHighlight(color)
        }
    }
    func textColor(_ color: NSColor?) { applyTextColor(color) }
    func fontSize(_ size: CGFloat) { applyFontSize(size) }
    func align(_ alignment: NSTextAlignment) { applyAlignment(alignment) }

    func noteSelection(_ range: NSRange, textViewIsEditing: Bool) {
        if range.length > 0 || textViewIsEditing {
            savedRange = range
        }
        if let forced = forcedHighlight {
            if range.length == 0, range.location == forced.location {
                writeHighlightTyping(forced.color)
                if !NoteHighlight.same(highlightColor, forced.color) {
                    highlightColor = forced.color
                }
                return
            }
            forcedHighlight = nil
        }
        refreshChrome()
    }

    private func refreshChrome() {
        guard let textView else { return }
        let attrs = attributesAtCaret(in: textView)
        let appearance = textView.effectiveAppearance
        let nextHighlight = NoteHighlight.displayColor(matching: attrs[.backgroundColor] as? NSColor, appearance: appearance)
        let nextInk = NoteInk.explicitColor(attrs[.foregroundColor] as? NSColor)
        let nextAlignment = displayedAlignment(attrs[.paragraphStyle] as? NSParagraphStyle)
        if !NoteHighlight.same(highlightColor, nextHighlight) { highlightColor = nextHighlight }
        if !NoteHighlight.same(inkColor, nextInk) { inkColor = nextInk }
        if alignment != nextAlignment { alignment = nextAlignment }
    }

    private func attributesAtCaret(in textView: NSTextView) -> [NSAttributedString.Key: Any] {
        let range = textView.selectedRange()
        if range.length == 0 { return textView.typingAttributes }
        guard let storage = textView.textStorage, range.location < storage.length else { return textView.typingAttributes }
        return storage.attributes(at: range.location, effectiveRange: nil)
    }

    private func activeRange(in textView: NSTextView) -> NSRange {
        let current = textView.selectedRange()
        let length = textView.string.utf16.count
        if current.length > 0 { return current }
        if savedRange.length > 0, savedRange.location + savedRange.length <= length {
            return savedRange
        }
        return current
    }

    private func toggleTrait(_ trait: NSFontTraitMask) {
        guard let textView, let storage = textView.textStorage else { return }
        let manager = NSFontManager.shared
        let range = activeRange(in: textView)
        if range.length == 0 {
            textView.window?.makeFirstResponder(textView)
            let current = (textView.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 14)
            let hasTrait = manager.traits(of: current).contains(trait)
            let next = hasTrait
                ? manager.convert(current, toNotHaveTrait: trait)
                : manager.convert(current, toHaveTrait: trait)
            textView.typingAttributes[.font] = next
            return
        }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let current = (value as? NSFont) ?? NSFont.systemFont(ofSize: 14)
            let hasTrait = manager.traits(of: current).contains(trait)
            let next = hasTrait
                ? manager.convert(current, toNotHaveTrait: trait)
                : manager.convert(current, toHaveTrait: trait)
            storage.addAttribute(.font, value: next, range: subrange)
        }
        storage.endEditing()
        textView.didChangeText()
        restoreSelection(range, in: textView)
    }

    private func toggleUnderline() {
        guard let textView, let storage = textView.textStorage else { return }
        let range = activeRange(in: textView)
        if range.length == 0 {
            textView.window?.makeFirstResponder(textView)
            textView.underline(nil)
            return
        }
        var anyMissing = false
        storage.enumerateAttribute(.underlineStyle, in: range) { value, _, stop in
            if (value as? Int ?? 0) == 0 {
                anyMissing = true
                stop.pointee = true
            }
        }
        storage.beginEditing()
        if anyMissing {
            storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
        } else {
            storage.removeAttribute(.underlineStyle, range: range)
        }
        storage.endEditing()
        textView.didChangeText()
        restoreSelection(range, in: textView)
    }

    private func applyHighlight(_ color: NSColor?) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = textView.selectedRange()
        let paint = color.map { NoteHighlight.adapted($0, for: textView.effectiveAppearance) }
        var typing = textView.typingAttributes
        if let paint {
            typing[.backgroundColor] = paint
        } else {
            typing.removeValue(forKey: .backgroundColor)
        }
        if range.length > 0 {
            storage.beginEditing()
            if let paint {
                storage.addAttribute(.backgroundColor, value: paint, range: range)
            } else {
                storage.removeAttribute(.backgroundColor, range: range)
            }
            storage.endEditing()
            textView.didChangeText()
            restoreSelection(range, in: textView)
            forcedHighlight = nil
        } else {
            textView.window?.makeFirstResponder(textView)
            forcedHighlight = (color, range.location)
        }
        textView.typingAttributes = typing
        highlightColor = color
    }

    private func writeHighlightTyping(_ color: NSColor?) {
        guard let textView else { return }
        var typing = textView.typingAttributes
        if let color {
            typing[.backgroundColor] = NoteHighlight.adapted(color, for: textView.effectiveAppearance)
        } else {
            typing.removeValue(forKey: .backgroundColor)
        }
        textView.typingAttributes = typing
    }

    private func applyFontSize(_ size: CGFloat) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = activeRange(in: textView)
        let manager = NSFontManager.shared
        if range.length == 0 {
            textView.window?.makeFirstResponder(textView)
            let current = (textView.typingAttributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: 14)
            textView.typingAttributes[.font] = manager.convert(current, toSize: size)
            return
        }
        storage.beginEditing()
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let current = (value as? NSFont) ?? NSFont.systemFont(ofSize: 14)
            storage.addAttribute(.font, value: manager.convert(current, toSize: size), range: subrange)
        }
        storage.endEditing()
        textView.didChangeText()
        restoreSelection(range, in: textView)
    }

    private func applyTextColor(_ color: NSColor?) {
        guard let textView, let storage = textView.textStorage else { return }
        let range = textView.selectedRange()
        let explicit = NoteInk.explicitColor(color)
        let paint = explicit ?? NSColor.textColor
        if range.length == 0 {
            var typing = textView.typingAttributes
            typing[.foregroundColor] = paint
            textView.typingAttributes = typing
            textView.window?.makeFirstResponder(textView)
            inkColor = explicit
            return
        }
        storage.beginEditing()
        if let explicit {
            storage.addAttribute(.foregroundColor, value: explicit, range: range)
        } else {
            storage.removeAttribute(.foregroundColor, range: range)
        }
        storage.endEditing()
        textView.didChangeText()
        var typing = textView.typingAttributes
        typing[.foregroundColor] = paint
        textView.typingAttributes = typing
        restoreSelection(range, in: textView)
        inkColor = explicit
    }

    /// Makes the current paragraph run right to left when its text is Arabic, without changing an alignment that was already chosen.
    func applyScriptDirection(in textView: NSTextView, wholeDocument: Bool) {
        let undo = textView.undoManager
        undo?.disableUndoRegistration()
        defer { undo?.enableUndoRegistration() }
        guard let storage = textView.textStorage else { return }
        let ns = textView.string as NSString
        if ns.length == 0 {
            applyTypingDirection(sample: "", in: textView)
            refreshChrome()
            return
        }
        let scope = wholeDocument ? NSRange(location: 0, length: ns.length) : paragraphRange(around: textView.selectedRange(), in: ns)
        storage.beginEditing()
        var index = scope.location
        let end = min(scope.location + scope.length, ns.length)
        while index < end {
            let paragraph = ns.paragraphRange(for: NSRange(location: index, length: 0))
            let upper = min(paragraph.location + paragraph.length, ns.length)
            guard upper > paragraph.location else { break }
            let sample = ns.substring(with: NSRange(location: paragraph.location, length: upper - paragraph.location))
            let existing = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
            let style = mutableParagraphStyle(existing)
            let wasRightToLeft = style.baseWritingDirection == .rightToLeft
            let writing = writingDirection(for: sample, in: textView)
            style.baseWritingDirection = writing
            if writing == .rightToLeft, !wasRightToLeft, style.alignment == .natural || style.alignment == .left {
                style.alignment = .right
            }
            if writing == .leftToRight, wasRightToLeft, style.alignment == .right {
                style.alignment = .left
            }
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: paragraph.location, length: upper - paragraph.location))
            index = upper
        }
        storage.endEditing()
        let caret = min(textView.selectedRange().location, max(storage.length - 1, 0))
        if let caretStyle = storage.attribute(.paragraphStyle, at: caret, effectiveRange: nil) as? NSParagraphStyle {
            var typing = textView.typingAttributes
            typing[.paragraphStyle] = caretStyle
            textView.typingAttributes = typing
            textView.baseWritingDirection = caretStyle.baseWritingDirection
        }
        refreshChrome()
    }

    func adoptKeyboardDirection() {
        guard let textView, textView.window?.firstResponder === textView else { return }
        let ns = textView.string as NSString
        let sample: String
        if ns.length == 0 {
            sample = ""
        } else {
            let caret = min(textView.selectedRange().location, ns.length)
            let location = min(caret, max(ns.length - 1, 0))
            sample = ns.substring(with: ns.paragraphRange(for: NSRange(location: location, length: 0)))
        }
        guard NoteScript.firstStrong(in: sample) == nil else { return }
        applyTypingDirection(sample: sample, in: textView)
        refreshChrome()
    }

    private func applyAlignment(_ alignment: NSTextAlignment) {
        guard let textView, let storage = textView.textStorage else { return }
        textView.window?.makeFirstResponder(textView)
        let ns = textView.string as NSString
        if ns.length > 0 {
            let scope = paragraphRange(around: activeRange(in: textView), in: ns)
            storage.beginEditing()
            var index = scope.location
            let end = min(scope.location + scope.length, ns.length)
            while index < end {
                let paragraph = ns.paragraphRange(for: NSRange(location: index, length: 0))
                let upper = min(paragraph.location + paragraph.length, ns.length)
                guard upper > paragraph.location else { break }
                let sample = ns.substring(with: NSRange(location: paragraph.location, length: upper - paragraph.location))
                let existing = storage.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
                let style = mutableParagraphStyle(existing)
                style.alignment = alignment
                style.baseWritingDirection = writingDirection(for: sample, in: textView)
                storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: paragraph.location, length: upper - paragraph.location))
                index = upper
            }
            storage.endEditing()
        }
        var typing = textView.typingAttributes
        let style = mutableParagraphStyle(typing[.paragraphStyle])
        style.alignment = alignment
        style.baseWritingDirection = writingDirection(for: "", in: textView)
        if ns.length > 0 {
            let caret = min(textView.selectedRange().location, max(ns.length - 1, 0))
            let sample = ns.substring(with: ns.paragraphRange(for: NSRange(location: caret, length: 0)))
            style.baseWritingDirection = writingDirection(for: sample, in: textView)
        }
        typing[.paragraphStyle] = style
        textView.typingAttributes = typing
        textView.baseWritingDirection = style.baseWritingDirection
        textView.didChangeText()
        self.alignment = alignment
    }

    private func applyTypingDirection(sample: String, in textView: NSTextView) {
        let writing = writingDirection(for: sample, in: textView)
        var typing = textView.typingAttributes
        let style = mutableParagraphStyle(typing[.paragraphStyle])
        style.baseWritingDirection = writing
        if NoteScript.firstStrong(in: sample) == nil, style.alignment == .natural {
            style.alignment = writing == .rightToLeft ? .right : .left
        }
        typing[.paragraphStyle] = style
        textView.typingAttributes = typing
        textView.baseWritingDirection = writing
    }

    private func writingDirection(for sample: String, in textView: NSTextView) -> NSWritingDirection {
        switch NoteScript.firstStrong(in: sample) {
        case .rightToLeft:
            return .rightToLeft
        case .leftToRight:
            return .leftToRight
        case nil:
            return NoteScript.keyboardDirection(in: textView) ?? .leftToRight
        }
    }

    private func paragraphRange(around range: NSRange, in text: NSString) -> NSRange {
        let location = min(range.location, text.length)
        let end = min(range.location + range.length, text.length)
        let start = text.paragraphRange(for: NSRange(location: location, length: 0))
        let finishLocation = max(location, end == 0 ? location : end - 1)
        let finish = text.paragraphRange(for: NSRange(location: min(finishLocation, max(text.length - 1, 0)), length: 0))
        let lower = start.location
        let upper = min(finish.location + finish.length, text.length)
        return NSRange(location: lower, length: max(upper - lower, 0))
    }

    private func mutableParagraphStyle(_ value: Any?) -> NSMutableParagraphStyle {
        let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        return style
    }

    private func displayedAlignment(_ style: NSParagraphStyle?) -> NSTextAlignment {
        switch style?.alignment ?? .natural {
        case .center:
            return .center
        case .right:
            return .right
        case .left:
            return .left
        default:
            return style?.baseWritingDirection == .rightToLeft ? .right : .left
        }
    }

    private func restoreSelection(_ range: NSRange, in textView: NSTextView) {
        guard range.length > 0 else { return }
        textView.setSelectedRange(range)
        savedRange = range
        textView.window?.makeFirstResponder(textView)
    }
}

private enum NoteScript {
    case leftToRight
    case rightToLeft

    static func firstStrong(in text: String) -> NoteScript? {
        for scalar in text.unicodeScalars {
            if scalar.value == 10 || scalar.value == 13 { continue }
            if isRightToLeft(scalar) { return .rightToLeft }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .otherLetter:
                return .leftToRight
            default:
                continue
            }
        }
        return nil
    }

    static func keyboardDirection(in textView: NSTextView) -> NSWritingDirection? {
        let source = (textView.inputContext?.selectedKeyboardInputSource ?? "").lowercased()
        guard !source.isEmpty else { return nil }
        let rightToLeft = ["arabic", "hebrew", "persian", "farsi", "urdu", "yiddish", "pashto", "sindhi", "kurdish", "uyghur", "divehi", "syriac"]
        if rightToLeft.contains(where: { source.contains($0) }) { return .rightToLeft }
        return .leftToRight
    }

    private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
            return true
        default:
            return false
        }
    }
}

enum NoteHighlight {
    struct Swatch: Identifiable {
        var name: String
        var color: NSColor?
        var isNone = false
        var id: String { name }
    }

    static let yellow = NSColor(srgbRed: 1.00, green: 0.86, blue: 0.20, alpha: 1)
    static let green = NSColor(srgbRed: 0.49, green: 0.84, blue: 0.36, alpha: 1)
    static let pink = NSColor(srgbRed: 1.00, green: 0.58, blue: 0.72, alpha: 1)
    static let blue = NSColor(srgbRed: 0.48, green: 0.74, blue: 1.00, alpha: 1)
    static let white = NSColor.white

    static let swatches: [Swatch] = [
        Swatch(name: "No Highlight", color: nil, isNone: true),
        Swatch(name: "Yellow", color: yellow),
        Swatch(name: "Green", color: green),
        Swatch(name: "Pink", color: pink),
        Swatch(name: "Blue", color: blue),
        Swatch(name: "White", color: white),
    ]

    static func adapted(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        guard let source = color.usingColorSpace(.sRGB) else { return color }
        if source.redComponent > 0.95, source.greenComponent > 0.95, source.blueComponent > 0.95 {
            return NSColor.white
        }
        let matched = appearance.bestMatch(from: [.darkAqua, .aqua])
        guard matched == .darkAqua else { return color }
        return NSColor(
            srgbRed: source.redComponent * 0.55,
            green: source.greenComponent * 0.45,
            blue: source.blueComponent * 0.35,
            alpha: 1
        )
    }

    static func displayColor(matching stored: NSColor?, appearance: NSAppearance) -> NSColor? {
        guard let stored, let rgb = stored.usingColorSpace(.sRGB), rgb.alphaComponent > 0.05 else { return nil }
        for swatch in swatches {
            guard let base = swatch.color else { continue }
            if same(rgb, base) || same(rgb, adapted(base, for: appearance)) { return base }
        }
        return stored
    }

    static func same(_ lhs: NSColor?, _ rhs: NSColor?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (left?, right?):
            guard let a = left.usingColorSpace(.sRGB), let b = right.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) < 0.04
                && abs(a.greenComponent - b.greenComponent) < 0.04
                && abs(a.blueComponent - b.blueComponent) < 0.04
        default: return false
        }
    }
}

enum NoteCSV {
    static func rows(in text: String) -> [[String]] {
        var source = text
        if source.hasPrefix("\u{feff}") { source.removeFirst() }
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        let characters = Array(source)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if quoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 2
                        continue
                    }
                    quoted = false
                } else {
                    field.append(character)
                }
                index += 1
                continue
            }
            switch character {
            case "\"":
                quoted = true
                index += 1
            case ",":
                row.append(field)
                field = ""
                index += 1
            case "\r":
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                index += (index + 1 < characters.count && characters[index + 1] == "\n") ? 2 : 1
            case "\n":
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                index += 1
            default:
                field.append(character)
                index += 1
            }
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        return rows
    }

    static func text(from rows: [[String]]) -> String {
        guard !rows.isEmpty, !rows.allSatisfy({ $0.allSatisfy(\.isEmpty) }) else { return "" }
        return rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }

    static func normalized(_ raw: String) -> String {
        text(from: rows(in: raw))
    }

    static func preview(_ text: String) -> String {
        guard let first = rows(in: text).first else { return "No additional text" }
        let line = first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        if line.isEmpty { return "No additional text" }
        if line.count <= 80 { return line }
        return String(line.prefix(80)) + "…"
    }

    private static func field(_ value: String) -> String {
        guard value.contains(where: { ",\"\n\r".contains($0) }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

enum NoteInk {
    /// Near-white that stays white in both appearances. Pure white is the system text color in dark mode.
    static let explicitWhite = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1)

    static let swatches: [NoteHighlight.Swatch] = [
        NoteHighlight.Swatch(name: "Default", color: nil),
        NoteHighlight.Swatch(name: "Red", color: NSColor(srgbRed: 0.86, green: 0.18, blue: 0.18, alpha: 1)),
        NoteHighlight.Swatch(name: "Orange", color: NSColor(srgbRed: 0.92, green: 0.45, blue: 0.12, alpha: 1)),
        NoteHighlight.Swatch(name: "Green", color: NSColor(srgbRed: 0.16, green: 0.62, blue: 0.28, alpha: 1)),
        NoteHighlight.Swatch(name: "Blue", color: NSColor(srgbRed: 0.16, green: 0.42, blue: 0.86, alpha: 1)),
        NoteHighlight.Swatch(name: "Purple", color: NSColor(srgbRed: 0.52, green: 0.28, blue: 0.78, alpha: 1)),
        NoteHighlight.Swatch(name: "White", color: explicitWhite),
    ]

    static func explicitColor(_ color: NSColor?) -> NSColor? {
        guard let color, !isAutomatic(color) else { return nil }
        return color
    }

    static func isAutomatic(_ color: NSColor) -> Bool {
        if color == .textColor || color == .labelColor || color == .controlTextColor { return true }
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        let r = rgb.redComponent, g = rgb.greenComponent, b = rgb.blueComponent
        if r < 0.001, g < 0.001, b < 0.001 { return true }
        if r > 0.999, g > 0.999, b > 0.999 { return true }
        return false
    }

    static func removingAutomaticForeground(_ source: NSAttributedString) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: source)
        let full = NSRange(location: 0, length: copy.length)
        guard full.length > 0 else { return copy }
        copy.beginEditing()
        copy.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            guard let color = value as? NSColor, isAutomatic(color) else { return }
            copy.removeAttribute(.foregroundColor, range: range)
        }
        copy.endEditing()
        return copy
    }

    /// Default text has no stored color on disk. Put the system text color back so it stays light on a dark screen.
    static func adoptingSystemTextColor(_ source: NSAttributedString) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: removingAutomaticForeground(source))
        let full = NSRange(location: 0, length: copy.length)
        guard full.length > 0 else { return copy }
        copy.beginEditing()
        copy.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            guard value == nil else { return }
            copy.addAttribute(.foregroundColor, value: NSColor.textColor, range: range)
        }
        copy.endEditing()
        return copy
    }
}

private struct NoteTaskFile {
    var name: String
    var data: Data
    var modified: Date
}

private struct NoteSnap {
    var files: [String: Data]
    var dates: [String: Date]
    var taskToRemove: String?
    var taskToRestore: NoteTaskFile?
}

enum NoteUnlockPhase: Equatable {
    case locked
    case asking
    case failed(String)
}

@MainActor
final class NotesStore: ObservableObject {
    static let shared = NotesStore()

    @Published private(set) var notes: [NoteFile] = []
    @Published private(set) var deleted: [NoteFile] = []
    @Published private(set) var locked: [NoteFile] = []
    @Published private(set) var lockedDeleted: [NoteFile] = []
    @Published var showingDeleted = false
    @Published var viewingLocked = false
    @Published var selection: Set<URL> = []
    @Published var confirmErase = false
    @Published var text = NSAttributedString(string: "")
    @Published private(set) var loadedIsCSV = false
    @Published private(set) var loadedIsPEM = false
    @Published var status = ""
    /// Bumps when a note is renamed so open note windows pick up the stored name.
    @Published private(set) var titleRevision = 0
    /// The locked note whose text is allowed on screen. Nil hides every locked note.
    @Published private(set) var revealedURL: URL?
    @Published private(set) var noteUnlock = NoteUnlockPhase.locked

    let bridge = EditorBridge()
    private let biometric = BiometricLock()
    private var loadedURL: URL?
    private var authGeneration = 0
    private var entryGeneration = 0
    /// True after Touch ID or the Mac password has opened Locked Notes. Leaving the section clears it.
    private var lockedSectionAdmitted = false
    /// Vault key, held only while Locked Notes is open or a locked note is on screen.
    private var noteKey: SymmetricKey?
    /// Notes moved into Tasks. A detached window must not write them back into Notes.
    private var handedOff: Set<URL> = []
    private var holdReveal = false
    private var lastSaved = NSAttributedString(string: "")
    private var saveTask: Task<Void, Never>?
    private var undoStack: [NoteSnap] = []
    private var redoStack: [NoteSnap] = []
    private var pendingUndo: NoteSnap?
    private var applyingUndo = false
    private var editUndoOpen = false
    private var editChanged = false

    var directory: URL { AppPaths.notesDirectory }
    var trashDirectory: URL { directory.appendingPathComponent("Trash", isDirectory: true) }
    var lockedDirectory: URL { directory.appendingPathComponent("Locked", isDirectory: true) }
    var lockedTrashDirectory: URL { lockedDirectory.appendingPathComponent("Trash", isDirectory: true) }
    var hasLockedSection: Bool { !locked.isEmpty || !lockedDeleted.isEmpty }
    var selectedURL: URL? { selection.count == 1 ? selection.first : nil }
    var selectedIsDeleted: Bool {
        guard let selectedURL else { return false }
        return isInTrash(selectedURL)
    }

    func reload() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        notes = files(in: directory)
        deleted = files(in: trashDirectory)
        locked = files(in: lockedDirectory)
        lockedDeleted = files(in: lockedTrashDirectory)
        let known = Set((notes + deleted + locked + lockedDeleted).map(\.url))
        let kept = selection.intersection(known)
        if kept != selection {
            selection = kept
            if kept.count != 1 {
                loadedURL = nil
                text = NSAttributedString(string: "")
                loadedIsCSV = false
                loadedIsPEM = false
            }
        }
    }

    func showBin(_ show: Bool) {
        guard showingDeleted != show || viewingLocked else { return }
        flushSave()
        viewingLocked = false
        showingDeleted = show
        select(nil)
    }

    func showNotes() {
        guard viewingLocked || showingDeleted else { return }
        flushSave()
        viewingLocked = false
        showingDeleted = false
        select(nil)
    }

    /// Asks for Touch ID or the Mac password before Locked Notes can open. A later visit asks again.
    func admitLockedSection() async -> Bool {
        if lockedSectionAdmitted, noteKey != nil { return true }
        entryGeneration += 1
        let generation = entryGeneration
        biometric.cancel()
        do {
            let key = try await biometric.key(reason: "Unlock Locked Notes")
            guard generation == entryGeneration else { return false }
            noteKey = key
            lockedSectionAdmitted = true
            encryptPlainLockedFiles()
            reload()
            return true
        } catch {
            return false
        }
    }

    func revokeLockedEntry() {
        entryGeneration += 1
        biometric.cancel()
        lockedSectionAdmitted = false
        noteKey = nil
    }

    func showLocked() {
        guard lockedSectionAdmitted else { return }
        guard !viewingLocked else { return }
        flushSave()
        showingDeleted = false
        viewingLocked = true
        select(nil)
    }

    func closeLocked() {
        guard viewingLocked else { return }
        flushSave()
        viewingLocked = false
        showingDeleted = false
        select(nil)
    }

    func showLockedBin(_ show: Bool) {
        guard viewingLocked, showingDeleted != show else { return }
        flushSave()
        showingDeleted = show
        select(nil)
    }

    func newNote() {
        showingDeleted = false
        viewingLocked = false
        flushSave()
        prepareUndo()
        let url = uniqueURL(base: "Untitled")
        do {
            try storeNote(NSAttributedString(string: ""), to: url)
            reload()
            select(url)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to create a note"
        }
    }

    func openFromPanel() {
        let panel = NSOpenPanel()
        // macOS tags .pem as public.x509-certificate, not plain text.
        panel.allowedContentTypes = [.rtf, .plainText, .commaSeparatedText, .x509Certificate]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "Open"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(from: url)
    }

    func select(_ url: URL?) {
        updateSelection(url.map { [$0] } ?? [])
    }

    func updateSelection(_ newValue: Set<URL>) {
        let single = newValue.count == 1 ? newValue.first : nil
        if newValue == selection, single == loadedURL { return }
        if single != loadedURL {
            flushSave()
            if let single, noteIsSealed(single) {
                loadedURL = nil
                revealedURL = nil
                text = NSAttributedString(string: "")
                lastSaved = text
                loadedIsCSV = false
                loadedIsPEM = false
                selection = newValue
                if !holdReveal {
                    revealLocked(single)
                }
                return
            }
            cancelLockedReveal()
            loadedURL = single
            revealedURL = single
            if let single {
                text = loadNote(single)
                lastSaved = text
                loadedIsCSV = noteIsCSV(single)
                loadedIsPEM = noteIsPEM(single)
                status = "Saved"
            } else {
                text = NSAttributedString(string: "")
                lastSaved = text
                loadedIsCSV = false
                loadedIsPEM = false
                status = ""
            }
        }
        selection = newValue
    }

    func retryLockedNote() {
        guard let selectedURL, noteIsSealed(selectedURL), revealedURL != selectedURL else { return }
        revealLocked(selectedURL)
    }

    func authenticateNote(_ url: URL) {
        guard noteIsSealed(url), revealedURL != url else { return }
        revealLocked(url)
    }

    func textChanged(_ value: NSAttributedString) {
        if !applyingUndo, loadedURL != nil, !value.isEqual(to: lastSaved) {
            if !editUndoOpen {
                prepareUndo()
                editUndoOpen = true
            }
            editChanged = true
        }
        text = value
        if let loadedURL {
            refreshListing(loadedURL, source: value, touchDate: false)
        }
        scheduleSave()
    }

    func rename(_ url: URL, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        flushSave()
        prepareUndo()
        let source = loadedURL == url ? text : loadNote(url)
        do {
            try storeNote(source, to: url, title: name, pinned: isPinned(url))
            assignCustomTitle(name, url: url)
            refreshListing(url, source: source, touchDate: true)
            titleRevision += 1
            status = "Saved"
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to rename"
        }
    }

    func customTitle(of url: URL) -> String? {
        if let item = (notes + locked + deleted + lockedDeleted).first(where: { $0.url == url }) {
            return item.customTitle
        }
        return readStored(url).title
    }

    func displayTitle(for url: URL, text: NSAttributedString) -> String {
        customTitle(of: url) ?? noteHeading(text)
    }

    func deleteNote(_ url: URL) {
        holdReveal = true
        if !selection.contains(url) {
            updateSelection([url])
        }
        holdReveal = false
        cancelLockedReveal()
        deleteSelection()
    }

    func contents(of url: URL) -> NSAttributedString {
        loadNote(url)
    }

    /// Reads a normal note so Tasks can keep a copy before the note leaves Notes.
    func snapshotForTask(_ url: URL) -> (data: Data, modified: Date, baseName: String)? {
        guard notes.contains(where: { $0.url == url }) else { return nil }
        flushSave()
        do {
            let data = try Data(contentsOf: url)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            return (data, modified, url.deletingPathExtension().lastPathComponent)
        } catch {
            status = "Unable to move"
            return nil
        }
    }

    /// Removes a note after Tasks has stored its own copy.
    func removeMovedNote(_ url: URL) {
        guard notes.contains(where: { $0.url == url }) else { return }
        let nextURL = nextRemaining(afterRemoving: [url], from: notes)
        do {
            try FileManager.default.removeItem(at: url)
            handedOff.insert(url)
            if loadedURL == url {
                loadedURL = nil
                revealedURL = nil
                text = NSAttributedString(string: "")
                lastSaved = text
                loadedIsCSV = false
                loadedIsPEM = false
            }
            reload()
            if selection.contains(url) || selection.isEmpty {
                select(nextURL)
            }
        } catch {
            status = "Unable to move"
        }
    }

    /// Puts a task back into Notes and keeps its name, text, and date.
    func receiveFromTask(text: NSAttributedString, title: String?, csv: Bool, modified: Date) -> URL? {
        let cleaned = (title ?? "Untitled")
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let url = uniqueURL(base: cleaned)
        do {
            try storeNote(text, to: url, title: title, pinned: false, csv: csv)
            try FileManager.default.setAttributes([
                .posixPermissions: 0o600,
                .modificationDate: modified,
            ], ofItemAtPath: url.path)
            reload()
            select(url)
            return url
        } catch {
            status = "Unable to move"
            return nil
        }
    }

    func saveDetached(_ value: NSAttributedString, url: URL) {
        if handedOff.contains(url) { return }
        if noteIsSealed(url), revealedURL != url { return }
        do {
            try storeNote(value, to: url, title: customTitle(of: url), pinned: isPinned(url))
            if loadedURL == url {
                text = value
            }
            markEdited(url, source: value)
            status = "Saved"
        } catch {
            status = "Unable to save"
        }
    }

    func lockNote(_ url: URL) {
        guard notes.contains(where: { $0.url == url }) else { return }
        flushSave()
        let nextURL = nextRemaining(afterRemoving: [url], from: notes)
        Task { @MainActor in
            var prepared = false
            do {
                let key = try await sealingKey(reason: "Lock this note")
                prepareUndo()
                prepared = true
                let plain = try Data(contentsOf: url)
                let payload = NoteCipher.isSealed(plain) ? plain : try NoteCipher.seal(plain, key: key)
                let destination = uniqueURL(base: url.deletingPathExtension().lastPathComponent, in: lockedDirectory)
                try FileManager.default.createDirectory(at: lockedDirectory, withIntermediateDirectories: true)
                try payload.write(to: destination, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                try FileManager.default.removeItem(at: url)
                if loadedURL == url {
                    loadedURL = nil
                    revealedURL = nil
                    text = NSAttributedString(string: "")
                    lastSaved = text
                    loadedIsCSV = false
                    loadedIsPEM = false
                }
                reload()
                select(nextURL)
                finishUndoStep()
            } catch let error as UnlockError where error == .cancelled {
                if prepared { cancelUndoStep() }
                return
            } catch is CancellationError {
                if prepared { cancelUndoStep() }
                return
            } catch {
                if prepared { cancelUndoStep() }
                status = "Unable to lock"
            }
        }
    }

    func unlockNote(_ url: URL) {
        guard locked.contains(where: { $0.url == url }) else { return }
        if revealedURL == url || lockedSectionAdmitted {
            moveUnlocked(url)
            return
        }
        authGeneration += 1
        let generation = authGeneration
        biometric.cancel()
        noteUnlock = .asking
        Task { @MainActor in
            do {
                try await biometric.authenticate(reason: "Unlock this note")
                guard generation == authGeneration else { return }
                moveUnlocked(url)
            } catch let error as UnlockError where error == .cancelled {
                guard generation == authGeneration else { return }
                noteUnlock = .locked
            } catch is CancellationError {
                return
            } catch {
                guard generation == authGeneration else { return }
                noteUnlock = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    func exportToTextEdit(_ url: URL) {
        flushSave()
        let source = loadedURL == url ? text : loadNote(url)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.rtf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent
        panel.prompt = "Export"
        panel.title = "Export RTF"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try storeNote(source, to: destination)
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([destination], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            status = "Unable to export"
        }
    }

    func exportCSV(_ url: URL) {
        flushSave()
        let source: NSAttributedString
        if loadedURL == url {
            source = text
        } else {
            do {
                source = try readStoredNote(url).text
            } catch {
                status = "Unable to export"
                return
            }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = displayTitle(for: url, text: source)
        panel.prompt = "Export"
        panel.title = "Export CSV"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        var csv = source.string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if !csv.hasSuffix("\n") {
            csv += "\n"
        }
        do {
            try csv.write(to: destination, atomically: true, encoding: .utf8)
        } catch {
            status = "Unable to export"
        }
    }

    func exportPEM(_ url: URL) {
        flushSave()
        let source: NSAttributedString
        if loadedURL == url {
            source = text
        } else {
            do {
                source = try readStoredNote(url).text
            } catch {
                status = "Unable to export"
                return
            }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "pem") ?? .plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = displayTitle(for: url, text: source)
        panel.prompt = "Export"
        panel.title = "Export PEM"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        var pem = source.string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if !pem.isEmpty, !pem.hasSuffix("\n") {
            pem += "\n"
        }
        do {
            try pem.write(to: destination, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            status = "Unable to export"
        }
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        if showingDeleted {
            confirmErase = true
            return
        }
        let source = viewingLocked ? locked : notes
        let bin = viewingLocked ? lockedTrashDirectory : trashDirectory
        let targets = selection
        flushSave()
        let nextURL = nextRemaining(afterRemoving: targets, from: source)
        prepareUndo()
        do {
            for url in targets {
                guard source.contains(where: { $0.url == url }) else { continue }
                let destination = try moveNote(from: url, to: bin)
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            }
            if let loadedURL, targets.contains(loadedURL) { self.loadedURL = nil }
            revealedURL = nil
            reload()
            select(nextURL)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to delete"
        }
    }

    func restoreSelection() {
        let targets = selection.filter(isInTrash)
        guard !targets.isEmpty else { return }
        let toLocked = targets.contains(where: isInLockedTrash)
        flushSave()
        prepareUndo()
        do {
            var restored: Set<URL> = []
            let folder = toLocked ? lockedDirectory : directory
            for url in targets {
                let destination = uniqueURL(base: url.deletingPathExtension().lastPathComponent, in: folder)
                try FileManager.default.moveItem(at: url, to: destination)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
                restored.insert(destination)
            }
            showingDeleted = false
            viewingLocked = toLocked
            reload()
            updateSelection(restored)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to restore"
        }
    }

    func eraseSelection() {
        let targets = selection.filter(isInTrash)
        guard !targets.isEmpty else { return }
        flushSave()
        prepareUndo()
        do {
            for url in targets {
                try FileManager.default.removeItem(at: url)
            }
            loadedURL = nil
            loadedIsCSV = false
            loadedIsPEM = false
            reload()
            select(nil)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to delete"
        }
    }

    func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        saveNow()
        sealEditUndo()
    }

    private func scheduleSave() {
        status = "Saving…"
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        guard let loadedURL else { return }
        if text.isEqual(to: lastSaved) {
            status = "Saved"
            return
        }
        do {
            try storeNote(text, to: loadedURL, title: customTitle(of: loadedURL), pinned: isPinned(loadedURL))
            status = "Saved"
            lastSaved = text
            markEdited(loadedURL, source: text)
        } catch {
            status = "Unable to save"
        }
    }

    func prepareExternalUndo() {
        prepareUndo()
    }

    func markExternalTask(_ name: String) {
        pendingUndo?.taskToRemove = name
    }

    func finishExternalUndo() {
        finishUndoStep()
    }

    func cancelExternalUndo() {
        cancelUndoStep()
    }

    func undo() {
        flushSave()
        guard let step = undoStack.popLast() else { return }
        push(&redoStack, opposite(of: step))
        applyingUndo = true
        restore(step)
        applyingUndo = false
    }

    func redo() {
        flushSave()
        guard let step = redoStack.popLast() else { return }
        push(&undoStack, opposite(of: step))
        applyingUndo = true
        restore(step)
        applyingUndo = false
    }

    private func sealEditUndo() {
        guard editUndoOpen else { return }
        editUndoOpen = false
        if editChanged {
            editChanged = false
            finishUndoStep()
        } else {
            editChanged = false
            cancelUndoStep()
        }
    }

    private func prepareUndo() {
        guard !applyingUndo else { return }
        if editUndoOpen { sealEditUndo() }
        guard pendingUndo == nil else { return }
        pendingUndo = captureSnap()
    }

    private func finishUndoStep() {
        guard !applyingUndo, let step = pendingUndo else { return }
        pendingUndo = nil
        push(&undoStack, step)
        redoStack.removeAll()
    }

    private func cancelUndoStep() {
        pendingUndo = nil
    }

    private func push(_ stack: inout [NoteSnap], _ step: NoteSnap) {
        stack.append(step)
        if stack.count > 40 { stack.removeFirst() }
    }

    private func opposite(of step: NoteSnap) -> NoteSnap {
        var opposite = captureSnap()
        if let name = step.taskToRemove {
            let url = AppPaths.tasksDirectory.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) {
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
                opposite.taskToRestore = NoteTaskFile(name: name, data: data, modified: modified)
            }
        }
        if let task = step.taskToRestore {
            opposite.taskToRemove = task.name
        }
        return opposite
    }

    private func captureSnap() -> NoteSnap {
        var files: [String: Data] = [:]
        var dates: [String: Date] = [:]
        for folder in [directory, trashDirectory, lockedDirectory, lockedTrashDirectory] {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls where url.pathExtension.lowercased() == "rtf" {
                guard let relative = relativeNotePath(url), let data = try? Data(contentsOf: url) else { continue }
                files[relative] = data
                dates[relative] = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            }
        }
        return NoteSnap(files: files, dates: dates)
    }

    private func relativeNotePath(_ url: URL) -> String? {
        let base = directory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    private func restore(_ step: NoteSnap) {
        saveTask?.cancel()
        saveTask = nil
        editUndoOpen = false
        editChanged = false
        pendingUndo = nil
        let folders = [directory, trashDirectory, lockedDirectory, lockedTrashDirectory]
        for folder in folders {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        var current: [URL] = []
        for folder in folders {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            current.append(contentsOf: urls.filter { $0.pathExtension.lowercased() == "rtf" })
        }
        for url in current {
            guard let relative = relativeNotePath(url), step.files[relative] == nil else { continue }
            try? FileManager.default.removeItem(at: url)
        }
        for (relative, data) in step.files {
            let url = directory.appendingPathComponent(relative)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            if let date = step.dates[relative] {
                attributes[.modificationDate] = date
            }
            try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
        }
        if let name = step.taskToRemove {
            TasksStore.shared.removeTaskFile(named: name)
        }
        if let task = step.taskToRestore {
            TasksStore.shared.restoreTaskFile(named: task.name, data: task.data, modified: task.modified)
        }
        reload()
        if let loadedURL {
            if FileManager.default.fileExists(atPath: loadedURL.path) {
                let fresh = loadNote(loadedURL)
                text = fresh
                lastSaved = fresh
                loadedIsCSV = noteIsCSV(loadedURL)
                loadedIsPEM = noteIsPEM(loadedURL)
            } else {
                self.loadedURL = nil
                revealedURL = nil
                text = NSAttributedString(string: "")
                lastSaved = text
                loadedIsCSV = false
                loadedIsPEM = false
            }
        }
    }

    private func importFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let folder = viewingLocked ? lockedDirectory : directory
        if url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
            reload()
            select(url)
            return
        }
        let extensionName = url.pathExtension.lowercased()
        let csv = extensionName == "csv"
        let pem = extensionName == "pem"
        let loaded: NSAttributedString
        if csv || pem {
            let raw = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .utf16))
                ?? ""
            let body = csv ? NoteCSV.normalized(raw) : raw
            loaded = NSAttributedString(string: body, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
            ])
        } else {
            loaded = loadNote(url)
        }
        let destination = uniqueURL(base: url.deletingPathExtension().lastPathComponent, in: folder)
        prepareUndo()
        do {
            try storeNote(
                loaded,
                to: destination,
                title: (csv || pem) ? url.deletingPathExtension().lastPathComponent : nil,
                csv: csv,
                pem: pem
            )
            showingDeleted = false
            reload()
            select(destination)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to open this file"
        }
    }

    private func files(in folder: URL) -> [NoteFile] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension.lowercased() == "rtf" }
            .map { url in
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let folderURL = folder.standardizedFileURL
                let sealed = folderURL == lockedDirectory.standardizedFileURL || folderURL == lockedTrashDirectory.standardizedFileURL
                let raw = (try? Data(contentsOf: url)) ?? Data()
                if sealed, NoteCipher.isSealed(raw), noteKey == nil {
                    return NoteFile(url: url, title: "Locked", customTitle: nil, pinned: false, modified: modified, preview: "Locked")
                }
                let read = readStored(url)
                return NoteFile(
                    url: url,
                    title: read.title ?? noteHeading(read.text),
                    customTitle: read.title,
                    pinned: read.pinned,
                    modified: modified,
                    preview: sealed ? "Locked" : noteListPreview(read),
                    isCSV: read.csv,
                    isPEM: read.pem,
                    tint: read.tint
                )
            }
            .sorted(by: noteSort)
    }

    private func markEdited(_ url: URL, source: NSAttributedString) {
        refreshListing(url, source: source, touchDate: true)
    }

    private func assignCustomTitle(_ name: String, url: URL) {
        func update(_ items: inout [NoteFile]) -> Bool {
            guard let index = items.firstIndex(where: { $0.url == url }) else { return false }
            items[index].customTitle = name
            return true
        }
        _ = update(&notes) || update(&locked) || update(&deleted) || update(&lockedDeleted)
    }

    private func refreshListing(_ url: URL, source: NSAttributedString, touchDate: Bool) {
        func update(_ items: inout [NoteFile]) -> Bool {
            guard let index = items.firstIndex(where: { $0.url == url }) else { return false }
            let custom = items[index].customTitle
            items[index].title = custom ?? noteHeading(source)
            if items[index].isCSV {
                items[index].preview = NoteCSV.preview(source.string)
            } else if items[index].isPEM {
                items[index].preview = pemPreview(source.string)
            } else {
                items[index].preview = notePreview(source, namedSeparately: custom != nil)
            }
            if touchDate { items[index].modified = Date() }
            return true
        }
        if update(&notes) {
            if touchDate { notes.sort(by: noteSort) }
        } else if update(&locked) {
            if touchDate { locked.sort(by: noteSort) }
        } else if update(&deleted) {
            if touchDate { deleted.sort(by: noteSort) }
        } else if update(&lockedDeleted) {
            if touchDate { lockedDeleted.sort(by: noteSort) }
        }
    }

    func setRowTint(_ url: URL, _ tint: NoteRowTint) {
        flushSave()
        let current = listedTint(of: url) ?? readStored(url).tint
        let next: NoteRowTint? = current == tint ? nil : tint
        let source = loadedURL == url ? text : loadNote(url)
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        prepareUndo()
        do {
            try storeNote(
                source,
                to: url,
                title: customTitle(of: url),
                pinned: isPinned(url),
                csv: noteIsCSV(url),
                pem: noteIsPEM(url),
                tint: .some(next)
            )
            if let modified {
                try FileManager.default.setAttributes([
                    .posixPermissions: 0o600,
                    .modificationDate: modified,
                ], ofItemAtPath: url.path)
            }
            setListedTint(next, url: url)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to highlight"
        }
    }

    func togglePin(_ url: URL) {
        guard let pinned = pinnedFlag(of: url) else { return }
        flushSave()
        prepareUndo()
        let source = loadedURL == url ? text : loadNote(url)
        do {
            try storeNote(source, to: url, title: customTitle(of: url), pinned: !pinned)
            setPinned(!pinned, url: url)
            status = "Saved"
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to pin"
        }
    }

    private func isPinned(_ url: URL) -> Bool {
        pinnedFlag(of: url) ?? false
    }

    private func pinnedFlag(of url: URL) -> Bool? {
        for items in [notes, locked, deleted, lockedDeleted] {
            if let item = items.first(where: { $0.url == url }) {
                return item.pinned
            }
        }
        return nil
    }

    private func setPinned(_ pinned: Bool, url: URL) {
        func update(_ items: inout [NoteFile]) -> Bool {
            guard let index = items.firstIndex(where: { $0.url == url }) else { return false }
            items[index].pinned = pinned
            items.sort(by: noteSort)
            return true
        }
        _ = update(&notes) || update(&locked) || update(&deleted) || update(&lockedDeleted)
    }

    private func listedTint(of url: URL) -> NoteRowTint? {
        for items in [notes, locked, deleted, lockedDeleted] {
            if let item = items.first(where: { $0.url == url }) {
                return item.tint
            }
        }
        return nil
    }

    private func setListedTint(_ tint: NoteRowTint?, url: URL) {
        func update(_ items: inout [NoteFile]) -> Bool {
            guard let index = items.firstIndex(where: { $0.url == url }) else { return false }
            items[index].tint = tint
            return true
        }
        _ = update(&notes) || update(&locked) || update(&deleted) || update(&lockedDeleted)
    }

    private func noteSort(_ lhs: NoteFile, _ rhs: NoteFile) -> Bool {
        if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
        return lhs.modified > rhs.modified
    }

    private func moveNote(from url: URL, to folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = uniqueURL(base: url.deletingPathExtension().lastPathComponent, in: folder)
        try FileManager.default.moveItem(at: url, to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        return destination
    }

    func noteIsSealed(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        return parent == lockedDirectory.standardizedFileURL || parent == lockedTrashDirectory.standardizedFileURL
    }

    private func revealLocked(_ url: URL) {
        if lockedSectionAdmitted, noteKey != nil {
            showRevealed(url)
            return
        }
        authGeneration += 1
        let generation = authGeneration
        biometric.cancel()
        noteUnlock = .asking
        Task { @MainActor in
            do {
                let key = try await biometric.key(reason: "Unlock this note")
                guard generation == authGeneration, noteIsSealed(url) else { return }
                noteKey = key
                showRevealed(url)
            } catch let error as UnlockError where error == .cancelled {
                guard generation == authGeneration else { return }
                noteUnlock = .locked
            } catch is CancellationError {
                return
            } catch {
                guard generation == authGeneration else { return }
                noteUnlock = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    private func cancelLockedReveal() {
        authGeneration += 1
        biometric.cancel()
        noteUnlock = .locked
    }

    private func showRevealed(_ url: URL) {
        do {
            let loaded = try readStoredNote(url)
            loadedURL = url
            text = loaded.text
            lastSaved = loaded.text
            loadedIsCSV = loaded.csv
            loadedIsPEM = loaded.pem
            revealedURL = url
            noteUnlock = .locked
            status = "Saved"
        } catch {
            revealedURL = nil
            noteUnlock = .failed("This note could not be opened.")
        }
    }

    private func moveUnlocked(_ url: URL) {
        flushSave()
        prepareUndo()
        cancelLockedReveal()
        do {
            let plain = try plainData(at: url)
            let destination = uniqueURL(base: url.deletingPathExtension().lastPathComponent, in: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try plain.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            try FileManager.default.removeItem(at: url)
            if loadedURL == url { loadedURL = nil }
            revealedURL = nil
            reload()
            viewingLocked = false
            showingDeleted = false
            select(destination)
            finishUndoStep()
        } catch {
            cancelUndoStep()
            status = "Unable to unlock"
        }
    }

    private func sealingKey(reason: String) async throws -> SymmetricKey {
        if let noteKey { return noteKey }
        return try await biometric.key(reason: reason)
    }

    private func encryptPlainLockedFiles() {
        guard let noteKey else { return }
        for folder in [lockedDirectory, lockedTrashDirectory] {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls where url.pathExtension.lowercased() == "rtf" {
                guard let data = try? Data(contentsOf: url), !data.isEmpty, !NoteCipher.isSealed(data) else { continue }
                guard let sealed = try? NoteCipher.seal(data, key: noteKey) else { continue }
                try? sealed.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            }
        }
    }

    private func isInTrash(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        return parent == trashDirectory.standardizedFileURL || parent == lockedTrashDirectory.standardizedFileURL
    }

    private func isInLockedTrash(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == lockedTrashDirectory.standardizedFileURL
    }

    private func nextRemaining(afterRemoving removed: Set<URL>, from notes: [NoteFile]) -> URL? {
        let order = notes.map(\.url)
        guard let firstIndex = order.firstIndex(where: { removed.contains($0) }) else { return nil }
        let remaining = order.filter { !removed.contains($0) }
        guard !remaining.isEmpty else { return nil }
        if let following = order[firstIndex...].first(where: { !removed.contains($0) }) {
            return following
        }
        return remaining.last
    }

    private func uniqueURL(base: String) -> URL {
        uniqueURL(base: base, in: directory)
    }

    private func uniqueURL(base: String, in folder: URL) -> URL {
        let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty ? "Untitled" : cleaned
        var candidate = folder.appendingPathComponent("\(name).rtf")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(name) \(number).rtf")
            number += 1
        }
        return candidate
    }

    func noteIsCSV(_ url: URL) -> Bool {
        readStored(url).csv
    }

    func noteIsPEM(_ url: URL) -> Bool {
        readStored(url).pem
    }

    private func loadNote(_ url: URL) -> NSAttributedString {
        readStored(url).text
    }

    private func readStored(_ url: URL) -> (text: NSAttributedString, title: String?, pinned: Bool, csv: Bool, pem: Bool, tint: NoteRowTint?) {
        (try? readStoredNote(url)) ?? (NSAttributedString(string: "", attributes: Self.typingAttributes), nil, false, false, false, nil)
    }

    private func readStoredNote(_ url: URL) throws -> (text: NSAttributedString, title: String?, pinned: Bool, csv: Bool, pem: Bool, tint: NoteRowTint?) {
        try Self.parseNote(plainData(at: url))
    }

    private func plainData(at url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        guard NoteCipher.isSealed(data) else { return data }
        guard let noteKey else { throw VaultError.unreadable }
        return try NoteCipher.open(data, key: noteKey)
    }

    private static func parseNote(_ data: Data) throws -> (text: NSAttributedString, title: String?, pinned: Bool, csv: Bool, pem: Bool, tint: NoteRowTint?) {
        let fallback = NSAttributedString(string: "", attributes: typingAttributes)
        if data.starts(with: Data("{\\rtf".utf8)) {
            var document: NSDictionary?
            if let rich = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: &document
            ) {
                let keywords = documentKeywords(document)
                return (
                    NoteInk.adoptingSystemTextColor(rich),
                    cleanedTitle(document),
                    keywords.contains(pinKeyword),
                    keywords.contains(csvKeyword),
                    keywords.contains(pemKeyword),
                    NoteRowTint.matching(keywords)
                )
            }
        }
        if let plain = String(data: data, encoding: .utf8) {
            return (NSAttributedString(string: plain, attributes: typingAttributes), nil, false, false, false, nil)
        }
        if data.isEmpty { return (fallback, nil, false, false, false, nil) }
        throw VaultError.unreadable
    }

    private static func cleanedTitle(_ document: NSDictionary?) -> String? {
        guard let title = document?[NSAttributedString.DocumentAttributeKey.title] as? String else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static let pinKeyword = "idxr-pin"
    private static let csvKeyword = "idxr-csv"
    private static let pemKeyword = "idxr-pem"

    private static func documentKeywords(_ document: NSDictionary?) -> [String] {
        guard let keywords = document?[NSAttributedString.DocumentAttributeKey.keywords] else { return [] }
        if let list = keywords as? [String] { return list }
        if let list = keywords as? [Any] { return list.map { String(describing: $0) } }
        return []
    }

    private static func isPinnedDocument(_ document: NSDictionary?) -> Bool {
        documentKeywords(document).contains(pinKeyword)
    }

    private static func isCSVDocument(_ document: NSDictionary?) -> Bool {
        documentKeywords(document).contains(csvKeyword)
    }

    private func storeNote(_ text: NSAttributedString, to url: URL, title: String? = nil, pinned: Bool? = nil, csv: Bool? = nil, pem: Bool? = nil, tint: NoteRowTint?? = nil) throws {
        let existing = readStored(url)
        let keepPinned = pinned ?? (pinnedFlag(of: url) ?? existing.pinned)
        let keepCSV = csv ?? existing.csv
        let keepPEM = pem ?? existing.pem
        let keepTint = tint ?? existing.tint
        let cleaned = NoteInk.removingAutomaticForeground(text)
        let range = NSRange(location: 0, length: cleaned.length)
        var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [
            .documentType: NSAttributedString.DocumentType.rtf
        ]
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            attributes[.title] = title
        }
        var keywords: [String] = []
        if keepPinned { keywords.append(Self.pinKeyword) }
        if keepCSV { keywords.append(Self.csvKeyword) }
        if keepPEM { keywords.append(Self.pemKeyword) }
        if let keepTint { keywords.append(keepTint.keyword) }
        if !keywords.isEmpty {
            attributes[.keywords] = keywords
        }
        let rtf = try cleaned.data(from: range, documentAttributes: attributes)
        let payload: Data
        if noteIsSealed(url) {
            guard let noteKey else { throw VaultError.sealFailed }
            payload = try NoteCipher.seal(rtf, key: noteKey)
        } else {
            payload = rtf
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try payload.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static var typingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: NSFont.systemFont(ofSize: 14),
        ]
    }
}

private func noteHeading(_ text: NSAttributedString) -> String {
    let line = text.string.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
        .map(String.init)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return line.isEmpty ? "Untitled" : line
}

private func noteListPreview(_ read: (text: NSAttributedString, title: String?, pinned: Bool, csv: Bool, pem: Bool, tint: NoteRowTint?)) -> String {
    if read.csv { return NoteCSV.preview(read.text.string) }
    if read.pem { return pemPreview(read.text.string) }
    return notePreview(read.text, namedSeparately: read.title != nil)
}

private func pemPreview(_ text: String) -> String {
    let line = text
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty } ?? ""
    if line.uppercased().hasPrefix("-----BEGIN ") {
        let kind = line
            .dropFirst("-----BEGIN ".count)
            .prefix { $0 != "-" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return kind.isEmpty ? "PEM file" : "PEM · \(kind)"
    }
    return line.isEmpty ? "PEM file" : line
}

private func notePreview(_ text: NSAttributedString, namedSeparately: Bool = false) -> String {
    let rest = (namedSeparately
        ? text.string.replacingOccurrences(of: "\n", with: " ")
        : text.string.components(separatedBy: "\n").dropFirst().joined(separator: " "))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if rest.isEmpty { return "No additional text" }
    if rest.count <= 80 { return rest }
    return String(rest.prefix(80)) + "…"
}

private extension View {
    @ViewBuilder
    func noteRowTint(_ tint: NoteRowTint?) -> some View {
        if let tint {
            listRowBackground(tint.fill)
        } else {
            self
        }
    }
}

private struct LockedNoteMenu: ViewModifier {
    @ObservedObject var store: NotesStore
    var note: NoteFile

    func body(content: Content) -> some View {
        if store.viewingLocked, !store.showingDeleted {
            content.overlay {
                NoteRowMenuAnchor(url: note.url, pinned: note.pinned, tint: note.tint, title: note.title) {
                    lockedContextMenu(note)
                }
            }
        } else {
            content
        }
    }

    private func lockedContextMenu(_ note: NoteFile) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem("Unlock Note", symbol: "lock.open") {
            store.unlockNote(note.url)
        })
        menu.addItem(NoteTintMenuItem(current: note.tint) { tint in
            store.setRowTint(note.url, tint)
        })
        menu.addItem(ActionMenuItem("Export CSV", symbol: "tablecells") {
            store.exportCSV(note.url)
        })
        menu.addItem(ActionMenuItem("Export PEM", symbol: "key") {
            store.exportPEM(note.url)
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Delete Note", symbol: "trash") {
            store.deleteNote(note.url)
        })
        return menu
    }
}

private struct NoteRowMenuAnchor: NSViewRepresentable {
    var url: URL
    var pinned: Bool
    var tint: NoteRowTint?
    var title: String
    var makeMenu: () -> NSMenu

    func makeNSView(context: Context) -> NoteRowMenuView {
        let view = NoteRowMenuView()
        view.menuProvider = makeMenu
        return view
    }

    func updateNSView(_ view: NoteRowMenuView, context: Context) {
        view.menuProvider = makeMenu
    }
}

private final class NoteRowMenuView: NSView {
    var menuProvider: () -> NSMenu = { NSMenu() }

    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(menuProvider(), with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
        pass(event) { $0.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        pass(event) { $0.mouseUp(with: event) }
    }

    override func mouseDragged(with event: NSEvent) {
        pass(event) { $0.mouseDragged(with: event) }
    }

    private func pass(_ event: NSEvent, send: (NSView) -> Void) {
        isHidden = true
        let hit = window?.contentView?.hitTest(event.locationInWindow)
        isHidden = false
        if let hit, hit !== self {
            send(hit)
        }
    }
}

private final class ActionMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func invoke() { handler() }
}

private final class NoteTintMenuItem: NSMenuItem {
    init(current: NoteRowTint?, choose: @escaping (NoteRowTint) -> Void) {
        super.init(title: "Highlight", action: nil, keyEquivalent: "")
        let swatches = NoteTintMenuView()
        swatches.current = current
        swatches.choose = choose
        swatches.frame = NSRect(x: 0, y: 0, width: 148, height: 28)
        view = swatches
        isEnabled = true
    }

    required init(coder: NSCoder) { fatalError() }
}

private final class NoteTintMenuView: NSView {
    var current: NoteRowTint?
    var choose: ((NoteRowTint) -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat = 14
        let step: CGFloat = 28
        let originX: CGFloat = 16
        let originY = (bounds.height - diameter) / 2
        for (index, tint) in NoteRowTint.allCases.enumerated() {
            let rect = NSRect(x: originX + CGFloat(index) * step, y: originY, width: diameter, height: diameter)
            let path = NSBezierPath(ovalIn: rect)
            tint.cocoa.setFill()
            path.fill()
            if current == tint {
                NSColor.labelColor.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = Int((point.x - 12) / 28)
        guard NoteRowTint.allCases.indices.contains(index) else { return }
        choose?(NoteRowTint.allCases[index])
        enclosingMenuItem?.menu?.cancelTracking()
    }
}

struct NotesListColumn: View {
    @ObservedObject var store: NotesStore
    @Environment(\.openWindow) private var openWindow
    @State private var keyMonitor: Any?
    @State private var renameTarget: URL?
    @State private var renameName = ""

    var body: some View {
        List(selection: Binding(
            get: { store.selection },
            set: { store.updateSelection($0) }
        )) {
            ForEach(groups, id: \.title) { group in
                Section(group.title) {
                    ForEach(group.notes) { note in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(note.title)
                                    .font(.body.weight(.semibold))
                                    .lineLimit(1)
                                if note.isPEM {
                                    Text("PEM")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                        .accessibilityLabel("PEM file")
                                } else if note.isCSV {
                                    Text("CSV")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                        .accessibilityLabel("CSV file")
                                }
                                Spacer(minLength: 4)
                                if note.pinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel("Pinned")
                                }
                            }
                            HStack(spacing: 6) {
                                Text(note.modified.formatted(date: .abbreviated, time: .omitted))
                                Text(note.preview)
                                    .lineLimit(1)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .noteRowTint(note.tint)
                        .overlay {
                            if !store.showingDeleted, !store.viewingLocked {
                                NoteRowMenuAnchor(url: note.url, pinned: note.pinned, tint: note.tint, title: note.title) {
                                    noteContextMenu(note)
                                }
                            }
                        }
                        .tag(note.url)
                        .modifier(LockedNoteMenu(store: store, note: note))
                    }
                }
            }
        }
        .listStyle(.inset)
        .alert("Rename Note", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Name", text: $renameName)
            Button("Cancel", role: .cancel) { renameTarget = nil }
            Button("Rename") {
                if let renameTarget {
                    store.rename(renameTarget, to: renameName)
                }
                renameTarget = nil
            }
        }
        .overlay {
            if listedNotes.isEmpty {
                ContentUnavailableView(
                    store.showingDeleted ? "Trash is empty" : (store.viewingLocked ? "No locked notes" : "No Notes"),
                    systemImage: store.showingDeleted ? "trash" : (store.viewingLocked ? "lock" : "note.text"),
                    description: Text(emptyListDescription)
                )
            }
        }
        .navigationTitle(store.showingDeleted ? "Trash" : (store.viewingLocked ? "Locked Notes" : "Notes"))
        .navigationSubtitle(countLabel)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button {
                if store.viewingLocked {
                    store.showLockedBin(!store.showingDeleted)
                } else {
                    store.showBin(!store.showingDeleted)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: store.showingDeleted ? (store.viewingLocked ? "lock" : "note.text") : "trash")
                        .font(.system(size: 11))
                        .frame(width: 13, height: 13)
                    Text(trashButtonTitle)
                        .font(.system(size: 11))
                    Spacer(minLength: 8)
                    if !store.showingDeleted, trashCount > 0 {
                        Text("\(trashCount)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 1)
                .padding(.bottom, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(trashButtonTitle)
            .accessibilityLabel(trashButtonTitle)
            .background(.bar)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: store.newNote) {
                    Label("New Note", systemImage: "square.and.pencil")
                }
                .labelStyle(.iconOnly)
                .keyboardShortcut("n", modifiers: .command)
                .help("New Note")
            }
            ToolbarItem(placement: .navigation) {
                Button(action: store.openFromPanel) {
                    Label("Open", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .keyboardShortcut("o", modifiers: .command)
                .help("Open")
            }
        }
        .onAppear {
            store.reload()
            installDeleteMonitor()
        }
        .onDisappear { removeDeleteMonitor() }
        .confirmationDialog(eraseTitle, isPresented: $store.confirmErase, titleVisibility: .visible) {
            Button("Delete Permanently") { store.eraseSelection() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be restored.")
        }
    }

    private var eraseTitle: String {
        store.selection.count == 1 ? "Delete this note permanently?" : "Delete \(store.selection.count) notes permanently?"
    }

    private func noteContextMenu(_ note: NoteFile) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem("Open Note in New Window", symbol: "macwindow") {
            openWindow(id: "note", value: note.url)
        })
        menu.addItem(ActionMenuItem("Lock Note", symbol: "lock") {
            store.lockNote(note.url)
        })
        menu.addItem(ActionMenuItem(note.pinned ? "Unpin Note" : "Pin Note", symbol: note.pinned ? "pin.slash" : "pin") {
            store.togglePin(note.url)
        })
        menu.addItem(NoteTintMenuItem(current: note.tint) { tint in
            store.setRowTint(note.url, tint)
        })
        menu.addItem(ActionMenuItem("Rename", symbol: "pencil") {
            renameName = note.title == "Untitled" ? "" : note.title
            renameTarget = note.url
        })
        menu.addItem(ActionMenuItem("Move to Tasks", symbol: "checklist") {
            TasksStore.shared.adopt(note.url)
        })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Delete Note", symbol: "trash") {
            store.deleteNote(note.url)
        })
        menu.addItem(ActionMenuItem("Export RTF", symbol: "square.and.arrow.up") {
            store.exportToTextEdit(note.url)
        })
        menu.addItem(ActionMenuItem("Export CSV", symbol: "tablecells") {
            store.exportCSV(note.url)
        })
        menu.addItem(ActionMenuItem("Export PEM", symbol: "key") {
            store.exportPEM(note.url)
        })
        return menu
    }

    private func installDeleteMonitor() {
        removeDeleteMonitor()
        let store = store
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let window = event.window, window.sheets.isEmpty else { return event }
            let typing = window.firstResponder is NSTextView || window.firstResponder is NSTextField
            let stepped = (flags.contains(.command) || flags.contains(.control)) && flags.isDisjoint(with: [.option, .shift])
            let textUndo = window.firstResponder?.undoManager
            if stepped, typing, event.keyCode == 6, textUndo?.canUndo == true {
                return event
            }
            if stepped, typing, event.keyCode == 16, textUndo?.canRedo == true {
                textUndo?.redo()
                return nil
            }
            guard window === NSApp.mainWindow || window === NSApp.keyWindow else { return event }
            if stepped, event.keyCode == 6 {
                store.undo()
                return nil
            }
            if stepped, event.keyCode == 16 {
                store.redo()
                return nil
            }
            let isDelete = event.keyCode == 51 || event.keyCode == 117
            guard isDelete, flags.isDisjoint(with: [.command, .option, .control, .shift]) else { return event }
            if typing { return event }
            guard !store.selection.isEmpty else { return event }
            store.deleteSelection()
            return nil
        }
    }

    private func removeDeleteMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private var emptyListDescription: String {
        if store.showingDeleted {
            return store.viewingLocked
                ? "Deleted locked notes stay here until you restore them."
                : "Deleted notes stay here until you restore them."
        }
        if store.viewingLocked {
            return "Lock a note to keep it in this list."
        }
        return "Create a note to get started."
    }

    private var trashButtonTitle: String {
        if store.showingDeleted {
            return store.viewingLocked ? "Locked Notes" : "All Notes"
        }
        return "Trash"
    }

    private var trashCount: Int {
        store.viewingLocked ? store.lockedDeleted.count : store.deleted.count
    }

    private var listedNotes: [NoteFile] {
        if store.viewingLocked {
            return store.showingDeleted ? store.lockedDeleted : store.locked
        }
        return store.showingDeleted ? store.deleted : store.notes
    }

    private var countLabel: String {
        let count = listedNotes.count
        if store.viewingLocked, !store.showingDeleted {
            return count == 1 ? "1 locked note" : "\(count) locked notes"
        }
        if store.showingDeleted {
            return count == 1 ? "1 deleted" : "\(count) deleted"
        }
        return count == 1 ? "1 note" : "\(count) notes"
    }

    private var groups: [NoteGroup] {
        let calendar = Calendar.current
        let now = Date()
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        let monthAgo = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        var today: [NoteFile] = []
        var previousWeek: [NoteFile] = []
        var previousMonth: [NoteFile] = []
        var older: [String: [NoteFile]] = [:]

        for note in listedNotes where !note.pinned || store.showingDeleted || store.viewingLocked {
            if calendar.isDateInToday(note.modified) {
                today.append(note)
            } else if note.modified >= weekAgo {
                previousWeek.append(note)
            } else if note.modified >= monthAgo {
                previousMonth.append(note)
            } else {
                let title = note.modified.formatted(.dateTime.month(.wide).year())
                older[title, default: []].append(note)
            }
        }

        var result: [NoteGroup] = []
        if !store.showingDeleted, !store.viewingLocked {
            let pinned = listedNotes.filter(\.pinned).sorted { $0.modified > $1.modified }
            if !pinned.isEmpty { result.append(NoteGroup(title: "Pinned", notes: pinned)) }
        }
        if !today.isEmpty { result.append(NoteGroup(title: "Today", notes: today)) }
        if !previousWeek.isEmpty { result.append(NoteGroup(title: "Previous 7 Days", notes: previousWeek)) }
        if !previousMonth.isEmpty { result.append(NoteGroup(title: "Previous 30 Days", notes: previousMonth)) }
        let olderGroups = older.keys.sorted { lhs, rhs in
            let left = older[lhs]?.first?.modified ?? .distantPast
            let right = older[rhs]?.first?.modified ?? .distantPast
            return left > right
        }
        for title in olderGroups {
            result.append(NoteGroup(title: title, notes: older[title] ?? []))
        }
        return result
    }
}

private struct NoteGroup: Identifiable {
    var title: String
    var notes: [NoteFile]
    var id: String { title }
}

private struct LockedNotePrompt: View {
    @ObservedObject var store: NotesStore
    var url: URL? = nil

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "touchid")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Unlock Note")
                .font(.title2.weight(.semibold))
            Text("IDXR asks for Touch ID. If this Mac has no fingerprint set up, it asks for your Mac password.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 440)
            if store.noteUnlock == .asking {
                ProgressView()
                    .controlSize(.small)
                Text("Waiting for Touch ID or your Mac password…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                if case .failed(let message) = store.noteUnlock {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                Button(store.noteUnlock == .locked ? "Unlock Note" : "Try Again") {
                    if let url {
                        store.authenticateNote(url)
                    } else {
                        store.retryLockedNote()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

struct NoteEditorColumn: View {
    @ObservedObject var store: NotesStore

    var body: some View {
        Group {
            if store.selection.count > 1 {
                VStack(spacing: 16) {
                    ContentUnavailableView(
                        "\(store.selection.count) Notes Selected",
                        systemImage: "note.text",
                        description: Text(store.showingDeleted ? "Press Delete to remove them permanently." : "Press Delete to move them to Trash.")
                    )
                    if store.showingDeleted {
                        Button(action: store.restoreSelection) {
                            Label("Restore", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.borderedProminent)
                        .help(store.viewingLocked ? "Put these notes back in Locked Notes" : "Put these notes back in Notes")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selectedURL = store.selectedURL, store.noteIsSealed(selectedURL), store.revealedURL != selectedURL {
                LockedNotePrompt(store: store)
            } else if let selectedURL = store.selectedURL {
                VStack(spacing: 0) {
                    NoteFormatBar(
                        bridge: store.bridge,
                        dateText: editedDate,
                        showsRestore: store.selectedIsDeleted,
                        plain: store.loadedIsCSV || store.loadedIsPEM,
                        formatLabel: store.loadedIsPEM ? "PEM" : (store.loadedIsCSV ? "CSV" : nil),
                        onRestore: store.restoreSelection
                    )
                    if store.loadedIsCSV {
                        CSVNoteGrid(text: store.text) { updated in
                            store.textChanged(updated)
                        }
                    } else {
                        RichTextEditor(text: store.text, bridge: store.bridge) { updated in
                            store.textChanged(updated)
                        }
                    }
                }
                .id(selectedURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .textBackgroundColor))
            } else if store.showingDeleted {
                ContentUnavailableView(
                    "Trash",
                    systemImage: "trash",
                    description: Text(store.viewingLocked ? "Choose a note to restore it, or go back to Locked Notes." : "Choose a note to restore it, or go back to All Notes.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "No note open",
                    systemImage: "note.text",
                    description: Text("Create a note, or open a text or RTF file. Notes stay on this Mac when IDXR is updated.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onDisappear { store.flushSave() }
    }

    private var editedDate: String {
        let source = store.lockedDeleted.contains { $0.url == store.selectedURL } ? store.lockedDeleted : (store.selectedIsDeleted ? store.deleted : (store.locked.contains { $0.url == store.selectedURL } ? store.locked : store.notes))
        let date = source.first { $0.url == store.selectedURL }?.modified ?? Date()
        return date.idxrStamp
    }
}

struct NoteFormatBar: View {
    @ObservedObject var bridge: EditorBridge
    var dateText: String
    var showsRestore = false
    var plain = false
    /// Shown next to the date for imported formats (CSV, PEM).
    var formatLabel: String? = nil
    var onRestore: () -> Void = {}
    var onDone: (() -> Void)? = nil
    @State private var openTray: ColorTray?

    private enum ColorTray: Hashable {
        case highlight
        case text
    }

    var body: some View {
        HStack(spacing: 10) {
            if !plain {
                HStack(spacing: 2) {
                    formatButton("Bold", systemImage: "bold", shortcut: "b") { bridge.bold() }
                    formatButton("Italic", systemImage: "italic", shortcut: "i") { bridge.italic() }
                    formatButton("Underline", systemImage: "underline", shortcut: "u") { bridge.underline() }
                    fontSizeMenu
                    Divider().frame(height: 16).padding(.horizontal, 4)
                    alignmentControl
                    Divider().frame(height: 16).padding(.horizontal, 4)
                    highlightControl
                    textColorControl
                }
                .padding(3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

                if let onDone {
                    Button(action: onDone) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Done")
                    .accessibilityLabel("Done")
                }
            } else if let formatLabel {
                Text(formatLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .accessibilityLabel("\(formatLabel) file")
            }

            Spacer(minLength: 8)

            Text(dateText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if showsRestore {
                Button(action: onRestore) {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .help("Put this note back in Notes")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var fontSizeMenu: some View {
        Menu {
            ForEach([12, 14, 18, 24, 32], id: \.self) { size in
                Button("\(size)") { bridge.fontSize(CGFloat(size)) }
            }
        } label: {
            Text("Aa")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .frame(height: 22)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Font Size")
        .accessibilityLabel("Font Size")
    }

    private var alignmentControl: some View {
        HStack(spacing: 2) {
            alignmentButton("Align Left", systemImage: "text.alignleft", value: .left)
            alignmentButton("Align Center", systemImage: "text.aligncenter", value: .center)
            alignmentButton("Align Right", systemImage: "text.alignright", value: .right)
        }
    }

    private func alignmentButton(_ title: String, systemImage: String, value: NSTextAlignment) -> some View {
        let selected = bridge.alignment == value
        return Button {
            bridge.align(value)
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .frame(width: 24, height: 22)
                .foregroundStyle(.primary)
                .background(selected ? Color.primary.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
        .frame(width: 28, height: 24)
    }

    private var highlightControl: some View {
        HStack(spacing: 0) {
            Button {
                toggleTray(.highlight)
            } label: {
                highlightMark
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: 26, height: 22)
            .help("Highlight")
            .accessibilityLabel("Highlight")

            slidingDots(NoteHighlight.swatches, open: openTray == .highlight, isSelected: { swatch in
                swatch.isNone
                    ? bridge.highlightColor == nil
                    : NoteHighlight.same(bridge.highlightColor, swatch.color)
            }) { swatch in
                bridge.highlight(swatch.color)
                foldTray()
            }
        }
    }

    private var textColorControl: some View {
        HStack(spacing: 0) {
            Button {
                toggleTray(.text)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(bridge.inkColor.map { Color(nsColor: $0) } ?? Color.primary)
                    .shadow(color: pencilEdge, radius: 0.6)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.borderless)
            .help("Text Color")
            .accessibilityLabel("Text Color")

            slidingDots(NoteInk.swatches, open: openTray == .text, isSelected: { swatch in
                swatch.color == nil
                    ? bridge.inkColor == nil
                    : NoteHighlight.same(bridge.inkColor, swatch.color)
            }) { swatch in
                bridge.textColor(swatch.color)
                foldTray()
            }
        }
    }

    private func slidingDots(
        _ swatches: [NoteHighlight.Swatch],
        open: Bool,
        isSelected: @escaping (NoteHighlight.Swatch) -> Bool,
        choose: @escaping (NoteHighlight.Swatch) -> Void
    ) -> some View {
        let chip: CGFloat = 22
        let gap: CGFloat = 2
        let width = CGFloat(swatches.count) * chip + CGFloat(max(swatches.count - 1, 0)) * gap + 10
        return HStack(spacing: gap) {
            ForEach(swatches) { swatch in
                Button {
                    choose(swatch)
                } label: {
                    ZStack {
                        if isSelected(swatch) {
                            Circle()
                                .strokeBorder(Color.primary, lineWidth: 1.5)
                                .frame(width: 18, height: 18)
                        }
                        if swatch.isNone {
                            noneHighlightMark(diameter: 13)
                        } else if swatch.color == nil {
                            defaultInkMark(diameter: 13)
                        } else {
                            Circle()
                                .fill(Color(nsColor: swatch.color ?? .textColor))
                                .frame(width: 11, height: 11)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 0.5))
                        }
                    }
                    .frame(width: chip, height: chip)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(swatch.name)
                .accessibilityLabel(swatch.name)
            }
        }
        .padding(.leading, 8)
        .fixedSize()
        .frame(width: open ? width : 0, height: 22, alignment: .leading)
        .clipped()
        .allowsHitTesting(open)
        .zIndex(open ? 1 : 0)
    }

    private var pencilEdge: Color {
        guard let color = bridge.inkColor?.usingColorSpace(.sRGB) else { return .clear }
        let luminance = color.redComponent * 0.3 + color.greenComponent * 0.6 + color.blueComponent * 0.1
        return luminance > 0.75 ? Color.black.opacity(0.55) : .clear
    }

    private var highlightMark: some View {
        Group {
            if let color = bridge.highlightColor {
                Circle()
                    .fill(Color(nsColor: color))
                    .overlay(Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 0.6))
                    .frame(width: 13, height: 13)
            } else {
                noneHighlightMark(diameter: 13)
            }
        }
    }

    private func defaultInkMark(diameter: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(Color.white)
            Rectangle()
                .fill(Color.black)
                .frame(width: diameter / 2, height: diameter)
                .frame(width: diameter, height: diameter, alignment: .leading)
            Circle()
                .strokeBorder(Color.primary.opacity(0.45), lineWidth: 0.6)
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .accessibilityLabel("Default")
    }

    private func noneHighlightMark(diameter: CGFloat) -> some View {
        ZStack {
            Circle()
                .strokeBorder(Color.secondary, lineWidth: max(1, diameter * 0.1))
            Rectangle()
                .fill(Color.secondary)
                .frame(width: max(1, diameter * 0.09), height: diameter * 0.92)
                .rotationEffect(.degrees(-40))
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .accessibilityLabel("No Highlight")
    }

    private func toggleTray(_ tray: ColorTray) {
        withAnimation(.easeInOut(duration: 0.22)) {
            openTray = openTray == tray ? nil : tray
        }
    }

    private func foldTray() {
        withAnimation(.easeInOut(duration: 0.22)) {
            openTray = nil
        }
    }

    private func formatButton(_ title: String, systemImage: String, shortcut: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(width: 24, height: 22)
        }
        .keyboardShortcut(shortcut, modifiers: .command)
        .help(title)
        .accessibilityLabel(title)
        .buttonStyle(.borderless)
        .frame(width: 28, height: 24)
    }
}

struct NoteWindow: View {
    let url: URL
    @StateObject private var model: DetachedNote
    @ObservedObject private var notes = NotesStore.shared

    init(url: URL) {
        self.url = url
        _model = StateObject(wrappedValue: DetachedNote(url: url))
    }

    var body: some View {
        Group {
            if notes.noteIsSealed(url), notes.revealedURL != url {
                LockedNotePrompt(store: notes, url: url)
            } else {
                VStack(spacing: 0) {
                    NoteFormatBar(
                        bridge: model.bridge,
                        dateText: model.dateText,
                        plain: model.isCSV || model.isPEM,
                        formatLabel: model.isPEM ? "PEM" : (model.isCSV ? "CSV" : nil)
                    )
                    if model.isCSV {
                        CSVNoteGrid(text: model.text) { updated in
                            model.textChanged(updated)
                        }
                    } else {
                        RichTextEditor(text: model.text, bridge: model.bridge) { updated in
                            model.textChanged(updated)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(model.title)
        .onChange(of: notes.revealedURL) { _, revealed in
            if revealed == url { model.loadRevealed() }
        }
        .onChange(of: notes.titleRevision) { _, _ in
            model.adoptStoredTitle()
        }
        .onDisappear { model.flush() }
    }
}

@MainActor
private final class DetachedNote: ObservableObject {
    let url: URL
    let bridge = EditorBridge()
    @Published var text: NSAttributedString
    @Published var title: String
    @Published var dateText: String
    @Published var isCSV: Bool
    @Published var isPEM: Bool
    private var saveTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
        if NotesStore.shared.noteIsSealed(url), NotesStore.shared.revealedURL != url {
            text = NSAttributedString(string: "")
            title = "Locked Note"
            isCSV = false
            isPEM = false
        } else {
            let loaded = NotesStore.shared.contents(of: url)
            text = loaded
            title = NotesStore.shared.displayTitle(for: url, text: loaded)
            isCSV = NotesStore.shared.noteIsCSV(url)
            isPEM = NotesStore.shared.noteIsPEM(url)
        }
        let match = NotesStore.shared.notes.first { $0.url == url } ?? NotesStore.shared.locked.first { $0.url == url }
        dateText = (match?.modified ?? Date()).idxrStamp
    }

    func adoptStoredTitle() {
        if let custom = NotesStore.shared.customTitle(of: url) {
            title = custom
        }
    }

    func loadRevealed() {
        let loaded = NotesStore.shared.contents(of: url)
        text = loaded
        title = NotesStore.shared.displayTitle(for: url, text: loaded)
        isCSV = NotesStore.shared.noteIsCSV(url)
        isPEM = NotesStore.shared.noteIsPEM(url)
    }

    func textChanged(_ value: NSAttributedString) {
        text = value
        if NotesStore.shared.customTitle(of: url) == nil {
            title = noteHeading(value)
        }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        if NotesStore.shared.noteIsSealed(url), NotesStore.shared.revealedURL != url { return }
        NotesStore.shared.saveDetached(text, url: url)
        dateText = Date().idxrStamp
    }
}

struct CSVNoteGrid: View {
    var text: NSAttributedString
    var editable = true
    var detailFocus = 0
    var onBeginEditing: (() -> Void)? = nil
    var onTextChange: (NSAttributedString) -> Void
    @State private var rows: [[String]] = []
    @State private var appliedFocus = 0
    @FocusState private var firstCellFocused: Bool

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(0..<columnCount, id: \.self) { column in
                            cell(row: row, column: column)
                        }
                    }
                    .overlay(alignment: .top) {
                        if row == 0 {
                            Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
                        }
                    }
                }
            }
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
            }
            .padding(16)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear { adopt(text.string) }
        .onChange(of: text.string) { _, newValue in
            if newValue != NoteCSV.text(from: rows) {
                adopt(newValue)
            }
        }
        .onChange(of: detailFocus) { _, token in
            focusFirstCell(token)
        }
        .onChange(of: editable) { _, _ in
            focusFirstCell(detailFocus)
        }
    }

    @ViewBuilder
    private func cell(row: Int, column: Int) -> some View {
        let field = TextField("", text: binding(row: row, column: column))
            .textFieldStyle(.plain)
            .disabled(!editable)
            .font(row == 0 ? .system(size: 13, weight: .semibold) : .system(size: 13, design: .monospaced))
            .lineLimit(1)
            .frame(width: columnWidth(column), alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(row == 0 ? Color.primary.opacity(0.06) : Color.clear)
            .overlay(alignment: .trailing) {
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1)
            }
        if row == 0, column == 0 {
            field.focused($firstCellFocused)
        } else {
            field
        }
    }

    private func focusFirstCell(_ token: Int) {
        guard token > 0, editable, token != appliedFocus else { return }
        appliedFocus = token
        DispatchQueue.main.async { firstCellFocused = true }
    }

    private var columnCount: Int {
        max(rows.map(\.count).max() ?? 1, 1)
    }

    private func columnWidth(_ column: Int) -> CGFloat {
        let longest = rows.map { column < $0.count ? $0[column].count : 0 }.max() ?? 0
        return max(CGFloat(longest) * 7.4 + 28, 120)
    }

    private func binding(row: Int, column: Int) -> Binding<String> {
        Binding(
            get: {
                guard row < rows.count, column < rows[row].count else { return "" }
                return rows[row][column]
            },
            set: { newValue in
                guard row < rows.count else { return }
                onBeginEditing?()
                while rows[row].count <= column {
                    rows[row].append("")
                }
                rows[row][column] = newValue
                let value = NSAttributedString(string: NoteCSV.text(from: rows), attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .regular),
                ])
                onTextChange(value)
            }
        )
    }

    private func adopt(_ source: String) {
        let parsed = NoteCSV.rows(in: source)
        rows = parsed.isEmpty ? [[""]] : parsed
    }
}

struct RichTextEditor: NSViewRepresentable {
    var text: NSAttributedString
    var bridge: EditorBridge
    var editable = true
    var onBeginEditing: (() -> Void)? = nil
    var onTextChange: (NSAttributedString) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.borderType = .noBorder

        let textView = scroll.documentView as! NSTextView
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = editable
        textView.isSelectable = true
        textView.usesFontPanel = true
        textView.usesRuler = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = true
        textView.isAutomaticDashSubstitutionEnabled = true
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .textColor
        textView.insertionPointColor = .textColor
        textView.baseWritingDirection = .natural
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .natural
        paragraph.baseWritingDirection = .natural
        textView.defaultParagraphStyle = paragraph
        textView.usesAdaptiveColorMappingForDarkAppearance = false
        textView.backgroundColor = .textBackgroundColor
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = context.coordinator
        context.coordinator.applying = true
        textView.textStorage?.setAttributedString(text)
        if text.length == 0 {
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.textColor,
                .paragraphStyle: paragraph,
            ]
        }
        bridge.applyScriptDirection(in: textView, wholeDocument: true)
        context.coordinator.applying = false
        bridge.textView = textView
        bridge.noteSelection(textView.selectedRange(), textViewIsEditing: false)
        return scroll
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = editable
            bridge.textView = textView
            let editing = textView.window?.firstResponder === textView
            let sameWriting = textView.string == text.string
            if !editing, !sameWriting {
                context.coordinator.applying = true
                textView.textStorage?.setAttributedString(text)
                bridge.applyScriptDirection(in: textView, wholeDocument: true)
                context.coordinator.applying = false
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 640, height: proposal.height ?? 480)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichTextEditor
        var applying = false
        private var keyboardObserver: NSObjectProtocol?

        init(parent: RichTextEditor) {
            self.parent = parent
            super.init()
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.parent.bridge.adoptKeyboardDirection()
                }
            }
        }

        deinit {
            if let keyboardObserver {
                NotificationCenter.default.removeObserver(keyboardObserver)
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.onBeginEditing?()
        }

        func textDidChange(_ notification: Notification) {
            guard !applying, let textView = notification.object as? NSTextView, let storage = textView.textStorage else { return }
            applying = true
            parent.bridge.applyScriptDirection(in: textView, wholeDocument: false)
            applying = false
            parent.bridge.noteSelection(textView.selectedRange(), textViewIsEditing: true)
            parent.onTextChange(NSAttributedString(attributedString: storage))
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let editing = textView.window?.firstResponder === textView
            parent.bridge.noteSelection(textView.selectedRange(), textViewIsEditing: editing)
        }
    }
}
