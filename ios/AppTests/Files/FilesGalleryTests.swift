#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import class Directory.MachineDirectory
import WorkspaceLayout
@testable import Machines
import SwiftUI
import XCTest
@testable import Tailterm

/// Draws the pages of Files that the interface tests do not reach, and looks at the drawing itself.
@MainActor
final class FilesGalleryTests: XCTestCase {
    func testReopeningPathSelectsTheEntireFolder() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        for _ in 0..<2 {
            let field = PathInput()
            field.text = "/demo"
            field.frame = CGRect(x: 0, y: 80, width: 240, height: 44)
            parent.view.addSubview(field)
            let deadline = ContinuousClock.now + .seconds(2)
            while !field.isFirstResponder && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(field.isFirstResponder)
            let range = try XCTUnwrap(field.selectedTextRange)
            XCTAssertTrue(field.text(in: range) == field.text)
            field.insertText("~/Documentos")
            XCTAssertTrue(field.text == "~/Documentos")
            field.removeFromSuperview()
        }
    }

    /// Use the real view and its model. Only the Machine and the key are invented.
    func testVisitAtLargestTypeAndIdleMismatch() async throws {
        let machine = Machine(manual: "aurora")
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        tree["/demo/Documentos"] = .folder
        tree["/demo/Notas da semana.txt"] = .link(Array("Documentos/Notas.txt".utf8))
        tree["/demo/Documentos/Notas.txt"] = .file([1, 2, 3])
        access.transport.script.files = tree
        let login = FilesLogin(machine: machine, access: access)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        let page = NavigationStack { FilesView(model: model, login: login.window, stack: false, close: {}, machines: {}) }
        try await draw("files-large", .light, page.environment(\.dynamicTypeSize, .accessibility5))
        XCTAssertEqual(model.rows.count, 2)
        try await draw("files-dark", .dark, page)
        let file = try XCTUnwrap(model.rows.last)
        let folder = try XCTUnwrap(model.state.folder)
        await model.perform(.open(file.entry, in: folder))
        let details = try XCTUnwrap(model.details)
        try await draw("files-large-details", .light, FileDetails(intent: details.intent)
            .environment(\.dynamicTypeSize, .accessibility5))
        model.details = nil
        tree.fail("/demo/Documentos", .permission)
        let first = try XCTUnwrap(model.rows.first)
        await model.perform(.open(first.entry, in: folder))
        try await draw("files-large-error", .light, page.environment(\.dynamicTypeSize, .accessibility5))
        await model.perform(.editPath)
        model.input = "/falta"
        await model.perform(.jump(model.input))
        try await draw("files-large-jump", .light, page.environment(\.dynamicTypeSize, .accessibility5))
        XCTAssertNotNil(model.state.field?.error)
        await model.perform(.dismissPath)
        let connection = try XCTUnwrap(access.transport.connections.first)
        connection.present(FakeKey.b, rekey: true)
        let deadline = ContinuousClock.now + .seconds(4)
        while model.state.phase != .ended(.identityMismatch), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(model.canNavigate)
        XCTAssertFalse(model.state.canReconnect)
        guard case .mismatch(let mismatch) = login.window.sheet else { return XCTFail("Missing warning") }
        XCTAssertTrue(mismatch.wasOpen)
        try await draw("files-mismatch", .light, IdentityMismatchSheet(mismatch: mismatch, example: .init(), close: {}))
        let directory = MachineDirectory { _ in
            #"{"Self":{"OS":"linux","DNSName":"aurora.example."}}"#
        }
        let discovery = try await directory.discover(seeds: ["aurora"])
        let reported = Machine(try XCTUnwrap(discovery.machines.first))
        try await draw("files-mismatch-list", .light, IdentityMismatchSheet(
            mismatch: .init(machine: reported, key: mismatch.key, wasOpen: true), example: .init(), close: {}))
    }

    /// The folder and the path field failed: each shows its own error, and only the folder has a retry.
    func testFolderAndPathErrorsTogether() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        for name in ["Documentos", "Imagens", "Reservada"] { tree["/dados/" + name] = .folder }
        tree.fail(".", .permission)
        tree.fail("/dados/Reservada", .permission)
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ done: () -> Bool) async throws {
            while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done())
        }
        await model.perform(.start)
        await model.perform(.editPath)
        await model.perform(.jump("/dados"))
        try await wait { model.rows.count == 3 }
        let locked = try XCTUnwrap(model.rows.last)
        await model.perform(.open(locked.entry, in: try XCTUnwrap(model.state.folder)))
        await model.perform(.editPath)
        try await wait { model.state.field != nil }
        model.input = "~"
        await model.perform(.jump("~"))
        try await wait { model.state.field?.error != nil && model.state.phase == .ready }
        XCTAssertNotNil(model.state.failure)
        let page = NavigationStack { FilesView(model: model, login: login.window, stack: false, close: {}, machines: {}) }
        try await draw("files-two-errors", .light, page)
    }

    /// The notice that sends the owner to the list, over the folder that was open.
    func testChoosingTheMachineOverAFolder() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        for name in ["Documentos", "Imagens", "Projetos"] { tree["/demo/" + name] = .folder }
        access.transport.script.files = tree
        let directory = MachineDirectory { _ in #"{"Self":{"OS":"linux","DNSName":"aurora.exemplo.ts.net."}}"# }
        let discovery = try await directory.discover(seeds: ["aurora"])
        let machine = Machine(try XCTUnwrap(discovery.machines.first))
        let unsure = LockedFlag(false)
        let login = FilesLogin(machine: machine, access: access, reopening: { _ in unsure.value ? .choose : .open(machine) })
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ phase: BrowserState.Phase) async throws {
            while model.state.phase != phase, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.state.phase, phase)
        }
        await model.perform(.start)
        try await wait(.ready)
        access.transport.connections.first?.end(.dropped)
        try await wait(.ended(.dropped))
        unsure.value = true
        await model.perform(.reconnect)
        try await wait(.ended(.chooseMachine))
        XCTAssertEqual(model.rows.count, 3)
        let page = NavigationStack { FilesView(model: model, login: login.window, stack: false, close: {}, machines: {}) }
        try await draw("files-choose", .light, page)
        try await draw("files-dark-choose", .dark, page)
        try await draw("files-large-choose", .light, page.environment(\.dynamicTypeSize, .accessibility5))
    }

    func testReconnectingWithAVisibleFolder() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        tree["/demo/Documentos"] = .folder
        // Without the marker, this one reads as "contratotxt.pdf".
        tree["/demo/contrato\u{202E}fdp.txt"] = .file([1])
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        let page = NavigationStack { FilesView(model: model, login: login.window, stack: false, close: {}, machines: {}) }
        let deadline = ContinuousClock.now + .seconds(8)
        func wait(_ phase: BrowserState.Phase) async throws {
            while model.state.phase != phase, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(model.state.phase, phase)
        }
        try await wait(.ready)
        try await draw("files-invisible", .light, page)
        access.transport.connections.first?.end(.dropped)
        try await wait(.ended(.dropped))
        try await draw("files-dark-drop", .dark, page)
        access.failure = .loginRefused
        await model.perform(.reconnect)
        try await wait(.ended(.refused))
        try await draw("files-long", .light, page)
        try await drawWide("files-long-wide", page)
        access.failure = nil
        access.transport.script.trusted = {
            $0.banner("# Tailscale SSH requires an additional check.\n# To authenticate, visit: https://login.tailscale.com/a/exemplo\n")
        }
        model.send(.reconnect)
        try await wait(.waiting(.approval))
        guard case .approval(let shown) = login.window.sheet else { return XCTFail("Missing Approval page") }
        login.window.close(shown)
        try await drawWide("files-approval-wide", page)
        try await draw("files-large-approval", .light, page.environment(\.dynamicTypeSize, .accessibility5))
        XCTAssertEqual(model.rows.count, 2)
        await model.perform(.cancelWait)
    }

    /// Looks at the drawing itself: a bar that takes no touch has nothing in the colour of what does.
    func testADisabledPathBarLooksDisabled() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/dados/Documentos")
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        let deadline = ContinuousClock.now + .seconds(8)
        while model.state.phase != .ready, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.state.trail.count, 3)
        for (style, palette) in [(UIUserInterfaceStyle.light, WorkspacePalette.light), (.dark, .dark)] {
            let bar = FilesPathBar(model: model, palette: palette).background(Color("Surface"))
                .tint(palette.color(.primary))
            let primary = Pixel(palette.color(.primary)), muted = Pixel(palette.color(.onSurfaceVariant))
            let on = try await pixels(of: bar, style, showing: primary)
            XCTAssertGreaterThan(count(primary, in: on), 40, "The bar was not drawn")
            // The name of the open folder is still there to read.
            let off = try await pixels(of: bar.disabled(true), style, showing: muted)
            XCTAssertGreaterThan(count(muted, in: off), 40, "The bar was not drawn")
            XCTAssertEqual(count(primary, in: off), 0)
        }
    }

    private struct Pixel {
        var red = 0, green = 0, blue = 0
        init(_ bytes: ArraySlice<UInt8>) {
            let first = bytes.startIndex
            red = Int(bytes[first])
            green = Int(bytes[first + 1])
            blue = Int(bytes[first + 2])
        }
        init(_ color: Color) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
            red = Int(r * 255)
            green = Int(g * 255)
            blue = Int(b * 255)
        }
        func isClose(to other: Pixel) -> Bool {
            if abs(red - other.red) > 16 { return false }
            if abs(green - other.green) > 16 { return false }
            return abs(blue - other.blue) <= 16
        }
    }

    private func count(_ color: Pixel, in pixels: [Pixel]) -> Int {
        pixels.count { $0.isClose(to: color) }
    }

    /// Every pixel of a bar as wide as the smallest window, in sRGB, as soon as it shows this colour.
    private func pixels(of view: some View, _ style: UIUserInterfaceStyle, showing color: Pixel) async throws -> [Pixel] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.frame(width: 320, height: 60)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).ignoresSafeArea())
        window.isHidden = false
        defer { window.isHidden = true }
        let deadline = ContinuousClock.now + .seconds(8)
        while true {
            let drawn = try pixels(of: window)
            if count(color, in: drawn) > 40 || ContinuousClock.now >= deadline { return drawn }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Drawn from the whole window and cut to the bar.
    private func pixels(of window: UIWindow) throws -> [Pixel] {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 60)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.preferredRange = .standard
        let drawing = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            // An early try may draw nothing. The caller asks again, and checks the colours.
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let image = try XCTUnwrap(drawing.cgImage)
        let width: Int = image.width, height: Int = image.height, row: Int = width * 4
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = try XCTUnwrap(context.data)
        let bytes = [UInt8](UnsafeRawBufferPointer(start: data, count: row * height))
        var result: [Pixel] = []
        result.reserveCapacity(width * height)
        for start in stride(from: 0, to: bytes.count, by: 4) { result.append(Pixel(bytes[start..<(start + 4)])) }
        return result
    }

    /// Ver máquinas asks for the focus before the sidebar with the list is on the screen.
    func testChoosingRequestsListTitleFocusAndTheListConsumesIt() async throws {
        let window = MachinesWindow()
        let rows = (1...9).map { Machine(manual: "aurora\($0).exemplo.ts.net") }
        let state = MachineListState(phase: .ready, seedIssues: [], source: nil, age: nil, machines: rows, added: rows, recent: [],
                                     nameless: 0, manualCondition: .intact, unfinished: [])
        window.state = state
        window.browser.openSearch(in: state)
        window.returningFromFiles = "aurora.exemplo.ts.net"
        window.browser.search("aur")
        XCTAssertEqual(window.browser.query, "aur")
        window.choose()
        XCTAssertNil(window.returningFromFiles, "The Machine in doubt would take the focus")
        XCTAssertNil(window.browser.query, "The search may hide one of the homonyms")
        XCTAssertNil(window.focus, "The page that led here is still sliding away")
        window.arrive()
        XCTAssertEqual(window.focus, MachinesWindow.title)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let screen = UIWindow(windowScene: scene)
        screen.rootViewController = UIHostingController(rootView: NavigationStack {
            MachinesView(window: window, selected: nil, connected: nil, shown: nil, inDoubt: false, open: { _ in }, connect: { _ in }, files: { _ in }, goBack: { _ in })
        })
        screen.isHidden = false
        defer { screen.isHidden = true }
        let deadline = ContinuousClock.now + .seconds(8)
        while window.focus != nil, ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNil(window.focus, "The list never consumed the focus request")
    }

    /// Looks at the drawing itself: nothing to the right of the last letter of a broken line.
    func testABrokenNameGetsNoHyphen() throws {
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let label = NameLines()
        label.show("Documentos", font: font, limit: 2, color: .black)
        let width = ("Documen" as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 12
        label.frame = CGRect(origin: .zero, size: CGSize(width: width, height: label.sizeThatFits(CGSize(width: width, height: 0)).height))
        label.layoutIfNeeded()
        let lines = try XCTUnwrap(label.text).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines.joined(), "Documentos")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = try XCTUnwrap(UIGraphicsImageRenderer(bounds: label.bounds, format: format)
            .image { label.layer.render(in: $0.cgContext) }.cgImage)
        let columns = image.width, rows = Int(font.lineHeight)
        var pixels = [UInt8](repeating: 0, count: columns * image.height * 4)
        pixels.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: columns, height: image.height, bitsPerComponent: 8, bytesPerRow: columns * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: columns, height: image.height))
        }
        let ink = (0..<columns).last { x in (0..<rows).contains { pixels[($0 * columns + x) * 4 + 3] > 60 } }
        let end = (lines[0] as NSString).size(withAttributes: [.font: font]).width
        XCTAssertGreaterThan(try XCTUnwrap(ink), Int(end) / 2, "Nothing was drawn")
        XCTAssertLessThanOrEqual(try XCTUnwrap(ink), Int(end) + 2)
    }

    /// The names and the path field of the real screen, at the normal and at the largest size.
    func testNamesAndSelectionHandlesAtEverySize() async throws {
        let access = TestAccess()
        let tree = FakeFiles(home: "/demo")
        // Two full rows in a row: one that outgrows its height runs into the other.
        tree["/Documentos"] = .folder
        tree["/Documentos/Notas.txt"] = .file([1])
        for name in ["Notas da semana.txt", "Notas da reunião.txt"] {
            tree["/demo/" + name] = .link(Array("../Documentos/Notas.txt".utf8))
        }
        access.transport.script.files = tree
        let login = FilesLogin(machine: Machine(manual: "aurora"), access: access)
        let target = Target(machine: try XCTUnwrap(MachineID("aurora")), loginUser: "demo", mark: nil)
        let model = FilesModel(target: target) { _, report in await login.open(report: report) }
        defer { model.close() }
        await model.perform(.start)
        await model.perform(.editPath)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        var widths: [CGFloat] = []
        for size in [DynamicTypeSize.large, .accessibility5] {
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                FilesView(model: model, login: login.window, stack: false, close: {}, machines: {})
            }.environment(\.dynamicTypeSize, size))
            window.isHidden = false
            defer { window.isHidden = true }
            let deadline = ContinuousClock.now + .seconds(4)
            func find<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
                (view as? V).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) }
            }
            var fields: [PathInput] = [], names: [NameLines] = []
            while fields.isEmpty || names.count < 4, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                fields = find(PathInput.self, in: window)
                names = find(NameLines.self, in: window)
            }
            window.layoutIfNeeded()
            // Names and details in the order of the screen. None may run into the next one.
            let frames = names.map { $0.convert($0.bounds, to: window) }.sorted { $0.minY < $1.minY }
            XCTAssertGreaterThanOrEqual(frames.count, 4)
            for (above, below) in zip(frames, frames.dropFirst()) { XCTAssertLessThanOrEqual(above.maxY, below.minY + 1) }
            for name in names {
                let full = try XCTUnwrap(name.accessibilityLabel)
                XCTAssertGreaterThanOrEqual(name.bounds.height + 1, name.sizeThatFits(name.bounds.size).height, "Cut: \(full)")
                guard full.hasPrefix("Notas") else { continue }
                XCTAssertEqual(name.text?.replacingOccurrences(of: "\n", with: " "), full, "The whole name fits two lines")
            }
            let field = try XCTUnwrap(fields.first)
            let line = try XCTUnwrap(field.font).lineHeight
            XCTAssertGreaterThanOrEqual((field.bounds.height - line) / 2, 14)
            XCTAssertEqual(field.borderStyle, .none)
            widths.append(field.bounds.width)
            XCTAssertGreaterThanOrEqual(field.textRect(forBounds: field.bounds).minX, 8)
        }
        // The icons at its sides grow with the text and take their room from it.
        XCTAssertLessThan(widths[1], widths[0])
    }

    private func draw(_ name: String, _ style: UIUserInterfaceStyle, _ view: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.background(Color("Surface"))
            .tint((style == .dark ? WorkspacePalette.dark : .light).color(.primary)))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(150))
        attach(name, UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        })
    }

    private func attach(_ name: String, _ image: UIImage) {
        let item = XCTAttachment(image: image)
        item.name = "TTExample-gallery-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    /// The hosted view uses the two dimensions of this simulator in landscape
    /// order, independent of the test runner's device orientation.
    private func drawWide(_ name: String, _ page: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: page.tint(WorkspacePalette.light.color(.primary)))
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.view.frame = CGRect(x: 0, y: 0, width: max(window.bounds.width, window.bounds.height),
                                 height: min(window.bounds.width, window.bounds.height))
        host.didMove(toParent: parent)
        try await Task.sleep(for: .milliseconds(200))
        attach(name, UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
            XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
        })
    }
}
#endif
