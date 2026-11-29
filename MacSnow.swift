// --- MacSnow 1.1, Nov-2-2026 ---
// --- Began as functional Gemini slop (in the Brave browser lol) ---
// --- 1.0 was released on Oct 31, 1.1 includes a better GUI, MacOS 14+ support, snow refinements ---

import SwiftUI
import AppKit
import Combine
import CoreGraphics
import IOKit.ps

// --- 1. SNOWFLAKE DATA MODEL ---

struct Snowflake: Identifiable {
    let id = UUID()
    // 0 is the far plane, 1 the near one. Size, opacity, fall speed and how
    // far the air moves the flake all follow it, so the field reads as depth.
    var depth: CGFloat
    var initialY: CGFloat
    var speedMultiplier: CGFloat
    var seed: UInt64
    var type: Int

    var size: CGFloat { 4 + depth * 8 }
    var opacity: Double { 0.45 + Double(depth) * 0.5 }
    var parallax: CGFloat { 0.35 + depth * 0.65 }
}

struct FlakePose {
    var x: CGFloat
    var y: CGFloat
    var spin: Double
    var squash: CGFloat
}

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension Snowflake {

    // Every random trait of one trip down the screen comes from (seed, trip),
    // so each trip starts elsewhere and moves differently without keeping
    // per-frame state.
    // The dip peaks at 6 * parallax * 0.55 px/s; keep it under the slowest
    // fall (smallest speedMultiplier * 0.5 at the slider minimum) or flakes
    // float upward.
    func pose(fall: CGFloat, time: Double, wind: CGFloat, screen: CGSize) -> FlakePose {
        let span = screen.height + 60
        let trip = (fall / span).rounded(.down)
        var rng = SplitMix64(
            state: seed ^ (UInt64(bitPattern: Int64(trip)) &* 0x9E3779B97F4A7C15)
        )

        let startX = CGFloat.random(in: 0...1, using: &rng)
        let swayWidth = CGFloat.random(in: 6...16, using: &rng) * parallax
        let swayFreq1 = Double.random(in: 0.25...0.55, using: &rng)
        let swayFreq2 = Double.random(in: 0.7...1.3, using: &rng)
        let swayPhase1 = Double.random(in: 0...(2 * .pi), using: &rng)
        let swayPhase2 = Double.random(in: 0...(2 * .pi), using: &rng)
        let maxTilt = Double.random(in: 25...55, using: &rng) * .pi / 180
        let tiltFreq = Double.random(in: 0.6...1.4, using: &rng)
        let tiltPhase = Double.random(in: 0...(2 * .pi), using: &rng)
        let spinRate = Double.random(in: 4...14, using: &rng)
            * (Bool.random(using: &rng) ? 1 : -1)
        let spinStart = Double.random(in: 0...360, using: &rng)

        let swing = swayFreq1 * time + swayPhase1
        let sway = (0.65 * sin(swing) + 0.35 * sin(swayFreq2 * time + swayPhase2))
            * Double(swayWidth)
        let dip = 3 * Double(parallax) * cos(2 * swing)

        let wrapWidth = screen.width + 100
        var x = (startX * wrapWidth + wind * parallax + CGFloat(sway))
            .truncatingRemainder(dividingBy: wrapWidth)
        if x < 0 { x += wrapWidth }

        let tilt = maxTilt * sin(tiltFreq * time + tiltPhase)

        return FlakePose(
            x: x - 50,
            y: fall - trip * span - 30 + CGFloat(dip),
            spin: spinStart + spinRate * time,
            squash: CGFloat(cos(tilt))
        )
    }
}

// Breeze shared by every flake: a light steady drift plus two slow gusts.
// It returns the displacement, the integral of the wind speed, so flakes
// move continuously however long the app runs.
enum Wind {
    static func offset(at time: Double) -> CGFloat {
        let steady = 5 * time
        let gusts = -14 / 0.13 * cos(0.13 * time) - 6 / 0.47 * cos(0.47 * time + 1.3)
        return CGFloat(steady + gusts)
    }
}

// --- 2. GLOBAL CONTROLLER STATE ---

// Integrates speed over time, so a speed change leaves every flake where it is.
// Times are system uptime: a wall clock stepping back would make the phase
// negative and hide every flake above the screen.
struct FallClock {
    private var anchorTime: TimeInterval
    private var anchorPhase: Double = 0
    private var speed: Double

    init(speed: Double, now: TimeInterval) {
        self.speed = speed
        self.anchorTime = now
    }

    func phase(at time: TimeInterval) -> Double {
        anchorPhase + (time - anchorTime) * speed
    }

    mutating func setSpeed(_ newSpeed: Double, at time: TimeInterval) {
        anchorPhase = phase(at: time)
        anchorTime = time
        speed = newSpeed
    }
}

class SnowSettings: ObservableObject {
    private static let defaults = UserDefaults.standard

    @Published var speedMultiplier: Double {
        didSet {
            fallClock.setSpeed(speedMultiplier, at: ProcessInfo.processInfo.systemUptime)
            Self.defaults.set(speedMultiplier, forKey: "speedMultiplier")
        }
    }
    @Published var sizeMultiplier: Double {
        didSet { Self.defaults.set(sizeMultiplier, forKey: "sizeMultiplier") }
    }
    @Published var isSnowing: Bool = true
    @Published var isSavingPower: Bool = false
    @Published var behindWindows: Bool {
        didSet { Self.defaults.set(behindWindows, forKey: "behindWindows") }
    }

    private(set) var fallClock: FallClock

    init() {
        let defaults = Self.defaults
        defaults.register(defaults: [
            "speedMultiplier": 1.5,
            "sizeMultiplier": 1.0,
            "behindWindows": false
        ])

        let speed = defaults.double(forKey: "speedMultiplier")
        _speedMultiplier = Published(initialValue: speed)
        _sizeMultiplier = Published(initialValue: defaults.double(forKey: "sizeMultiplier"))
        _behindWindows = Published(initialValue: defaults.bool(forKey: "behindWindows"))
        fallClock = FallClock(speed: speed, now: ProcessInfo.processInfo.systemUptime)
    }
}

// --- 3. MAIN APPLICATION LIFECYCLE ---

@main
struct MacSnowApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

// --- 4. APP DELEGATE AND WINDOW MANAGEMENT ---

class AppDelegate: NSObject, NSApplicationDelegate {

    var snowWindows: [NSWindow] = []
    var controlWindow: NSWindow?

    var settingsObserver: AnyCancellable?
    var workspaceObserver: NSObjectProtocol?
    var screenObserver: NSObjectProtocol?
    var powerModeObserver: NSObjectProtocol?
    var powerSourceRunLoopSource: CFRunLoopSource?

    let settings = SnowSettings()

    func applicationDidFinishLaunching(_ notification: Notification) {

        rebuildSnowWindows()

        // Create control panel

        let controlBox = NSWindow(
            contentRect: NSRect(
                x: 150,
                y: 150,
                width: 320,
                height: 310
            ),
            styleMask: [
                .titled,
                .closable,
                .miniaturizable
            ],
            backing: .buffered,
            defer: false
        )

        controlBox.title = "MacSnow"
        controlBox.level = .floating
        controlBox.isReleasedWhenClosed = false

        let controlView = NSHostingView(
            rootView: ControlPanelView(settings: settings)
        )

        controlBox.contentView = controlView
        controlBox.center()
        controlBox.makeKeyAndOrderFront(nil)

        controlWindow = controlBox

        // Observe Behind App Windows setting

        settingsObserver = settings.$behindWindows.sink { [weak self] behind in

            DispatchQueue.main.async {
                self?.updateSnowWindowLevels(behind: behind)
            }
        }

        // Update snow layering when switching applications

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in

            guard let self = self else { return }

            self.updateSnowWindowLevels(
                behind: self.settings.behindWindows
            )
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in

            guard let self = self else { return }

            self.rebuildSnowWindows()
            self.updateSnowWindowLevels(
                behind: self.settings.behindWindows
            )
        }

        updateSnowWindowLevels(behind: settings.behindWindows)

        powerModeObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updatePowerSaving()
        }

        let context = Unmanaged.passUnretained(self).toOpaque()

        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context = context else { return }
            Unmanaged<AppDelegate>.fromOpaque(context)
                .takeUnretainedValue()
                .updatePowerSaving()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = source
        }

        updatePowerSaving()
    }

    func updatePowerSaving() {

        let powerSource = IOPSGetProvidingPowerSourceType(nil)?
            .takeUnretainedValue() as String?

        settings.isSavingPower =
            ProcessInfo.processInfo.isLowPowerModeEnabled ||
            powerSource == kIOPMBatteryPowerKey
    }

    func rebuildSnowWindows() {

        // Keep it this way: with the control panel closed, a moment without
        // snow windows quits the app through
        // applicationShouldTerminateAfterLastWindowClosed. So an empty screen
        // list keeps the old windows, and new windows open before old ones close.
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let oldWindows = snowWindows
        snowWindows = screens.map(makeSnowWindow)
        oldWindows.forEach { $0.close() }
    }

    func makeSnowWindow(for screen: NSScreen) -> NSWindow {

        let frame = screen.frame

        let snowWindow = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        snowWindow.isOpaque = false
        snowWindow.backgroundColor = .clear
        snowWindow.hasShadow = false
        snowWindow.isReleasedWhenClosed = false

        snowWindow.level = .mainMenu + 1
        snowWindow.ignoresMouseEvents = true

        snowWindow.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle
        ]

        let contentView = NSHostingView(
            rootView: SnowCanvasView(
                screenSize: frame.size,
                settings: settings
            )
        )

        snowWindow.contentView = contentView
        snowWindow.makeKeyAndOrderFront(nil)

        return snowWindow
    }

    // Position snow relative to the foreground application window

    func updateSnowWindowLevels(behind: Bool) {

        guard behind else {

            for window in snowWindows {
                window.level = .mainMenu + 1
                window.orderFront(nil)
            }

            return
        }

        for window in snowWindows {
            window.level = .normal
        }

        let ownPID = Int(ProcessInfo.processInfo.processIdentifier)

        let frontmostPID = NSWorkspace.shared.frontmostApplication?
            .processIdentifier

        let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly],
            kCGNullWindowID
        ) as? [[String: Any]] ?? []

        // Find the frontmost ordinary application window.
        // Exclude MacSnow's own windows.

        let foregroundWindow = windowList.first { info in

            guard
                let ownerPID = info[kCGWindowOwnerPID as String] as? Int,
                let layer = info[kCGWindowLayer as String] as? Int,
                layer == 0,
                ownerPID != ownPID
            else {
                return false
            }

            // Prefer the active application when it is not MacSnow.
            if let frontmostPID = frontmostPID,
               Int(frontmostPID) != ownPID {
                return ownerPID == Int(frontmostPID)
            }

            // When MacSnow is active, use the previous
            // frontmost external application window.

            return true
        }

        guard let windowNumber = foregroundWindow?[
            kCGWindowNumber as String
        ] as? Int else {
            return
        }

        // Place snow immediately below the foreground window

        for window in snowWindows {

            window.order(
                .below,
                relativeTo: windowNumber
            )
        }
    }

    // Reopen control panel when Dock icon is clicked

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {

        controlWindow?.makeKeyAndOrderFront(nil)

        NSApp.activate(ignoringOtherApps: true)

        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        return true
    }

    deinit {
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = powerModeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }
}

// --- 5. NATIVE MACOS CONTROL PANEL ---

struct ControlPanelView: View {

    @ObservedObject var settings: SnowSettings

    var body: some View {

        VStack(spacing: 15) {

            // Header

            HStack {

                Image(systemName: "snowflake")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {

                    Text("MacSnow")
                        .font(.title3.weight(.semibold))

                    Text("Customize your snowfall")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 5) {

                    Circle()
                        .fill(settings.isSnowing ? .green : .secondary)
                        .frame(width: 7, height: 7)

                    Text(settings.isSnowing ? "Active" : "Paused")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            // Start / Pause Snowfall

            Button {
                settings.isSnowing.toggle()
            } label: {

                Label(
                    settings.isSnowing ? "Pause Snowfall" : "Resume Snowfall",
                    systemImage: settings.isSnowing ? "pause.fill" : "play.fill"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            // Behind App Windows

            Toggle(
                "Behind App Windows",
                isOn: $settings.behindWindows
            )
            .toggleStyle(.switch)

            // Snow Velocity

            VStack(alignment: .leading, spacing: 8) {

                HStack {

                    Label("Snow Velocity", systemImage: "wind")
                        .font(.subheadline.weight(.medium))

                    Spacer()

                    Text(
                        settings.speedMultiplier < 5 ? "Gentle" :
                        settings.speedMultiplier < 10 ? "Heavy" : "Blizzard"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }

                Slider(
                    value: $settings.speedMultiplier,
                    in: 1.0...15.0
                )
                .disabled(!settings.isSnowing)
            }

            // Snowflake Size

            VStack(alignment: .leading, spacing: 8) {

                HStack {

                    Label("Flake Size", systemImage: "snowflake")
                        .font(.subheadline.weight(.medium))

                    Spacer()

                    Text(
                        String(format: "%.1fx", settings.sizeMultiplier)
                    )
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                Slider(
                    value: $settings.sizeMultiplier,
                    in: 0.25...4.0
                )
                .disabled(!settings.isSnowing)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 320, height: 310)
    }
}

// --- 6. SNOWFALL ANIMATION AND RENDERING ---

struct SnowCanvasView: View {

    let screenSize: CGSize

    @ObservedObject var settings: SnowSettings

    @State private var flakes: [Snowflake] = []

    init(screenSize: CGSize, settings: SnowSettings) {

        self.screenSize = screenSize
        self.settings = settings

        let flakeCount = Int(screenSize.width / 18)

        var temporaryFlakes: [Snowflake] = []

        for _ in 0..<flakeCount {

            let depth = pow(CGFloat.random(in: 0...1), 1.5)

            temporaryFlakes.append(
                Snowflake(
                    depth: depth,
                    initialY: CGFloat.random(
                        in: 0...screenSize.height + 60
                    ),
                    speedMultiplier: 25 + depth * 55 + CGFloat.random(in: -6...6),
                    seed: UInt64.random(in: 0...UInt64.max),
                    type: Int.random(in: 0...2)
                )
            )
        }

        temporaryFlakes.sort { $0.depth < $1.depth }

        _flakes = State(initialValue: temporaryFlakes)
    }

    var body: some View {

        Group {

            if settings.isSnowing {

                TimelineView(.animation(
                    minimumInterval: settings.isSavingPower ? 1.0 / 15.0 : 1.0 / 30.0
                )) { _ in

                    // Keep it outside the Canvas: SwiftUI redraws the Canvas
                    // only when its closure captures a value that changed.
                    let time = ProcessInfo.processInfo.systemUptime

                    Canvas { context, size in

                        let fallPhase = settings.fallClock.phase(at: time)

                        let wind = Wind.offset(at: time)

                        for flake in flakes {

                            guard let resolvedFlake = context.resolveSymbol(
                                id: flake.type
                            ) else {
                                continue
                            }

                            let currentGlobalSize =
                                CGFloat(settings.sizeMultiplier)

                            // Calculate falling position

                            let calculatedFall =
                                flake.initialY +
                                flake.speedMultiplier *
                                CGFloat(fallPhase * 0.5)

                            let pose = flake.pose(
                                fall: calculatedFall,
                                time: time,
                                wind: wind,
                                screen: screenSize
                            )

                            var innerContext = context

                            innerContext.opacity = flake.opacity

                            innerContext.translateBy(
                                x: pose.x,
                                y: pose.y
                            )

                            // Calculate flake size

                            let dynamicSize =
                                flake.size * currentGlobalSize

                            let scale = dynamicSize / 30.0

                            // Squash before spinning, so the tilt narrows
                            // the flake along the screen's horizontal axis
                            innerContext.scaleBy(
                                x: scale * pose.squash,
                                y: scale
                            )

                            innerContext.rotate(
                                by: Angle(degrees: pose.spin)
                            )

                            innerContext.draw(
                                resolvedFlake,
                                at: .zero
                            )
                        }

                    } symbols: {

                        CrystalTemplateView(type: 0).tag(0)
                        CrystalTemplateView(type: 1).tag(1)
                        CrystalTemplateView(type: 2).tag(2)

                    }
                }

            } else {

                Color.clear

            }
        }
        .background(Color.clear)
    }
}

// --- 7. SNOWFLAKE GEOMETRIES ---

struct CrystalTemplateView: View {

    let type: Int

    var body: some View {

        Group {

            if type == 0 {

                Path { path in

                    for i in 0..<6 {

                        let angle = CGFloat(i) * .pi / 3.0

                        path.move(to: .zero)

                        path.addLine(
                            to: CGPoint(
                                x: 15 * cos(angle),
                                y: 15 * sin(angle)
                            )
                        )

                        let midX = 10 * cos(angle)
                        let midY = 10 * sin(angle)

                        path.move(to: CGPoint(x: midX, y: midY))

                        path.addLine(
                            to: CGPoint(
                                x: midX + 5 * cos(angle + .pi/4),
                                y: midY + 5 * sin(angle + .pi/4)
                            )
                        )

                        path.move(to: CGPoint(x: midX, y: midY))

                        path.addLine(
                            to: CGPoint(
                                x: midX + 5 * cos(angle - .pi/4),
                                y: midY + 5 * sin(angle - .pi/4)
                            )
                        )
                    }
                }
                .stroke(
                    Color.white,
                    style: StrokeStyle(
                        lineWidth: 2.2,
                        lineCap: .round
                    )
                )

            } else if type == 1 {

                Path { path in

                    for i in 0..<6 {

                        let angle = CGFloat(i) * .pi / 3.0

                        path.move(to: .zero)

                        path.addLine(
                            to: CGPoint(
                                x: 14 * cos(angle),
                                y: 14 * sin(angle)
                            )
                        )

                        let tipX = 9 * cos(angle)
                        let tipY = 9 * sin(angle)

                        path.move(to: CGPoint(x: tipX, y: tipY))

                        path.addLine(
                            to: CGPoint(
                                x: tipX + 4 * cos(angle + .pi/3),
                                y: tipY + 4 * sin(angle + .pi/3)
                            )
                        )

                        path.move(to: CGPoint(x: tipX, y: tipY))

                        path.addLine(
                            to: CGPoint(
                                x: tipX + 4 * cos(angle - .pi/3),
                                y: tipY + 4 * sin(angle - .pi/3)
                            )
                        )
                    }
                }
                .stroke(
                    Color.white,
                    style: StrokeStyle(
                        lineWidth: 1.8,
                        lineCap: .round
                    )
                )

            } else {

                Circle()
                    .fill(Color.white)
                    .frame(width: 10, height: 10)
                    .shadow(
                        color: Color.white.opacity(0.6),
                        radius: 1
                    )
            }
        }
        .frame(width: 32, height: 32)
    }
}
