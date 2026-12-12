//
//  CityViewController.swift
//  rain
//
//  One city: a CAMetalLayer-backed view driven by RainRenderer, frame by frame from a
//  display link, as RainView does on the Mac. The renderer lives only while the page is
//  on screen (a city's photo alone is tens of megabytes), so each visit is a new street.
//  The camera is always still.
//

import UIKit
import Metal
import QuartzCore

final class CityViewController: UIViewController {

    let scene: RainScene

    private final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
        var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    }

    private let metalView = MetalView()
    private var metalLayer: CAMetalLayer { metalView.metalLayer }
    private var renderer: RainRenderer?
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var onScreen = false
    private var frameCount: UInt64 = 0

    /// Low Power Mode: 30 fps, 75 % resolution (see PowerState).
    private var economy = false

    /// Dynamic resolution, as on the Mac: if the GPU can't keep up, draw fewer pixels (down to
    /// half the resolution), and climb back slowly once it has room again.
    private var dynamicScale: CGFloat = 1
    private var scaleCooldown = 0
    private var roomyChecks = 0

    init(scene: RainScene) {
        self.scene = scene
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm_srgb
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.maximumDrawableCount = 3
        metalView.backgroundColor = .black
        view = metalView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // no drawing in the background (Metal is not allowed there), none while another app is in front
        NotificationCenter.default.addObserver(self, selector: #selector(sceneActivity), name: UIScene.didActivateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sceneActivity), name: UIScene.didEnterBackgroundNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateDrawableSize()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onScreen = true
        updateRunning()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onScreen = false
        updateRunning()
    }

    @objc private func sceneActivity() { updateRunning() }

    /// Draws while the page is on screen and the app is in the foreground; the renderer goes
    /// away with the page, and stays (paused) while the app is in the background.
    private func updateRunning() {
        let foreground = view.window?.windowScene.map { $0.activationState != .background } ?? true
        if onScreen && foreground {
            if renderer == nil { makeRenderer() }
            guard displayLink == nil else { return }
            lastTimestamp = 0
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = frameRateRange
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
            if !onScreen { renderer = nil }
        }
    }

    /// The display's own rate (120 Hz on ProMotion; an iPhone needs CADisableMinimumFrameDurationOnPhone
    /// in Info.plist to go past 60), or 30 when saving energy.
    private var maximumFrameRate: Float { Float(view.window?.screen.maximumFramesPerSecond ?? 60) }
    private var frameRateRange: CAFrameRateRange {
        economy ? CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
                : CAFrameRateRange(minimum: 30, maximum: maximumFrameRate, preferred: maximumFrameRate)
    }

    private func makeRenderer() {
        updateDrawableSize()
        let start = CACurrentMediaTime()
        renderer = RainRenderer(layer: metalLayer, bundle: .main, isPreview: false, scene: scene,
                                worldSeed: UInt64.random(in: 1...UInt64.max))
        rainLog.info("\(self.scene.rawValue, privacy: .public): renderer built in \(Int((CACurrentMediaTime() - start) * 1000), privacy: .public) ms")
        renderer?.stillCamera = true
        applyOptions()
    }

    /// The options from Settings (the clock and "Still camera" aren't offered here).
    func applyOptions() {
        renderer?.heavyRain = RainOptions.heavyRain
        renderer?.increasedTraffic = RainOptions.increasedTraffic
        renderer?.increasedPatrol = RainOptions.increasedPatrol
        renderer?.increasedWind = RainOptions.increasedWind
        renderer?.filmColours = RainOptions.filmColours
    }

    private func updateDrawableSize() {
        let scale = view.window?.screen.nativeScale ?? traitCollection.displayScale
        metalLayer.contentsScale = scale
        // saving energy or a struggling GPU: fewer pixels, and the layer scales them up to fill the screen
        let k = (economy ? PowerState.economyScale : 1) * dynamicScale
        let bounds = view.bounds
        metalLayer.drawableSize = CGSize(width: max(1, (bounds.width * scale * k).rounded()),
                                         height: max(1, (bounds.height * scale * k).rounded()))
    }

    @objc private func step(_ link: CADisplayLink) {
        if frameCount % 30 == 0 {            // twice a second is plenty
            let saving = PowerState.constrained
            if saving != economy {
                economy = saving
                dynamicScale = 1
                scaleCooldown = 4
                link.preferredFrameRateRange = frameRateRange
                updateDrawableSize()         // the renderer rebuilds its textures for the new size
            } else {
                adjustResolution()
            }
        }
        frameCount &+= 1
        guard let renderer else { return }
        let now = link.timestamp
        let dt = lastTimestamp == 0 ? 1.0 / 60.0 : now - lastTimestamp
        lastTimestamp = now
        #if os(iOS)
        // the headroom follows the display's brightness
        renderer.edrHeadroom = Float(view.window?.screen.currentEDRHeadroom ?? 1)
        #endif
        renderer.render(dt: Float(min(max(dt, 0.0), 0.1)))
    }

    /// Checked twice a second: the frame's GPU time against what the frame rate allows.
    /// Down quickly (10 % steps), back up slowly (5 %, after 3 s with plenty of room).
    private func adjustResolution() {
        guard let renderer else { return }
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
            dynamicScale = next
            scaleCooldown = 4
            updateDrawableSize()
        }
    }
}
