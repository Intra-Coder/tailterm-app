import SwiftUI
import Combine
import WorkspaceLayout

@main
struct TailtermApp: App {
    @MainActor init() { _ = TransferStorage.shared }

    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            let env = ProcessInfo.processInfo.environment
            if let id = UUID(uuidString: env["TAILTERM_PROTECTION_TEST"] ?? ""),
               let step = DeviceCheckpoint(rawValue: env["TAILTERM_CHECKPOINT"] ?? "") {
                SimulatorProbe(id: id, step: step, reopen: env["TAILTERM_REOPEN"] != nil)
            } else if ProcessInfo.processInfo.arguments.contains("-sample-seed-question") {
                SeedQuestionExample()
            } else if ProcessInfo.processInfo.arguments.contains("-sample-preview") { PreviewExample()
            } else {
                protectedWorkspace
            }
            #else
            protectedWorkspace
            #endif
        }
    }
    @Environment(\.scenePhase) private var phase

    private var protectedWorkspace: some View {
        WorkspaceWindow()
            .task {
                #if DEBUG
                if NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                    return
                }
                #endif
                await DeviceEvents.shared.start()
            }
            .onChange(of: phase) { _, value in
                if value == .active { DeviceEvents.shared.changed() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                DeviceEvents.shared.changed()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                DeviceEvents.shared.changed(locking: true)
            }
            .editorExampleRoute()
            .onReceive(NotificationCenter.default.publisher(for: .deviceStorageChanged)) { _ in
                DeviceEvents.shared.changed()
            }
    }
}

struct WorkspaceWindow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.colorScheme) private var scheme
    #if DEBUG
    private let environment = ProcessInfo.processInfo.environment

    private var theme: ColorScheme? {
        switch environment["TAILTERM_THEME"] {
        case "light": .light
        case "dark": .dark
        default: nil
        }
    }

    #else
    private let theme: ColorScheme? = nil
    #endif

    var body: some View {
        GeometryReader { window in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-sample-transfers") { TransferSample() } else
            // Render the design widths inside a real iPad simulator, even on a mini.
            // Scaling is applied after layout and never changes the measured grid.
            if let value = environment["TAILTERM_WIDTH"], let points = Int(value), (320...1366).contains(points) {
                let width = CGFloat(points)
                let list = ProcessInfo.processInfo.arguments.contains { ["-sample-machines", "-sample-connections"].contains($0) }
                WorkspaceView(page: list ? .machines : .files(1, fromSession: true), compact: points <= 500, theme: theme)
                    .environment(\.horizontalSizeClass, points <= 500 ? .compact : .regular)
                    .frame(width: width, height: window.size.height)
                    .scaleEffect(min(1, window.size.width / width))
                    .frame(width: window.size.width, height: window.size.height)
            } else {
                workspace
            }
            #else
            workspace
            #endif

            // A single strip covers all navigation bars, including the terminal's.
            Color("Surface")
                .frame(width: window.size.width, height: window.safeAreaInsets.top)
                .offset(y: -window.safeAreaInsets.top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #if DEBUG
        .environment(\.dynamicTypeSize, ProcessInfo.processInfo.arguments.contains("-large-sample") ? .accessibility5 : typeSize)
        #endif
        .ignoresSafeArea(.keyboard)
        .background(Color("Surface").ignoresSafeArea())
        .tint((scheme == .dark ? WorkspacePalette.dark : .light).color(.primary))
    }

    private var workspace: some View {
        WorkspaceView(page: .machines, compact: sizeClass == .compact || UIDevice.current.userInterfaceIdiom == .phone, theme: theme)
    }
}

extension WorkspacePalette {
    func color(_ role: Role) -> Color {
        let argb = self[role]
        return Color(.sRGB, red: Double(argb >> 16 & 255) / 255,
                     green: Double(argb >> 8 & 255) / 255, blue: Double(argb & 255) / 255)
    }
}
