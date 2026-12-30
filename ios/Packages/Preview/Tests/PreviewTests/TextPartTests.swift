@testable import Preview
import Testing

private func joined(_ parts: [PreviewDocument.TextPart]) -> String {
    parts.lazy.flatMap(\.runs).map(\.text).joined()
}

enum TextPartCase: CaseIterable {
    case empty, short, words, boundary, unbroken, emoji, crlf

    var text: String {
        switch self {
        case .empty: ""
        case .short: "Guia breve"
        case .words: String(repeating: "guia ", count: 520) + "fim"
        case .boundary: String(repeating: "a", count: 2048)
        case .unbroken: String(repeating: "a", count: 4100)
        case .emoji: String(repeating: "👩🏽‍💻", count: 2055) + "fim"
        case .crlf: String(repeating: "linha\r\n", count: 450) + "fim"
        }
    }
}

@Test(arguments: TextPartCase.allCases)
func textPartsPreserveEveryCharacter(_ example: TextPartCase) {
    let source = example.text
    let literal = PreviewDocument.Run(text: source, style: [], link: .none, image: nil, sourcePosition: 10)
    let block = PreviewDocument.Block(kind: .paragraph, source: 10..<(10 + source.utf16.count), runs: [literal])
    let parts = block.textParts()

    #expect(joined(parts).utf8.elementsEqual(source.utf8))
    #expect(parts.allSatisfy { joined([$0]).count <= 2048 })
    #expect((parts.count > 1) == (source.count > 2048))
    var expectedPosition = 10
    for part in parts {
        #expect(part.sourcePosition == expectedPosition)
        expectedPosition += joined([part]).utf16.count
    }
}

@Test func ordinaryHeadingAndParagraphHaveOnePartEach() throws {
    let document = try #require(PreviewDocument.parse("# Guia\n\nUm trecho.", at: markdown).document)
    #expect(document.blocks.map { $0.textParts().count } == [1, 1])
    #expect(document.blocks.map { joined($0.textParts()) } == ["Guia", "Um trecho."])
}

@Test func softBreaksDoNotSplitAShortParagraph() throws {
    let lines = Array(repeating: "linha", count: 180)
    let document = try #require(PreviewDocument.parse(lines.joined(separator: "\r\n"), at: markdown).document)
    let block = try #require(document.blocks.first)
    #expect(document.blocks.count == 1)
    #expect(block.textParts().count == 1)
    #expect(joined(block.textParts()) == lines.joined(separator: " "))
}

@Test func aLongTableCellUsesBoundedParts() throws {
    let value = String(repeating: "a", count: 4800)
    let source = "| Nome | Estado |\n| --- | --- |\n| \(value) | Pronto |"
    let document = try #require(PreviewDocument.parse(source, at: markdown).document)
    let row = try #require(document.blocks.first?.children.last?.children.first)
    #expect(row.kind == .row)
    let parts = row.children.map { $0.textParts() }
    #expect(parts.map(\.count) == [3, 1])
    #expect(parts.map(joined) == [value, "Pronto"])
}

@Test func longParagraphPartsPointIntoTheOriginalMarkdown() throws {
    let heading = "# Guia\r\n\r\n"
    let prefix = heading + "**😀** &amp; "
    let literal = String(repeating: "a", count: 4150)
    let suffix = "\r\n[Guia](https://example.com)"
    let document = try #require(PreviewDocument.parse(prefix + literal + suffix, at: markdown).document)
    let block = try #require(document.blocks.last)
    let parts = block.textParts()
    #expect(parts.count == 3)
    #expect(joined(parts) == "😀 & " + literal + " Guia")
    #expect(parts.map(\.sourcePosition) == [heading.utf16.count + "**".utf16.count, prefix.utf16.count + 2044,
                                          prefix.utf16.count + 4092])

    let insertion = "# Novo\r\n\r\n"
    let edited = try #require(PreviewDocument.parse(insertion + prefix + literal + suffix, at: markdown).document)
    #expect(edited.blocks.last?.textParts().map(\.sourcePosition) ==
            parts.map { $0.sourcePosition + insertion.utf16.count })
}
