import XCTest
import SwiftUI
@testable import Retappd

final class HTMLTextTests: XCTestCase {
    private func links(_ s: AttributedString) -> [(String, URL)] {
        s.runs.compactMap { run in
            run.link.map { (String(s[run.range].characters), $0) }
        }
    }

    func testBarFlyDescriptionLinksToInstagram() {
        let html = #"Follow <a href="https://www.instagram.com/untappd/">@untappd</a> on Instagram & check in at a bar."#
        let s = HTMLText.attributed(html)
        XCTAssertEqual(String(s.characters), "Follow @untappd on Instagram & check in at a bar.")
        XCTAssertEqual(links(s).map(\.0), ["@untappd"])
        XCTAssertEqual(links(s).first?.1, URL(string: "https://www.instagram.com/untappd/"))
    }

    func testPlainTextIsUnchanged() {
        let text = "Drink 5 different beers with an ABV of 3 < 4 and you're set."
        XCTAssertEqual(HTMLText.plain(text), text)
        XCTAssertTrue(links(HTMLText.attributed(text)).isEmpty)
    }

    func testEmptyAndBlankTextAreEmpty() {
        XCTAssertEqual(HTMLText.plain(""), "")
        XCTAssertEqual(HTMLText.plain("  \n "), "")
    }

    func testEntitiesAreDecoded() {
        XCTAssertEqual(HTMLText.plain("Fish &amp; Chips &#39;n&#x27; &quot;more&quot; &hellip;"),
                       "Fish & Chips 'n' \"more\" …")
        // Unknown entities and bare ampersands are left alone.
        XCTAssertEqual(HTMLText.plain("R&D &bogus; A & B"), "R&D &bogus; A & B")
    }

    func testUnsafeAndUnknownLinksBecomePlainText() {
        let s = HTMLText.attributed(#"<a href="javascript:alert(1)">bad</a> <a>none</a> <a href='mailto:a@b.c'>mail</a>"#)
        XCTAssertEqual(String(s.characters), "bad none mail")
        XCTAssertEqual(links(s).map(\.0), ["mail"])
    }

    func testHrefWithEntitiesAndSingleQuotesAndOtherAttributes() {
        let s = HTMLText.attributed(#"<A target="_blank" HREF='https://x.com/?a=1&amp;b=2' rel=nofollow>x</A>"#)
        XCTAssertEqual(links(s).first?.1, URL(string: "https://x.com/?a=1&b=2"))
    }

    func testOtherTagsAreStrippedAndBreaksKept() {
        let s = HTMLText.plain("<p>One <span class=\"x\">two</span></p><p>Three<br/>four<br>five</p>")
        XCTAssertEqual(s, "One two\n\nThree\nfour\nfive")
    }

    func testEmphasis() {
        let s = HTMLText.attributed("a <b>bold</b> <em>it</em>")
        let intents = s.runs.map { (String(s[$0.range].characters), $0.inlinePresentationIntent) }
        XCTAssertEqual(intents.first { $0.0 == "bold" }?.1, .stronglyEmphasized)
        XCTAssertEqual(intents.first { $0.0 == "it" }?.1, .emphasized)
    }

    func testBrokenMarkupDoesNotLoseTheText() {
        XCTAssertTrue(HTMLText.plain("Go <a href=\"https://x").hasPrefix("Go"))
        let s = HTMLText.attributed(#"<b>Unclosed <a href="https://untappd.com">link"#)
        XCTAssertEqual(String(s.characters), "Unclosed link")
        XCTAssertEqual(links(s).map(\.0), ["link"])
    }

    func testLineBreaksInPlainTextAreKept() {
        XCTAssertEqual(HTMLText.plain("One\nTwo <i>three</i>\r\nFour"), "One\nTwo three\nFour")
    }

    func testScriptAndCommentsAreDropped() {
        XCTAssertEqual(HTMLText.plain("Hi<script>alert(1)</script><!-- note --> there"), "Hi there")
    }

    func testRichTextUnderlinesLinks() {
        let s = TaproomRichText.styled(#"See <a href="https://untappd.com">Untappd</a>"#)
        let linked = s.runs.filter { $0.link != nil }
        XCTAssertEqual(linked.count, 1)
        let key = AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self
        XCTAssertNotNil(linked.first?.attributes[key])
        XCTAssertNil(s.runs.first { $0.link == nil }?.attributes[key])
    }
}
