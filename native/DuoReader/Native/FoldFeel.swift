import Foundation
import AVFoundation
import CoreHaptics
import UIKit

/// Your settings for the fold, from the Aa panel. 1 is the standard amount.
enum FoldTuning {
    private static func value(_ key: String) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? 1
    }
    static var curve: Double { value("tuneCurve") }
    static var shade: Double { value("tuneShade") }
    static var haptics: Double { value("tuneHaptics") }
    static var volume: Double { value("tuneVolume") }
}

/// What opening and closing the Duo feels and sounds like: a soft paper friction under your
/// hands while the hinge moves, a settle when it lies flat, a muffled thump when it shuts.
/// The sounds are made here (no recordings), quiet, and follow the silent switch.
final class FoldFeel {
    static let shared = FoldFeel()

    var soundsOn: Bool { UserDefaults.standard.object(forKey: "bookSounds") as? Bool ?? true }

    // Haptics
    private var hapticEngine: CHHapticEngine?
    private var friction: CHHapticAdvancedPatternPlayer?
    private var stopFriction: DispatchWorkItem?
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    // Sound
    private let audio = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var audioReady = false

    // MARK: - Events

    private var lastOpenness: Double?
    private var lastTime = Date()

    /// The hinge is moving. Faster folding, firmer friction.
    func moving(openness: Double) {
        let now = Date()
        defer { lastOpenness = openness; lastTime = now }
        guard let last = lastOpenness, supportsHaptics else { return }
        let speed = abs(openness - last) / max(0.008, now.timeIntervalSince(lastTime))
        guard speed > 0.02 else { return }
        startHaptics()
        guard FoldTuning.haptics > 0.01 else { return }
        let intensity = Float(min(1, (min(1, speed / 2.4) * 0.6 + 0.06) * FoldTuning.haptics))
        let sharpness = Float(0.08 + (1 - openness) * 0.22)
        if friction == nil, let engine = hapticEngine {
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.8),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.12)
            ], relativeTime: 0, duration: 30)
            if let pattern = try? CHHapticPattern(events: [event], parameters: []) {
                friction = try? engine.makeAdvancedPlayer(with: pattern)
                try? friction?.start(atTime: CHHapticTimeImmediate)
            }
        }
        try? friction?.sendParameters([
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: intensity, relativeTime: 0),
            CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: sharpness, relativeTime: 0)
        ], atTime: CHHapticTimeImmediate)

        // Stop as soon as the hinge rests.
        stopFriction?.cancel()
        let work = DispatchWorkItem { [weak self] in
            try? self?.friction?.stop(atTime: CHHapticTimeImmediate)
            self?.friction = nil
        }
        stopFriction = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// The Duo has opened flat.
    func settledOpen() {
        play("settle", volume: 0.32)
    }

    /// The Duo has shut: a book closing.
    func closedShut() {
        let h = CGFloat(min(1.5, FoldTuning.haptics))
        if h > 0.01 {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: min(1, 0.85 * h))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: min(1, 0.5 * h))
            }
        }
        play("thump", volume: 0.55)
    }

    /// A page beginning to turn.
    func rustle() {
        play("rustle", volume: 0.16)
    }

    // MARK: - Haptic engine

    private func startHaptics() {
        guard hapticEngine == nil else { return }
        let engine = try? CHHapticEngine()
        engine?.playsHapticsOnly = true
        engine?.isAutoShutdownEnabled = true
        engine?.resetHandler = { [weak self] in
            self?.friction = nil
            try? self?.hapticEngine?.start()
        }
        engine?.stoppedHandler = { [weak self] _ in self?.friction = nil }
        try? engine?.start()
        hapticEngine = engine
    }

    // MARK: - Sound

    private func play(_ name: String, volume: Float) {
        guard soundsOn else { return }
        prepareAudio()
        guard audioReady, let buffer = buffers[name] else { return }
        if !audio.isRunning { try? audio.start() }
        player.volume = volume * Float(FoldTuning.volume)
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func prepareAudio() {
        guard !audioReady else { return }
        let session = AVAudioSession.sharedInstance()
        // Don't stop the user's music, and stay quiet with the silent switch on
        // (the narrator switches to spoken-audio playback when it starts).
        if session.category == .soloAmbient {
            try? session.setCategory(.ambient, options: [.mixWithOthers])
        }
        try? session.setActive(true)
        audio.attach(player)
        audio.connect(player, to: audio.mainMixerNode, format: format)
        do { try audio.start() } catch { return }
        buffers["thump"] = Self.synth(seconds: 0.42, format: format, thumpSample)
        buffers["settle"] = Self.synth(seconds: 0.4, format: format, settleSample)
        buffers["rustle"] = Self.synth(seconds: 0.3, format: format, rustleSample)
        audioReady = true
    }

    /// Low body of a hardcover meeting itself, a little paper click on top.
    private func thumpSample(_ t: Double, _ noise: Double, _ soft: Double) -> Double {
        let body = sin(2 * .pi * 74 * t) * exp(-t * 20) * 0.9
        let knock = sin(2 * .pi * 150 * t) * exp(-t * 45) * 0.35
        let click = soft * exp(-t * 140) * 0.6
        let pages = noise * exp(-t * 28) * 0.08
        return body + knock + click + pages
    }

    /// Pages relaxing flat: a short breath of paper and a faint landing.
    private func settleSample(_ t: Double, _ noise: Double, _ soft: Double) -> Double {
        let rise = min(1, t / 0.05)
        let air = noise * rise * exp(-t * 11) * 0.5
        let land = sin(2 * .pi * 96 * t) * exp(-t * 34) * 0.25
        return air + land
    }

    /// A leaf lifting: brushed paper with a slight flutter.
    private func rustleSample(_ t: Double, _ noise: Double, _ soft: Double) -> Double {
        let rise = min(1, t / 0.03)
        let flutter = 1 + 0.45 * sin(2 * .pi * 21 * t)
        return (noise - soft * 0.6) * rise * exp(-t * 13) * flutter * 0.55
    }

    /// Builds a sound sample by sample. `noise` is white noise; `soft` is the same noise smoothed.
    private static func synth(seconds: Double, format: AVAudioFormat,
                              _ sample: (Double, Double, Double) -> Double) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate
        let frames = AVAudioFrameCount(seconds * rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let data = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        var smooth = 0.0
        var peak = 0.0001
        var values = [Double](repeating: 0, count: Int(frames))
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            let n = Double.random(in: -1...1)
            smooth += 0.08 * (n - smooth)
            let v = sample(t, n, smooth * 3)
            values[i] = v
            peak = max(peak, abs(v))
        }
        // Normalize, then a short fade at the end so nothing clicks.
        let fade = Int(rate * 0.02)
        for i in 0..<Int(frames) {
            var v = values[i] / peak * 0.9
            let left = Int(frames) - i
            if left < fade { v *= Double(left) / Double(fade) }
            data[i] = Float(v)
        }
        return buffer
    }
}
