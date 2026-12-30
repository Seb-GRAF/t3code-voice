import Foundation

/// A message's Markdown as blocks to draw. Foundation reads it, with GitHub's tables: this
/// only turns the flat runs it gives back into a tree.
struct Markdown: Decodable, Equatable {
    indirect enum Block: Equatable {
        case heading(level: Int, AttributedString)
        case paragraph(AttributedString)
        case list([Item])
        case code(language: String?, String)
        case quote([Block])
        case table(Table)
        case image(Image)
        case rule
    }

    struct Item: Equatable {
        enum Marker: Equatable {
            case bullet
            case number(Int)
            case box(checked: Bool)
        }

        let marker: Marker
        let blocks: [Block]
    }

    struct Table: Equatable {
        enum Alignment: Equatable { case leading, center, trailing }

        let alignments: [Alignment]
        let header: [AttributedString]
        let rows: [[AttributedString]]
    }

    struct Image: Equatable {
        /// As the companion wants it: a web address, or the path of a file on the Mac.
        let source: String
        let alt: String
    }

    /// The text as it was written.
    let source: String
    let blocks: [Block]

    init(from decoder: Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    init(_ text: String) {
        source = text
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        // With this policy, any text gives an answer.
        let parsed = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        blocks = Self.blocks(Self.leaves(parsed)[...], depth: 0)
    }

    var pictures: [Image] { Self.pictures(of: blocks) }

    var firstParagraph: AttributedString? {
        for case let .paragraph(text) in blocks { return text }
        return nil
    }

    private static func pictures(of blocks: [Block]) -> [Image] {
        blocks.flatMap { block -> [Image] in
            switch block {
            case let .image(image): [image]
            case let .list(items): items.flatMap { pictures(of: $0.blocks) }
            case let .quote(blocks): pictures(of: blocks)
            default: []
            }
        }
    }

    // MARK: From runs to a tree

    /// The text of one paragraph, cell or code block, and the blocks around it, outermost first.
    private struct Leaf {
        let path: [PresentationIntent.IntentType]
        var text: AttributedString
    }

    private static func leaves(_ text: AttributedString) -> [Leaf] {
        var leaves: [Leaf] = []
        for (intent, range) in text.runs[\.presentationIntent] {
            let path = Array((intent?.components ?? []).reversed())
            leaves.append(Leaf(path: path, text: AttributedString(text[range])))
        }
        return leaves
    }

    private static func blocks(_ leaves: ArraySlice<Leaf>, depth: Int) -> [Block] {
        groups(leaves, depth: depth).flatMap { group -> [Block] in
            // A block of HTML has no path: its text is all there is to show.
            guard let kind = group.first!.path[safe: depth]?.kind else {
                return group.flatMap { paragraph($0.text) }
            }
            let text = group.first!.text
            switch kind {
            case let .header(level):
                return [.heading(level: level, inline(text))]
            case let .codeBlock(language):
                let code = String(text.characters)
                return [.code(language: language, code.hasSuffix("\n") ? String(code.dropLast()) : code)]
            case .blockQuote:
                return [.quote(blocks(group, depth: depth + 1))]
            case .unorderedList, .orderedList:
                return [.list(groups(group, depth: depth + 1).map { item($0, depth: depth + 1, of: kind) })]
            case let .table(columns):
                return [.table(table(group, columns: columns, depth: depth + 1))]
            case .thematicBreak:
                return [.rule]
            default:
                return paragraph(text)
            }
        }
    }

    /// Cuts the leaves where the block at this depth changes.
    private static func groups(_ leaves: ArraySlice<Leaf>, depth: Int) -> [ArraySlice<Leaf>] {
        var groups: [ArraySlice<Leaf>] = []
        for index in leaves.indices {
            let identity = leaves[index].path[safe: depth]?.identity
            if let last = groups.last, last.first!.path[safe: depth]?.identity == identity {
                groups[groups.count - 1] = leaves[last.startIndex...index]
            } else {
                groups.append(leaves[index...index])
            }
        }
        return groups
    }

    private static func item(_ leaves: ArraySlice<Leaf>, depth: Int, of list: PresentationIntent.Kind) -> Item {
        var leaves = Array(leaves)
        for (mark, checked) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)]
        where String(leaves[0].text.characters).hasPrefix(mark) {
            leaves[0].text.characters.removeFirst(mark.count)
            return Item(marker: .box(checked: checked), blocks: blocks(leaves[...], depth: depth + 1))
        }
        var marker = Item.Marker.bullet
        if list == .orderedList, case let .listItem(ordinal) = leaves[0].path[depth].kind { marker = .number(ordinal) }
        return Item(marker: marker, blocks: blocks(leaves[...], depth: depth + 1))
    }

    /// Foundation leaves empty cells out: each cell says its column.
    private static func table(
        _ leaves: ArraySlice<Leaf>,
        columns: [PresentationIntent.TableColumn],
        depth: Int
    ) -> Table {
        let rows = groups(leaves, depth: depth).map { row -> [AttributedString] in
            var cells = Array(repeating: AttributedString(), count: columns.count)
            for cell in row {
                if case let .tableCell(column) = cell.path[depth + 1].kind { cells[column] = inline(cell.text) }
            }
            return cells
        }
        let alignments = columns.map { column -> Table.Alignment in
            switch column.alignment {
            case .center: .center
            case .right: .trailing
            default: .leading
            }
        }
        return Table(alignments: alignments, header: rows[0], rows: Array(rows.dropFirst()))
    }

    /// A paragraph, cut around its images: each one is a block of its own.
    private static func paragraph(_ text: AttributedString) -> [Block] {
        var blocks: [Block] = []
        var words = AttributedString()
        func endWords() {
            let trimmed = inline(words).trimmed
            if !trimmed.characters.isEmpty { blocks.append(.paragraph(trimmed)) }
            words = AttributedString()
        }
        for (url, range) in text.runs[\.imageURL] {
            guard let url else {
                words.append(text[range])
                continue
            }
            endWords()
            let source = url.scheme == nil ? url.path(percentEncoded: false) : url.absoluteString
            blocks.append(.image(Image(source: source, alt: String(text[range].characters))))
        }
        endWords()
        return blocks
    }

    /// Without HTML tags, and with links only to the web: a path on the Mac opens nothing here.
    private static func inline(_ text: AttributedString) -> AttributedString {
        var result = AttributedString()
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            piece.presentationIntent = nil
            if run.inlinePresentationIntent?.contains(.inlineHTML) == true {
                if String(piece.characters).hasPrefix("<br") { result.append(AttributedString("\n")) }
                continue
            }
            if let link = run.link, link.scheme != "https", link.scheme != "http" {
                piece.link = nil
                piece.inlinePresentationIntent = .code
            }
            result.append(piece)
        }
        return result
    }
}

private extension AttributedString {
    var trimmed: AttributedString {
        var text = self
        while text.characters.first?.isWhitespace == true { text.characters.removeFirst() }
        while text.characters.last?.isWhitespace == true { text.characters.removeLast() }
        return text
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
