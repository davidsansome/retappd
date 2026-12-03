import Foundation

/// Turns the bits of HTML that Untappd puts in otherwise plain text (badge descriptions carry
/// things like `<a href="https://www.instagram.com/untappd/">@untappd</a>`) into an
/// `AttributedString` that `Text` can show, with tappable links.
///
/// It's deliberately small and never fails: `<a href>` becomes a link (http, https and mailto
/// only), `<b>`/`<strong>` and `<i>`/`<em>` keep their emphasis, `<br>` and paragraph tags
/// become line breaks, common entities are decoded, and every other tag is dropped while its
/// text is kept. `NSAttributedString`'s HTML importer would do more, but it spins up WebKit on
/// the main thread and brings the page's fonts and colours with it.
enum HTMLText {
    /// Whether `text` looks like it has any markup or entities worth parsing.
    static func containsMarkup(_ text: String) -> Bool {
        text.contains("<") || text.contains("&")
    }

    static func attributed(_ html: String) -> AttributedString {
        var parser = Parser(html)
        return parser.run()
    }

    /// The text without any markup, e.g. for accessibility labels or sharing.
    static func plain(_ html: String) -> String {
        String(attributed(html).characters)
    }

    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    static func linkURL(_ href: String) -> URL? {
        let s = decodeEntities(href).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else { return nil }
        return url
    }

    // MARK: Entities

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "copy": "©", "reg": "®", "trade": "™", "deg": "°",
    ]

    /// Decodes `&amp;`, `&#39;`, `&#x27;` and the other common entities; leaves anything it
    /// doesn't recognise (including a bare `&`) as it is.
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = s[s.index(after: i)..<semi]
                if let decoded = entity(String(name)) {
                    out += decoded
                    i = s.index(after: semi)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    private static func entity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value: UInt32?
            if digits.first == "x" || digits.first == "X" {
                value = UInt32(digits.dropFirst(), radix: 16)
            } else {
                value = UInt32(digits)
            }
            return value.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
        }
        return namedEntities[name.lowercased()]
    }

    // MARK: Parser

    private struct Parser {
        let html: String
        var i: String.Index
        var result = AttributedString()
        /// Text since the last tag, flushed with the current styling when a tag changes it.
        var pending = ""
        var link: URL?
        var bold = 0
        var italic = 0

        init(_ html: String) {
            self.html = html
            i = html.startIndex
        }

        mutating func run() -> AttributedString {
            while i < html.endIndex {
                if html[i] == "<", let tag = readTag() {
                    handle(tag)
                } else {
                    pending.append(html[i])
                    i = html.index(after: i)
                }
            }
            flush()
            return trimmed(result)
        }

        /// Reads a `<…>` starting at `i`, or returns nil (leaving `i` alone) when the `<` isn't
        /// the start of a tag, as in "a < b".
        mutating func readTag() -> Tag? {
            let start = html.index(after: i)
            guard start < html.endIndex else { return nil }
            let first = html[start]
            guard first.isLetter || first == "/" || first == "!" else { return nil }
            // Skip to the closing ">", ignoring any inside quoted attribute values.
            var j = start
            var quote: Character?
            while j < html.endIndex {
                let c = html[j]
                if let q = quote {
                    if c == q { quote = nil }
                } else if c == "\"" || c == "'" {
                    quote = c
                } else if c == ">" {
                    break
                }
                j = html.index(after: j)
            }
            guard j < html.endIndex else { return nil }
            let body = html[start..<j]
            i = html.index(after: j)
            return Tag(body)
        }

        mutating func handle(_ tag: Tag) {
            switch tag.name {
            case "a":
                flush()
                link = tag.closing ? nil : tag.attributes["href"].flatMap(HTMLText.linkURL)
            case "b", "strong":
                flush()
                bold = max(0, bold + (tag.closing ? -1 : 1))
            case "i", "em":
                flush()
                italic = max(0, italic + (tag.closing ? -1 : 1))
            case "br":
                pending += "\n"
            case "p", "div", "li", "ul", "ol":
                // Block elements start on a new line; a paragraph gets a blank line before it.
                flush()
                breakLine(blank: tag.name == "p")
            default:
                // Unknown, scripts, comments and so on: drop the tag, keep the text.
                break
            }
        }

        /// Ends the current line, unless the text so far already ends with one (or is empty).
        mutating func breakLine(blank: Bool) {
            let chars = result.characters
            guard !chars.isEmpty else { return }
            let trailing = chars.reversed().prefix { $0 == "\n" }.count
            let wanted = blank ? 2 : 1
            if trailing < wanted {
                result += AttributedString(String(repeating: "\n", count: wanted - trailing))
            }
        }

        mutating func flush() {
            guard !pending.isEmpty else { return }
            var piece = AttributedString(HTMLText.decodeEntities(collapsingWhitespace(pending)))
            pending = ""
            if let link { piece.link = link }
            var intent: InlinePresentationIntent = []
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if italic > 0 { intent.insert(.emphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            result += piece
        }

        /// HTML-style whitespace: runs of spaces, tabs and source newlines become one space, but
        /// newlines from `<br>` (already in `pending` as "\n") are kept. Untappd's descriptions
        /// are plain text that sometimes contains HTML, so a real newline is kept too.
        func collapsingWhitespace(_ s: String) -> String {
            var out = ""
            var lastWasSpace = false
            for c in s {
                if c == "\n" {
                    while out.last == " " { out.removeLast() }
                    out.append(c)
                    lastWasSpace = true
                } else if c == " " || c == "\t" || c == "\r" {
                    if !lastWasSpace { out.append(" ") }
                    lastWasSpace = true
                } else {
                    out.append(c)
                    lastWasSpace = false
                }
            }
            return out
        }

        func trimmed(_ s: AttributedString) -> AttributedString {
            let chars = s.characters
            guard let first = chars.firstIndex(where: { !$0.isWhitespace }),
                  let last = chars.lastIndex(where: { !$0.isWhitespace }) else { return AttributedString() }
            return AttributedString(s[first...last])
        }
    }

    private struct Tag {
        var name: String
        var closing: Bool
        var attributes: [String: String]

        init(_ body: Substring) {
            var s = body
            closing = s.hasPrefix("/")
            if closing { s = s.dropFirst() }
            let nameEnd = s.firstIndex { $0.isWhitespace || $0 == "/" } ?? s.endIndex
            name = s[..<nameEnd].lowercased()
            attributes = Tag.parseAttributes(s[nameEnd...])
        }

        /// `key="value"`, `key='value'` and `key=value`; keys are lowercased.
        static func parseAttributes(_ s: Substring) -> [String: String] {
            var attrs: [String: String] = [:]
            var i = s.startIndex
            func skipSpace() { while i < s.endIndex, s[i].isWhitespace || s[i] == "/" { i = s.index(after: i) } }
            while true {
                skipSpace()
                guard i < s.endIndex else { break }
                let keyStart = i
                while i < s.endIndex, !s[i].isWhitespace, s[i] != "=", s[i] != "/" { i = s.index(after: i) }
                let key = s[keyStart..<i].lowercased()
                while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
                guard i < s.endIndex, s[i] == "=" else {
                    if !key.isEmpty { attrs[key] = "" }
                    if i == keyStart { i = s.index(after: i) }
                    continue
                }
                i = s.index(after: i)
                while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
                var value = ""
                if i < s.endIndex, s[i] == "\"" || s[i] == "'" {
                    let q = s[i]
                    i = s.index(after: i)
                    let vStart = i
                    while i < s.endIndex, s[i] != q { i = s.index(after: i) }
                    value = String(s[vStart..<i])
                    if i < s.endIndex { i = s.index(after: i) }
                } else {
                    let vStart = i
                    while i < s.endIndex, !s[i].isWhitespace { i = s.index(after: i) }
                    value = String(s[vStart..<i])
                }
                if !key.isEmpty { attrs[key] = value }
            }
            return attrs
        }
    }
}
