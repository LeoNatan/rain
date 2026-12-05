//
//  RainSound.swift
//  rain
//
//  The sound of the rain: a minute of a real recording, heavy or light to match "Heavy rain",
//  looped without a seam (RainHeavy.m4a, RainLight.m4a: the last seconds of each are
//  crossfaded into its start). One player for the whole process, whatever the number of
//  displays; the thumbnail in System Settings stays silent. The loop is decoded once and
//  scheduled as a looping buffer, which repeats sample-accurately, unlike file playback.
//

import AVFoundation
import os

final class RainSound {
    static let shared = RainSound()

    /// Level of the loops (they are mastered to −23 / −29 dBFS RMS).
    private static let volume: Float = 0.8
    private static let fadeIn: Float = 2.0, fadeOut: Float = 0.8, crossfade: Float = 1.5

    private let engine = AVAudioEngine()
    private var players: [Bool: AVAudioPlayerNode] = [:]     // heavy → player
    private var buffers: [Bool: AVAudioPCMBuffer] = [:]
    private var levels: [Bool: Float] = [false: 0, true: 0]   // current gain of each player
    private var targets: [Bool: Float] = [false: 0, true: 0]
    private var rates: [Bool: Float] = [false: 1, true: 1]   // gain change per second
    private var timer: Timer?
    private var wanted = false
    private var heavy = false

    private init() {
        // a new output device (headphones, AirPlay) stops the engine: start over on the new one
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: .main) { [weak self] _ in self?.restart() }
    }

    private func restart() {
        rainLog.info("rain sound: audio output changed")
        timer?.invalidate()
        timer = nil
        for (_, player) in players { player.stop(); engine.detach(player) }
        players = [:]
        buffers = [:]
        levels = [false: 0, true: 0]
        targets = [false: 0, true: 0]
        engine.stop()
        if wanted { wanted = false; update(playing: true, heavy: heavy) }
    }

    /// Plays (or fades out) the loop for the current state; call when a view starts or stops,
    /// and when "Heavy rain" changes.
    func update(playing: Bool, heavy newHeavy: Bool) {
        let changed = newHeavy != heavy
        heavy = newHeavy
        guard playing || wanted else { return }
        wanted = playing
        if playing {
            guard prepare(heavy) else { return }
            if !engine.isRunning {
                do { try engine.start() } catch {
                    rainLog.error("rain sound: the audio engine will not start: \(error.localizedDescription, privacy: .public)")
                    return
                }
                rainLog.info("rain sound: playing \(self.heavy ? "heavy" : "light", privacy: .public) rain")
            }
            let fade = levels.values.contains { $0 > 0.001 } && changed ? Self.crossfade : Self.fadeIn
            ramp(heavy, to: Self.volume, over: fade)
            ramp(!heavy, to: 0, over: changed ? Self.crossfade : Self.fadeOut)
        } else {
            ramp(true, to: 0, over: Self.fadeOut)
            ramp(false, to: 0, over: Self.fadeOut)
        }
    }

    /// The player for one loop, decoded and scheduled; false if the file cannot be read.
    private func prepare(_ which: Bool) -> Bool {
        if players[which] != nil { return true }
        let name = which ? "RainHeavy" : "RainLight"
        guard let url = Bundle(for: RainSound.self).url(forResource: name, withExtension: "m4a"),
              let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil else {
            rainLog.error("rain sound: cannot read \(name, privacy: .public).m4a")
            return false
        }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
        player.volume = 0
        if !engine.isRunning { try? engine.start() }
        player.scheduleBuffer(buffer, at: nil, options: .loops)
        player.play()
        players[which] = player
        buffers[which] = buffer
        return true
    }

    private func ramp(_ which: Bool, to level: Float, over seconds: Float) {
        guard players[which] != nil else { return }
        targets[which] = level
        rates[which] = max(abs(level - (levels[which] ?? 0)) / max(seconds, 0.01), 0.01)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.step(1.0 / 30.0) }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func step(_ dt: Float) {
        var moving = false
        for which in [false, true] {
            guard let player = players[which] else { continue }
            let now = levels[which] ?? 0, target = targets[which] ?? 0
            let next = now < target ? min(target, now + rates[which]! * dt) : max(target, now - rates[which]! * dt)
            levels[which] = next
            // equal-power curve: a crossfade between two noises keeps its loudness
            player.volume = sin(next / Self.volume * .pi / 2) * Self.volume
            if next != target { moving = true }
        }
        guard !moving else { return }
        timer?.invalidate()
        timer = nil
        // silent: let go of the loop that is not wanted, and stop when nothing is
        for which in [false, true] where (levels[which] ?? 0) == 0 && players[which] != nil && (which != heavy || !wanted) {
            players[which]!.stop()
            engine.detach(players[which]!)
            players[which] = nil
            buffers[which] = nil
        }
        if !wanted && players.isEmpty {
            engine.stop()
            rainLog.info("rain sound: stopped")
        }
    }
}
