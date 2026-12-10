//
//  NeonClock.swift
//  rain
//
//  A cyan neon clock sign hanging behind the glass, top-right.
//  It is drawn in the scene pass, so condensation, drops and parallax
//  treat it exactly like the rest of the street.
//
//  The time string follows the system's own format (12/24 h, locale digits).
//  Whenever it changes, the text is rasterised once and blurred into four
//  glow textures (tube core → wide haze); the shader only adds them up.
//

#if os(macOS)
import AppKit
private typealias PlatformFont = NSFont
#else
import UIKit
private typealias PlatformFont = UIFont
#endif
import CoreText
import Metal
import MetalPerformanceShaders
import simd

final class NeonClock {

    private static let fontSize: CGFloat = 0.12      // glass units (fraction of screen height)
    private static let padding: CGFloat = 0.24       // room for the widest glow
    private static let margin: Float = 0.07          // from the top and right edges
    private static let pixelsPerUnit: CGFloat = 1100
    /// Gaussian radii in glass units: tube core, inner glow, outer glow, haze.
    private static let sigmas: [Float] = [3.06, 5.0, 18.2, 70.1].map { $0 / 900 }

    private let device: MTLDevice
    private let blurs: [MPSImageGaussianBlur]
    private let formatter: DateFormatter
    private var rng: RandomGenerator

    /// core, inner glow, outer glow, haze (rg16Float: R lit tubes, G switched-off tubes).
    private(set) var textures: [MTLTexture] = []
    private var regionSize = SIMD2<Float>(0, 0)
    private var textWidth: Float = 0
    private var shownText = ""
    private var checkTimer: Float = 0

    // Flicker: steady stretches broken by bursts of several quick dropouts,
    // like a tube with a tired transformer.
    private var level: Float = 1
    private var burst: [(level: Float, duration: Float)] = []
    private var stepLeft: Float = 0
    private var nextFlicker: Float

    init(device: MTLDevice, seed: UInt64) {
        self.device = device
        self.blurs = Self.sigmas.map { sigma in
            let blur = MPSImageGaussianBlur(device: device, sigma: sigma * Float(Self.pixelsPerUnit))
            blur.edgeMode = .zero
            return blur
        }
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.dateStyle = .none
        f.timeStyle = .short
        self.formatter = f
        var generator = RandomGenerator(seed: seed | 1)
        self.nextFlicker = generator.range(4, 12)
        self.rng = generator
    }

    /// Advances the clock; may encode glow blurs into `commandBuffer`.
    /// Returns the sign's region (x, y, width, height in glass units) and its brightness.
    func update(dt: Float, aspect: Float, commandBuffer: MTLCommandBuffer) -> (region: SIMD4<Float>, level: Float) {
        checkTimer -= dt
        if checkTimer <= 0 {
            checkTimer = 0.5
            let now = Date()
            let text = formatter.string(from: now)
            if text != shownText || textures.isEmpty {
                shownText = text
                rebuild(now, commandBuffer)
            }
        }
        updateFlicker(dt)
        guard !textures.isEmpty else { return (.zero, 0) }
        let pad = Float(Self.padding)
        let x = aspect - Self.margin - textWidth - pad
        let y = Self.margin - pad
        return (SIMD4(x, y, regionSize.x, regionSize.y), level)
    }

    private func updateFlicker(_ dt: Float) {
        if !burst.isEmpty {
            stepLeft -= dt
            if stepLeft <= 0 {
                burst.removeFirst()
                stepLeft = burst.first?.duration ?? 0
            }
            if let step = burst.first {
                // the tube re-ignites fast but not instantly
                level += (step.level - level) * min(1, dt * (step.level > level ? 45 : 90))
                return
            }
        }
        level += (1 - level) * min(1, dt * 30)
        nextFlicker -= dt
        if nextFlicker <= 0 {
            startBurst()
            nextFlicker = rng.range(6, 22)
        }
    }

    /// 2–6 quick dropouts; sometimes a longer, nervous stutter.
    private func startBurst() {
        let long = rng.chance(0.2)
        let count = long ? Int(rng.range(6, 12)) : Int(rng.range(2, 6.99))
        burst.removeAll()
        for i in 0..<count {
            let off = rng.chance(0.75) ? rng.range(0.0, 0.08) : rng.range(0.15, 0.45)
            burst.append((off, rng.range(0.03, 0.09)))
            let lastStep = i == count - 1
            burst.append((rng.range(0.7, 1.0), lastStep ? 0.05 : rng.range(0.04, long ? 0.18 : 0.12)))
        }
        stepLeft = burst.first?.duration ?? 0
    }

    // MARK: - Layout

    private struct Piece {
        let line: CTLine
        let bounds: CGRect   // glyph bounds in the line's own coordinates
        var origin: CGPoint
        let lit: Bool
    }

    private static func line(_ text: String, _ font: PlatformFont) -> (CTLine, CGRect) {
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
        let l = CTLineCreateWithAttributedString(attributed)
        return (l, CTLineGetBoundsWithOptions(l, .useGlyphPathBounds))
    }

    /// Splits the system's short time format into the time itself and, for a
    /// 12-hour clock, its day period (AM/PM) and on which side it sits.
    private func components(_ date: Date) -> (time: String, period: (am: String, pm: String, isAM: Bool, leading: Bool)?) {
        let pattern = formatter.dateFormat ?? ""
        let periodChars: Set<Character> = ["a", "b", "B"]
        guard let periodIndex = pattern.firstIndex(where: { periodChars.contains($0) }) else {
            return (formatter.string(from: date), nil)
        }
        let hourIndex = pattern.firstIndex(where: { "hHkK".contains($0) }) ?? pattern.startIndex
        let spaces: Set<Character> = [" ", "\u{00A0}", "\u{202F}"]
        var stripped = String(pattern.filter { !periodChars.contains($0) })
        while let c = stripped.first, spaces.contains(c) { stripped.removeFirst() }
        while let c = stripped.last, spaces.contains(c) { stripped.removeLast() }

        let timeOnly = DateFormatter()
        timeOnly.locale = formatter.locale
        timeOnly.dateFormat = stripped
        let hour = Calendar.autoupdatingCurrent.component(.hour, from: date)
        return (timeOnly.string(from: date),
                (formatter.amSymbol, formatter.pmSymbol, hour < 12, periodIndex < hourIndex))
    }

    private func rebuild(_ date: Date, _ commandBuffer: MTLCommandBuffer) {
        let ppu = Self.pixelsPerUnit
        let font = PlatformFont.monospacedDigitSystemFont(ofSize: Self.fontSize * ppu, weight: .thin)
        let parts = components(date)

        let (timeLine, tb) = Self.line(parts.time, font)
        guard tb.width > 0, tb.height > 0 else { return }
        var pieces = [Piece(line: timeLine, bounds: tb, origin: .zero, lit: true)]

        // AM above PM, together exactly as tall as the digits, with a gap between
        if let period = parts.period {
            let digitH = tb.height
            let tallest = max(Self.line(period.am, font).1.height, Self.line(period.pm, font).1.height, 1)
            let symbolFont = PlatformFont.systemFont(ofSize: font.pointSize * 0.40 * digitH / tallest, weight: .thin)
            let (amLine, amB) = Self.line(period.am, symbolFont)
            let (pmLine, pmB) = Self.line(period.pm, symbolFont)
            let stackW = max(amB.width, pmB.width)
            let gap = 0.2 * digitH
            let stackX = period.leading ? tb.minX - gap - stackW : tb.maxX + gap
            func x(_ b: CGRect) -> CGFloat {
                period.leading ? stackX + stackW - b.maxX : stackX - b.minX   // hug the digits
            }
            pieces.append(Piece(line: amLine, bounds: amB,
                                origin: CGPoint(x: x(amB), y: tb.maxY - amB.maxY), lit: period.isAM))
            pieces.append(Piece(line: pmLine, bounds: pmB,
                                origin: CGPoint(x: x(pmB), y: tb.minY - pmB.minY), lit: !period.isAM))
        }

        var union = CGRect.null
        for p in pieces { union = union.union(p.bounds.offsetBy(dx: p.origin.x, dy: p.origin.y)) }

        let padPx = Self.padding * ppu
        let w = Int(ceil(union.width + 2 * padPx))
        let h = Int(ceil(union.height + 2 * padPx))
        let shift = CGPoint(x: padPx - union.minX, y: padPx - union.minY)

        // Two masks: lit tubes (R) and switched-off tubes (G)
        func draw(lit: Bool) -> CGContext? {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.setShouldSmoothFonts(false)
            for p in pieces where p.lit == lit {
                ctx.textPosition = CGPoint(x: p.origin.x + shift.x, y: p.origin.y + shift.y)
                CTLineDraw(p.line, ctx)
            }
            return ctx
        }
        guard let litCtx = draw(lit: true), let offCtx = draw(lit: false),
              let litData = litCtx.data?.assumingMemoryBound(to: UInt8.self),
              let offData = offCtx.data?.assumingMemoryBound(to: UInt8.self) else { return }
        var rg = [UInt8](repeating: 0, count: w * h * 2)
        for y in 0..<h {
            let a = y * litCtx.bytesPerRow, b = y * offCtx.bytesPerRow, o = y * w * 2
            for x in 0..<w {
                rg[o + 2 * x] = litData[a + x]
                rg[o + 2 * x + 1] = offData[b + x]
            }
        }

        let md = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: w, height: h, mipmapped: false)
        md.usage = [.shaderRead]
        #if os(macOS)
        md.storageMode = device.hasUnifiedMemory ? .shared : .managed
        #else
        md.storageMode = .shared
        #endif
        guard let mask = device.makeTexture(descriptor: md) else { return }
        mask.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rg, bytesPerRow: w * 2)

        // Fresh textures every time, so frames still in flight keep reading the old ones.
        var glow: [MTLTexture] = []
        for blur in blurs {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { return }
            blur.encode(commandBuffer: commandBuffer, sourceTexture: mask, destinationTexture: t)
            glow.append(t)
        }
        textures = glow
        regionSize = SIMD2(Float(w), Float(h)) / Float(ppu)
        textWidth = Float(union.width / ppu)
    }
}
