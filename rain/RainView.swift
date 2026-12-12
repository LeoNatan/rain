//
//  RainView.swift
//  rain
//
//  Screen saver entry point. Hosts a CAMetalLayer and drives RainRenderer.
//  (macOS only: the iOS and tvOS app has its own, in RainApp.)
//

#if os(macOS)

import ScreenSaver
import QuartzCore
import Metal
import notify
import os

@objc(RainView)
final class RainView: ScreenSaverView {

    /// legacyScreenSaver creates a new view on every activation without releasing
    /// the old ones, so live instances are tracked to shut stale ones down.
    private static let instances = NSHashTable<RainView>.weakObjects()

    /// One activation spans every display: all screens started within a few seconds
    /// of the first one share the seed, so they show the same randomly built scene.
    /// The window is fixed from the first screen's start — it must not slide, or a
    /// long-lived host process would keep handing out the same seed forever.
    private static var sharedSeed: UInt64 = 0
    private static var sharedSeedStart: CFTimeInterval = -1_000

    private static func activationSeed() -> UInt64 {
        let now = CACurrentMediaTime()
        if now - sharedSeedStart > 3 {
            sharedSeed = UInt64.random(in: 1...UInt64.max)
            sharedSeedStart = now
        }
        return sharedSeed
    }

    /// This run's seed, taken once when the run starts.
    private var runSeed: UInt64?

    /// The seed this view builds its world from: the activation's shared seed, so all
    /// displays show the same scene, or — with "Different view on each display" — that
    /// seed mixed with the display's own number, so each one gets its own random take.
    private func worldSeed() -> UInt64 {
        let base = runSeed ?? UInt64.random(in: 1...UInt64.max)
        guard !isPreview, RainOptions.differentViews, let id = displayID else { return base }
        var z = base &+ UInt64(id) &* 0x9E37_79B9_7F4A_7C15          // splitmix64 step
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return (z ^ (z >> 31)) | 1
    }

    /// The display this view is on (nil while it is not in a window yet).
    private var displayID: UInt32? {
        (window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private let metalLayer = CAMetalLayer()
    private var renderer: RainRenderer?
    private var lastTimestamp: CFTimeInterval = 0
    /// Frames are drawn in step with the display (its own rate: 120 Hz on ProMotion), not on the
    /// host's 60 Hz `animateOneFrame` timer, which only keeps the books and says the host is
    /// still showing us (`hostFrameAt`): without it the frames stop too.
    private var displayLink: CADisplayLink?
    private var drawnFrames: UInt64 = 0
    private var hostFrameAt: CFTimeInterval = -1_000
    private var halted = false
    private var optionNotificationTokens: [Int32] = []
    private var startedAt: CFTimeInterval = -1_000
    /// Tells the views apart in the log.
    private var logID: String { String(UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xFFFFF, radix: 16) }

    /// Saving energy (on battery / Low Power Mode, with the option on): 30 fps, 75 % resolution.
    private var economy = false
    private var frameCount: UInt64 = 0

    /// Intel integrated graphics: economy always on (see PowerState.isWeakGPU).
    private lazy var weakGPU = PowerState.isWeakGPU(metalLayer.device)

    /// Dynamic resolution: if the GPU can't keep up, draw fewer pixels (down to half the
    /// resolution), and climb back slowly once it has room again. 1 on any Mac with headroom.
    private var dynamicScale: CGFloat = 1
    private var scaleCooldown = 0
    private var roomyChecks = 0

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    deinit {
        for token in optionNotificationTokens { notify_cancel(token) }
        DistributedNotificationCenter.default().removeObserver(self)
    }

    private func commonInit() {
        animationTimeInterval = 1.0 / 60.0

        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.backgroundColor = NSColor.black.cgColor
        wantsLayer = true
        updateDrawableSize()

        Self.instances.add(self)

        // legacyScreenSaver (macOS 14+) does not reliably call stopAnimation;
        // this notification is the dependable "dismissed" signal.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(screenSaverWillStop(_:)),
            name: Notification.Name("com.apple.screensaver.willstop"),
            object: nil)
        // Around the lock screen (waking to it, and a moment after unlocking), the host starts the
        // screen saver in a window that is never shown, and nothing stops it or posts "will stop":
        // it would draw, and the rain play, until the process goes away. No screen saver is on
        // screen after an unlock, so an unlock stops a run, and a start right after one is refused.
        // (The window can't tell: a real run's window doesn't report itself visible either.)
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(screenDidUnlock(_:)),
            name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil)

        // System Settings can run the options sheet and the preview in separate
        // legacyScreenSaver processes; preferences alone do not reach the live view.
        observeOptionChanges()
    }

    private func observeOptionChanges() {
        for key in RainOptionNotification.keys {
            var token: Int32 = 0
            let status = notify_register_dispatch(RainOptionNotification.name(for: key),
                                                  &token, DispatchQueue.main) { [weak self] _ in
                self?.applyOptionsChange(key)
            }
            if status == 0 { optionNotificationTokens.append(token) }
        }
    }

    // MARK: - Layer

    override func makeBackingLayer() -> CALayer { metalLayer }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { /* Metal renders into the layer */ }
    override func draw(_ rect: NSRect) { /* Metal renders into the layer */ }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        // saving energy or a struggling GPU: fewer pixels, and the layer scales them up to fill the display
        let k = (economy ? (weakGPU ? PowerState.weakGPUScale : PowerState.economyScale) : 1) * dynamicScale
        metalLayer.drawableSize = CGSize(width: max(1, (bounds.width * scale * k).rounded()),
                                         height: max(1, (bounds.height * scale * k).rounded()))
    }

    // MARK: - Animation

    override func startAnimation() {
        super.startAnimation()
        if !isPreview && CACurrentMediaTime() - Self.lastUnlockAt < Self.unlockQuiet {
            rainLog.info("view \(self.logID, privacy: .public): start right after an unlock: ignored")
            shutDown()
            return
        }
        // A fresh run makes an older instance stale only on the same display —
        // with several displays, each one has its own live instance. Not one from this
        // same activation: a preview from System Settings (it locks the screen) can get two
        // windows on one display a moment apart, and the host may show either of them.
        let now = CACurrentMediaTime()
        if !isPreview, let mine = displayID {
            for view in Self.instances.allObjects
            where view !== self && !view.isPreview && view.displayID == mine && now - view.startedAt > 3 {
                rainLog.info("view \(view.logID, privacy: .public): stale, a newer view started on display \(mine, privacy: .public)")
                view.shutDown()
            }
        }
        rainLog.info("view \(self.logID, privacy: .public): start (preview \(self.isPreview, privacy: .public), display \(self.displayID.map(String.init) ?? "none", privacy: .public), \(Int(self.bounds.width), privacy: .public)×\(Int(self.bounds.height), privacy: .public), window \(self.window?.windowNumber ?? -1, privacy: .public) level \(self.window?.level.rawValue ?? -1, privacy: .public))")
        halted = false
        startedAt = now
        lastTimestamp = 0
        runSeed = isPreview ? UInt64.random(in: 1...UInt64.max) : Self.activationSeed()
        // A preview host can outlive the options sheet process, so re-read the
        // preferences at the start of every run instead of trusting its cache.
        RainOptions.refresh()
        ensureRenderer()
        Self.updateSound()
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(drawFrame(_:)))
            link.preferredFrameRateRange = frameRateRange
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    /// The display's own rate, or 30 when saving energy.
    private var maximumFrameRate: Float { Float(window?.screen?.maximumFramesPerSecond ?? 60) }
    private var frameRateRange: CAFrameRateRange {
        economy ? CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: maximumFrameRate, preferred: maximumFrameRate)
    }

    override func stopAnimation() {
        rainLog.info("view \(self.logID, privacy: .public): stopAnimation")
        super.stopAnimation()
        shutDown()
    }

    override func animateOneFrame() {
        guard !halted else { return }
        if frameCount % 30 == 0 {            // twice a second is plenty (the setting is read from disk)
            let saving = weakGPU || (RainOptions.powerSaving && PowerState.constrained)
            if saving != economy {
                economy = saving
                dynamicScale = 1
                scaleCooldown = 4
                displayLink?.preferredFrameRateRange = frameRateRange
                updateDrawableSize()         // the renderer rebuilds its textures for the new size
            } else {
                adjustResolution()
            }
        }
        frameCount &+= 1
        if !isPreview {
            Self.lastFrameAt = CACurrentMediaTime()
            if !Self.soundPlaying && frameCount % 30 == 1 { Self.updateSound() }
        }
        if frameCount % 300 == 1 {
            rainLog.info("view \(self.logID, privacy: .public): frame \(self.frameCount, privacy: .public), drawn \(self.drawnFrames, privacy: .public), visible \(self.window?.occlusionState.contains(.visible) ?? false, privacy: .public), window \(self.window?.windowNumber ?? -1, privacy: .public)")
        }
        hostFrameAt = CACurrentMediaTime()
    }

    @objc private func drawFrame(_ link: CADisplayLink) {
        guard !halted, CACurrentMediaTime() - hostFrameAt < 0.5 else { return }
        ensureRenderer()
        guard let renderer else { return }
        drawnFrames &+= 1
        let now = link.timestamp
        let dt = lastTimestamp == 0 ? 1.0 / 60.0 : now - lastTimestamp
        lastTimestamp = now
        // the headroom follows the display's brightness (and which display we are on)
        renderer.edrHeadroom = Float(window?.screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1)
        renderer.render(dt: Float(min(max(dt, 0.0), 0.1)))
    }

    /// Checked twice a second: the frame's GPU time against what the frame rate allows.
    /// The GPU lowers its own clock when it has room, so a busy but fitting GPU is normal;
    /// only a frame that no longer fits at all (over budget) means it can't keep up.
    /// Down quickly (10 % steps), back up slowly (5 %, after 3 s with plenty of room).
    private func adjustResolution() {
        guard !isPreview, let renderer else { return }
        if scaleCooldown > 0 { scaleCooldown -= 1; return }          // let a new size settle first
        let gpu = renderer.gpuFrameTime
        guard gpu > 0 else { return }
        let budget = 1.0 / Double(economy ? 30 : maximumFrameRate)
        var next = dynamicScale
        if gpu > budget * 1.05 {
            next = max(0.5, dynamicScale - 0.1)
            roomyChecks = 0
        } else if gpu < budget * 0.5 && dynamicScale < 1 {
            roomyChecks += 1
            if roomyChecks >= 6 { next = min(1, dynamicScale + 0.05); roomyChecks = 0 }
        } else {
            roomyChecks = 0
        }
        if abs(next - dynamicScale) > 0.001 {
            rainLog.info("view \(self.logID, privacy: .public): resolution \(Int((next * 100).rounded()), privacy: .public) % (GPU \(String(format: "%.1f", gpu * 1000), privacy: .public) ms a frame, \(String(format: "%.1f", budget * 1000), privacy: .public) ms allowed)")
            dynamicScale = next
            scaleCooldown = 4
            updateDrawableSize()
        }
    }

    /// A new renderer per run also means a new random street every time.
    private func ensureRenderer() {
        guard renderer == nil else { return }
        updateDrawableSize()
        renderer = RainRenderer(layer: metalLayer,
                                bundle: Bundle(for: RainView.self),
                                isPreview: isPreview,
                                scene: RainOptions.scene,
                                worldSeed: worldSeed())
        renderer?.clockEnabled = RainOptions.showClock
        renderer?.heavyRain = RainOptions.heavyRain
        renderer?.stillCamera = RainOptions.stillCamera
        renderer?.increasedTraffic = RainOptions.increasedTraffic
        renderer?.increasedPatrol = RainOptions.increasedPatrol
        renderer?.increasedWind = RainOptions.increasedWind
        renderer?.filmColours = RainOptions.filmColours
    }

    @objc private func screenDidUnlock(_ note: Notification) {
        guard !isPreview else { return }
        Self.lastUnlockAt = CACurrentMediaTime()
        rainLog.info("view \(self.logID, privacy: .public): screen unlocked\(self.halted ? "" : " while running: halting", privacy: .public)")
        if !halted { shutDown() }
    }

    /// When the screen was last unlocked, and how long after that a start is taken as the host's
    /// spurious one (it came 0.3 s after the unlock).
    private static var lastUnlockAt: CFTimeInterval = -1_000
    private static let unlockQuiet: CFTimeInterval = 2

    /// Stops drawing and releases GPU resources; the view can be restarted later.
    private func shutDown() {
        halted = true
        displayLink?.invalidate()
        displayLink = nil
        renderer = nil
        runSeed = nil
        Self.updateSound()
    }

    /// The rain is heard while any display shows the screen saver (never from the thumbnail in
    /// System Settings) and "Sound" is on, heavy or light to match "Heavy rain".
    /// Only while frames are drawn, too: when the screen saver is dismissed, the host can go away
    /// without stopAnimation or "will stop", and this process lingers for half a minute or more.
    private static func updateSound() {
        let drawing = CACurrentMediaTime() - lastFrameAt < 1
        let playing = RainOptions.sound && drawing && instances.allObjects.contains { !$0.isPreview && !$0.halted }
        soundPlaying = playing
        RainSound.shared.update(playing: playing, heavy: RainOptions.heavyRain)
        if playing && soundWatchdog == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { _ in
                if CACurrentMediaTime() - lastFrameAt >= 1 {
                    rainLog.info("rain sound: no frames drawn for a second")
                    updateSound()
                }
            }
            RunLoop.main.add(t, forMode: .common)
            soundWatchdog = t
        } else if !playing {
            soundWatchdog?.invalidate()
            soundWatchdog = nil
        }
    }

    /// When a view last drew a frame on a display (the thumbnail in System Settings aside).
    private static var lastFrameAt: CFTimeInterval = -1_000
    private static var soundPlaying = false
    private static var soundWatchdog: Timer?

    private func applyOptionsChange(_ key: String) {
        RainOptions.refresh()
        rainLog.debug("options changed: \(key, privacy: .public) (scene now \(RainOptions.scene.rawValue, privacy: .public))")
        switch key {
        case RainOptionKey.showClock:
            renderer?.clockEnabled = RainOptions.showClock
        case RainOptionKey.heavyRain:
            renderer?.heavyRain = RainOptions.heavyRain
            Self.updateSound()
        case RainOptionKey.sound:
            Self.updateSound()
        case RainOptionKey.stillCamera:
            renderer?.stillCamera = RainOptions.stillCamera
        case RainOptionKey.increasedTraffic:
            renderer?.increasedTraffic = RainOptions.increasedTraffic
        case RainOptionKey.increasedPatrol:
            renderer?.increasedPatrol = RainOptions.increasedPatrol
        case RainOptionKey.increasedWind:
            renderer?.increasedWind = RainOptions.increasedWind
        case RainOptionKey.filmColours:
            renderer?.filmColours = RainOptions.filmColours
        case RainOptionKey.scene, RainOptionKey.differentViews:
            // These change which world is built, so the next frame starts a new renderer.
            // (This process's own change arrives here too: the sheet doesn't rebuild anything itself.)
            guard renderer != nil else { return }
            renderer = nil
            lastTimestamp = 0
        case RainOptionKey.powerSaving:
            PowerState.invalidate()
        default:
            break                            // every key above is handled; nothing else is posted
        }
    }

    @objc private func screenSaverWillStop(_ note: Notification) {
        // The small thumbnail in System Settings keeps running.
        guard !isPreview else { return }
        rainLog.info("view \(self.logID, privacy: .public): screensaver will stop")
        shutDown()
    }

    // MARK: - Options

    private static var optionsSheet: RainOptionsSheet?

    override var hasConfigureSheet: Bool { true }

    /// A fresh sheet for every request. Reusing one window is fragile: if System Settings
    /// lost track of the previous one (closed without Done, a preview in between, a
    /// restarted host), handing the same window back silently shows nothing. The old one
    /// is dismissed first and the new one kept alive here until the next request.
    override var configureSheet: NSWindow? {
        rainLog.debug("options sheet requested (previous still visible: \(Self.optionsSheet?.window.isVisible ?? false))")
        if let old = Self.optionsSheet, !old.isDismissed { old.dismiss() }
        let sheet = RainOptionsSheet()
        Self.optionsSheet = sheet
        // every live view in this process (the thumbnail in System Settings included) reacts
        // immediately; other processes follow through the option's notification
        sheet.onClockChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.clockEnabled = on }
        }
        sheet.onStillCameraChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.stillCamera = on }
        }
        sheet.onHeavyRainChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.heavyRain = on }
            RainView.updateSound()
        }
        sheet.onSoundChange = { _ in RainView.updateSound() }
        sheet.onIncreasedTrafficChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.increasedTraffic = on }
        }
        sheet.onIncreasedPatrolChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.increasedPatrol = on }
        }
        sheet.onIncreasedWindChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.increasedWind = on }
        }
        sheet.onFilmColoursChange = { on in
            for view in RainView.instances.allObjects { view.renderer?.filmColours = on }
        }
        sheet.onPowerSavingChange = { _ in
            PowerState.invalidate()          // takes effect on the next frame
        }
        // Scene and "different view on each display" rebuild the world: that is left to the
        // option's notification (see applyOptionsChange), which reaches every process, this
        // one included, so doing it here as well would rebuild twice.
        return sheet.window
    }
}

#endif
