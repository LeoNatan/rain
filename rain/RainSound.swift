//
//  RainSound.swift
//  rain
//
//  The sound of the rain: a minute of a real recording, heavy or light to match "Heavy rain",
//  looped without a seam (RainHeavy.m4a, RainLight.m4a: the last seconds of each are
//  crossfaded into its start). One player for the whole process, whatever the number of
//  displays; the thumbnail in System Settings stays silent. The loop is decoded once and
//  scheduled as a looping buffer, which repeats sample-accurately, unlike file playback.
//  The rain never gets louder than it would be at a low system volume: above that, it is
//  turned down by as many decibels as the system volume is turned up.
//  iOS and tvOS: an ambient audio session (it mixes with other audio and keeps to the
//  silent switch); the cap follows the session's output volume on iOS, and is left to
//  the TV on tvOS.
//

import AVFoundation
#if os(macOS)
import CoreAudio
import AudioToolbox
#endif
import os

final class RainSound {
    static let shared = RainSound()

    /// Level of the loops (they are mastered to −23 / −29 dBFS RMS).
    private static let volume: Float = 0.8
    private static let fadeIn: Float = 2.0, fadeOut: Float = 0.8, crossfade: Float = 1.5
    /// The loudest the rain gets, as a system volume: below it the system volume is followed,
    /// above it the rain sounds as it would at this volume.
    private static let maxSystemVolume: Float32 = 0.15

    private let engine = AVAudioEngine()
    private var players: [Bool: AVAudioPlayerNode] = [:]     // heavy → player
    private var buffers: [Bool: AVAudioPCMBuffer] = [:]
    private var levels: [Bool: Float] = [false: 0, true: 0]   // current gain of each player
    private var targets: [Bool: Float] = [false: 0, true: 0]
    private var rates: [Bool: Float] = [false: 1, true: 1]   // gain change per second
    private var timer: Timer?
    private var wanted = false
    private var heavy = false
    #if os(macOS)
    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private lazy var systemVolumeChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.capVolume() }
    #elseif os(iOS)
    private var volumeObservation: NSKeyValueObservation?
    #endif

    private init() {
        // a new output device (headphones, AirPlay) stops the engine: start over on the new one
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: .main) { [weak self] _ in self?.restart() }
        #if os(macOS)
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            self?.followOutputDevice()
        }
        followOutputDevice()
        #else
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient)
        // a call or an alarm stops the engine; pick the rain up again after it
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: session,
                                               queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { self?.restart() }
        }
        #if os(iOS)
        volumeObservation = session.observe(\.outputVolume) { [weak self] _, _ in
            DispatchQueue.main.async { self?.capVolume() }
        }
        capVolume()
        #endif
        #endif
    }

    #if os(macOS)
    private static func address(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput,
                                element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// Watches the volume of the current output device.
    private func followOutputDevice() {
        var volume = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if outputDevice != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(outputDevice, &volume, .main, systemVolumeChanged)
        }
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var device = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) != noErr {
            device = AudioObjectID(kAudioObjectUnknown)
        }
        outputDevice = device
        if device != kAudioObjectUnknown {
            AudioObjectAddPropertyListenerBlock(device, &volume, .main, systemVolumeChanged)
        }
        capVolume()
    }

    /// Turns the mixer down so that the rain is no louder than at `maxSystemVolume`.
    private func capVolume() {
        var gain: Float = 1
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var volume: Float32 = 0, size = UInt32(MemoryLayout<Float32>.size)
        // a device without a volume control (fixed output) is left alone
        if outputDevice != kAudioObjectUnknown,
           AudioObjectGetPropertyData(outputDevice, &address, 0, nil, &size, &volume) == noErr,
           volume > Self.maxSystemVolume {
            if let now = decibels(volume), let max = decibels(Self.maxSystemVolume) {
                gain = pow(10, (max - now) / 20)
            } else {
                gain = Self.maxSystemVolume / volume
            }
        }
        if engine.mainMixerNode.outputVolume != gain {
            engine.mainMixerNode.outputVolume = gain
            rainLog.debug("rain sound: system volume \(volume, privacy: .public), gain \(gain, privacy: .public)")
        }
    }

    /// The device's level in dB at a volume, from its main volume control or else its first channel's.
    /// Found by inverting the device's dB-to-volume conversion: its volume-to-dB conversion can be
    /// wrong (the MacBook Pro speakers report a straight line, −11.9 dB at 81%, for a real −6.3 dB).
    private func decibels(_ scalar: Float32) -> Float32? {
        for element in [kAudioObjectPropertyElementMain, 1] {
            var range = AudioValueRange(), size = UInt32(MemoryLayout<AudioValueRange>.size)
            var address = Self.address(kAudioDevicePropertyVolumeRangeDecibels, element: element)
            guard AudioObjectGetPropertyData(outputDevice, &address, 0, nil, &size, &range) == noErr,
                  range.mMinimum < range.mMaximum else { continue }
            address = Self.address(kAudioDevicePropertyVolumeDecibelsToScalar, element: element)
            var low = Float32(range.mMinimum), high = Float32(range.mMaximum), failed = false
            for _ in 0..<24 {
                var value = (low + high) / 2
                size = UInt32(MemoryLayout<Float32>.size)
                guard AudioObjectGetPropertyData(outputDevice, &address, 0, nil, &size, &value) == noErr else { failed = true; break }
                if value < scalar { low = (low + high) / 2 } else { high = (low + high) / 2 }
            }
            if !failed { return (low + high) / 2 }
        }
        return nil
    }
    #elseif os(iOS)
    /// Turns the mixer down so that the rain is no louder than at `maxSystemVolume`.
    private func capVolume() {
        let volume = AVAudioSession.sharedInstance().outputVolume
        let gain = volume > Self.maxSystemVolume ? Self.maxSystemVolume / volume : 1
        if engine.mainMixerNode.outputVolume != gain {
            engine.mainMixerNode.outputVolume = gain
            rainLog.debug("rain sound: system volume \(volume, privacy: .public), gain \(gain, privacy: .public)")
        }
    }
    #endif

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
                #if !os(macOS)
                try? AVAudioSession.sharedInstance().setActive(true)
                #endif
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
            #if !os(macOS)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            #endif
            rainLog.info("rain sound: stopped")
        }
    }
}
