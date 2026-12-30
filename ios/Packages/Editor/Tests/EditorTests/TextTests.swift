import Drafts
import Editor
import Foundation
import Testing

@Test func lineEndings() throws {
    for original in ["", "\n", "\r\n", "á\n\n", "\u{feff}字\0", "um\r\ndois", "a\rb\n",
                     "um\r\r\ndois\r\ntrês\r\r\n", "x\r\r\n\r", "🙂\nando"] {
        let edit = try decode(original)
        #expect(edit.fileBytes == Data(original.utf8))
    }
    let windows = try decode("a\r\nb\nc\r\n")
    #expect(windows.text == "a\nb\nc")
    #expect(windows.crlf && windows.finalNewline)
    #expect(windows.fileBytes == Data("a\r\nb\r\nc\r\n".utf8))
    let unix = try decode("a\nb\r\nc")
    #expect(!unix.crlf && !unix.finalNewline)
    #expect(unix.fileBytes == Data("a\nb\nc".utf8))
}

private func decode(_ original: String) throws -> Edit {
    var buffer = TextBuffer()
    try buffer.begin(size: nil)
    for byte in original.utf8 { try buffer.append(Data([byte])) }
    return try buffer.finish(version: version(original))
}

func version(_ text: String, _ tag: UInt8 = 1) -> Version {
    Version(size: UInt64(text.utf8.count), seconds: Int64(tag), sha256: Data(repeating: tag, count: 32))
}
