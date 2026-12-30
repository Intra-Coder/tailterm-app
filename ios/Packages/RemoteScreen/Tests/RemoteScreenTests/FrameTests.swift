import Testing
@testable import RemoteScreen

func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ encoding: Int = 0) -> Bytes {
    u16(x) + u16(y) + u16(w) + u16(h) + u32(encoding)
}

func raw(_ w: Int, _ h: Int, _ rgb: [UInt32]) -> Bytes {
    rect(0, 0, w, h) + rgb.flatMap { u32(Int($0 | 0x7f000000)).reversed() }
}

func update(_ rects: Bytes...) -> Bytes { [0, 0] + u16(rects.count) + rects.flatMap { $0 } }

func frame(_ w: Int, _ h: Int, _ rgb: [UInt32]) -> ScreenEvent {
    .frame(ScreenFrame(width: w, height: h, pixels: rgb.map { $0 | 0xff000000 }))
}

@Test func kotlinFramesAndClientSetup() async {
    let peer = Peer(success + setup(name: 3) + [65, 66, 67], chunk: 3)
    let screen = RemoteScreen(link: peer)
    async let run: Void = screen.start()
    #expect(await screen.next() == .passwordRequired)
    await submit(screen)
    #expect(await screen.next() == .connected(width: 4, height: 3))
    let setupBytes = authenticated + [0, 0, 0, 0] + format + hex("02000002000000000000000103000000000000040003")
    #expect(await peer.output == setupBytes)
    let first: [UInt32] = [
        0x102030, 0x405060, 0x708090, 0xa0b0c0,
        0x010203, 0x040506, 0x070809, 0x0a0b0c,
        0x111213, 0x141516, 0x171819, 0x1a1b1c,
    ]
    await peer.feed(update(raw(4, 3, first)))
    let delivered = await screen.next()
    let incremental = hex("03010000000000040003")
    await peer.waitForOutput(6)
    #expect(await peer.output == setupBytes + incremental)
    let second = update(raw(2, 2, [0xffffff, 0x123456, 0xabcdef, 0x0000ff]), rect(2, 0, 2, 1, 1) + u32(0))
    await peer.feed(second)
    #expect(await screen.next() == frame(4, 3, [
        0xffffff, 0x123456, 0xffffff, 0x123456,
        0xabcdef, 0x0000ff, 0x070809, 0x0a0b0c,
        0x111213, 0x141516, 0x171819, 0x1a1b1c,
    ]))
    #expect(delivered == frame(4, 3, first))
    await screen.close()
    await run
}

@Test func copyOverlapsBothAxes() async {
    let rgb: [UInt32] = [0x112233, 0x445566, 0x778899]
    for (dx, dy) in [(1, 0), (0, 1)] {
        let w = 1 + 2 * dx
        let h = 1 + 2 * dy
        for reverse in [false, true] {
            let from = reverse ? u16(dx) + u16(dy) : u32(0)
            let copy = rect(reverse ? 0 : dx, reverse ? 0 : dy, w - dx, h - dy, 1) + from
            let (events, _) = await replay(success + setup(w, h) + update(raw(w, h, rgb), copy), expectFrame: true)
            let colors = reverse ? [rgb[1], rgb[2], rgb[2]] : [rgb[0], rgb[0], rgb[1]]
            #expect(events == [.connected(width: w, height: h), frame(w, h, colors), .closed(.dropped)])
        }
    }
}

@Test func serverInitLimits() async {
    for (w, h) in [(8192, 1024), (1, 8192)] {
        let (events, _) = await replay(success + setup(w, h, name: 4096) + Bytes(repeating: 65, count: 4096))
        #expect(events == [.connected(width: w, height: h), .closed(.dropped)])
    }
    var bad = [(0, 1), (8193, 1), (1, 0), (1, 8193), (8192, 1025), (4096, 2049), (65535, 65535)]
        .map { setup($0, $1) }
    bad += [setup(name: 4097), setup(name: 0xffffffff)]
    for (offset, value) in [(0, 7), (1, 0), (1, 33), (2, 2), (3, 0), (5, 0), (7, 0), (9, 0),
                            (10, 30), (11, 40), (12, 255)] {
        var invalid = format
        invalid[offset] = UInt8(value)
        bad.append(setup(pixels: invalid))
    }
    for header in bad {
        let (events, output) = await replay(success + header)
        #expect(events == [.closed(.protocolError)])
        #expect(output == authenticated)
    }
}

@Test func rectangleLimitsAndAtomicUpdates() async {
    let prefix = success + setup(2, 2)
    let connected = ScreenEvent.connected(width: 2, height: 2)
    let full = raw(2, 2, [1, 2, 3, 4])
    let valid = update(full, full, full, full)
    let (events, _) = await replay(prefix + valid, expectFrame: true)
    #expect(events == [connected, frame(2, 2, [1, 2, 3, 4]), .closed(.dropped)])
    let unsupported = await replay(prefix + update(full, rect(0, 0, 1, 1, -223)))
    #expect(unsupported.0 == [connected, .closed(.unsupportedEncoding(-223))])
    for bad in [
        rect(1, 0, 2, 1), rect(0, 1, 1, 2), rect(0, 0, 0, 1), rect(0, 0, 1, 0),
        rect(65535, 65535, 65535, 65535), rect(0, 0, 2, 1, 1) + u16(1) + u16(0),
        rect(0, 0, 1, 2, 1) + u32(1), rect(0, 0, 1, 1, 1) + u32(0xffffffff),
    ] {
        let rejected = await replay(prefix + update(full, bad))
        #expect(rejected.0 == [connected, .closed(.protocolError)])
    }
    let copy = rect(0, 0, 2, 2, 1) + u32(0)
    let excess = await replay(prefix + update(full, copy, full, copy, rect(0, 0, 1, 1)))
    #expect(excess.0 == [connected, .closed(.protocolError)])
}

@Test func discardBellAndBoundedCutText() async {
    let prefix = success + setup(1, 1)
    let connected = ScreenEvent.connected(width: 1, height: 1)
    let cut: Bytes = [3, 0, 0, 0]
    let allowed = cut + u32(65536) + Bytes(repeating: 90, count: 65536)
    let good = await replay(prefix + [2] + allowed + update(raw(1, 1, [9])), expectFrame: true)
    #expect(good.0 == [connected, frame(1, 1, [9]), .closed(.dropped)])
    for bad in [[1], [99], [255], cut + u32(65537), cut + u32(0xffffffff)] {
        let result = await replay(prefix + bad)
        #expect(result.0 == [connected, .closed(.protocolError)])
    }
}

@Test func rawChunkAcrossRows() async {
    let colors = (0..<4098).map { UInt32($0) }
    let bytes = success + setup(2049, 2) + update(raw(2049, 2, colors))
    let (events, _) = await replay(bytes, chunk: 253, expectFrame: true)
    #expect(events == [.connected(width: 2049, height: 2), frame(2049, 2, colors), .closed(.dropped)])
}
