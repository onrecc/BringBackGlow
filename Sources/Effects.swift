import Foundation

enum Effect: String, CaseIterable, Identifiable {
    case breathe, heartbeat, candle, music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .breathe: "Breathe"
        case .heartbeat: "Heartbeat"
        case .candle: "Candle"
        case .music: "Music"
        }
    }

    var hint: String {
        switch self {
        case .breathe: "Slow fade in and out, like the old sleep light."
        case .heartbeat: "A double pulse about once a second."
        case .candle: "Gentle, uneven flicker."
        case .music: "Pulses with whatever the Mac is playing. macOS asks once for permission to listen to system audio."
        }
    }
}

/// Animates the logo by re-sending a brightness level about 20 times a second.
/// The daemon eases toward each new level, which smooths the steps out.
///
/// Every method must be called on the queue passed to `init`.
final class EffectRunner: @unchecked Sendable {
    private let light: LogoLight
    private let queue: DispatchQueue
    private let audio = SystemAudioLevel()
    private var timer: DispatchSourceTimer?

    private var effect = Effect.breathe
    private var peakNits = 200.0
    private var started = Date()
    private var lastSent = -1.0
    private var ticks = 0

    // Candle state.
    private var flame = 0.8
    private var flameTarget = 0.8
    private var flameHold = 0

    init(light: LogoLight, queue: DispatchQueue) {
        self.light = light
        self.queue = queue
    }

    func run(_ effect: Effect, peakNits: Double) {
        self.effect = effect
        self.peakNits = max(peakNits, LogoLight.minNits * 2)
        if effect == .music { audio.start() } else { audio.stop() }
        guard timer == nil else { return }

        started = Date()
        lastSent = -1
        light.beginEffect()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(5))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
        audio.stop()
    }

    private func tick() {
        ticks += 1
        // The daemon forgets the opened-up limits if it restarts; cheap to repeat.
        if ticks % 600 == 0 { light.beginEffect() }
        guard !light.displayAsleep else { return }

        let nits = currentNits()
        guard lastSent < 0 || abs(nits - lastSent) / lastSent > 0.01 else {
            light.keepAlive()
            return
        }
        lastSent = nits
        light.pulse(nits: nits)
    }

    /// `level` 0...1 placed on a log scale between `floor` and the chosen peak,
    /// so equal steps look equal.
    private func scale(_ level: Double, floor: Double) -> Double {
        let lo = min(max(floor, LogoLight.minNits), peakNits)
        return lo * pow(peakNits / lo, min(max(level, 0), 1))
    }

    // macOS limits how fast the logo may change: brightening, it can at most
    // double about every 0.19 s; dimming, it halves about every 0.14 s. Aiming
    // higher doesn't help. So the quick effects keep a raised floor (a short
    // pulse can't climb all the way from the minimum) and hold each peak long
    // enough to be seen.
    private func currentNits() -> Double {
        let t = Date().timeIntervalSince(started)
        switch effect {
        case .breathe:
            // exp(sin) lingers at the dim end, the way a sleeping chest does.
            let phase = 2 * Double.pi * t / 4.5 - Double.pi / 2
            return scale((exp(sin(phase)) - exp(-1)) / (exp(1) - exp(-1)), floor: LogoLight.minNits)

        case .heartbeat:
            // lub ... dub ...... rest
            let p = t.truncatingRemainder(dividingBy: 1.5)
            let level: Double = p < 0.34 ? 1 : (p >= 0.50 && p < 0.76 ? 0.85 : 0)
            return scale(level, floor: peakNits / 5)

        case .candle:
            if flameHold <= 0 {
                // Mostly steady, with the occasional deeper dip.
                flameTarget = Double.random(in: 0...1) < 0.15
                    ? Double.random(in: 0.35...0.6) : Double.random(in: 0.7...1)
                flameHold = Int.random(in: 2...6)
            }
            flameHold -= 1
            flame += (flameTarget - flame) * 0.45
            return scale(flame, floor: LogoLight.minNits)

        case .music:
            return scale(audio.level, floor: peakNits / 4)
        }
    }
}
