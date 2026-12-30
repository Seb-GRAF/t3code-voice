import SwiftUI

struct MarkdownView: View {
    let blocks: [Markdown.Block]
    /// The agent is still writing: its last words come in.
    var writing = false
    let threadId: String
    let onPicture: (Picture, CGRect) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(of: block, isLast: writing && index == blocks.count - 1)
            }
        }
    }

    @ViewBuilder
    private func view(of block: Markdown.Block, isLast: Bool) -> some View {
        switch block {
        case let .heading(level, text):
            Text(text.styled)
                .font(level == 1 ? .title2.weight(.bold) : level == 2 ? .title3.weight(.bold) : .headline)
                .foregroundStyle(Color.ink)
                .padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            Group {
                if isLast {
                    DryingText(letters: text.characters.count, isWritten: false) { ink, now in
                        Text(text.styled.drying(ink, at: now, .ink))
                    }
                } else {
                    Text(text.styled)
                }
            }
            .lineSpacing(3)
            .foregroundStyle(Color.ink)
            .textSelection(.enabled)
        case let .list(items):
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Marker(marker: item.marker)
                        AnyView(MarkdownView(
                            blocks: item.blocks,
                            writing: isLast && index == items.count - 1,
                            threadId: threadId,
                            onPicture: onPicture
                        ))
                    }
                }
            }
        case let .code(language, code):
            CodeView(language: language, code: code)
        case let .quote(blocks):
            AnyView(MarkdownView(blocks: blocks, threadId: threadId, onPicture: onPicture))
                .italic()
                .padding(.leading, 16)
                .overlay(alignment: .leading) { Capsule().fill(Color.hairline).frame(width: 3) }
        case let .table(table):
            TableView(table: table)
        case let .image(image):
            PictureView(
                picture: Picture(source: PictureSource(image.source, in: threadId), caption: image.alt),
                maxHeight: 460,
                onOpen: onPicture
            )
        case .rule:
            Rectangle().fill(Color.hairline).frame(height: 1).padding(.vertical, 4)
        }
    }
}

private struct Marker: View {
    let marker: Markdown.Item.Marker

    var body: some View {
        switch marker {
        case .bullet:
            Circle().fill(Color.inkSoft).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                .frame(width: 14)
        case let .number(number):
            Text("\(number).").monospacedDigit().foregroundStyle(Color.inkSoft).frame(minWidth: 14, alignment: .trailing)
        case let .box(checked):
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(checked ? Color.theirs : Color.inkSoft)
                .accessibilityLabel(checked ? "Fait" : "À faire")
        }
    }
}

/// Code scrolls sideways instead of breaking its lines.
private struct CodeView: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language ?? "texte").font(.caption.weight(.medium)).foregroundStyle(Color.inkSoft)
                Spacer()
                Button(copied ? "Copié" : "Copier", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = code
                    copied = true
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(copied ? Color.theirs : Color.inkSoft)
                .contentTransition(.symbolEffect(.replace))
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(4)
                    .foregroundStyle(Color.ink)
                    .textSelection(.enabled)
                    .padding(.leading, 16)
                    .padding(.trailing, 28)
                    .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)
            .mask(SidewaysFade())
        }
        .background(Color.surface, in: .rect(cornerRadius: 18, style: .continuous))
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            withAnimation { copied = false }
        }
    }
}

/// What is wider than the screen dissolves at its side, instead of being cut in the middle of a letter.
private struct SidewaysFade: View {
    var body: some View {
        HStack(spacing: 0) {
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
        }
    }
}

private struct TableView: View {
    let table: Markdown.Table

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 0) {
                row(table.header).font(.footnote.weight(.semibold)).foregroundStyle(Color.inkSoft)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
                    Rectangle().fill(Color.hairline).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                    row(cells).font(.subheadline).foregroundStyle(Color.ink)
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 28)
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .mask(SidewaysFade())
        .background(Color.surface, in: .rect(cornerRadius: 18, style: .continuous))
    }

    private func row(_ cells: [AttributedString]) -> some View {
        GridRow {
            ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in
                Text(cell.styled)
                    .monospacedDigit()
                    .frame(maxWidth: 260, alignment: .leading)
                    .fixedSize()
                    .gridColumnAlignment(alignment(of: column))
                    .padding(.vertical, 10)
            }
        }
    }

    private func alignment(of column: Int) -> HorizontalAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

private extension AttributedString {
    /// Code in the text gets its own ground, and links the colour of T3.
    var styled: AttributedString {
        var text = self
        for run in runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                text[run.range].swiftUI.font = .system(.callout, design: .monospaced)
                text[run.range].swiftUI.backgroundColor = .ink.opacity(0.07)
            }
            if run.link != nil {
                text[run.range].swiftUI.foregroundColor = .theirs
                text[run.range].swiftUI.underlineStyle = .single
            }
        }
        return text
    }
}
