import AppKit
import ServiceManagement
import SwiftUI

enum Mode: String {
    case automatic  // logo follows the display, as shipped
    case custom     // logo held at a fixed level
    case off
}

@MainActor
final class Model: ObservableObject {
    @Published private(set) var mode: Mode
    @Published private(set) var level: Double  // 0...1, perceptual
    @Published private(set) var supported = true
    @Published private(set) var liveNits: Double?
    @Published var openAtLogin: Bool {
        didSet {
            guard openAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if openAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("login item change failed: \(error.localizedDescription)")
            }
            let actual = SMAppService.mainApp.status == .enabled
            if actual != openAtLogin { openAtLogin = actual }
        }
    }

    private let light = LogoLight()
    private let queue = DispatchQueue(label: "logo-light", qos: .userInitiated)
    private var pending: DispatchWorkItem?
    private var timer: Timer?
    private let defaults = UserDefaults.standard

    init() {
        mode = Mode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .automatic
        level = defaults.object(forKey: "level") as? Double ?? 0.6
        openAtLogin = SMAppService.mainApp.status == .enabled

        supported = light.isSupported
        guard supported else { return }
        light.captureFactoryTables()
        apply()

        // corebrightnessd forgets custom tables when it restarts; put them back.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reapplyIfLost() }
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2))
                    self?.reapplyIfLost()
                }
            }
        }
    }

    /// Slider position -> nits, spaced evenly to the eye (log scale).
    static func nits(for level: Double) -> Double {
        LogoLight.minNits * pow(LogoLight.maxNits / LogoLight.minNits, min(max(level, 0), 1))
    }

    func setMode(_ new: Mode) {
        guard new != mode else { return }
        mode = new
        defaults.set(new.rawValue, forKey: "mode")
        apply()
    }

    func setLevel(_ new: Double) {
        level = new
        defaults.set(new, forKey: "level")
        if mode != .custom {
            mode = .custom
            defaults.set(Mode.custom.rawValue, forKey: "mode")
        }
        apply()
    }

    /// Push the current choice to the daemon. Coalesces bursts from slider drags.
    private func apply() {
        guard supported else { return }
        pending?.cancel()
        let mode = mode, nits = Self.nits(for: level), light = light
        let work = DispatchWorkItem { [weak self] in
            switch mode {
            case .automatic: light.applyAutomatic()
            case .custom: light.applyFixed(nits: nits)
            case .off: light.applyOff()
            }
            Thread.sleep(forTimeInterval: 0.8)  // let the daemon's ramp land
            let live = light.currentNits
            Task { @MainActor in self?.liveNits = live }
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func reapplyIfLost() {
        guard supported, mode != .automatic else { refreshLive(); return }
        let fixed = mode == .custom ? Self.nits(for: level) : nil
        let light = light
        queue.async { [weak self] in
            let ok = light.mappingMatches(fixedNits: fixed)
            Task { @MainActor in
                if ok { self?.refreshLive() } else { self?.apply() }
            }
        }
    }

    func refreshLive() {
        let light = light
        queue.async { [weak self] in
            let live = light.currentNits
            Task { @MainActor in self?.liveNits = live }
        }
    }

    /// Hand the logo back to the system before exiting.
    func restoreAndQuit() {
        pending?.cancel()
        if supported { queue.sync { light.applyAutomatic() } }
        NSApp.terminate(nil)
    }

    var iconName: String {
        switch mode {
        case .automatic: "lightbulb"
        case .custom: "lightbulb.fill"
        case .off: "lightbulb.slash"
        }
    }
}

struct Panel: View {
    @EnvironmentObject private var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Lid logo").font(.headline)
                Spacer()
                Text(status).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }

            if model.supported {
                Picker("Mode", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    Text("Auto").tag(Mode.automatic)
                    Text("Custom").tag(Mode.custom)
                    Text("Off").tag(Mode.off)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack(spacing: 8) {
                    Image(systemName: "light.min")
                    Slider(value: Binding(get: { model.level }, set: { model.setLevel($0) }), in: 0...1)
                    Image(systemName: "light.max")
                }
                .foregroundStyle(model.mode == .custom ? .primary : .secondary)

                Text(hint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()
                Toggle("Open at login", isOn: $model.openAtLogin)
            } else {
                Text("This Mac doesn't expose a controllable logo light.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }

            Button("Quit") { model.restoreAndQuit() }
                .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 270)
        .onAppear { model.refreshLive() }
    }

    private var status: String {
        guard model.supported, let n = model.liveNits else { return "" }
        return n < 0.5 ? "off" : "\(Int(n.rounded())) nits"
    }

    private var hint: String {
        switch model.mode {
        case .automatic: "Follows display brightness and room light."
        case .custom: "Stays at this level. Display brightness is unaffected."
        case .off: "Logo stays dark. Display brightness is unaffected."
        }
    }
}
