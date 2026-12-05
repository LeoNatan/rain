//
//  PlovdivWorld.swift
//  rain
//
//  "Plovdiv" – dusk over the city from a wooded hillside, Bunardzhik hill with its
//  monument in the middle. The background is a photograph, lens-blurred with its lamps
//  taken out (Plovdiv.bgh); the lamps come back as bokeh discs exactly where the
//  out-of-focus reference photo shows them (PlovdivData). Heatmaps painted over the photo
//  say which lamps flicker now and then, where the streets (occasional traffic) and the
//  highway (heavy traffic) run, and where the traffic lights stand.
//
//  Traffic keeps to the right: seen from here, cars coming towards us (headlights) drive on
//  the left of the road, cars going away (tail lights) on the right. Traffic lights run
//  red → red and amber → green → amber → red; cars wait at red, and stop at amber when
//  they still can. Now and then a police car passes with its blue lights flashing: often on
//  the highway, now and then on patrol in the city. It drives by the same rules.
//
//  Lights are placed on the photo layer (the scene shader's far-street parallax), not on
//  the usual bokeh layer: the renderer moves the light layer with the photo, so every
//  disc stays on its own building.
//

import Foundation
import simd

final class PlovdivWorld: SceneWorld {

    /// Applied to the photo and to every light.
    static let exposure: Float = 0.85

    /// Where the ground meets the far haze (photo fraction): sizes and speeds on the
    /// ground shrink towards it.
    private static let horizon: Float = 0.43

    private static let headlight = SIMD3<Float>(1.0, 0.86, 0.66)
    private static let tailLight = SIMD3<Float>(1.0, 0.04, 0.02)
    private static let signalRed = SIMD3<Float>(1.0, 0.06, 0.03)
    private static let signalAmber = SIMD3<Float>(1.0, 0.55, 0.05)
    private static let signalGreen = SIMD3<Float>(0.15, 1.0, 0.55)
    /// Pure blue, very bright: it is the green and red in a blue that turn it cyan and white
    /// once the tone curve clips it, so they stay low and the brightness goes into blue.
    private static let policeBlue = SIMD3<Float>(0.0, 0.045, 1.0)

    // MARK: - Types

    private struct Flicker {
        var light: PlovdivData.Light
        var seed: Float
        var calm: Float                     // seconds until the next burst
        var burst: Float = 0                // seconds left in the current one
        var level: Float = 1
        var hold: Float = 0                 // seconds until the level changes within a burst
    }

    /// Red → red and amber → green → amber → red. Lengths in seconds.
    private enum SignalPhase { case red, redAmber, green, amber }
    private static let cycle: [(SignalPhase, Float)] = [(.red, 22), (.redAmber, 2), (.green, 16), (.amber, 3)]

    private struct Road {
        var highway: Bool
        var points: [SIMD2<Float>]          // photo fractions, far end first
        var lengths: [Float]                // cumulative, in photo heights
        var depth: Float                    // perspective scale at the road (0 at the horizon, ~1 near)
        var cruise: Float                   // photo heights per second
        var gap: Float                      // bumper to bumper, photo heights
        var lane: Float                     // offset of each lane from the centre line, photo heights
        var nextIn: Float = 0, nextOut: Float = 0   // seconds until the next car may come in
        /// Stop lines (distance along the road) for incoming and outgoing cars, if it has traffic lights.
        var stopIn: Float? = nil, stopOut: Float? = nil
        var length: Float { lengths.last ?? 0 }
    }

    private struct Car {
        var road: Int
        var incoming: Bool                  // towards us: along the road, far → near
        var distance: Float                 // along the road, photo heights
        var speed: Float
        var cruise: Float
        var braking: Float = 0              // brake lights, 0…1
        var power: Float
        var seed: Float
        var police = false                  // blue lights flashing on the roof
    }

    // MARK: - State

    var sceneParams: SIMD4<Float> { .zero }
    var keepClockCornerClear: Bool {
        get { emitter.keepClockCornerClear }
        set { emitter.keepClockCornerClear = newValue }
    }

    private let emitter = SceneEmitter()
    private var rng: RandomGenerator
    private var flickers: [Flicker] = []
    private var roads: [Road] = []
    private var cars: [Car] = []
    private var signalHeads: [SIMD2<Float>] = []
    private var signalClock: Float = 0
    private var nextHighwayPolice: Float = 0, nextCityPolice: Float = 0   // seconds

    /// Testing: many more cars. Switching it on cuts short any long wait for the next one.
    var increasedTraffic = false {
        didSet {
            guard increasedTraffic else { return }
            for i in roads.indices {
                roads[i].nextIn = min(roads[i].nextIn, rng.range(0, 4))
                roads[i].nextOut = min(roads[i].nextOut, rng.range(0, 4))
            }
        }
    }

    /// Testing: police far more often. Switching it on cuts short any long wait for the next one.
    var increasedPatrol = false {
        didSet {
            guard increasedPatrol else { return }
            nextHighwayPolice = min(nextHighwayPolice, rng.range(0, 4))
            nextCityPolice = min(nextCityPolice, rng.range(0, 6))
        }
    }
    private var aspect: Float = 0

    // photo → glass, for the current aspect (see `photoSample` in Shaders.metal)
    private var photoScale = SIMD2<Float>(1, 1)
    private var discRadius: Float = 0.01

    init(seed: UInt64) {
        rng = RandomGenerator(seed: seed)
        flickers = PlovdivData.flickers.map { l in
            Flicker(light: l, seed: rng.unit(), calm: rng.range(2, 60))
        }
        buildRoads()
        signalClock = rng.range(0, Self.cycle.reduce(0) { $0 + $1.1 })
        nextHighwayPolice = rng.range(10, 120)
        nextCityPolice = rng.range(30, 300)
        // traffic already on its way when the screen saver starts
        for _ in 0..<600 { updateTraffic(dt: 0.1) }
    }

    // MARK: - Setup

    /// Perspective scale of the ground at a height in the photo: 0 at the horizon, 1 near the bottom.
    private static func depthScale(_ y: Float) -> Float {
        max((y - horizon) / 0.35, 0.08)
    }

    private func buildRoads() {
        let pa = PlovdivData.photoAspect
        roads = PlovdivData.roads.map { r in
            var lengths: [Float] = [0]
            for k in 1..<r.points.count {
                lengths.append(lengths[k - 1] + length((r.points[k] - r.points[k - 1]) * SIMD2(pa, 1)))
            }
            let s = Self.depthScale(r.points.map(\.y).reduce(0, +) / Float(r.points.count))
            return Road(highway: r.highway, points: r.points, lengths: lengths, depth: s,
                        cruise: (r.highway ? 0.020 : 0.011) * s,
                        gap: 0.016 * s,
                        lane: (r.highway ? 0.0035 : 0.0025) * s,
                        nextIn: rng.range(0, 20), nextOut: rng.range(0, 20))
        }

        // each traffic light stands at the nearest road: its heads mark the crossing,
        // and cars stop just before the first head they meet
        signalHeads = PlovdivData.trafficLights
        var crossings: [Int: (Float, Float)] = [:]
        for head in signalHeads {
            var best: (dist: Float, road: Int, along: Float) = (.infinity, -1, 0)
            for (i, road) in roads.enumerated() {
                let (d, along) = project(head, on: road)
                if d < best.dist { best = (d, i, along) }
            }
            guard best.road >= 0, best.dist < 0.03 else { continue }
            let c = crossings[best.road] ?? (best.along, best.along)
            crossings[best.road] = (min(c.0, best.along), max(c.1, best.along))
        }
        for (i, c) in crossings {
            let margin = roads[i].gap * 0.6
            roads[i].stopIn = c.0 - margin
            roads[i].stopOut = c.1 + margin
        }
    }

    /// Distance (photo heights) from a point to a road, and how far along the road it lies.
    private func project(_ p: SIMD2<Float>, on road: Road) -> (Float, Float) {
        let pa = PlovdivData.photoAspect
        let q = p * SIMD2(pa, 1)
        var best: (Float, Float) = (.infinity, 0)
        for k in 1..<road.points.count {
            let a = road.points[k - 1] * SIMD2(pa, 1), b = road.points[k] * SIMD2(pa, 1)
            let ab = b - a
            let t = min(max(dot(q - a, ab) / max(dot(ab, ab), 1e-9), 0), 1)
            let d = length(q - (a + ab * t))
            if d < best.0 { best = (d, road.lengths[k - 1] + t * (road.lengths[k] - road.lengths[k - 1])) }
        }
        return best
    }

    // MARK: - Frame

    func update(dt: Float, aspect newAspect: Float) {
        if abs(newAspect - aspect) > 0.001 {
            aspect = newAspect
            emitter.aspect = newAspect
            layout()
        }
        updateFlickers(dt: dt)
        updateTraffic(dt: dt)
        emitAll()
    }

    func writeLights(into p: UnsafeMutablePointer<GPUBokeh>, capacity: Int) -> Int {
        emitter.writeLights(into: p, capacity: capacity)
    }

    func writeShapes(into p: UnsafeMutablePointer<GPUShape>, capacity: Int) -> Int {
        emitter.writeShapes(into: p, capacity: capacity)
    }

    private func layout() {
        // the photo covers the screen (cropped to fit), zoomed like the far-street layer
        let pa = PlovdivData.photoAspect
        let cover: Float = aspect > pa ? aspect / pa : 1
        photoScale = aspect > pa ? SIMD2(1, aspect / pa) : SIMD2(pa / aspect, 1)
        discRadius = PlovdivData.discRadius * cover * RainRenderer.photoLayerZoom
    }

    /// Photo fractions → glass units (at rest; the renderer adds the photo layer's drift).
    private func glass(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let uvS = (p - 0.5) * photoScale + 0.5
        let uv = (uvS - 0.5) * RainRenderer.photoLayerZoom + 0.5
        return SIMD2(uv.x * aspect, uv.y)
    }

    // MARK: - Flickers

    private func updateFlickers(dt: Float) {
        for i in flickers.indices {
            var f = flickers[i]
            if f.burst > 0 {
                // a bad contact: the lamp drops out and catches again, irregularly
                f.burst -= dt
                f.hold -= dt
                if f.hold <= 0 {
                    f.level = f.level > 0.5 ? rng.range(0, 0.3) : 1
                    f.hold = rng.range(0.03, 0.14)
                }
                if f.burst <= 0 {
                    f.level = 1
                    f.calm = rng.range(8, 70)
                }
            } else {
                f.calm -= dt
                if f.calm <= 0 {
                    f.burst = rng.range(0.25, 1.6)
                    f.hold = 0
                }
            }
            flickers[i] = f
        }
    }

    // MARK: - Traffic

    private var signalPhase: SignalPhase {
        let total = Self.cycle.reduce(0) { $0 + $1.1 }
        var t = signalClock.truncatingRemainder(dividingBy: total)
        for (phase, length) in Self.cycle {
            if t < length { return phase }
            t -= length
        }
        return .red
    }

    private func updateTraffic(dt: Float) {
        signalClock += dt
        let phase = signalPhase

        // new cars at the ends of the roads: now and then on the streets, a steady stream on the highway
        for i in roads.indices {
            roads[i].nextIn -= dt
            roads[i].nextOut -= dt
            for incoming in [true, false] {
                guard (incoming ? roads[i].nextIn : roads[i].nextOut) <= 0 else { continue }
                let r = roads[i]
                let start: Float = incoming ? 0 : r.length
                let clear = !cars.contains { $0.road == i && $0.incoming == incoming && abs($0.distance - start) < r.gap * 1.5 }
                if clear {
                    let cruise = r.cruise * rng.range(0.85, 1.15)
                    cars.append(Car(road: i, incoming: incoming, distance: start, speed: cruise, cruise: cruise,
                                    power: rng.range(0.8, 1.2), seed: rng.unit()))
                }
                let wait = increasedTraffic ? (r.highway ? rng.range(0.4, 1.2) : rng.range(4, 15))
                                            : (r.highway ? rng.range(0.8, 3.0) : rng.range(25, 110))
                if incoming { roads[i].nextIn = clear ? wait : 0.5 } else { roads[i].nextOut = clear ? wait : 0.5 }
            }
        }

        updatePolice(dt: dt)

        // drive: keep a gap to the car ahead, stop for the lights
        let snapshot = cars
        for i in cars.indices {
            var c = cars[i]
            let r = roads[c.road]
            let dir: Float = c.incoming ? 1 : -1
            var room = Float.infinity
            for o in snapshot where o.road == c.road && o.incoming == c.incoming {
                let ahead = (o.distance - c.distance) * dir
                if ahead > 1e-5 { room = min(room, ahead - r.gap) }
            }
            if let line = c.incoming ? r.stopIn : r.stopOut {
                let toLine = (line - c.distance) * dir
                if toLine > -1e-4 {
                    let decel = c.cruise / 2.5
                    let stop: Bool
                    switch phase {
                    case .red, .redAmber: stop = true
                    case .green: stop = false
                    case .amber: stop = c.speed * c.speed / (2 * decel) <= toLine + r.gap * 0.2   // can still stop
                    }
                    if stop { room = min(room, toLine) }
                }
            }
            let decel = c.cruise / 2.5, accel = c.cruise / 4
            let limit = min(c.cruise, sqrt(2 * decel * max(room, 0)))
            let before = c.speed
            c.speed = c.speed < limit ? min(limit, c.speed + accel * dt) : limit
            let slowing = c.speed < before - 1e-6 || c.speed < c.cruise * 0.05
            c.braking += ((slowing ? 1 : 0) - c.braking) * min(1, dt * 8)
            // never past the stop line or into the car ahead; at the line it stands still
            c.distance += dir * min(c.speed * dt, max(room, 0))
            if room <= c.cruise * 1e-3 { c.speed = 0 }
            cars[i] = c
        }
        cars.removeAll { c in c.distance < -1e-4 || c.distance > roads[c.road].length + 1e-4 }
    }

    /// Police: a car with its blue lights on, now and then. Often on the highway; on patrol in
    /// the city only once in a while, on a street picked at random (the longer ones more often).
    private func updatePolice(dt: Float) {
        nextHighwayPolice -= dt
        nextCityPolice -= dt
        if nextHighwayPolice <= 0 {
            let highways = roads.indices.filter { roads[$0].highway }
            nextHighwayPolice = spawnPolice(on: highways, weighted: false)
                ? (increasedPatrol ? rng.range(8, 25) : rng.range(45, 150)) : 1
        }
        if nextCityPolice <= 0 {
            let streets = roads.indices.filter { !roads[$0].highway }
            nextCityPolice = spawnPolice(on: streets, weighted: true)
                ? (increasedPatrol ? rng.range(15, 40) : rng.range(120, 360)) : 1
        }
    }

    /// Puts a police car at the start of one of `candidates`; false if the way in is blocked.
    private func spawnPolice(on candidates: [Int], weighted: Bool) -> Bool {
        guard !candidates.isEmpty else { return true }
        var pick = candidates[Int(rng.unit() * Float(candidates.count)) % candidates.count]
        if weighted {
            var x = rng.unit() * candidates.reduce(0) { $0 + roads[$1].length }
            for i in candidates { x -= roads[i].length; if x <= 0 { pick = i; break } }
        }
        let r = roads[pick]
        let incoming = rng.chance(0.5)
        let start: Float = incoming ? 0 : r.length
        guard !cars.contains(where: { $0.road == pick && $0.incoming == incoming && abs($0.distance - start) < r.gap * 1.5 })
        else { return false }
        let cruise = r.cruise * rng.range(1.15, 1.3)
        cars.append(Car(road: pick, incoming: incoming, distance: start, speed: cruise, cruise: cruise,
                        power: rng.range(0.9, 1.1), seed: rng.unit(), police: true))
        return true
    }

    /// Where a car is (photo fractions): along the centre line, then out to its lane.
    private func position(of c: Car) -> SIMD2<Float> {
        let r = roads[c.road]
        let pa = PlovdivData.photoAspect
        let d = min(max(c.distance, 0), r.length)
        var k = 1
        while k < r.lengths.count - 1 && r.lengths[k] < d { k += 1 }
        let a = r.points[k - 1], b = r.points[k]
        let t = (d - r.lengths[k - 1]) / max(r.lengths[k] - r.lengths[k - 1], 1e-6)
        let centre = a + (b - a) * t
        // looking along the road away from us (near → far), incoming cars keep to its left
        var away = (a - b) * SIMD2(pa, 1)
        away /= max(length(away), 1e-6)
        let left = SIMD2(away.y, -away.x)                  // image axes: y down
        let offset = left * (c.incoming ? r.lane : -r.lane)
        return centre + offset / SIMD2(pa, 1)
    }

    // MARK: - Emission

    private func emitAll() {
        emitter.begin()
        let e = Self.exposure

        for l in PlovdivData.lights {
            let p = glass(l.position)
            emitter.light(p.x, p.y, discRadius, l.intensity * e, l.color, l.position.x * 37 + l.position.y * 11)
        }
        for f in flickers {
            let p = glass(f.light.position)
            emitter.light(p.x, p.y, discRadius, f.light.intensity * f.level * e, f.light.color, f.seed)
        }

        // traffic lights: red on top, amber, green below
        let phase = signalPhase
        let lit: [(SIMD3<Float>, Bool, Float)] = [
            (Self.signalRed, phase == .red || phase == .redAmber, -1),
            (Self.signalAmber, phase == .redAmber || phase == .amber, 0),
            (Self.signalGreen, phase == .green, 1),
        ]
        for (n, head) in signalHeads.enumerated() {
            let s = Self.depthScale(head.y)
            for (color, on, row) in lit where on {
                let p = glass(head + SIMD2(0, row * 0.0016 * s))
                emitter.light(p.x, p.y, discRadius, 1.7 * s * e, color, Float(n) * 0.37 + row * 0.1 + 0.5)
            }
        }

        for c in cars {
            let r = roads[c.road]
            // fade in and out at the ends of the road (where it goes behind something)
            let edge = min(r.gap, r.length * 0.25)
            let fade = smoothStep(0, edge, c.distance) * smoothStep(0, edge, r.length - c.distance)
            let s = Self.depthScale(position(of: c).y)
            let base = 2.4 * pow(max(s, 0.25), 1.2) * e
            let near = base * c.power * fade
            let p = glass(position(of: c))
            if c.incoming {
                emitter.light(p.x, p.y, discRadius * 0.9, near, Self.headlight, c.seed)
            } else {
                emitter.light(p.x, p.y, discRadius * 0.9, near * (0.4 + 0.5 * c.braking), Self.tailLight, c.seed)
            }
            if c.police { emitFlasher(of: c, depth: s, power: base, fade: fade) }
        }
    }

    /// A police light bar: all blue, a double flash on one side, then on the other.
    /// `power`: a headlight's brightness at the car, before the fade at the ends of the road.
    private func emitFlasher(of c: Car, depth s: Float, power: Float, fade: Float) {
        let t = (signalClock + c.seed * 0.8).truncatingRemainder(dividingBy: 0.8)
        let flash = { (start: Float) -> Bool in (t >= start && t < start + 0.07) || (t >= start + 0.13 && t < start + 0.20) }
        let roof = position(of: c) + SIMD2(0, -0.0035 * s)
        for (side, start) in [(Float(-1), Float(0)), (1, 0.4)] where flash(start) {
            let p = glass(roof + SIMD2(side * 0.0045 * s / PlovdivData.photoAspect, 0))
            // strobes outshine everything around them, and fade with the car at the ends of the road
            emitter.light(p.x, p.y, discRadius, max(power, 0.6) * 7 * fade, Self.policeBlue, c.seed + side * 0.2)
        }
    }
}
