import Foundation
import Testing
import Preview
import FileListing

let markdown = RemotePath(bytes: Array("/docs/readme.md".utf8))

@Test func positionsAndBlocks() throws {
    let source = "# 🔎\r\n\r\n[id]: ssh:host\r\n\r\n- [x] A\r\n- [ ] B\r\n- C\r\n\r\n> fim"
    let doc = try #require(PreviewDocument.parse(source, at: markdown).document)
    #expect(doc.blocks.map(\.kind) == [.heading(1), .unorderedList, .quote])
    for (index, block) in doc.blocks.enumerated() {
        #expect(doc.position(of: index) == block.source.lowerBound)
        #expect(doc.block(at: block.source.lowerBound) == index)
    }
    #expect(doc.blocks.first?.source == 0..<6)
    #expect(doc.block(at: 15) == 0)
    #expect(doc.position(of: 1) == source.utf16.count - "- [x] A\r\n- [ ] B\r\n- C\r\n\r\n> fim".utf16.count)
    #expect(doc.blocks[1].children.map(\.kind) == [.item(true), .item(false), .item(nil)])
    #expect(doc.blocks[1].children.map(\.plainText) == ["A", "B", "C"])
}

@Test func exactCode() throws {
    let doc = try #require(PreviewDocument.parse("```sh\r\n\tgit status  \r\n\r\n<x>\r\n```\r\n\n    sem linguagem", at: markdown).document)
    let code = try #require(doc.blocks.first?.code)
    #expect(code.language == "sh")
    #expect(code.lines.map(String.init) == ["\tgit status  ", "", "<x>"])
    #expect(code.copy() == "\tgit status  \r\n\r\n<x>")
    #expect(doc.blocks.last?.code?.language == nil)
    #expect(doc.blocks.last?.code?.copy() == "sem linguagem")
}

private func vectors() async throws -> [String: String] {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result { try readVectors() })
        }
    }
}

private func readVectors() throws -> [String: String] {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }
    let file = root.appendingPathComponent("contracts/Preview/vectors.tsv")
    var result: [String: String] = [:]
    for row in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
        let fields = row.split(separator: "\t")
        result[String(fields[0])] = fields[1].replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "\t")
    }
    return result
}

@Test func androidVectors() async throws {
    let source = try await vectors()
    func blocks(_ key: String) throws -> [PreviewDocument.Block] {
        let text = try #require(source[key])
        return try #require(PreviewDocument.parse(text, at: markdown).document).blocks
    }
    #expect(try blocks("heading").map(\.kind) == (1...6).map { .heading($0) })
    let styles = try blocks("style")[0].runs.filter { $0.text != " " }
    #expect(styles.map(\.style) == [.emphasis, .strong, .strike, .code])
    #expect(styles.last?.text == "<img>")
    #expect(try blocks("list").map(\.kind) == [.orderedList(start: 3), .unorderedList])
    #expect(try blocks("quote")[0].kind == .quote)
    #expect(try blocks("alerts").map(\.kind) == PreviewDocument.Alert.allCases.map { .alert($0) })
    #expect(try blocks("unknown")[0].kind == .quote)
    #expect(try blocks("unknown")[0].children.first?.plainText == "[!OTHER] texto")
    #expect(try blocks("code")[0].code?.copy() == "\techo ok\n\n\tfim")
    #expect(try blocks("reference")[0].plainText == "a c*")
    #expect(try blocks("linked")[0].runs.first?.image?.alt == "mapa")
    #expect(try blocks("written")[0].plainText == "x y")
    #expect(try blocks("automatic")[0].runs.filter { if case .review = $0.link { true } else { false } }.count == 3)
}

@Test func tableCells() async throws {
    let source = try await vectors()
    let text = try #require(source["table"])
    let table = try #require(PreviewDocument.parse(text, at: markdown).document?.blocks.first)
    #expect(table.kind == .table(columns: 3))
    #expect(table.children.map(\.kind) == [.header, .body])
    let header = table.children[0].children[0].children
    #expect(header.map(\.plainText) == ["A", "B", "C"])
    #expect(header.map(\.kind) == [.cell(.left), .cell(.center), .cell(.right)])
    let rows = table.children[1].children
    #expect(rows.map(\.kind) == [.row, .row])
    #expect(rows.map { $0.children.map(\.plainText) } == [["a", "b", ""], ["1", "2", "3"]])
    #expect(rows[0].children[0].runs.first?.image?.path?.bytes == Array("/docs/x.png".utf8))
}

@Test func inertHTML() async throws {
    let source = try await vectors()
    for (key, text) in source where key.hasPrefix("html") {
        let document = PreviewDocument.parse(text, at: markdown).document
        #expect(document?.images.isEmpty ?? true)
        switch key {
        case "htmlBlock", "htmlDetails", "htmlUnclosed": #expect(document == nil)
        case "htmlComment", "htmlImage": #expect(document?.blocks.first?.plainText == "antesdepois")
        case "htmlAnchor": #expect(document?.blocks.first?.plainText == "antestextodepois")
        case "htmlInline": #expect(document?.blocks.first?.plainText == "texto &amp;")
        case "htmlBreak": #expect(document?.blocks[0].children[1].children[0].children[0].plainText == "ab")
        case "htmlCode":
            #expect(document?.blocks.first?.plainText == "<img src=\"a.png\">")
            #expect(document?.blocks.last?.code?.copy() == "<b>texto</b>")
        default: Issue.record("missing HTML expectation")
        }
        for run in document?.blocks.flatMap(\.runs) ?? [] {
            if case .review = run.link { Issue.record("unexpected review") }
        }
    }
}

@Suite(.serialized) struct Limits {
    static let mib = 1 << 20

    @Test func emptyAndHostile() {
        for text in ["", "  \t \n\n", "[ref]: https://example.com"] {
            guard case .empty = PreviewDocument.parse(text, at: markdown) else {
                Issue.record("expected empty"); continue
            }
        }
        for text in [String(repeating: "a", count: Self.mib + 1),
                     String(repeating: "> ", count: 50000) + "x",
                     String(repeating: "- ", count: 50000) + "x\n" + String(repeating: "\n  \n", count: 50000),
                     String(repeating: "*a* ", count: 250000)] {
            guard case .overLimit = PreviewDocument.parse(text, at: markdown) else {
                Issue.record("expected a refusal for complexity"); continue
            }
        }
        let broken = String(repeating: "https://xx.xx#(", count: 20000) + "[x]()"
        #expect(PreviewDocument.parse(broken, at: markdown).document != nil)
    }

    @Test(.serialized, arguments: ["paragraph", "code", "links", "table"])
    func fullMiB(_ kind: String) throws {
        let prefix: String
        switch kind {
        case "code": prefix = "```\n" + String(repeating: "\txyz\n", count: 200_000)
        case "links": prefix = String(repeating: "[a](s:x) ", count: 100_000)
        case "table": prefix = "A|B\n---|---\n" + String(repeating: "1|2\n", count: 20_000)
        default: prefix = ""
        }
        let text = prefix + String(repeating: "z", count: Self.mib - prefix.utf8.count)
        let doc = try #require(PreviewDocument.parse(text, at: markdown).document)
        switch kind {
        case "code": #expect(doc.blocks[0].code?.lines.count == 200_001)
        case "links":
            #expect(doc.blocks[0].runs.count { if case .review = $0.link { true } else { false } } == 100_000)
        case "table": #expect(doc.blocks[0].children[1].children.count >= 20_000)
        default: #expect(doc.blocks[0].plainText.utf8.count == Self.mib)
        }
    }
}

@Test func cancellationAndDeadline() async {
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return PreviewDocument.parse("# título", at: markdown)
    }
    guard case .overLimit = await cancelled.value else { Issue.record("cancelled result"); return }
    guard case .overLimit = PreviewDocument.parse("conteúdo", at: markdown, budget: .zero) else {
        Issue.record("deadline ignored"); return
    }
}
