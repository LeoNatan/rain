//
//  PhotoCityWorld.swift
//  rain
//
//  The photo scenes (Plovdiv, San Francisco, Golden Gate): a city at dusk seen from a hill. The
//  background is a photograph, lens-blurred with its lamps taken out; the lamps come back as
//  bokeh discs where they are in the photo (PhotoSceneData). Heatmaps painted over the photo say
//  which lamps flicker now and then, where the streets (occasional traffic), the medium roads and
//  the highways (heavy traffic) run, and where the traffic-light stops stand.
//
//  Traffic keeps to the right: seen from here, cars coming towards us (headlights) drive on the
//  left of the road, cars going away (tail lights) on the right. Every stop runs its own signal,
//  red → red and amber → green → amber → red in Plovdiv, red → green → yellow → red in San
//  Francisco; cars wait at red, and stop at amber when they still can. Stops along the same road settle into a green wave: each one shifts its cycle a little at
//  every red until it turns green just as the cars released by the stop before it arrive.
//  Now and then a police car passes with its lights flashing (all blue in Plovdiv; red, blue and
//  white in San Francisco): often on the highways, now and then on patrol in the city. It drives
//  by the same rules.
//
//  Lights are placed on the photo layer (the scene shader's far-street parallax), not on the
//  usual bokeh layer: the renderer moves the light layer with the photo, so every disc stays on
//  its own building.
//

import Foundation
import simd

/// What sets one photo scene apart.
struct PhotoCity {
    enum Police { case bulgarian, american }

    /// The background's resource name (<name>.bgh).
    let photo: String
    let data: PhotoSceneData
    /// Applied to the photo and to every light.
    let exposure: Float
    /// On top of that, for the photo's own lamps (steady and flickering) only.
    let lampLevel: Float
    /// Where the ground meets the far haze (photo fraction): sizes and speeds on the ground shrink
    /// towards it; `depthSpan` below it they are full size.
    let horizon: Float
    let depthSpan: Float
    let police: Police
    /// How much more often than Plovdiv police come by (the test switch overrides it).
    let patrol: Float
    /// European signals show red and amber together before green; American ones go straight
    /// from red to green.
    let redAmber: Bool
    /// Trees torn out of the photo (<name>Trees.bgh), swaying in the wind (TreeSway).
    var trees: [TreeSway.Tree] = []
    /// The police strobes' brightness, on top of the usual (a darker photo wants more contrast).
    var strobeLevel: Float = 1

    static let plovdiv = PhotoCity(photo: "Plovdiv", data: .plovdiv, exposure: 0.85, lampLevel: 1,
                                   horizon: 0.43, depthSpan: 0.35, police: .bulgarian, patrol: 1, redAmber: true,
                                   trees: [
                                       // the left one leans in from beyond the left edge
                                       TreeSway.Tree(anchor: SIMD2(-0.02, 0.62), reach: 0.68, frequency: 0.45, delay: 0),
                                       // the right one's main limb leaves the frame at the right edge
                                       TreeSway.Tree(anchor: SIMD2(1.0, 0.70), reach: 0.85, frequency: 0.38, delay: 2.0),
                                   ])
    static let sanFrancisco = PhotoCity(photo: "SanFrancisco", data: .sanFrancisco, exposure: 0.85, lampLevel: 1,
                                        horizon: 0.50, depthSpan: 0.35, police: .american, patrol: 1.6, redAmber: false,
                                        strobeLevel: 1.3)
    static let goldenGate = PhotoCity(photo: "GoldenGate", data: .goldenGate, exposure: 0.8, lampLevel: 1,
                                      horizon: 0.55, depthSpan: 0.35, police: .american, patrol: 1.6, redAmber: false)
}

final class PhotoCityWorld: SceneWorld {

    private static let headlight = SIMD3<Float>(1.0, 0.86, 0.66)
    private static let tailLight = SIMD3<Float>(1.0, 0.04, 0.02)
    private static let signalRed = SIMD3<Float>(1.0, 0.06, 0.03)
    private static let signalAmber = SIMD3<Float>(1.0, 0.55, 0.05)
    private static let signalGreen = SIMD3<Float>(0.15, 1.0, 0.55)
    /// The strobes' LEDs as a camera's sensor sees them: a blue or a red LED registers in the other
    /// channels too. With the strobes as bright as they are, every channel clips in the disc's
    /// core, which goes whitish and hides what is behind it, as in a photo; the colour stays in
    /// its rim and glow. (Pure primaries left the other channels to the lamps behind, whose
    /// discs showed through the strobe's.)
    private static let policeBlue = SIMD3<Float>(0.06, 0.30, 1.0)
    private static let policeRed = SIMD3<Float>(1.0, 0.10, 0.05)
    private static let policeWhite = SIMD3<Float>(0.85, 0.9, 1.0)

    // MARK: - Types

    private struct Flicker {
        var light: PhotoSceneData.Light
        var seed: Float
        var calm: Float                     // seconds until the next burst
        var burst: Float = 0                // seconds left in the current one
        var level: Float = 1
        var hold: Float = 0                 // seconds until the level changes within a burst
    }

    /// Europe: red → red and amber → green → amber → red. America: red → green → yellow → red.
    /// Lengths in seconds; both cycles last 43 s.
    private enum SignalPhase { case red, redAmber, green, amber }
    private let cycle: [(SignalPhase, Float)]
    private let cycleLength: Float

    private struct Road {
        var kind: PhotoSceneData.RoadKind
        var points: [SIMD2<Float>]          // photo fractions, far end first
        var lengths: [Float]                // cumulative, in photo heights
        /// At each point: the road's left, looking along it away from us (unit, aspect-corrected,
        /// image axes), averaged over the two segments that meet there, so lanes bend smoothly.
        var lefts: [SIMD2<Float>]
        var cruise: Float                   // photo heights per second
        var gap: Float                      // bumper to bumper, photo heights
        var lane: Float                     // offset of each lane from the centre line, photo heights
        var nextIn: Float = 0, nextOut: Float = 0   // seconds until the next car may come in
        var stops: [Int] = []               // its traffic-light stops, nearest the far end first
        var length: Float { lengths.last ?? 0 }
        var highway: Bool { kind == .highway }
    }

    private struct Stop {
        var heads: [SIMD2<Float>]
        var road: Int
        /// Stop lines (distance along the road) for incoming and outgoing cars.
        var stopIn: Float, stopOut: Float
        var clock: Float                    // seconds into its cycle (any value; taken modulo the cycle)
        /// Green wave: the stop before it on its road and the drive from there, if it follows one.
        var follows: Int? = nil
        var travel: Float = 0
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
        var police = false                  // lights flashing on the roof
    }

    // MARK: - State

    var sceneParams: SIMD4<Float> { .zero }
    var keepClockCornerClear: Bool {
        get { emitter.keepClockCornerClear }
        set { emitter.keepClockCornerClear = newValue }
    }

    let city: PhotoCity
    private let emitter = SceneEmitter()
    private var rng: RandomGenerator
    private var flickers: [Flicker] = []
    private var roads: [Road] = []
    private var stops: [Stop] = []
    private var waveOrder: [Int] = []       // stops in the order their clocks are updated (leaders first)
    private var cars: [Car] = []
    private var time: Float = 0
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

    init(city: PhotoCity, seed: UInt64) {
        self.city = city
        cycle = city.redAmber ? [(.red, 22), (.redAmber, 2), (.green, 16), (.amber, 3)]
                              : [(.red, 24), (.green, 16), (.amber, 3)]
        cycleLength = cycle.reduce(0) { $0 + $1.1 }
        rng = RandomGenerator(seed: seed)
        flickers = city.data.flickers.map { l in
            Flicker(light: l, seed: rng.unit(), calm: rng.range(2, 60))
        }
        buildRoads()
        buildStops()
        nextHighwayPolice = rng.range(10, 120)
        nextCityPolice = rng.range(30, 300)
        // traffic already on its way when the screen saver starts
        for _ in 0..<600 { updateTraffic(dt: 0.1) }
    }

    // MARK: - Setup

    /// Perspective scale of the ground at a height in the photo: 0 at the horizon, 1 a depth span below.
    private func depthScale(_ y: Float) -> Float {
        max((y - city.horizon) / city.depthSpan, 0.08)
    }

    private func buildRoads() {
        let pa = city.data.photoAspect
        roads = city.data.roads.map { r in
            var lengths: [Float] = [0]
            for k in 1..<r.points.count {
                lengths.append(lengths[k - 1] + length((r.points[k] - r.points[k - 1]) * SIMD2(pa, 1)))
            }
            let s = depthScale(r.points.map(\.y).reduce(0, +) / Float(r.points.count))
            let cruise: Float, lane: Float
            switch r.kind {
            case .highway: cruise = 0.020; lane = 0.0035
            case .medium:  cruise = 0.015; lane = 0.003
            case .street:  cruise = 0.011; lane = 0.0025
            }
            // a near road is closer than the flat ground below the horizon makes it: faster, longer gaps
            let near: Float = r.width > 0 ? 1.5 : 1
            let segLefts: [SIMD2<Float>] = (1..<r.points.count).map { k in
                var away = (r.points[k - 1] - r.points[k]) * SIMD2(pa, 1)
                away /= max(length(away), 1e-6)
                return SIMD2(away.y, -away.x)          // image axes: y down
            }
            let lefts: [SIMD2<Float>] = r.points.indices.map { i in
                let a = segLefts[max(i - 1, 0)], b = segLefts[min(i, segLefts.count - 1)]
                let m = a + b
                return length(m) > 1e-4 ? m / length(m) : b
            }
            return Road(kind: r.kind, points: r.points, lengths: lengths, lefts: lefts,
                        cruise: cruise * s * near,
                        gap: 0.016 * s * near,
                        // a near road was painted edge to edge: its lanes sit in its painted width
                        lane: r.width > 0 ? r.width * 0.2 : lane * s,
                        nextIn: rng.range(0, 20), nextOut: rng.range(0, 20))
        }
    }

    /// Each stop stands at the nearest road: its heads mark the crossing, and cars stop just before
    /// the first head they meet. Stops along one road form a green wave in one direction, chosen
    /// at random for each road.
    private func buildStops() {
        stops = []
        for s in city.data.stops {
            let centre = s.heads.reduce(SIMD2<Float>(0, 0), +) / Float(s.heads.count)
            var best: (dist: Float, road: Int) = (.infinity, -1)
            for (i, road) in roads.enumerated() {
                let (d, _) = project(centre, on: road)
                if d < best.dist { best = (d, i) }
            }
            guard best.road >= 0, best.dist < 0.05 else { continue }      // a dab painted a little off its road still belongs to it
            let along = s.heads.map { project($0, on: roads[best.road]).1 }
            let margin = roads[best.road].gap * 0.6
            stops.append(Stop(heads: s.heads, road: best.road,
                              stopIn: along.min()! - margin, stopOut: along.max()! + margin,
                              clock: rng.range(0, cycleLength)))
        }
        for i in roads.indices {
            roads[i].stops = stops.indices.filter { stops[$0].road == i }
                .sorted { stops[$0].stopIn < stops[$1].stopIn }
        }
        // green waves: stops joined by painted road (one stroke or several in a row) form a stretch;
        // along it, in a direction chosen at random, each stop follows the one before it
        let pa = city.data.photoAspect
        func onRoad(_ p: SIMD2<Float>) -> (Float, Float) {          // distance to the nearest road, its cruise
            var best: (Float, Float) = (.infinity, 0)
            for r in roads { let d = project(p, on: r).0; if d < best.0 { best = (d, r.cruise) } }
            return best
        }
        func centre(_ s: Int) -> SIMD2<Float> { stops[s].heads.reduce(SIMD2<Float>(0, 0), +) / Float(stops[s].heads.count) }
        var stretch = Array(stops.indices)                            // union-find
        func root(_ i: Int) -> Int { var i = i; while stretch[i] != i { i = stretch[i] }; return i }
        var cruiseBetween: [Int: Float] = [:]
        for a in stops.indices {
            for b in stops.indices where b > a {
                let pA = centre(a), pB = centre(b)
                guard length((pB - pA) * SIMD2(pa, 1)) < 0.3 else { continue }
                // joined if the way between them runs along paint, but for a few gaps between strokes
                var slowest = Float.infinity, off = 0
                for k in 0...16 {
                    let (d, cruise) = onRoad(pA + (pB - pA) * Float(k) / 16)
                    if d > 0.02 { off += 1 } else { slowest = min(slowest, cruise) }
                }
                let joined = off <= 3
                if joined { stretch[root(b)] = root(a); cruiseBetween[a * 1000 + b] = slowest }
            }
        }
        waveOrder = []
        var groups: [Int: [Int]] = [:]
        for s in stops.indices { groups[root(s), default: []].append(s) }
        for (_, members) in groups.sorted(by: { $0.key < $1.key }) {
            // in order along the stretch: by the longer extent of its stops
            let pts = members.map { centre($0) * SIMD2(pa, 1) }
            let span = (pts.map(\.x).max()! - pts.map(\.x).min()!, pts.map(\.y).max()! - pts.map(\.y).min()!)
            var chain = members.sorted { span.0 > span.1 ? centre($0).x < centre($1).x : centre($0).y < centre($1).y }
            if chain.count > 1 && rng.chance(0.5) { chain.reverse() }
            for (k, s) in chain.enumerated() {
                if k > 0 {
                    let prev = chain[k - 1]
                    let gap = length((centre(s) - centre(prev)) * SIMD2(pa, 1))
                    let cruise = cruiseBetween[min(s, prev) * 1000 + max(s, prev)] ?? roads[stops[s].road].cruise
                    stops[s].follows = prev
                    stops[s].travel = gap / max(cruise, 1e-4)
                }
                waveOrder.append(s)
            }
        }
    }

    /// Distance (photo heights) from a point to a road, and how far along the road it lies.
    private func project(_ p: SIMD2<Float>, on road: Road) -> (Float, Float) {
        let pa = city.data.photoAspect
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
        let pa = city.data.photoAspect
        let cover: Float = aspect > pa ? aspect / pa : 1
        photoScale = aspect > pa ? SIMD2(1, aspect / pa) : SIMD2(pa / aspect, 1)
        discRadius = city.data.discRadius * cover * RainRenderer.photoLayerZoom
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

    // MARK: - Signals

    private func phase(at clock: Float) -> SignalPhase {
        var t = clock.truncatingRemainder(dividingBy: cycleLength)
        if t < 0 { t += cycleLength }
        for (phase, length) in cycle {
            if t < length { return phase }
            t -= length
        }
        return .red
    }

    /// Every stop's clock runs on; a stop in a green wave runs its red a little slower or faster
    /// until it lags the stop before it by the drive between them. Only red is ever stretched or
    /// cut (by at most a third), so green and amber always last their full time.
    private func updateSignals(dt: Float) {
        for s in waveOrder {
            var rate: Float = 1
            if let lead = stops[s].follows, phase(at: stops[s].clock) == .red {
                let target = stops[lead].clock - stops[s].travel
                var err = (stops[s].clock - target).truncatingRemainder(dividingBy: cycleLength)
                if err > cycleLength / 2 { err -= cycleLength }
                if err < -cycleLength / 2 { err += cycleLength }
                rate = 1 - min(max(err / 6, -0.35), 0.35)
            }
            stops[s].clock += dt * rate
        }
    }

    /// How far a stop is from its green wave (seconds; 0 when it is in step, or leads one).
    func waveError(ofStop s: Int) -> Float {
        guard let lead = stops[s].follows else { return 0 }
        var err = (stops[s].clock - (stops[lead].clock - stops[s].travel)).truncatingRemainder(dividingBy: cycleLength)
        if err > cycleLength / 2 { err -= cycleLength }
        if err < -cycleLength / 2 { err += cycleLength }
        return err
    }

    // MARK: - Traffic

    private func updateTraffic(dt: Float) {
        time += dt
        updateSignals(dt: dt)

        // new cars at the ends of the roads: now and then on the streets, more on the medium roads,
        // a steady stream on the highways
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
                let wait: Float
                switch (r.kind, increasedTraffic) {
                case (.highway, false): wait = rng.range(0.8, 3.0)
                case (.highway, true):  wait = rng.range(0.4, 1.2)
                case (.medium, false):  wait = rng.range(8, 30)
                case (.medium, true):   wait = rng.range(2, 6)
                case (.street, false):  wait = rng.range(25, 110)
                case (.street, true):   wait = rng.range(4, 15)
                }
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
            for s in r.stops {
                let line = c.incoming ? stops[s].stopIn : stops[s].stopOut
                let toLine = (line - c.distance) * dir
                guard toLine > -1e-4 else { continue }
                let decel = c.cruise / 2.5
                let stop: Bool
                switch phase(at: stops[s].clock) {
                case .red, .redAmber: stop = true
                case .green: stop = false
                case .amber: stop = c.speed * c.speed / (2 * decel) <= toLine + r.gap * 0.2   // can still stop
                }
                if stop { room = min(room, toLine) }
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

    /// Police: a car with its lights on, now and then. Often on the highways; on patrol in the
    /// city only once in a while, on a street or medium road picked at random (the longer ones more
    /// often). How often depends on the city (`PhotoCity.patrol`).
    private func updatePolice(dt: Float) {
        nextHighwayPolice -= dt
        nextCityPolice -= dt
        if nextHighwayPolice <= 0 {
            let highways = roads.indices.filter { roads[$0].highway }
            nextHighwayPolice = spawnPolice(on: highways, weighted: false)
                ? (increasedPatrol ? rng.range(8, 25) : rng.range(45, 150) / city.patrol) : 1
        }
        if nextCityPolice <= 0 {
            let streets = roads.indices.filter { !roads[$0].highway }
            nextCityPolice = spawnPolice(on: streets, weighted: true)
                ? (increasedPatrol ? rng.range(15, 40) : rng.range(120, 360) / city.patrol) : 1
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

    /// Where a car is (photo fractions), and its own left (a unit vector in the photo, y down).
    private func place(_ c: Car) -> (position: SIMD2<Float>, left: SIMD2<Float>) {
        let r = roads[c.road]
        let pa = city.data.photoAspect
        let d = min(max(c.distance, 0), r.length)
        var k = 1
        while k < r.lengths.count - 1 && r.lengths[k] < d { k += 1 }
        let a = r.points[k - 1], b = r.points[k]
        let t = (d - r.lengths[k - 1]) / max(r.lengths[k] - r.lengths[k - 1], 1e-6)
        let centre = a + (b - a) * t
        // looking along the road away from us (near → far), incoming cars keep to its left;
        // the left turns gradually from one point to the next, so a car never jumps sideways
        var left = r.lefts[k - 1] * (1 - t) + r.lefts[k] * t
        left /= max(length(left), 1e-6)
        let offset = left * (c.incoming ? r.lane : -r.lane)
        // an outgoing car heads away, so its left is the road's; an incoming one's is the other side
        return (centre + offset / SIMD2(pa, 1), c.incoming ? -left : left)
    }

    // MARK: - Emission

    private func emitAll() {
        emitter.begin()
        let e = city.exposure

        for l in city.data.lights {
            let p = glass(l.position)
            emitter.light(p.x, p.y, discRadius, l.intensity * e * city.lampLevel, l.color, l.position.x * 37 + l.position.y * 11)
        }
        for f in flickers {
            let p = glass(f.light.position)
            emitter.light(p.x, p.y, discRadius, f.light.intensity * f.level * e * city.lampLevel, f.light.color, f.seed)
        }

        // traffic lights: red on top, amber, green below
        for (n, stop) in stops.enumerated() {
            let phase = phase(at: stop.clock)
            let lit: [(SIMD3<Float>, Bool, Float)] = [
                (Self.signalRed, phase == .red || phase == .redAmber, -1),
                (Self.signalAmber, phase == .redAmber || phase == .amber, 0),
                (Self.signalGreen, phase == .green, 1),
            ]
            for (h, head) in stop.heads.enumerated() {
                let s = depthScale(head.y)
                for (color, on, row) in lit where on {
                    let p = glass(head + SIMD2(0, row * 0.0016 * s))
                    emitter.light(p.x, p.y, discRadius, 1.7 * s * e, color, Float(n * 3 + h) * 0.37 + row * 0.1 + 0.5)
                }
            }
        }

        for c in cars {
            let r = roads[c.road]
            // fade in and out at the ends of the road (where it goes behind something)
            let edge = min(r.gap, r.length * 0.25)
            let fade = smoothStep(0, edge, c.distance) * smoothStep(0, edge, r.length - c.distance)
            let (pos, left) = place(c)
            let s = depthScale(pos.y)
            let base = 2.4 * pow(max(s, 0.25), 1.2) * e
            let near = base * c.power * fade
            let p = glass(pos)
            if c.incoming {
                emitter.light(p.x, p.y, discRadius * 0.9, near, Self.headlight, c.seed)
            } else {
                emitter.light(p.x, p.y, discRadius * 0.9, near * (0.4 + 0.5 * c.braking), Self.tailLight, c.seed)
            }
            if c.police { emitFlasher(of: c, at: pos, left: left, depth: s, power: base, fade: fade) }
        }
    }

    /// A police light bar. `power`: a headlight's brightness at the car, before the fade at the
    /// ends of the road; the strobes outshine everything around them, and fade with the car.
    private func emitFlasher(of c: Car, at pos: SIMD2<Float>, left: SIMD2<Float>, depth s: Float, power: Float, fade: Float) {
        let t = (time + c.seed * 0.8).truncatingRemainder(dividingBy: 0.8)
        let flash = { (start: Float) -> Bool in (t >= start && t < start + 0.07) || (t >= start + 0.13 && t < start + 0.20) }
        let roof = pos + SIMD2(0, -0.0035 * s)
        let pa = city.data.photoAspect
        let strobe = max(power, 0.6) * 21 * fade * city.strobeLevel
        switch city.police {
        case .bulgarian:
            // all blue: a double flash on one side, then on the other
            for (side, start) in [(Float(-1), Float(0)), (1, 0.4)] where flash(start) {
                let p = glass(roof + SIMD2(side * 0.0045 * s / pa, 0))
                emitter.light(p.x, p.y, discRadius, strobe, Self.policeBlue, c.seed + side * 0.2)
            }
        case .american:
            // red on the car's left, blue on its right, each a double flash in turn, and a white
            // flash from the middle of the bar between them. The bar lies across the car: seen
            // from up here its depth is foreshortened.
            let across = SIMD2(left.x, left.y * 0.5) * 0.0045 * s
            let bars: [(Float, Float, SIMD3<Float>, Float)] = [(1, 0, Self.policeRed, 1), (-1, 0.4, Self.policeBlue, 1)]
            for (side, start, color, k) in bars where flash(start) {
                let p = glass(roof + SIMD2(across.x * side / pa, across.y * side))
                emitter.light(p.x, p.y, discRadius, strobe * k, color, c.seed + side * 0.2)
            }
            if (t >= 0.27 && t < 0.32) || (t >= 0.67 && t < 0.72) {
                let p = glass(roof)
                emitter.light(p.x, p.y, discRadius, strobe * 0.7, Self.policeWhite, c.seed + 0.5)
            }
        }
    }
}
