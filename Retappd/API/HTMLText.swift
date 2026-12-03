import Foundation
import libxml2

/// Turns the bits of HTML that Untappd puts in otherwise plain text (badge descriptions carry
/// things like `<a href="https://www.instagram.com/untappd/">@untappd</a>`) into an
/// `AttributedString` that `Text` can show, with tappable links.
///
/// The markup is parsed with libxml2's HTML parser, which ships with iOS and copes with the
/// usual tag soup (unclosed tags, bare `&`, stray `<`), then walked: `<a href>` becomes a link
/// (http, https and mailto only), `<b>`/`<strong>` and `<i>`/`<em>` keep their emphasis,
/// `<br>` and block elements become line breaks, entities are decoded by the parser, and every
/// other element is dropped while its text is kept (`<script>`, `<style>` and the like are
/// dropped with their text). `NSAttributedString`'s HTML importer would do more, but it spins
/// up WebKit on the main thread and brings the page's fonts and colours with it.
enum HTMLText {
    /// Whether `text` has anything that needs parsing; plain text is shown as it is.
    static func containsMarkup(_ text: String) -> Bool {
        text.contains("<") || text.contains("&")
    }

    static func attributed(_ text: String) -> AttributedString {
        guard containsMarkup(text) else {
            return AttributedString(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        // Untappd's text is plain text with HTML mixed in, so its own line breaks count. HTML
        // would fold them into spaces; make them `<br>`s first.
        // libxml2 also takes a `<` that can't start a tag ("3 < 4") as the start of one and drops
        // the rest of the text; HTML5 says it's text, so escape it.
        let html = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "<(?![A-Za-z/!?])", with: "&lt;", options: .regularExpression)
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue
        let doc = html.withCString { htmlReadMemory($0, Int32(html.utf8.count), nil, "UTF-8", Int32(options)) }
        guard let doc else { return AttributedString(text) }
        defer { xmlFreeDoc(doc) }
        var builder = Builder()
        builder.walk(xmlDocGetRootElement(doc))
        return builder.finished()
    }

    /// The text without any markup, e.g. for accessibility labels or sharing.
    static func plain(_ text: String) -> String {
        String(attributed(text).characters)
    }

    private static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    static func linkURL(_ href: String) -> URL? {
        let s = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(),
              allowedSchemes.contains(scheme) else { return nil }
        return url
    }

    // MARK: Walking the tree

    /// Elements that start and end on a line of their own.
    private static let blockElements: Set<String> = [
        "p", "div", "li", "ul", "ol", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "table",
    ]
    /// Elements whose text isn't content.
    private static let skippedElements: Set<String> = ["head", "script", "style", "title", "template"]

    private struct Builder {
        var result = AttributedString()
        var link: URL?
        var bold = 0
        var italic = 0

        mutating func walk(_ first: xmlNodePtr?) {
            var node = first
            while let n = node {
                switch n.pointee.type {
                case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                    if let content = n.pointee.content { append(String(cString: content)) }
                case XML_ELEMENT_NODE:
                    element(n)
                default:
                    break // comments, processing instructions and so on
                }
                node = n.pointee.next
            }
        }

        mutating func element(_ node: xmlNodePtr) {
            let name = String(cString: node.pointee.name).lowercased()
            if HTMLText.skippedElements.contains(name) { return }
            if name == "br" {
                trimTrailingSpaces()
                result += AttributedString("\n")
                return
            }
            let saved = (link, bold, italic)
            let isBlock = HTMLText.blockElements.contains(name)
            if isBlock { breakLine(blank: name == "p") }
            switch name {
            case "a": link = attribute("href", of: node).flatMap(HTMLText.linkURL)
            case "b", "strong": bold += 1
            case "i", "em": italic += 1
            default: break
            }
            walk(node.pointee.children)
            if isBlock { breakLine(blank: name == "p") }
            (link, bold, italic) = saved
        }

        func attribute(_ name: String, of node: xmlNodePtr) -> String? {
            let value = name.withCString {
                $0.withMemoryRebound(to: xmlChar.self, capacity: name.utf8.count + 1) { xmlGetProp(node, $0) }
            }
            guard let value else { return nil }
            defer { xmlFree(value) }
            return String(cString: value)
        }

        /// Appends a text node, folding runs of HTML whitespace into one space (and dropping
        /// it at the start of a line). Non-breaking spaces are kept.
        mutating func append(_ text: String) {
            var out = ""
            var lastWasSpace = result.characters.last.map { $0 == " " || $0 == "\n" } ?? true
            for c in text {
                if c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" {
                    if !lastWasSpace { out.append(" ") }
                    lastWasSpace = true
                } else {
                    out.append(c)
                    lastWasSpace = false
                }
            }
            guard !out.isEmpty else { return }
            var piece = AttributedString(out)
            if let link { piece.link = link }
            var intent: InlinePresentationIntent = []
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if italic > 0 { intent.insert(.emphasized) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            result += piece
        }

        mutating func trimTrailingSpaces() {
            while result.characters.last == " " {
                let i = result.characters.index(before: result.endIndex)
                result.removeSubrange(i..<result.endIndex)
            }
        }

        /// Ends the current line (with a blank line after it for a paragraph), unless the text
        /// so far already ends that way or is empty.
        mutating func breakLine(blank: Bool) {
            trimTrailingSpaces()
            guard !result.characters.isEmpty else { return }
            let trailing = result.characters.reversed().prefix { $0 == "\n" }.count
            let wanted = blank ? 2 : 1
            if trailing < wanted {
                result += AttributedString(String(repeating: "\n", count: wanted - trailing))
            }
        }

        func finished() -> AttributedString {
            let chars = result.characters
            guard let first = chars.firstIndex(where: { !$0.isWhitespace }),
                  let last = chars.lastIndex(where: { !$0.isWhitespace }) else { return AttributedString() }
            return AttributedString(result[first...last])
        }
    }
}
