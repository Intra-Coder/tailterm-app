import Foundation
import Testing
import Transfers

@Test func thumbnailRoundsTheShorterSideUpBeforeCheckingBudget() throws {
    for (width, height) in [(6000, 4000), (5472, 3648), (7008, 4672), (8256, 5504)] {
        for (w, h) in [(width, height), (height, width)] {
            let frame = try TransferImageLimits.Dimensions(width: w, height: h)
            let side = try #require(frame.thumbnailSide(viewportWidth: 2800, viewportHeight: 2000))
            #expect(side == 3546)
            let shorter = Int(ceil(Double(side) * Double(min(w, h)) / Double(max(w, h))))
            #expect(side * shorter <= 8_388_608)
            let nextShorter = Int(ceil(Double(side + 1) * Double(min(w, h)) / Double(max(w, h))))
            #expect((side + 1) * nextShorter > 8_388_608)
        }
    }
}

@Test func onePixelStripsKeepTheirWidthOrHeight() throws {
    for (w, h) in [(1, 16_384), (16_384, 1)] {
        let frame = try TransferImageLimits.Dimensions(width: w, height: h)
        #expect(frame.thumbnailSide(viewportWidth: 2800, viewportHeight: 2000) == 4096)
    }
}

@Test func limitsSourceSideIndependently() throws {
    _ = try TransferImageLimits.Dimensions(width: 16_384, height: 1)
    #expect(throws: TransferImageLimits.Failure.exceedsLimits) {
        try TransferImageLimits.Dimensions(width: 16_385, height: 1)
    }
}

@Test func limitsSourcePixelsIndependently() throws {
    _ = try TransferImageLimits.Dimensions(width: 8000, height: 8000)
    #expect(throws: TransferImageLimits.Failure.exceedsLimits) {
        try TransferImageLimits.Dimensions(width: 8001, height: 8000)
    }
}

@Test func limitsEncodedBytesIndependently() throws {
    let edge = 128 * 1024 * 1024
    try TransferImageLimits.checkFileSize(edge)
    #expect(throws: TransferImageLimits.Failure.exceedsLimits) {
        try TransferImageLimits.checkFileSize(edge + 1)
    }
}

@Test func rejectsZeroWidthOrHeightIndependently() {
    for (w, h) in [(0, 1), (1, 0)] {
        #expect(throws: TransferImageLimits.Failure.cannotOpen) {
            try TransferImageLimits.Dimensions(width: w, height: h)
        }
    }
}

@Test func exifTranspositionFitsTheOrientedRaster() throws {
    let frame = try TransferImageLimits.Dimensions(width: 6000, height: 4000)
    for exif in 1...8 {
        let side = frame.thumbnailSide(viewportWidth: 300, viewportHeight: 100, exif: exif)
        #expect(side == (exif < 5 ? 750 : 500))
    }
}

@Test func gifAtFrameLimitAnimatesAndOneMoreKeepsFirst() throws {
    let lastAnimated = gifFrames(repeating: 1024)
    let animation = try TransferGIF(lastAnimated)
    #expect(animation.frameCount == 1024)
    #expect(animation.data == lastAnimated)

    let first = try TransferGIF(gifFrames(repeating: 1025))
    #expect(first.frameCount == 1)
    #expect(first.data == gifFrames(repeating: 1))
}

@Test func gifScreenRecordingHasNoAggregatePixelLimit() throws {
    let recording = gifFrames(repeating: 100, canvasWidth: 1920, canvasHeight: 1080)
    let opened = try TransferGIF(recording)
    #expect(opened.frameCount == 100)
    #expect(opened.data == recording)
}

@Test func gifKeepsCompleteFramesWithAnOptionalTrailer() throws {
    let original = gifFrames(repeating: 2)
    for variant in [original + Data([0, 0x2C, 0, 0]), Data(original.dropLast()), Data(original.dropLast()) + Data([0x2C, 0])] {
        let recovered = try TransferGIF(variant)
        #expect(recovered.data == original)
        #expect(recovered.frameCount == 2)
    }
}

@Test func gifChecksEachFrameSeparatelyFromItsCanvas() throws {
    var gif = Data(gifFrames(repeating: 1).dropLast())
    gif.append(gifFrame(width: 8001, height: 8000))
    gif.append(0x3B)
    #expect(throws: TransferImageLimits.Failure.exceedsLimits) { try TransferGIF(gif) }
}

private func gifFrames(repeating count: Int, canvasWidth: Int = 1, canvasHeight: Int = 1) -> Data {
    var data = Data("GIF89a".utf8)
    data.append(contentsOf: gifWord(canvasWidth) + gifWord(canvasHeight) + [0x80, 0, 0])
    data.append(contentsOf: [0, 0, 0, 255, 255, 255])
    // The trailer byte can also occur inside an extension.
    data.append(contentsOf: [0x21, 0xFE, 3, 0x41, 0x3B, 0x42, 0])
    for _ in 0..<count { data.append(gifFrame(width: 1, height: 1)) }
    data.append(0x3B)
    return data
}

private func gifFrame(width: Int, height: Int) -> Data {
    // Delay of one tenth of a second and one LZW-encoded pixel.
    var frame = Data([0x21, 0xF9, 4, 0, 10, 0, 0, 0, 0x2C, 0, 0, 0, 0])
    frame.append(contentsOf: gifWord(width) + gifWord(height) + [0, 2, 2, 0x44, 0x01, 0])
    return frame
}

private func gifWord(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value), UInt8(value >> 8)]
}

@Test func pngPreflightChecksDeclaredDimensionsBeforePixels() throws {
    // The full IHDR declares dimensions of 20,000 by 20,000.
    let header = Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
                       0, 0, 78, 32, 0, 0, 78, 32, 8, 6, 0, 0, 0, 227, 112, 70, 57])
    #expect(throws: TransferImageLimits.Failure.exceedsLimits) {
        try TransferImageLimits.checkPNGHeader(header)
    }
    #expect(throws: TransferImageLimits.Failure.cannotOpen) {
        try TransferImageLimits.checkPNGHeader(header.prefix(24))
    }
    try TransferImageLimits.checkPNGHeader(Data("GIF89a".utf8))
}
