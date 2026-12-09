//
//  TreeSway.swift
//  rain
//
//  Trees in the foreground of a photo scene, swaying in the wind. The trees are torn out of the
//  photo (tools/plovdiv/trees.py) into a layer of their own, and the scene shader draws that
//  layer displaced over the tree-free photo.
//
//  The wind: a mean speed, slow swells and lulls (an Ornstein–Uhlenbeck process, ~5 s long),
//  turbulence (~0.7 s), and now and then a gust: a sudden surge that comes in within half a second,
//  blows for a moment and dies away over a few seconds (random arrivals, every 30 s on average;
//  every 12 s in heavy rain). It blows from left to right, so the right-hand tree feels everything
//  a little after the left one (frozen turbulence carried by the mean wind). Drag goes with the
//  square of the speed.
//
//  Each tree is a set of damped oscillators driven by that drag, measured from the photo, where the
//  tree stands as the photo caught it:
//   - the tree as a whole (its first bending mode, ~0.4 Hz, lightly damped: bare winter wood),
//   - three limbs (~0.9–1.7 Hz), each with turbulence of its own on top of the tree's wind,
//   - twigs (two modes at ~3–4 Hz), on fast turbulence.
//  The shader turns them into displacement: every mode bends about the tree's anchor (where it
//  leaves the frame or the still part of the photo) with a cantilever's static deflection shape,
//  so the tips move most; the limbs share the crown between them by direction from the anchor, and
//  the twig modes by a fixed fine noise, so neighbouring twigs move out of step.
//
//  Heavy rain brings more wind: 15 % more speed, so about a third more drag, and gusts more than
//  twice as often. The trees lean a little further and sway a little harder.
//
//  Increased wind (an option, for the photo scenes with trees): 30 % more speed on top of the
//  rain's (so about 1.7 times the drag), gusts 30 % stronger and twice as often. The trees sway
//  about twice as hard. It comes and goes like the rain's, over several seconds.
//

import Foundation
import simd

final class TreeSway {

    /// One tree, in photo fractions (x right, y down).
    struct Tree {
        /// Where it bends from: its base, or where it meets the part of the photo that stays still.
        let anchor: SIMD2<Float>
        /// From the anchor to its furthest tip, in photo heights.
        let reach: Float
        /// Its first bending mode (Hz).
        let frequency: Float
        /// Gusts reach it this many seconds after they reach the left edge.
        let delay: Float
    }

    private struct Oscillator {
        let omega: Float                    // rad/s
        let zeta: Float                     // damping ratio
        let gain: Float                     // static deflection per unit of drag, photo heights
        var x: Float = 0
        var v: Float = 0

        init(hz: Float, zeta: Float, gain: Float) {
            omega = 2 * .pi * hz
            self.zeta = zeta
            self.gain = gain
        }

        mutating func step(force: Float, h: Float) {
            // semi-implicit Euler: x'' = ω²·(gain·F − x) − 2ζω·x'
            v += (omega * omega * (gain * force - x) - 2 * zeta * omega * v) * h
            x += v * h
        }
    }

    /// Ornstein–Uhlenbeck: correlated noise with unit variance and the given time scale.
    private struct Turbulence {
        let tau: Float
        var value: Float = 0

        mutating func step(h: Float, rng: inout RandomGenerator) {
            value += -value / tau * h + sqrt(2 * h / tau) * rng.gaussian()
        }
    }

    /// A sudden surge of wind: in fast, a moment at full strength, then out slowly.
    private struct Gust {
        let strength: Float                 // relative to the mean wind
        let rise: Float, hold: Float, fall: Float
        var age: Float = 0

        var level: Float {
            if age < rise { return strength * 0.5 * (1 - cos(.pi * age / rise)) }
            if age < rise + hold { return strength }
            let t = min((age - rise - hold) / fall, 1)
            return strength * 0.5 * (1 + cos(.pi * t))
        }
        var over: Bool { age >= rise + hold + fall }
    }

    private struct TreeState {
        let tree: Tree
        var whole: Oscillator
        var limbs: [Oscillator]
        var limbAir: [Turbulence]
        var twigs: [Oscillator]
        var twigAir: [Turbulence]
    }

    private static let step: Float = 1.0 / 240
    /// Mean wind, relative to the wind the photo was taken in (where drag 1 is the photo's pose).
    private static let calm: Float = 1.0
    private static let stormy: Float = 1.15
    private static let swelling: Float = 0.30       // swells and lulls, relative to the mean wind
    private static let turbulence: Float = 0.15
    /// Seconds between gusts, on average (they come at random: a Poisson process).
    private static let calmGustInterval: Float = 30
    private static let stormyGustInterval: Float = 12
    private static let historyLength: Float = 4     // seconds of wind kept for the delays
    /// Increased wind: speed, gust strength and gust frequency, relative to the rain's own.
    private static let windySpeed: Float = 1.3
    private static let windyGustStrength: Float = 1.3
    private static let windyGustFrequency: Float = 2

    private var trees: [TreeState]
    private var rng: RandomGenerator
    private var mean: Float = calm
    private var swells = Turbulence(tau: 5)
    private var eddies = Turbulence(tau: 0.7)
    private var gusts: [Gust] = []
    /// The wind at the left edge, one sample per step, newest last.
    private var history: [Float]
    private var historyHead = 0
    private var carry: Float = 0

    var heavyRain = false
    var increasedWind = false

    init(trees: [Tree], seed: UInt64) {
        rng = RandomGenerator(seed: seed)
        history = Array(repeating: Self.calm, count: Int(Self.historyLength / Self.step))
        self.trees = []
        for (i, tree) in trees.enumerated() {
            // the two trees are not the same tree: their limbs and twigs are a little different
            let k = 1 + 0.08 * Float(i) - 0.04
            self.trees.append(TreeState(
                tree: tree,
                whole: Oscillator(hz: tree.frequency, zeta: 0.06, gain: 0.0024),
                limbs: [Oscillator(hz: 0.90 * k, zeta: 0.08, gain: 0.0015),
                        Oscillator(hz: 1.25 * k, zeta: 0.08, gain: 0.0012),
                        Oscillator(hz: 1.70 * k, zeta: 0.09, gain: 0.0010)],
                limbAir: [Turbulence(tau: 0.6), Turbulence(tau: 0.5), Turbulence(tau: 0.4)],
                twigs: [Oscillator(hz: 3.1 * k, zeta: 0.12, gain: 0.0008),
                        Oscillator(hz: 4.3 * k, zeta: 0.12, gain: 0.0006)],
                twigAir: [Turbulence(tau: 0.2), Turbulence(tau: 0.15)]))
        }
        // start in the middle of the weather, not from a standstill
        for _ in 0..<Int(30 / Self.step) { advance() }
    }

    func update(dt: Float) {
        carry += min(max(dt, 0), 0.1)
        while carry >= Self.step {
            advance()
            carry -= Self.step
        }
    }

    private func advance() {
        let h = Self.step
        let target = (heavyRain ? Self.stormy : Self.calm) * (increasedWind ? Self.windySpeed : 1)
        mean += (target - mean) * h / 8
        swells.step(h: h, rng: &rng)
        eddies.step(h: h, rng: &rng)
        let interval = (heavyRain ? Self.stormyGustInterval : Self.calmGustInterval)
            / (increasedWind ? Self.windyGustFrequency : 1)
        if rng.chance(h / interval) {
            let strength = rng.range(0.3, 0.6) * (increasedWind ? Self.windyGustStrength : 1)
            gusts.append(Gust(strength: strength, rise: rng.range(0.25, 0.6),
                              hold: rng.range(0.4, 2.5), fall: rng.range(2, 5)))
        }
        var surge: Float = 0
        for i in gusts.indices {
            gusts[i].age += h
            surge += gusts[i].level
        }
        gusts.removeAll { $0.over }
        surge = min(surge, increasedWind ? 1.0 : 0.7)   // gusts that overlap merge into one
        let wind = mean * (1 + Self.swelling * swells.value + Self.turbulence * eddies.value + surge)
        history[historyHead] = wind
        historyHead = (historyHead + 1) % history.count

        for i in trees.indices {
            let lag = min(Int(trees[i].tree.delay / h), history.count - 1)
            let u = history[(historyHead - 1 - lag + history.count) % history.count]
            trees[i].whole.step(force: Self.drag(u), h: h)
            for j in trees[i].limbs.indices {
                trees[i].limbAir[j].step(h: h, rng: &rng)
                let local = u + mean * 0.2 * trees[i].limbAir[j].value
                trees[i].limbs[j].step(force: Self.drag(local), h: h)
            }
            for j in trees[i].twigs.indices {
                trees[i].twigAir[j].step(h: h, rng: &rng)
                let local = u + mean * 0.25 * trees[i].twigAir[j].value
                trees[i].twigs[j].step(force: Self.drag(local) - Self.drag(u), h: h)
            }
        }
    }

    /// Drag goes with u·|u|; 0 in the photo's own wind, so the trees rest where the photo has them.
    private static func drag(_ u: Float) -> Float { u * abs(u) - calm * calm }

    /// For the scene shader: per tree, its anchor (photo fractions) and reach, then the whole tree
    /// and its three limbs, then the twigs of both trees.
    var uniforms: (o: SIMD4<Float>, p: SIMD4<Float>, q: SIMD4<Float>, r: SIMD4<Float>, w: SIMD4<Float>) {
        func shape(_ i: Int) -> SIMD4<Float> {
            guard i < trees.count else { return .zero }
            let t = trees[i].tree
            return SIMD4(t.anchor.x, t.anchor.y, t.reach, 1)
        }
        func modes(_ i: Int) -> SIMD4<Float> {
            guard i < trees.count else { return .zero }
            let s = trees[i]
            return SIMD4(s.whole.x, s.limbs[0].x, s.limbs[1].x, s.limbs[2].x)
        }
        func twigs(_ i: Int) -> SIMD2<Float> {
            guard i < trees.count else { return .zero }
            return SIMD2(trees[i].twigs[0].x, trees[i].twigs[1].x)
        }
        let a = twigs(0), b = twigs(1)
        return (shape(0), shape(1), modes(0), modes(1), SIMD4(a.x, a.y, b.x, b.y))
    }
}

extension RandomGenerator {
    /// Standard normal (Box–Muller).
    mutating func gaussian() -> Float {
        let u1 = max(unit(), 1e-7), u2 = unit()
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
