import AudioToolbox
import CoreAudio
import Foundation
import os

/// Listens to whatever the Mac is playing (a Core Audio system tap, so it works
/// with headphones too) and boils it down to one number: how hard the music is
/// hitting right now, 0...1.
///
/// macOS asks the user to allow system audio recording the first time. Until
/// they do, the tap delivers silence and `level` stays at 0.
final class SystemAudioLevel: @unchecked Sendable {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "audio-tap", qos: .userInteractive)
    // Setting up the tap can take seconds (and waits on the permission prompt
    // the first time), so it gets its own queue and never holds up the caller.
    private let control = DispatchQueue(label: "audio-tap-control", qos: .userInitiated)

    // Written on ioQueue, read from the effect timer.
    private let shared = OSAllocatedUnfairLock(initialState: Float(0))

    // ioQueue only.
    private var sampleRate: Float = 48_000
    private var bass: Float = 0        // one-pole low-pass state
    private var envelope: Float = 0    // follower: instant attack, short hold, then release
    private var hold: Float = 0        // seconds left before the envelope may fall
    private var ceiling: Float = 0     // slow running maximum, for automatic gain


    /// 0 when silent, 1 on the loudest hits of the last several seconds.
    var level: Double { Double(shared.withLock { $0 }) }

    func start() {
        control.async { _ = self.startNow() }
    }

    func stop() {
        control.async { self.stopNow() }
    }

    private func startNow() -> Bool {
        guard procID == nil else { return true }

        let tap = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tap.uuid = UUID()
        tap.name = "Logo light level meter"
        tap.isPrivate = true
        tap.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(tap, &tapID) == noErr else { stopNow(); return false }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32
        else { stopNow(); return false }
        sampleRate = Float(format.mSampleRate > 0 ? format.mSampleRate : 48_000)

        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Logo light level meter",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapUIDKey: tap.uuid.uuidString, kAudioSubTapDriftCompensationKey: true],
            ],
        ]
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &deviceID) == noErr else {
            stopNow(); return false
        }

        let status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, ioQueue) { [weak self] _, input, _, _, _ in
            self?.process(input)
        }
        guard status == noErr, let procID, AudioDeviceStart(deviceID, procID) == noErr else {
            stopNow(); return false
        }
        return true
    }

    private func stopNow() {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        ioQueue.sync { bass = 0; envelope = 0; hold = 0; ceiling = 0 }
        shared.withLock { $0 = 0 }
    }

    private func process(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first, let data = first.mData else { return }
        let channels = max(Int(first.mNumberChannels), 1)
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / channels
        guard frames > 0 else { return }
        let samples = data.assumingMemoryBound(to: Float.self)

        // Kick drums and bass lines carry the beat, so weight the low end.
        let k = 1 - exp(-2 * Float.pi * 160 / sampleRate)
        var bassEnergy: Float = 0, fullEnergy: Float = 0
        for f in 0..<frames {
            var mono: Float = 0
            for c in 0..<channels { mono += samples[f * channels + c] }
            mono /= Float(channels)
            bass += k * (mono - bass)
            bassEnergy += bass * bass
            fullEnergy += mono * mono
        }
        let n = Float(frames)
        let hit = (bassEnergy / n).squareRoot() + 0.25 * (fullEnergy / n).squareRoot()

        let seconds = n / sampleRate
        // The LED brightens slowly (see Effects.swift), so keep each hit up long
        // enough for it to get somewhere before letting go.
        if hit >= envelope {
            envelope = hit
            hold = 0.2
        } else if hold > 0 {
            hold -= seconds
        } else {
            envelope *= exp(-seconds / 0.15)
        }
        ceiling = max(hit, ceiling * exp(-seconds / 6))

        // Below this it's noise floor, not music.
        let value: Float = ceiling < 0.002 ? 0 : pow(min(envelope / ceiling, 1), 1.8)
        shared.withLock { $0 = value }
    }
}
