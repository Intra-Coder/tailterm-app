import CMarkdown
import FileListing
import Foundation

extension PreviewDocument {
    public static func parse(_ text: String, at markdown: RemotePath, budget: Duration = .seconds(5)) -> Result {
        guard text.utf8.count <= 1 << 20 else { return .overLimit }
        if text.isEmpty { return .empty }
        let builder = Builder(markdown, source: text, budget: min(.seconds(5), budget))
        var parser = MD_PARSER()
        parser.flags = UInt32(PREVIEW_FLAGS)
        parser.enter_block = { type, detail, raw in
            let context = context(raw)
            return builderFor(context).enter(type, detail, context)
        }
        parser.leave_block = { type, _, raw in
            let context = context(raw)
            return builderFor(context).leave(type, context)
        }
        parser.enter_span = { type, detail, raw in
            let context = context(raw)
            return builderFor(context).open(type, detail, context)
        }
        parser.leave_span = { type, _, raw in builderFor(context(raw)).close(type) }
        parser.text = { type, bytes, size, raw in
            let context = context(raw)
            return builderFor(context).append(type, bytes, Int(size), context)
        }
        var state = PreviewContext(builder: Unmanaged.passUnretained(builder).toOpaque(),
                                   checkpoint: { raw in builderFor(context(raw)).expired ? 1 : 0 },
                                   start: 0, end: 0)
        let result = text.withCString { md_parse($0, UInt32(text.utf8.count), &parser, &state) }
        guard result == 0, !builder.expired, builder.frames.isEmpty, builder.spans.isEmpty else { return .overLimit }
        if builder.blocks.isEmpty { return .empty }
        return .ready(Self(blocks: builder.blocks, images: builder.images, revision: builder.revision))
    }
}

// MD4C calls synchronously, including on early abort. Only this file sees C pointers.
private func context(_ raw: UnsafeMutableRawPointer?) -> PreviewContext {
    raw!.assumingMemoryBound(to: PreviewContext.self).pointee
}

private func builderFor(_ context: PreviewContext) -> Builder {
    Unmanaged<Builder>.fromOpaque(context.builder).takeUnretainedValue()
}

private final class Frame {
    var block: PreviewDocument.Block
    var language: String?
    var code = ""
    var breaks: [Range<Int>] = []
    var fenced = false
    init(_ kind: PreviewDocument.Kind, _ range: Range<Int>) {
        block = .init(kind: kind, source: range)
    }

    func extend(to end: Int) {
        if end > block.source.upperBound { block.source = block.source.lowerBound..<end }
    }
}

private final class Builder {
    typealias Document = PreviewDocument
    let revision = Revision()
    let markdown: RemotePath
    let deadline: ContinuousClock.Instant
    var expired: Bool { Task.isCancelled || ContinuousClock.now >= deadline }
    private var remaining = 600_000
    private var outputBudget = 8 << 20
    private let offsets: [Int32]
    private var lineStarts: [Int32] = [0]
    var frames: [Frame] = []
    var blocks: [Document.Block] = []
    var images: [PreviewImage] = []
    var spans: [(MD_SPANTYPE, Document.Style, PreviewLink)] = []
    private var style: Document.Style = []
    private var link: PreviewLink = .none
    private var image: (depth: Int, path: RemotePath?, link: PreviewLink, sourcePosition: Int)?
    private var alt = ""

    init(_ markdown: RemotePath, source: String, budget: Duration) {
        deadline = .now + max(budget, .zero)
        self.markdown = markdown
        var positions = [Int32]()
        positions.reserveCapacity(source.utf8.count + 1)
        var offset: Int32 = 0
        var previous: UInt8 = 0
        for byte in source.utf8 {
            positions.append(offset)
            if byte >= 240 { offset += 2 }
            else if byte & 192 != 128 { offset += 1 }
            if byte == 10 && previous == 13 { lineStarts[lineStarts.count - 1] = offset }
            else if byte == 10 || byte == 13 { lineStarts.append(offset) }
            previous = byte
        }
        positions.append(offset)
        offsets = positions
    }

    private func consume(_ bytes: Int = 0) -> Bool {
        remaining -= 1
        outputBudget -= bytes
        return remaining >= 0 && outputBudget >= 0 && !expired
    }

    func enter(_ type: MD_BLOCKTYPE, _ detail: UnsafeMutableRawPointer?, _ context: PreviewContext) -> Int32 {
        guard consume(), frames.count < 64, context.start <= context.end,
              Int(context.end) < offsets.count else { return 1 }
        let range = Int(offsets[Int(context.start)])..<Int(offsets[Int(context.end)])
        let kind: Document.Kind
        var language: String?
        switch type {
        case MD_BLOCK_DOC, MD_BLOCK_HTML: return 0
        case MD_BLOCK_H: kind = .heading(Int(detail!.load(as: MD_BLOCK_H_DETAIL.self).level))
        case MD_BLOCK_P: kind = .paragraph
        case MD_BLOCK_HR: kind = .rule
        case MD_BLOCK_QUOTE: kind = .quote
        case MD_BLOCK_UL: kind = .unorderedList
        case MD_BLOCK_OL: kind = .orderedList(start: Int(detail!.load(as: MD_BLOCK_OL_DETAIL.self).start))
        case MD_BLOCK_LI:
            let item = detail!.load(as: MD_BLOCK_LI_DETAIL.self)
            kind = .item(item.is_task == 0 ? nil : item.task_mark != 32)
        case MD_BLOCK_ADMONITION:
            let name = decode(detail!.load(as: MD_BLOCK_ADMONITION_DETAIL.self).type)
            guard let alert = Document.Alert(rawValue: name) else { return 1 }
            kind = .alert(alert)
        case MD_BLOCK_CODE:
            let value = decode(detail!.load(as: MD_BLOCK_CODE_DETAIL.self).lang, nul: "�")
            language = value.isEmpty ? nil : value
            kind = .code
        case MD_BLOCK_TABLE: kind = .table(columns: Int(detail!.load(as: MD_BLOCK_TABLE_DETAIL.self).col_count))
        case MD_BLOCK_THEAD: kind = .header
        case MD_BLOCK_TBODY: kind = .body
        case MD_BLOCK_TR: kind = .row
        case MD_BLOCK_TH, MD_BLOCK_TD:
            switch detail!.load(as: MD_BLOCK_TD_DETAIL.self).align {
            case MD_ALIGN_LEFT: kind = .cell(.left)
            case MD_ALIGN_RIGHT: kind = .cell(.right)
            case MD_ALIGN_CENTER: kind = .cell(.center)
            default: kind = .cell(.natural)
            }
        default: return 1
        }
        let frame = Frame(kind, range)
        frame.language = language
        if type == MD_BLOCK_CODE {
            frame.fenced = detail!.load(as: MD_BLOCK_CODE_DETAIL.self).fence_char != 0
        }
        frames.append(frame)
        return 0
    }

    func leave(_ type: MD_BLOCKTYPE, _ context: PreviewContext) -> Int32 {
        if type == MD_BLOCK_DOC || type == MD_BLOCK_HTML { return 0 }
        guard !expired, let frame = frames.popLast(), Int(context.end) < offsets.count else { return 1 }
        frame.extend(to: Int(offsets[Int(context.end)]))
        if type == MD_BLOCK_CODE {
            let first = lineStarts.floorIndex(at: frame.block.source.lowerBound, start: Int.init) ?? 0
            let starts = lineStarts.dropFirst(first + (frame.fenced ? 1 : 0))
            // An empty block has no line of its own in the source. Use its fence.
            let own = frame.breaks.isEmpty ? [Int32(frame.block.source.lowerBound)] : starts
            frame.block.code = .init(language: frame.language, text: frame.code, breaks: frame.breaks, starts: own)
        }
        if let parent = frames.last {
            parent.extend(to: frame.block.source.upperBound)
            parent.block.children.append(frame.block)
        } else {
            blocks.append(frame.block)
        }
        return 0
    }

    func open(_ type: MD_SPANTYPE, _ detail: UnsafeMutableRawPointer?, _ context: PreviewContext) -> Int32 {
        guard consume(), frames.count + spans.count < 64 else { return 1 }
        spans.append((type, style, link))
        switch type {
        case MD_SPAN_EM: style.insert(.emphasis)
        case MD_SPAN_STRONG: style.insert(.strong)
        case MD_SPAN_DEL: style.insert(.strike)
        case MD_SPAN_CODE: style.insert(.code)
        case MD_SPAN_A:
            let href = detail!.load(as: MD_SPAN_A_DETAIL.self).href
            guard consume(Int(href.size)) else { return 1 }
            link = .init(decode(href), revision: revision)
        case MD_SPAN_IMG where image == nil:
            let source = detail!.load(as: MD_SPAN_IMG_DETAIL.self).src
            guard consume(Int(source.size) + markdown.bytes.count) else { return 1 }
            guard Int(context.start) < offsets.count else { return 1 }
            image = (spans.count, PreviewImage.resolve(decode(source, image: true), at: markdown),
                     link, Int(offsets[Int(context.start)]))
        default: break
        }
        return 0
    }

    func close(_ type: MD_SPANTYPE) -> Int32 {
        guard !expired, let previous = spans.popLast(), previous.0 == type else { return 1 }
        style = previous.1
        link = previous.2
        if let image, image.depth == spans.count + 1 {
            let text = alt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let occurrence = PreviewImage(alt: text.isEmpty ? nil : text, link: image.link,
                                          path: image.path, revision: revision)
            images.append(occurrence)
            frames.last?.block.runs.append(.init(text: text, style: style, link: link, image: occurrence,
                                                sourcePosition: image.sourcePosition))
            self.image = nil
            alt = ""
        }
        return 0
    }

    func append(_ type: MD_TEXTTYPE, _ bytes: UnsafePointer<CChar>?, _ count: Int,
                _ context: PreviewContext) -> Int32 {
        guard consume(count) else { return 1 }
        if type == MD_TEXT_HTML { return 0 }
        guard let frame = frames.last, Int(context.start) < offsets.count,
              Int(context.end) < offsets.count else { return 1 }
        frame.extend(to: Int(offsets[Int(context.end)]))
        let text: String
        switch type {
        case MD_TEXT_SOFTBR: text = " "
        case MD_TEXT_BR: text = "\n"
        case MD_TEXT_NULLCHAR: text = "�"
        case MD_TEXT_CODE:
            // Inline code may contain literal NULs without a separate event.
            let literal = string(bytes, count)
            text = literal.utf8.contains(0) ? literal.replacingOccurrences(of: "\0", with: "�") : literal
        case MD_TEXT_ENTITY: text = entity(bytes!, count, image: false)
        default: text = string(bytes, count)
        }
        if frame.block.kind == .code {
            let start = frame.code.utf8.count
            frame.code += text
            // MD4C ends every code line with a text event of its own.
            if text == "\n" || text == "\r" || text == "\r\n" { frame.breaks.append(start..<start + count) }
        }
        else if image != nil { alt += text }
        else {
            frame.block.runs.append(.init(text: text, style: style, link: link, image: nil,
                                          sourcePosition: Int(offsets[Int(context.start)])))
        }
        return 0
    }
}

private func string(_ bytes: UnsafePointer<CChar>?, _ count: Int) -> String {
    String(decoding: UnsafeRawBufferPointer(start: bytes, count: count), as: UTF8.self)
}

// Escapes have already been processed by MD4C. Only its entity segments
// are eligible for expansion, so neither \&amp; nor &amp;amp; is rescanned.
private func decode(_ attribute: MD_ATTRIBUTE, image: Bool = false, nul: String = "\0") -> String {
    var result = ""
    var index = 0
    while attribute.size > 0 && attribute.substr_offsets[index] < attribute.size {
        let start = Int(attribute.substr_offsets[index])
        let length = Int(attribute.substr_offsets[index + 1]) - start
        let bytes = attribute.text.advanced(by: start)
        if attribute.substr_types[index] == MD_TEXT_ENTITY {
            result += entity(bytes, length, image: image)
        } else if attribute.substr_types[index] == MD_TEXT_NULLCHAR {
            result += nul
        } else {
            result += string(bytes, length)
        }
        index += 1
    }
    return result
}

private func entity(_ bytes: UnsafePointer<CChar>, _ count: Int, image: Bool) -> String {
    let literal = string(bytes, count)
    if literal.hasPrefix("&#") {
        let hex = bytes[2] == 120 || bytes[2] == 88
        let digits = literal.dropFirst(hex ? 3 : 2).dropLast()
        guard let value = UInt32(digits, radix: hex ? 16 : 10),
              let scalar = Unicode.Scalar(value), value != 0 else { return image ? "\0" : "�" }
        return String(scalar)
    }
    guard let pair = entity_lookup(bytes, count)?.pointee.codepoints else { return literal }
    return [pair.0, pair.1].filter { $0 != 0 }.compactMap(Unicode.Scalar.init).map(String.init).joined()
}
