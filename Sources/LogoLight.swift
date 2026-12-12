import CoreGraphics
import Foundation

/// Talks to `corebrightnessd`, which owns the lid "light emitter" (the logo LED,
/// device-tree node `bklb-backlight`).
///
/// The daemon derives the logo's brightness from three tables:
///   - LEPWMBrightnessNitsMapping:          display nits -> logo nits
///   - LEPWMLuxToMinNitsRestrictionMapping: ambient lux  -> floor for logo nits
///   - LEPWMLuxToMaxNitsRestrictionMapping: ambient lux  -> ceiling for logo nits
///
/// Replacing the first with a flat line (and opening up the floor/ceiling)
/// decouples the logo from the display. The display itself is never changed.
///
/// Not thread-safe by itself: after init, call it from one serial queue.
final class LogoLight: @unchecked Sendable {
    typealias Table = [[Double]]

    enum Key {
        static let mapping = "LEPWMBrightnessNitsMapping"
        static let minRestriction = "LEPWMLuxToMinNitsRestrictionMapping"
        static let maxRestriction = "LEPWMLuxToMaxNitsRestrictionMapping"
        static let state = "LEPWMState"
    }

    /// Lowest and highest level the hardware tables use.
    static let minNits = 12.5
    static let maxNits = 1000.0
    private static let inf = Double(Float.greatestFiniteMagnitude)

    /// Tables shipped on Mac17,13 / macOS 27.2. Only used if the live ones were
    /// never seen unmodified (see `captureFactoryTables`).
    private static let fallbackFactory: [String: Table] = [
        Key.mapping: [
            [0, 0], [0.1, 12.5], [16.84, 12.5], [34.12, 28.62], [50, 45.37],
            [69.11, 65.52], [140, 150], [300, 300], [600, 1000], [inf, 1000],
        ],
        Key.minRestriction: [[0, 12.5], [190, 150], [560, 300], [1350, 1000], [inf, 1000]],
        Key.maxRestriction: [[0, 180], [190, 1000], [inf, 1000]],
    ]

    private typealias CopyFn = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    private typealias SetFn = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Bool
    private typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private let client: NSObject?
    private let copySel = NSSelectorFromString("copyPropertyForKey:")
    private let setSel = NSSelectorFromString("setProperty:forKey:")
    private var getBrightness: GetBrightnessFn?
    private var setBrightness: SetBrightnessFn?
    private let defaults = UserDefaults.standard

    init() {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        if let cls = NSClassFromString("BrightnessSystemClient") as? NSObject.Type {
            let c = cls.init()
            client = (c.responds(to: copySel) && c.responds(to: setSel)) ? c : nil
        } else {
            client = nil
        }
        if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW) {
            if let p = dlsym(h, "DisplayServicesGetBrightness") {
                getBrightness = unsafeBitCast(p, to: GetBrightnessFn.self)
            }
            if let p = dlsym(h, "DisplayServicesSetBrightness") {
                setBrightness = unsafeBitCast(p, to: SetBrightnessFn.self)
            }
        }
    }

    // MARK: - Raw property access

    private func copy(_ key: String) -> Any? {
        guard let client, let imp = client.method(for: copySel) else { return nil }
        let fn = unsafeBitCast(imp, to: CopyFn.self)
        return fn(client, copySel, key as NSString)?.takeRetainedValue()
    }

    @discardableResult
    private func set(_ key: String, _ value: Any) -> Bool {
        guard let client, let imp = client.method(for: setSel) else { return false }
        let fn = unsafeBitCast(imp, to: SetFn.self)
        return fn(client, setSel, value as AnyObject, key as NSString)
    }

    private func table(_ key: String) -> Table? {
        guard let rows = copy(key) as? [[NSNumber]], !rows.isEmpty else { return nil }
        return rows.map { $0.map(\.doubleValue) }
    }

    // MARK: - Public API

    /// True when this Mac exposes a controllable logo light.
    var isSupported: Bool { table(Key.mapping) != nil }

    /// What the daemon is currently driving the LED at, in nits (0 = off).
    var currentNits: Double? {
        guard let s = copy(Key.state) as? [String: Any] else { return nil }
        let final = (s["FinalNits"] as? NSNumber)?.doubleValue ?? 0
        let factor = (s["Factor"] as? NSNumber)?.doubleValue ?? 1
        return final * factor
    }

    /// Remember the stock tables the first time we see them untouched, so
    /// "Automatic" can put back exactly what this machine shipped with.
    func captureFactoryTables() {
        for key in [Key.mapping, Key.minRestriction, Key.maxRestriction] {
            guard let t = table(key), !Self.isFlat(t) else { continue }
            defaults.set(t, forKey: "factory." + key)
        }
    }

    private func factory(_ key: String) -> Table {
        (defaults.array(forKey: "factory." + key) as? Table) ?? Self.fallbackFactory[key]!
    }

    /// Our tables are always flat (same output everywhere); Apple's never are.
    private static func isFlat(_ t: Table) -> Bool {
        let ys = t.dropFirst().compactMap(\.last)
        guard let first = ys.first else { return true }
        return ys.allSatisfy { $0 == first }
    }

    /// Logo follows the display again, exactly as shipped.
    func applyAutomatic() {
        set(Key.mapping, factory(Key.mapping))
        set(Key.minRestriction, factory(Key.minRestriction))
        set(Key.maxRestriction, factory(Key.maxRestriction))
        refresh()
    }

    /// Logo held at `nits` regardless of display brightness or ambient light.
    /// It still goes dark with the display (sleep, lid closed).
    func applyFixed(nits: Double) {
        let n = min(max(nits, Self.minNits), Self.maxNits)
        set(Key.mapping, [[0, 0], [0.1, n], [Self.inf, n]])
        openRestrictions()
        refresh()
    }

    /// Logo off.
    func applyOff() {
        set(Key.mapping, [[0, 0], [Self.inf, 0]])
        openRestrictions()
        refresh()
    }

    /// Does the live mapping table still match what we last asked for?
    /// (The daemon forgets custom tables when it restarts, e.g. after a reboot.)
    func mappingMatches(fixedNits: Double?) -> Bool {
        guard let t = table(Key.mapping), Self.isFlat(t), let y = t.last?.last else { return false }
        return abs(y - (fixedNits ?? 0)) < 0.01
    }

    private func openRestrictions() {
        set(Key.minRestriction, [[0, 0], [Self.inf, 0]])
        set(Key.maxRestriction, [[0, Self.maxNits], [Self.inf, Self.maxNits]])
    }

    // MARK: - Making the daemon re-evaluate

    /// The daemon only recomputes the logo when it hears a display-brightness
    /// update. Writing the display's *current* value back to it produces that
    /// update without changing anything on screen. If the display is mid-ramp
    /// (keys held, auto-brightness moving) we leave it alone: the ramp itself
    /// delivers the update.
    private func refresh() {
        guard let getBrightness, let setBrightness, let display = Self.builtInDisplay() else { return }
        var a: Float = -1
        guard getBrightness(display, &a) == 0, a >= 0 else { return }
        usleep(120_000)
        var b: Float = -1
        guard getBrightness(display, &b) == 0, b >= 0 else { return }
        if abs(a - b) < 0.0005 {
            _ = setBrightness(display, b)
        }
    }

    // MARK: - Effects (many small updates a second)

    private var lastBrightness: Float?
    private var refreshOwed = false

    /// Call once before a run of `pulse` calls.
    func beginEffect() {
        openRestrictions()
    }

    /// Like `applyFixed`, minus everything that is too slow to do 20 times a second.
    func pulse(nits: Double) {
        let n = min(max(nits, Self.minNits), Self.maxNits)
        set(Key.mapping, [[0, 0], [0.1, n], [Self.inf, n]])
        refreshOwed = true
        quickRefresh()
    }

    /// Delivers a refresh that `pulse` had to skip because the display was moving.
    func keepAlive() {
        if refreshOwed { quickRefresh() }
    }

    /// Same idea as `refresh`, but compares against the previous call's reading
    /// instead of sleeping, so it costs a couple of milliseconds.
    private func quickRefresh() {
        guard let getBrightness, let setBrightness, let display = Self.builtInDisplay() else { return }
        var b: Float = -1
        guard getBrightness(display, &b) == 0, b >= 0 else { return }
        if let last = lastBrightness, abs(last - b) < 0.0005 {
            _ = setBrightness(display, b)
            refreshOwed = false
        }
        lastBrightness = b
    }

    /// True while the built-in display is off (sleep, lid closed).
    var displayAsleep: Bool {
        guard let display = Self.builtInDisplay() else { return true }
        return CGDisplayIsAsleep(display) != 0
    }

    private static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }
}
