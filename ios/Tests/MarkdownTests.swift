// The blocks a message's Markdown makes, and the pictures in it.

import XCTest
@testable import T3Voice

final class MarkdownTests: XCTestCase {
    private func text(_ block: Markdown.Block?) -> String? {
        switch block {
        case let .paragraph(text), let .heading(_, text): String(text.characters)
        default: nil
        }
    }

    func testAMessageBecomesItsBlocksInOrder() {
        let blocks = Markdown("""
        ## Fait

        Le **menu** marche.

        ```swift
        let a = 1

        print(a)
        ```

        ---
        """).blocks

        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(text(blocks[0]), "Fait")
        XCTAssertEqual(text(blocks[1]), "Le menu marche.")
        XCTAssertEqual(blocks[2], .code(language: "swift", "let a = 1\n\nprint(a)"))
        XCTAssertEqual(blocks[3], .rule)
    }

    func testListsKeepTheirMarksAndWhatIsInsideThem() {
        let blocks = Markdown("""
        3. trois
        4. quatre
           - dedans
        - [x] fait
        - [ ] à faire
        """).blocks

        guard case let .list(numbers) = blocks.first, case let .list(boxes) = blocks.last else {
            return XCTFail("two lists expected, got \(blocks)")
        }
        XCTAssertEqual(numbers.map(\.marker), [.number(3), .number(4)])
        guard case let .list(inner) = numbers[1].blocks.last else { return XCTFail("a list inside the second item") }
        XCTAssertEqual(text(inner[0].blocks[0]), "dedans")
        XCTAssertEqual(boxes.map(\.marker), [.box(checked: true), .box(checked: false)])
        XCTAssertEqual(text(boxes[1].blocks[0]), "à faire")
    }

    func testATableKeepsItsEmptyCellsInTheirColumn() {
        let blocks = Markdown("""
        | Page | Avant | Après |
        |:--|:-:|--:|
        | Accueil | | 1,2 s |
        """).blocks

        guard case let .table(table) = blocks.first else { return XCTFail("a table expected") }
        XCTAssertEqual(table.alignments, [.leading, .center, .trailing])
        XCTAssertEqual(table.header.map { String($0.characters) }, ["Page", "Avant", "Après"])
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } }, [["Accueil", "", "1,2 s"]])
    }

    func testPicturesLeaveTheirParagraphAndKeepTheirPath() {
        let markdown = Markdown("""
        Avant ![Accueil](/Users/me/shots/home_1.png) après.

        - ![Écran](</tmp/Mon écran.png>)
        - ![Web](https://example.com/a%20b.png?x=1)
        """)

        XCTAssertEqual(text(markdown.blocks[0]), "Avant")
        XCTAssertEqual(markdown.blocks[1], .image(.init(source: "/Users/me/shots/home_1.png", alt: "Accueil")))
        XCTAssertEqual(text(markdown.blocks[2]), "après.")
        XCTAssertEqual(
            markdown.pictures.map(\.source),
            ["/Users/me/shots/home_1.png", "/tmp/Mon écran.png", "https://example.com/a%20b.png?x=1"]
        )
    }

    func testOnlyLinksToTheWebOpenSomething() {
        guard case let .paragraph(text) = Markdown("[http.ts:42](/repo/http.ts:42) et [doc](https://example.com)").blocks[0]
        else { return XCTFail("a paragraph expected") }

        XCTAssertEqual(text.runs.compactMap(\.link), [URL(string: "https://example.com")!])
        XCTAssertEqual(String(text.characters), "http.ts:42 et doc")
    }

    func testACodeBlockStillBeingWrittenIsCodeAlready() {
        XCTAssertEqual(Markdown("```js\nconst a = 1").blocks, [.code(language: "js", "const a = 1")])
    }
}
