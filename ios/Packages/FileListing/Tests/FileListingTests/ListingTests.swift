import FileListing
import Foundation
import Testing

private let utc = TimeZone(secondsFromGMT: 0)!

private func entry(_ name: String, _ kind: Entry.Kind = .file) -> Entry {
    Entry(name: Array(name.utf8), kind: kind)
}

private func ordered(_ names: [String]) -> [[UInt8]] {
    FileListing(names.map { entry($0) }, showHidden: true, zone: utc).rows.map(\.entry.name)
}

private func checkOrder(_ expected: [String]) {
    // Swift String equality would hide a swap of composed and decomposed names.
    let bytes = expected.map { Array($0.utf8) }
    for offset in expected.indices {
        let rotated = Array(expected[offset...] + expected[..<offset])
        #expect(ordered(rotated) == bytes)
        #expect(ordered(rotated.reversed()) == bytes)
    }
}

@Test func folderInMemory() {
    let nines = String(repeating: "9", count: 254)
    let larger = "1" + String(repeating: "0", count: 254)
    let folderLink = entry("zebra", .link(target: nil, state: .folder))
    let entries = [entry(larger), entry(".draft.md"), entry("ábaco.txt"), folderLink,
                   entry("1-pasta", .folder), entry(nines), entry("Abacate.txt")]
    let rows = FileListing(entries, zone: utc).rows
    #expect(rows.map(\.name.fullText) == ["1-pasta", "zebra", nines, larger, "Abacate.txt", "ábaco.txt"])
    #expect(rows.prefix(2).map(\.action) == [.openFolder, .openFolder])
}

@Test func portuguesePrimaryOrder() {
    checkOrder(["1.txt", "2.txt", "10.txt", "arquivo2.md", "arquivo10.md"])
    checkOrder(["Abacate.txt", "abacaxi.txt", "ábaco.txt", "Banana.txt", "cajú.txt", "cajuina.txt"])
    checkOrder(["çasa.txt", "casb.txt", "oleo.txt", "óleo.txt", "ultim.txt", "último.txt"])
    checkOrder(["abacate", "abacaxi", "Ǎbaco", "exame", "Ệxito", "fim"])
    checkOrder(["αλφα", "Βήτα", "Γάμμα"])
    checkOrder(["aez", "æz", "aff"])
    // With no contraction, the breve is ignored and the suffix a sorts before z.
    checkOrder(["иz", "и\u{306}a", "йa", "к"])
    checkOrder(["и", "и\u{306}", "й", "к"])
    checkOrder(["_a", "-a", ",a", ";a", "!a", "?a", ".a", "'a", "(a", "@a", "*a", "&a",
                "#a", "%a", "+a", "~a", "$a", "1a", "a"])
}

@Test func primaryTiesUseExactUTF16() {
    checkOrder(["007.txt", "07.txt", "7.txt", "caju.txt", "caju\u{301}.txt", "cajú.txt", "cajuina.txt"])
    checkOrder(["-", "--", "-b", "1", "1a", "2.txt", "007.md", "07.md", "7.md", "10.txt",
                "A.md", "a.md", "á.md", "a1"])
    // Supplementary one starts with a high surrogate below U+FF11 in UTF-16.
    checkOrder(["1", "𝟏", "１"])
}

@Test func decimalRuns() {
    checkOrder(["arquivo2", "arquivo٣", "arquivo7", "arquivo٠٧", "arquivo१०", "arquivo11"])
    checkOrder(["1.txt", String(repeating: "9", count: 30) + ".txt",
                "1" + String(repeating: "0", count: 30) + ".txt"])
    checkOrder(["1", "1e", "1e1", "1x", "2", "9", "9e", "10", "1𝟎", "1𝟎.txt", "1𝟎a",
                "𝟏𝟎x", "𝟏1", "1𝟎𝟎", "2" + String(repeating: "0", count: 253),
                String(repeating: "9", count: 254), "1" + String(repeating: "0", count: 254), "a"])
    checkOrder(["000a0", "0a1", "٠a٢", "00a10", "1"])
}

@Test func preservesBytesEvenWhenLabelsCollide() {
    let names: [[UInt8]] = [[0xEF, 0xBF, 0xBD], [0xFE], [0xFF]]
    let entries = names.reversed().map { Entry(name: $0, kind: .file) }
    let rows = FileListing(entries, zone: utc).rows
    #expect(rows.map(\.entry.name) == names)
    #expect(rows.map(\.name.fullText) == ["�", "�", "�"])
    let raw = [0xFF] + Array(".txt".utf8)
    let file = FileListing([Entry(name: raw, kind: .file)], zone: utc).rows.first
    #expect(file?.action == .editText)
    #expect(file?.entry.name == raw)
}

@Test func emptyRegardlessOfFilter() {
    #expect(FileListing([], zone: utc).isKnownEmpty)
    #expect(FileListing([entry("."), entry("..")], zone: utc).isKnownEmpty)
    #expect(!FileListing([entry(".draft")], zone: utc).isKnownEmpty)
}

@Test func unreadEmptyAndHiddenOnly() {
    #expect(FileListing(nil, zone: utc).content == .unread)
    #expect(!FileListing(nil, zone: utc).isKnownEmpty)
    #expect(FileListing([], zone: utc).content == .empty)
    #expect(FileListing([], showHidden: true, zone: utc).content == .empty)
    #expect(FileListing([entry(".draft")], zone: utc).content == .onlyHidden)
    #expect(FileListing([], omittedHidden: true, zone: utc).content == .onlyHidden)
    #expect(FileListing([entry(".draft")], showHidden: true, zone: utc).content == .visible)
}

@Test func hiddenToggle() {
    let entries = ["notes10.md", ".", ".draft.md", "..", "notes2.md", ".\u{301}x"].map { entry($0) }
    let hidden = FileListing(entries, zone: utc)
    let shown = FileListing(entries, showHidden: true, zone: utc)
    #expect(hidden.rows.map(\.name.fullText) == ["notes2.md", "notes10.md"])
    #expect(shown.rows.map(\.name.fullText) == [".draft.md", ".\u{301}x", "notes2.md", "notes10.md"])
    #expect(FileListing(entries, showHidden: false, zone: utc).rows == hidden.rows)
    #expect(!FileListing([entry(".draft")], zone: utc).isKnownEmpty)
    #expect(FileListing([entry("."), entry("..")], showHidden: true, zone: utc).isKnownEmpty)
}

@Test func wholeGraphemesAndVisibleControls() throws {
    let text = "👩🏽‍💻a\u{301}bcdef.jpeg"
    let row = try #require(FileListing([entry(text)], zone: utc).rows.first)
    #expect(row.name.shortened(to: 8, measure: { $0.count }) == "👩🏽‍💻a\u{301}….jpeg")
    #expect(row.name.shortened(to: 6, measure: { $0.count }) == "….jpeg")
    #expect(row.name.shortened(to: 4, measure: { $0.count }) == "👩🏽‍💻…eg")
    #expect(row.name.shortened(to: 0, measure: { $0.count }) == "…")
    #expect(row.name.fullText == text)
    #expect(row.entry.name == Array(text.utf8))
    let controls = "a\r\n\t\u{7F}\u{85}\u{2028}\u{2029}.txt"
    let name = try #require(FileListing([entry(controls)], zone: utc).rows.first?.name)
    #expect(name.oneLine == "a␍␊␉␡���.txt")
    #expect(name.fullText == controls)
}

@Test func linesAddNothingToTheName() {
    func wrap(_ text: String, _ width: Int, _ lines: Int = 0) -> [String] {
        FileLabel.wrap(text, to: width, lines: lines, measure: \.count)
    }
    #expect(wrap("Documentos", 10) == ["Documentos"])
    #expect(wrap("Documentos", 7) == ["Documen", "tos"])
    #expect(wrap("Notas da semana.txt", 10) == ["Notas da", "semana.txt"])
    #expect(wrap("Pasta «/demo/Documentos»", 14) == ["Pasta «/demo/", "Documentos»"])
    #expect(wrap("→ Documentos/Notas.txt", 9) == ["→ Documen", "tos/", "Notas.txt"])
    #expect(wrap("1 byte\n31/12/1969 21:00", 10) == ["1 byte", "31/12/1969", "21:00"])
    #expect(wrap("Relatório anual completo.txt", 9, 2) == ["Relatório", "anua….txt"])
    #expect(wrap("1 byte\n31/12/1969 21:00", 10, 2).count == 2)
    #expect(wrap("", 5) == [""] && wrap("ab", 0) == ["a", "b"])
    #expect(wrap("abc def.txt", 7) == ["abc", "def.txt"])
    #expect(wrap("abc  def.txt", 8) == ["abc", " def.txt"])
    // One space or two never look the same, whatever the width.
    for width in 1...12 {
        #expect(wrap("abc def.txt", width) != wrap("abc  def.txt", width))
        #expect(wrap("abc  def.txt", width) != wrap("abc   def.txt", width))
    }
    for name in ["Documentos", "a-b_c.d/e", "👩🏽‍💻👩🏽‍💻👩🏽‍💻", "contrato‹U+202E›fdp.txt"] {
        for width in 1...8 {
            let lines = wrap(name, width)
            #expect(lines.joined() == name)
            #expect(lines.allSatisfy { $0.count <= width })
        }
    }
}

/// A name must not hide its extension by reversing the text, nor look equal to another one.
@Test func directionAndZeroWidthAreVisible() throws {
    let name = "contrato\u{202E}fdp.txt"
    let row = try #require(FileListing([entry(name)], zone: utc).rows.first)
    #expect(row.name.oneLine == "contrato‹U+202E›fdp.txt")
    #expect(row.name.fullText == name)
    #expect(row.entry.name == Array(name.utf8))
    for value: UInt32 in Array(0x200B...0x200F) + Array(0x202A...0x202E) + Array(0x2066...0x2069) + [0x61C, 0xAD, 0x2060, 0xFEFF] {
        let scalar = try #require(Unicode.Scalar(value))
        let label = FileLabel(Array("a\(Character(scalar))b".utf8)).oneLine
        #expect(!label.unicodeScalars.contains(scalar))
        #expect(label.hasPrefix("a‹U+") && label.hasSuffix("›b"))
    }
    #expect(FileLabel(Array("a\u{61C}\u{FE0F}\u{E0041}".utf8)).oneLine == "a‹U+061C›‹U+FE0F›‹U+E0041›")
    // Joiners inside an emoji draw it. The same joiner between letters does not.
    let england = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}\u{E007F}"
    for whole in ["©\u{FE0F}", "®\u{FE0F}", england, "👩🏽\u{200D}💻", "❤\u{FE0F}\u{200D}🔥", "1\u{FE0F}\u{20E3}", "ação ё йog 日本"] {
        #expect(FileLabel(Array(whole.utf8)).oneLine == whole)
    }
    #expect(FileLabel(Array("💻\u{200D}a".utf8)).oneLine == "💻‹U+200D›a")
    // Repeated or incomplete, they would hide again.
    #expect(FileLabel(Array("❤\u{FE0F}\u{FE0F}".utf8)).oneLine == "❤\u{FE0F}‹U+FE0F›")
    #expect(FileLabel(Array("©\u{200D}💻".utf8)).oneLine == "©‹U+200D›💻")
    #expect(FileLabel(Array((england + "\u{E0041}").utf8)).oneLine == england + "‹U+E0041›")
    #expect(FileLabel(Array("\u{1F3F4}\u{E0067}".utf8)).oneLine == "\u{1F3F4}‹U+E0067›")
    // Spelling the mark is not the same name as having the character.
    #expect(FileLabel(Array("contrato‹U+202E›fdp.txt".utf8)).oneLine == "contrato‹U+2039›U+202E›fdp.txt")
    #expect(FileLabel(Array("a\nb".utf8)).oneLine == "a␊b" && FileLabel(Array("a␊b".utf8)).oneLine == "a‹U+240A›b")
    #expect(FileLabel(Array("a\u{FE0F}\u{20E3}".utf8)).oneLine == "a‹U+FE0F›\u{20E3}")
    #expect(FileLabel(Array("‹a›".utf8)).oneLine == "‹a›")
}

@Test func metadataInSuppliedZone() throws {
    let time = Date(timeIntervalSince1970: 1_767_323_040)
    let file = Entry(name: [97], kind: .file, size: 4096, modifiedAt: time)
    let folder = Entry(name: [98], kind: .folder, size: 4096, modifiedAt: Date(timeIntervalSince1970: 1_798_164_479))
    let manaus = try #require(TimeZone(identifier: "America/Manaus"))
    let saoPaulo = try #require(TimeZone(identifier: "America/Sao_Paulo"))
    #expect(FileListing([file], zone: utc).rows.first?.detail == .file(.kib("4,0"), "02/01/2026 03:04"))
    #expect(FileListing([file], zone: manaus).rows.first?.detail == .file(.kib("4,0"), "01/01/2026 23:04"))
    #expect(FileListing([folder], zone: saoPaulo).rows.first?.detail == .folder("24/12/2026 23:07"))
    let rows = FileListing([entry("file"), entry("folder", .folder)], zone: utc).rows
    #expect(rows.map(\.detail) == [.folder("—"), .file(.bytes("0"), "—")])
}

@Test func sizesAndRefusalRounding() {
    let cases: [(UInt64, ReadableSize)] = [
        (0, .bytes("0")), (1023, .bytes("1023")), (1024, .kib("1,0")), (4096, .kib("4,0")),
        (1280, .kib("1,3")), (1_048_576, .mib("1,0")), (1_048_577, .mib("1,0")), (2_621_440, .mib("2,5")),
    ]
    for (bytes, expected) in cases {
        #expect(ReadableSize(bytes: bytes) == expected)
    }
    #expect(ReadableSize(bytes: 1_048_577, aboveLimit: true) == .mib("1,1"))
    #expect(ReadableSize(bytes: 1025, aboveLimit: true) == .kib("1,1"))
    #expect(ReadableSize(bytes: 500, aboveLimit: true) == .bytes("500"))
}

@Test func actionsByLastExtension() {
    let cases: [(FileRow.Action, [String])] = [
        (.editText, ["notes.md", "notes.txt", ".env.txt"]),
        (.viewImage, ["photo.png", "photo.jpg", "photo.jpeg", "photo.gif", "photo.webp"]),
        (.openPDF, ["document.pdf", "notes.txt.pdf"]),
        (.unsupported, ["archive.zip", "README", ".txt", "notes.", "notes.txt ", "notes.md.zip"]),
    ]
    for (action, names) in cases {
        let entries = (names + names.map { $0.uppercased() }).map { entry($0) }
        let rows = FileListing(entries, showHidden: true, zone: utc).rows
        #expect(rows.count == entries.count)
        #expect(rows.allSatisfy { $0.action == action })
    }
}

@Test func linksUseFinalNameButShowFirstHop() throws {
    let hop = RemotePath(bytes: Array("chain-b.txt".utf8))
    let final = RemotePath(bytes: Array("/docs/alvo.pdf".utf8))
    let link = entry("chain-a.jpg", .link(target: hop, state: .file(final)))
    let row = try #require(FileListing([link], zone: utc).rows.first)
    #expect(row.action == .openPDF)
    #expect(row.entry == link)
    guard case .link(let target) = row.detail else {
        Issue.record("Expected a link")
        return
    }
    #expect(target?.fullText == "chain-b.txt")
    for state in [Entry.LinkState.cyclic, .missing, .unknown, .inaccessible] {
        let link = entry("alias.txt", .link(target: nil, state: state))
        let row = try #require(FileListing([link], zone: utc).rows.first)
        let broken = state == .cyclic || state == .missing
        #expect(row.action == (broken ? .brokenLink : .unresolvedLink))
        #expect(row.detail == (broken ? .brokenLink : .link(nil)))
    }
}

@Test func tenThousandEntries() {
    let entries = (0..<10_000).map { entry("relatório\(($0 * 7919) % 10_000).txt") }
    let start = ContinuousClock.now
    let rows = FileListing(entries, zone: utc).rows
    print("FileListing 10 000: \(start.duration(to: .now))")
    #expect(rows.map(\.name.fullText) == (0..<10_000).map { "relatório\($0).txt" })
}
