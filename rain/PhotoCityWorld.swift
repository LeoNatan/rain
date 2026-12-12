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
//  left of the road, cars going away (tail lights) on the right. Highways have three lanes each way,
//  medium roads two, streets one (two on a wide near street); the inside lanes run a little faster,
//  and drivers move over (signalling, mostly) to pass a slower vehicle, or back to the right. Every
//  driver is their own: the speed they like (wandering a little), the time they keep to the car
//  ahead, how briskly they pull away and how late they move off at green; they follow the
//  Intelligent Driver Model, and on the faster roads now and then touch the brakes for no reason,
//  which ripples back through the cars behind. They arrive in waves: busy spells and lulls, and on
//  the city roads bunches let through by a light somewhere out of sight. Most are cars (halogen,
//  xenon or LED headlights, the odd lamp out, now and then high beams), some trucks and buses (slower,
//  longer, with marker lights up top), a few motorcycles (one lamp, weaving a little). Close enough,
//  a vehicle's lamps part into a pair.
//
//  Every stop runs its own signal,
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
    /// American cars often signal at the back with the red tail lamps rather than amber ones.
    var redRearSignals = false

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
                                        strobeLevel: 1.3, redRearSignals: true)
    static let goldenGate = PhotoCity(photo: "GoldenGate", data: .goldenGate, exposure: 0.8, lampLevel: 1,
                                      horizon: 0.55, depthSpan: 0.35, police: .american, patrol: 1.6, redAmber: false,
                                      redRearSignals: true)
}

final class PhotoCityWorld: SceneWorld {

    private static let halogen = SIMD3<Float>(1.0, 0.82, 0.58)
    private static let xenon = SIMD3<Float>(0.80, 0.87, 1.0)
    private static let led = SIMD3<Float>(0.92, 0.95, 1.0)
    private static let tailLights: [SIMD3<Float>] = [SIMD3(1.0, 0.04, 0.02), SIMD3(0.95, 0.02, 0.04), SIMD3(1.0, 0.12, 0.03)]
    private static let indicator = SIMD3<Float>(1.0, 0.45, 0.04)
    private static let marker = SIMD3<Float>(1.0, 0.55, 0.08)
    private static let busSign = SIMD3<Float>(1.0, 0.62, 0.15)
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
    /// The part of a cycle a stop lets cars through (green and amber).
    private let greenShare: Float

    private struct Road {
        var kind: PhotoSceneData.RoadKind
        var points: [SIMD2<Float>]          // photo fractions, far end first
        var lengths: [Float]                // cumulative, in photo heights
        /// At each point: the road's left, looking along it away from us (unit, aspect-corrected,
        /// image axes), averaged over the two segments that meet there, so lanes bend smoothly.
        var lefts: [SIMD2<Float>]
        var cruise: Float                   // photo heights per second
        var gap: Float                      // a car's spacing in traffic, photo heights: stop lines and the fades at the ends
        var lanes: Int                      // each way
        var metre: Float                    // photo heights
        var flows: [Flow]                   // arrivals: incoming, outgoing
        var stops: [Int] = []               // its traffic-light stops, nearest the far end first
        var length: Float { lengths.last ?? 0 }
        var highway: Bool { kind == .highway }

        /// A lane's middle from the centre line (photo heights); lane 0 is the inside one. Lanes are 3.5 m.
        func laneOffset(_ lane: Float) -> Float { metre * 3.5 * (lane + 0.5) }
        /// The inside lanes run a little faster than the outside ones.
        func laneFactor(_ lane: Int) -> Float { 1 + 0.05 * (Float(lanes - 1) / 2 - Float(lane)) }
    }

    /// Arrivals at one end of a road: a Poisson stream whose rate drifts between busy spells and
    /// lulls; on the city roads, now and then a bunch let through by a light out of sight.
    private struct Flow {
        var next: Float                     // seconds until the next vehicle may come in
        var level: Float = 1                // the rate, relative to the road's usual
        var target: Float = 1
        var retarget: Float
        var bunch = 0                       // vehicles still to come in the current bunch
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

    private enum Vehicle { case car, truck, bus, motorcycle }

    /// A vehicle and its driver. Lengths in photo heights (the road's metres), times in seconds.
    private struct Car {
        var road: Int
        var incoming: Bool                  // towards us: along the road, far → near
        var distance: Float                 // along the road, photo heights (the vehicle's middle)
        var speed: Float = 0
        var kind = Vehicle.car
        var police = false                  // lights flashing on the roof
        var seed: Float
        var id = 0                          // its lamps' slots (see `emitAll`)

        // the driver (Intelligent Driver Model)
        var cruise: Float = 0               // the speed they like on this road
        var drift: Float = 0                // their speed wandering around it, a fraction of it
        var headway: Float = 1.5            // time they keep to the vehicle ahead
        var jam: Float = 0                  // bumper to bumper, standing
        var length: Float = 0
        var accel: Float = 0, decel: Float = 0   // comfortable, photo heights per second²
        var reaction: Float = 1             // before they move off when the way clears
        var hold: Float = 0
        var tap: Float = 0, tapStrength: Float = 0   // a touch of the brakes: time left, part of decel
        var acceleration: Float = 0
        var runsStop = -1                   // the stop whose amber they chose to go through

        // the lane
        var lane = 0
        var laneFrom: Float = 0, laneShift: Float = 1   // a lane change: the lane left, how far across (0…1)
        var shiftTime: Float = 3
        var pendingLane = -1                // signalling to move over to it
        var signalLead: Float = 0           // signalling left before they move over
        var signal: Float = 0               // turn signal: 1 right, -1 left, 0 off
        var think: Float = 0                // until they next look at the other lanes
        var sway: Float = 0                 // where in the lane they keep, metres off its middle

        // the lamps
        var braking: Float = 0              // brake lights, 0…1
        var power: Float = 1
        var head = PhotoCityWorld.halogen
        var tail = PhotoCityWorld.tailLights[0]
        var dead = 0                        // a lamp out: 0 none, 1 the left one, 2 the right one
        var redSignals = false              // the rear turn signals are the red tail lamps

        var heavy: Bool { kind == .truck || kind == .bus }
        var lanePos: Float { laneFrom + (Float(lane) - laneFrom) * smoothStep(0, 1, laneShift) }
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
    private var nextCarID = 0
    /// The first of the vehicles' light slots, past every lamp and signal.
    private static let carSlots = 4096
    private var time: Float = 0
    private var nextHighwayPolice: Float = 0, nextCityPolice: Float = 0   // seconds

    /// Testing: many more cars. Switching it on cuts short any long wait for the next one.
    var increasedTraffic = false {
        didSet {
            guard increasedTraffic else { return }
            for i in roads.indices {
                for d in 0..<2 { roads[i].flows[d].next = min(roads[i].flows[d].next, rng.range(0, 4)) }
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
        greenShare = cycle.filter { $0.0 == .green || $0.0 == .amber }.reduce(0) { $0 + $1.1 } / cycleLength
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
            let lanes: Int
            switch r.kind {
            case .highway: lanes = 3
            case .medium:  lanes = 2
            case .street:  lanes = r.width > 0 ? 2 : 1
            }
            // a near road was painted edge to edge: its lanes (3.5 m) and a verge fill its painted
            // width. Elsewhere each way's lanes are centred where its one lane used to be.
            let metre = r.width > 0 ? r.width / (7 * Float(lanes) + 2) : 2 * lane * s / Float(lanes) / 3.5
            let flows = (0..<2).map { _ in Flow(next: rng.range(0, 20), level: rng.range(0.5, 1.5),
                                                target: rng.range(0.5, 1.5), retarget: rng.range(10, 120)) }
            return Road(kind: r.kind, points: r.points, lengths: lengths, lefts: lefts,
                        cruise: cruise * s * near,
                        gap: 0.016 * s * near,
                        lanes: lanes, metre: metre, flows: flows)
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
        updateArrivals(dt: dt)
        updatePolice(dt: dt)

        // drive: follow the vehicle ahead, stop for the lights, move over now and then
        let snapshot = cars
        for i in cars.indices {
            var c = cars[i]
            let r = roads[c.road]
            let dir: Float = c.incoming ? 1 : -1

            // the speed they would like: their own, wandering slowly, a little more in the inside lanes
            c.drift += -c.drift * dt / 15 + rng.range(-1, 1) * 0.032 * sqrt(dt)
            c.drift = min(max(c.drift, -0.15), 0.15)
            let v0 = desired(c)

            // the vehicle ahead in its lane, and in the lane it is leaving while still partly in it
            var acc = idm(c, cruise: v0, gap: .infinity, closing: 0)
            var room = Float.infinity
            var lanes = [c.lane]
            if c.laneShift < 1 { lanes.append(Int(c.laneFrom.rounded())) }
            if c.pendingLane >= 0 { lanes.append(c.pendingLane) }      // easing off to slot in
            for l in lanes {
                guard let ahead = leader(of: c, index: i, lane: l, among: snapshot) else { continue }
                let a = idm(c, cruise: v0, gap: ahead.gap, closing: c.speed - ahead.car.speed)
                acc = min(acc, l == c.lane || c.laneShift < 1 ? a : max(a, -c.decel * 0.3))
                if l == c.lane || c.laneShift < 1 { room = min(room, ahead.gap) }
            }

            // the lights: a red is a standing car at the line; at amber, stop if they still can
            for s in r.stops {
                let line = c.incoming ? stops[s].stopIn : stops[s].stopOut
                let toLine = (line - c.distance) * dir
                guard toLine > -1e-4 else {
                    if c.runsStop == s { c.runsStop = -1 }
                    continue
                }
                guard c.runsStop != s else { continue }
                let stop: Bool
                switch phase(at: stops[s].clock) {
                case .red, .redAmber: stop = true
                case .green: stop = false
                case .amber:
                    stop = c.speed * c.speed / (2 * c.decel * 1.6) <= toLine
                    if !stop { c.runsStop = s }
                }
                if stop {
                    acc = min(acc, idm(c, cruise: v0, gap: toLine - c.length / 2, closing: c.speed))
                    room = min(room, toLine)
                }
            }

            // a touch of the brakes for no reason, on the faster roads: it ripples back through the
            // cars behind
            if c.tap > 0 {
                c.tap -= dt
                acc = min(acc, -c.decel * c.tapStrength)
            } else if r.kind != .street && !c.police && c.speed > v0 * 0.6 && rng.chance(dt / 50) {
                c.tap = rng.range(0.4, 1.4)
                c.tapStrength = rng.range(0.3, 0.9)
            }

            // standing: they move off a moment after the way clears
            if c.speed < v0 * 0.02 {
                if acc > 0 {
                    if c.hold > 0 { c.hold -= dt; acc = 0 }
                } else {
                    c.hold = c.reaction
                }
            }

            acc = max(acc, -c.decel * 4)
            c.acceleration = acc
            c.speed = max(0, c.speed + acc * dt)
            let slowing = acc < -c.decel * 0.2 || c.speed < v0 * 0.03
            c.braking += ((slowing ? 1 : 0) - c.braking) * min(1, dt * 8)
            // never past the stop line or into the vehicle ahead; there it stands still
            c.distance += dir * min(c.speed * dt, max(room, 0))
            if room <= c.cruise * 1e-3 { c.speed = 0 }

            // lanes: signal, then move over
            if c.pendingLane >= 0 {
                c.signalLead -= dt
                if c.signalLead <= 0 {
                    c.laneFrom = c.lanePos
                    c.lane = c.pendingLane
                    c.pendingLane = -1
                    c.laneShift = 0
                }
            }
            if c.laneShift < 1 {
                c.laneShift = min(1, c.laneShift + dt / c.shiftTime)
                if c.laneShift > 0.85 { c.signal = 0 }
            }
            considerLaneChange(&c, index: i, among: snapshot, cruise: v0, dt: dt)
            cars[i] = c
        }
        cars.removeAll { c in c.distance < -1e-4 || c.distance > roads[c.road].length + 1e-4 }
    }

    /// The speed a driver would like, where they are.
    private func desired(_ c: Car) -> Float {
        c.cruise * (1 + c.drift) * roads[c.road].laneFactor(c.lane)
    }

    /// Intelligent Driver Model: the acceleration a driver wants, at `cruise` on a free road,
    /// `gap` (bumper to bumper) behind something they close on at `closing`.
    private func idm(_ c: Car, cruise v0: Float, gap: Float, closing dv: Float) -> Float {
        let v = c.speed
        let x = v / max(v0, 1e-6)
        let free = 1 - x * x * x * x
        guard gap.isFinite else { return c.accel * free }
        let wanted = c.jam + max(0, v * c.headway + v * dv / (2 * sqrt(c.accel * c.decel)))
        let q = wanted / max(gap, c.jam * 0.05)
        return c.accel * (free - q * q)
    }

    /// Whether a vehicle is in a lane, or moving into or out of it.
    private func occupies(_ o: Car, _ lane: Int) -> Bool {
        o.lane == lane || o.pendingLane == lane || abs(o.lanePos - Float(lane)) < 0.75
    }

    /// The nearest vehicle ahead of `c` (at `index` in `cars`) in a lane, and the gap to it, bumper to bumper.
    private func leader(of c: Car, index: Int, lane: Int, among cars: [Car]) -> (car: Car, gap: Float)? {
        let dir: Float = c.incoming ? 1 : -1
        var best: (car: Car, gap: Float)?
        for (j, o) in cars.enumerated() where j != index && o.road == c.road && o.incoming == c.incoming && occupies(o, lane) {
            let ahead = (o.distance - c.distance) * dir
            guard ahead > 0 || (ahead == 0 && j > index) else { continue }
            let gap = ahead - (o.length + c.length) / 2
            if gap < (best?.gap ?? .infinity) { best = (o, gap) }
        }
        return best
    }

    /// The nearest vehicle behind `c` in a lane, and the gap to it, bumper to bumper.
    private func follower(of c: Car, index: Int, lane: Int, among cars: [Car]) -> (car: Car, gap: Float)? {
        let dir: Float = c.incoming ? 1 : -1
        var best: (car: Car, gap: Float)?
        for (j, o) in cars.enumerated() where j != index && o.road == c.road && o.incoming == c.incoming && occupies(o, lane) {
            let behind = (c.distance - o.distance) * dir
            guard behind > 0 || (behind == 0 && j < index) else { continue }
            let gap = behind - (o.length + c.length) / 2
            if gap < (best?.gap ?? .infinity) { best = (o, gap) }
        }
        return best
    }

    /// Now and then a driver looks at the lanes beside them: they move over to get past a slower
    /// vehicle when there is room, now and then back to the right, and once in a while for no
    /// reason at all; never if it would make the one they cut in front of brake hard.
    private func considerLaneChange(_ c: inout Car, index i: Int, among cars: [Car], cruise v0: Float, dt: Float) {
        let r = roads[c.road]
        guard r.lanes > 1, c.laneShift >= 1, c.pendingLane < 0 else { return }
        c.think -= dt
        guard c.think <= 0 else { return }
        c.think = rng.range(0.6, 1.6)
        guard c.speed > v0 * 0.3 else { return }

        let here = leader(of: c, index: i, lane: c.lane, among: cars)
        let accHere = idm(c, cruise: v0, gap: here?.gap ?? .infinity, closing: c.speed - (here?.car.speed ?? 0))
        var best: (lane: Int, gain: Float)?
        for l in [c.lane - 1, c.lane + 1] where l >= 0 && l < r.lanes {
            if c.heavy && r.lanes > 2 && l == 0 { continue }     // heavy vehicles keep out of the inside lane
            let ahead = leader(of: c, index: i, lane: l, among: cars)
            if let a = ahead, a.gap < c.jam + c.speed * c.headway * 0.4 { continue }
            if let b = follower(of: c, index: i, lane: l, among: cars) {
                let f = b.car
                let forced = idm(f, cruise: f.cruise, gap: b.gap, closing: f.speed - c.speed)
                if b.gap < f.jam + f.speed * f.headway * 0.4 || forced < -f.decel * 0.7 { continue }
            }
            let there = v0 * r.laneFactor(l) / r.laneFactor(c.lane)
            let accThere = idm(c, cruise: there, gap: ahead?.gap ?? .infinity, closing: c.speed - (ahead?.car.speed ?? 0))
            var gain = accThere - accHere
            if l > c.lane && rng.chance(0.08) { gain += c.accel * 0.3 }     // keep right
            if rng.chance(0.005) { gain += c.accel }                         // for no reason at all
            let threshold = (c.police ? 0.05 : 0.2) * c.accel
            if gain > threshold && gain > (best?.gain ?? -.infinity) { best = (l, gain) }
        }
        guard let b = best else { return }
        c.pendingLane = b.lane
        // some never signal
        if rng.chance(0.15) {
            c.signal = 0
            c.signalLead = 0
        } else {
            c.signal = b.lane > c.lane ? 1 : -1
            c.signalLead = rng.range(0.8, 2.2)
        }
        c.shiftTime = c.police ? rng.range(1.5, 2.2) : rng.range(2.2, 4)
    }

    /// New vehicles at the ends of the roads: now and then on the streets, more on the medium
    /// roads, a steady stream on the highways; busier and quieter in turn.
    private func updateArrivals(dt: Float) {
        for i in roads.indices {
            for d in 0..<2 {
                var f = roads[i].flows[d]
                f.retarget -= dt
                if f.retarget <= 0 {
                    f.target = rng.chance(0.15) ? rng.range(0.1, 0.35) : rng.range(0.5, 1.7)
                    f.retarget = rng.range(40, 160)
                }
                f.level += (f.target - f.level) * min(1, dt / 25)
                f.next -= dt
                if f.next <= 0 {
                    let r = roads[i]
                    if !spawn(on: i, incoming: d == 0) {
                        f.next = 0.3
                    } else if f.bunch > 0 {
                        f.bunch -= 1
                        f.next = rng.range(1.2, 3.5)
                    } else {
                        // mean seconds between arrivals (or bunches, on the city roads)
                        let mean: Float
                        switch (r.kind, increasedTraffic) {
                        case (.highway, false): mean = 1.9
                        case (.highway, true):  mean = 0.8
                        case (.medium, false):  mean = 38
                        case (.medium, true):   mean = 8
                        case (.street, false):  mean = 130
                        case (.street, true):   mean = 19
                        }
                        // never more than the road's lights can let through, or it jams for good
                        let perArrival: Float = r.highway ? 1 : 2.5                   // vehicles, with the bunch
                        let floor = perArrival / ((increasedTraffic ? 0.6 : 0.5) * capacity(of: r))
                        f.next = -log(max(rng.unit(), 1e-4)) * max(mean / f.level, floor)
                        if !r.highway { f.bunch = Int(rng.range(0, 4)) }
                    }
                }
                roads[i].flows[d] = f
            }
        }
    }

    /// Vehicles per second one way of a road takes: a lane lets one through about every 2.5
    /// seconds while its lights are green (less again past several stops, whose green wave runs
    /// one way only), or every 1.3 s where there are none.
    private func capacity(of r: Road) -> Float {
        guard !r.stops.isEmpty else { return Float(r.lanes) / 1.3 }
        return Float(r.lanes) / 2.5 * greenShare * (r.stops.count > 1 ? 0.75 : 1)
    }

    /// A new vehicle and its driver, for road `i`, not yet placed.
    private func makeCar(on i: Int, incoming: Bool, police: Bool) -> Car {
        let r = roads[i]
        let m = r.metre
        var c = Car(road: i, incoming: incoming, distance: incoming ? 0 : r.length, police: police, seed: rng.unit())
        if !police {
            let (truck, bus, bike): (Float, Float, Float)
            switch r.kind {
            case .highway: (truck, bus, bike) = (0.09, 0.02, 0.03)
            case .medium:  (truck, bus, bike) = (0.04, 0.04, 0.04)
            case .street:  (truck, bus, bike) = (0.02, 0.03, 0.05)
            }
            let x = rng.unit()
            c.kind = x < truck ? .truck : x < truck + bus ? .bus : x < truck + bus + bike ? .motorcycle : .car
        }
        // (length m, liked speed, headway s, standing gap m, seconds to pull away to speed, to stop from it, reaction s)
        let speed: Float, start: Float, stop: Float
        switch c.kind {
        case .car:
            c.length = 4.6 * m
            speed = police ? rng.range(1.15, 1.3) : 1 + rng.range(-0.12, 0.12) + rng.range(-0.06, 0.06)
            c.headway = police ? 0.9 : rng.chance(0.08) ? rng.range(0.5, 0.8) : rng.range(0.9, 2.2)
            c.jam = rng.range(1.5, 3) * m
            start = rng.range(3, 5); stop = rng.range(2.2, 3.2)
            c.reaction = rng.range(0.3, 1.0)
        case .truck:
            c.length = 14 * m
            speed = rng.range(0.84, 0.92)
            c.headway = rng.range(1.8, 2.8)
            c.jam = 3 * m
            start = rng.range(8, 12); stop = 3.5
            c.reaction = rng.range(0.8, 1.6)
        case .bus:
            c.length = 12 * m
            speed = rng.range(0.86, 0.94)
            c.headway = rng.range(1.6, 2.4)
            c.jam = 2.5 * m
            start = rng.range(6, 8); stop = 3.2
            c.reaction = rng.range(0.6, 1.4)
        case .motorcycle:
            c.length = 2.2 * m
            speed = rng.range(1.0, 1.12)
            c.headway = rng.range(0.8, 1.6)
            c.jam = 1.5 * m
            start = rng.range(2.5, 3.5); stop = 2.2
            c.reaction = rng.range(0.3, 0.9)
        }
        c.cruise = r.cruise * speed
        c.accel = r.cruise / start
        c.decel = r.cruise / stop
        c.sway = c.kind == .motorcycle ? rng.range(-0.6, 0.6) : rng.range(-0.35, 0.35)
        c.think = rng.range(0, 1.5)

        // lamps
        let lamp = rng.unit()
        c.head = police || lamp > 0.55 ? Self.led : lamp < 0.4 ? Self.halogen : Self.xenon
        c.power = rng.range(0.75, 1.25) * (c.head == Self.halogen ? 0.9 : 1.1)
        if incoming && rng.chance(0.025) { c.power *= 1.8 }       // high beams
        c.tail = Self.tailLights[min(Int(rng.unit() * 3), 2)]
        if rng.chance(0.03) { c.dead = rng.chance(0.5) ? 1 : 2 }
        c.redSignals = city.redRearSignals && rng.chance(0.45)
        return c
    }

    /// Puts a new vehicle at the start of road `i` in a lane with room for it to come in; false if
    /// there is none.
    @discardableResult
    private func spawn(on i: Int, incoming: Bool, police: Bool = false) -> Bool {
        let r = roads[i]
        var c = makeCar(on: i, incoming: incoming, police: police)
        var options: [(lane: Int, speed: Float, weight: Float)] = []
        for l in 0..<r.lanes {
            if c.heavy && r.lanes > 2 && l == 0 { continue }
            c.lane = l
            c.laneFrom = Float(l)
            var speed = c.cruise
            if let ahead = leader(of: c, index: -1, lane: l, among: cars) {
                let need = c.jam + c.headway * min(c.cruise, ahead.car.speed) * 0.6
                guard ahead.gap >= need else { continue }
                if ahead.gap < need * 4 { speed = min(c.cruise, ahead.car.speed) }
            }
            // most keep to the right; heavy vehicles more so
            options.append((l, speed, 1 + Float(l) * (c.heavy ? 3 : 0.3)))
        }
        guard !options.isEmpty else { return false }
        var x = rng.unit() * options.reduce(0) { $0 + $1.weight }
        var pick = options[options.count - 1]
        for o in options { x -= o.weight; if x <= 0 { pick = o; break } }
        c.lane = pick.lane
        c.laneFrom = Float(pick.lane)
        c.speed = pick.speed
        c.id = nextCarID
        nextCarID += 1
        cars.append(c)
        return true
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
        return spawn(on: pick, incoming: rng.chance(0.5), police: true)
    }

    /// Where a vehicle is (photo fractions), and its own left (a unit vector in the photo, y down).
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
        // its lane, where in it the driver keeps, and a slow wander (a motorcycle weaves more)
        let weave: Float = c.kind == .motorcycle ? 0.3 * sin(time * 1.3 + c.seed * 40) : 0.12 * sin(time * 0.4 + c.seed * 40)
        let lateral = r.laneOffset(c.lanePos) + (c.sway + weave) * r.metre
        let offset = left * (c.incoming ? lateral : -lateral)
        // an outgoing car heads away, so its left is the road's; an incoming one's is the other side
        return (centre + offset / SIMD2(pa, 1), c.incoming ? -left : left)
    }

    // MARK: - Emission

    private func emitAll() {
        emitter.begin()
        let e = city.exposure

        // every light keeps its slot from frame to frame (see `SceneEmitter.light`): the lamps,
        // then the flickering ones, the signals, and from `carSlots` on, eight to a vehicle
        for (n, l) in city.data.lights.enumerated() {
            let p = glass(l.position)
            emitter.light(p.x, p.y, discRadius, l.intensity * e * city.lampLevel, l.color, l.position.x * 37 + l.position.y * 11,
                          slot: n)
        }
        for (n, f) in flickers.enumerated() {
            let p = glass(f.light.position)
            emitter.light(p.x, p.y, discRadius, f.light.intensity * f.level * e * city.lampLevel, f.light.color, f.seed,
                          slot: city.data.lights.count + n)
        }
        let signalSlots = city.data.lights.count + flickers.count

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
                    emitter.light(p.x, p.y, discRadius, 1.7 * s * e, color, Float(n * 3 + h) * 0.37 + row * 0.1 + 0.5,
                                  slot: signalSlots + (n * 8 + h) * 3 + Int(row) + 1)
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
            // a lamp's disc is the same size near or far, so its light falls off with the square
            // of the distance, as `s` (1 / distance) squared; as bright as before close up
            let near = min(s, 1.3)
            let base = 1.95 * near * near * e
            emitLamps(of: c, at: pos, left: left, power: base * c.power * fade)
            if c.police { emitFlasher(of: c, at: pos, left: left, depth: s, power: base, fade: fade) }
        }
    }

    /// A vehicle's lamps: headlights coming towards us, tail lights going away, its turn signal,
    /// and a heavy vehicle's lights up top. Close enough, a pair of lamps parts into two discs;
    /// further off they make one. `power`: one disc's worth for the pair.
    private func emitLamps(of c: Car, at pos: SIMD2<Float>, left: SIMD2<Float>, power: Float) {
        let r = roads[c.road]
        let pa = city.data.photoAspect
        let m = r.metre
        // a point on the vehicle: metres to its left of its middle, and up from its lamps (seen
        // from up here, a little foreshortened)
        func at(_ across: Float, _ up: Float = 0) -> SIMD2<Float> {
            glass(pos + left * (across * m) / SIMD2(pa, 1) + SIMD2(0, -up * m * 0.85))
        }
        func lamp(_ p: SIMD2<Float>, _ intensity: Float, _ color: SIMD3<Float>, _ k: Float) {
            emitter.light(p.x, p.y, discRadius * 0.9, intensity, color, c.seed + k * 0.137,
                          slot: Self.carSlots + (c.id % 1500) * 8 + Int(k))
        }
        let half: Float = c.heavy ? 1.05 : c.incoming ? 0.75 : 0.7
        let apart = 2 * half * m > city.data.discRadius * 0.18 && c.kind != .motorcycle
        let blink = c.signal != 0 && (time + c.seed * 0.7).truncatingRemainder(dividingBy: 0.7) < 0.38
        let signalAt = -c.signal * (half + 0.1)                 // right is minus left

        // the main pair
        let level = c.incoming ? 1 : 0.4 + 0.5 * c.braking
        let color = c.incoming ? c.head : c.tail
        let bike: Float = c.kind == .motorcycle ? (c.incoming ? 0.6 : 0.5) : 1
        if apart {
            for (side, k) in [(Float(1), Float(0)), (-1, 1)] where c.dead != (side > 0 ? 1 : 2) {
                // an American rear signal is the tail lamp on that side, flashing
                let flashing = blink && c.redSignals && !c.incoming && side * signalAt > 0
                lamp(at(side * half), power * level * 0.5 * (flashing ? 1.6 : 1), color, k)
            }
            // the high brake light
            if !c.incoming && c.kind == .car && c.braking > 0.05 {
                lamp(at(0, 0.5), power * 0.3 * c.braking, c.tail, 2)
            }
        } else {
            let flashing = blink && c.redSignals && !c.incoming
            lamp(at(0), power * level * bike * (c.dead != 0 ? 0.6 : 1) * (flashing ? 1.3 : 1), color, 0)
        }

        // the turn signal: amber, or at the back of many American cars the tail lamp (above)
        if blink && (c.incoming || !c.redSignals) {
            lamp(at(signalAt), power * 0.55, Self.indicator, 3)
        }

        // up top: a truck's cab marker lights (or red ones at the back), a bus's destination sign
        switch (c.kind, c.incoming) {
        case (.truck, true):
            if apart {
                for (k, x) in [Float(-0.6), 0, 0.6].enumerated() { lamp(at(x, 2.6), power * 0.09, Self.marker, 4 + Float(k)) }
            } else {
                lamp(at(0, 2.6), power * 0.22, Self.marker, 4)
            }
        case (.bus, true):
            lamp(at(0, 2.2), power * 0.3, Self.busSign, 4)
        case (.truck, false), (.bus, false):
            if apart {
                for (k, x) in [Float(-1.2), 1.2].enumerated() { lamp(at(x, c.kind == .truck ? 2.9 : 2.4), power * 0.1, c.tail, 4 + Float(k)) }
            } else {
                lamp(at(0, c.kind == .truck ? 2.9 : 2.4), power * 0.18, c.tail, 4)
            }
        default:
            break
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
