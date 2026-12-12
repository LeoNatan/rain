//
//  SceneWorld.swift
//  rain
//
//  What lies behind the glass. Every scene produces, each frame:
//   • bokeh lights  – out-of-focus point lights, drawn as aperture-shaped discs
//   • shapes        – neon tubes, glowing panels and reflection streaks; drawn into
//                     their own layer, then blurred at three radii and added to the scene
//  The background itself (sky, buildings, water…) is painted by the scene shader.
//

import Foundation
import simd

enum RainScene: String, CaseIterable {
    case street, river, tokyo, towers, landing, airport, traffic, plovdiv, sanFrancisco, goldenGate

    /// Localised name; the cities ("Tokyo", "Plovdiv", "San Francisco", "Golden Gate") are the same in every language.
    var title: String {
        switch self {
        case .street: return RainStrings.street
        case .river:  return RainStrings.river
        case .tokyo:  return "Tokyo"
        case .towers: return RainStrings.towers
        case .landing: return RainStrings.landing
        case .airport: return RainStrings.airport
        case .traffic: return RainStrings.traffic
        case .plovdiv: return "Plovdiv"
        case .sanFrancisco: return "San Francisco"
        case .goldenGate: return "Golden Gate"
        }
    }

    /// Facades are opaque and drawn far to near (nearer buildings hide farther ones);
    /// every other shape glows additively. (Airport mixes both: see `opaqueShapeCount`.)
    var opaqueShapes: Bool { self == .towers }

    /// Shader id and blur weights for the shape layer: (kind, sharp, soft, haze).
    var shaderParams: SIMD4<Float> {
        switch self {
        case .street: return SIMD4(0, 0, 0, 0)
        case .river:  return SIMD4(1, 0.20, 0.90, 0.15)
        case .tokyo:  return SIMD4(2, 0.75, 0.45, 0.35)
        case .towers: return SIMD4(3, 0.85, 0.22, 0.07)
        case .landing: return SIMD4(4, 0.30, 0.70, 0.30)
        case .airport: return SIMD4(5, 0.80, 0.25, 0.05)
        case .traffic: return SIMD4(6, 0.25, 0.70, 0.30)
        case .plovdiv, .sanFrancisco, .goldenGate: return SIMD4(7, 0.30, 0.65, 0.25)
        }
    }

    /// Highlights above SDR white on displays that can show them (a photograph with real lamps in it).
    var usesHDR: Bool { photoCity != nil }

    /// The camera never drifts, whatever "Still camera" says.
    var staticCamera: Bool { photoCity != nil }

    /// The scenes made from a photograph, with their lamps, roads and traffic (PhotoCityWorld).
    var photoCity: PhotoCity? {
        switch self {
        case .plovdiv: return .plovdiv
        case .sanFrancisco: return .sanFrancisco
        case .goldenGate: return .goldenGate
        default: return nil
        }
    }
}

/// Layout must match `ShapeInstance` in Shaders.metal.
/// Kinds: 0 panel, 1 tube, 2 water streak, 3 facade, 4 glare, 5 solid (opaque, Airport).
struct GPUShape {
    var a: SIMD4<Float> // p0.xy, p1.xy (glass units)
    var b: SIMD4<Float> // p2.xy, p3.xy
    var c: SIMD4<Float> // rgb, intensity
    var d: SIMD4<Float> // kind (0 panel, 1 tube, 2 water streak, 3 facade, 4 glare), width, pattern, reflection

    static func tube(_ p0: SIMD2<Float>, _ p1: SIMD2<Float>, width: Float,
                     color: SIMD3<Float>, intensity: Float, reflection: Bool = false) -> GPUShape {
        GPUShape(a: SIMD4(p0.x, p0.y, p1.x, p1.y), b: .zero,
                 c: SIMD4(color.x, color.y, color.z, intensity),
                 d: SIMD4(1, width, 0, reflection ? 1 : 0))
    }

    /// Corners in order around the panel. `pattern` > 0: lettering rows; −1/−2: two halves of an LED screen.
    static func panel(_ p: [SIMD2<Float>], color: SIMD3<Float>, intensity: Float,
                      pattern: Float = 0, reflection: Bool = false, kind: Float = 0) -> GPUShape {
        GPUShape(a: SIMD4(p[0].x, p[0].y, p[1].x, p[1].y), b: SIMD4(p[2].x, p[2].y, p[3].x, p[3].y),
                 c: SIMD4(color.x, color.y, color.z, intensity),
                 d: SIMD4(kind, 0, pattern, reflection ? 1 : 0))
    }
}

protocol SceneWorld: AnyObject {
    /// Passed to the scene shader as `U.e`.
    var sceneParams: SIMD4<Float> { get }
    var keepClockCornerClear: Bool { get set }
    func update(dt: Float, aspect: Float)
    func writeLights(into p: UnsafeMutablePointer<GPUBokeh>, capacity: Int) -> Int
    func writeShapes(into p: UnsafeMutablePointer<GPUShape>, capacity: Int) -> Int
    /// The first this many shapes are opaque (drawn far to near), the rest additive.
    var opaqueShapeCount: Int { get }
}

extension SceneWorld {
    var opaqueShapeCount: Int { 0 }
}

extension BokehField: SceneWorld {
    func writeLights(into p: UnsafeMutablePointer<GPUBokeh>, capacity: Int) -> Int { write(into: p, capacity: capacity) }
    func writeShapes(into p: UnsafeMutablePointer<GPUShape>, capacity: Int) -> Int { 0 }
}

/// Collects one frame's lights and shapes, culling what is off screen
/// (and, with the neon clock on, keeping its corner free of street lights).
final class SceneEmitter {
    static let maxLights = 4096            // San Francisco draws ~1500 lamps, then its traffic
    static let maxShapes = 8192

    private(set) var lights: [GPUBokeh] = []
    private(set) var shapes: [GPUShape] = []
    var aspect: Float = 16.0 / 9.0
    var keepClockCornerClear = false

    init() {
        lights.reserveCapacity(Self.maxLights)
        shapes.reserveCapacity(Self.maxShapes)
    }

    func begin() {
        lights.removeAll(keepingCapacity: true)
        shapes.removeAll(keepingCapacity: true)
    }

    /// `slot`: the light's own, the same from frame to frame (below `RainRenderer.lightSlots`), so
    /// the renderer can carry what happens to it over (a photo scene's trees fading it); −1 none.
    func light(_ x: Float, _ y: Float, _ r: Float, _ intensity: Float, _ color: SIMD3<Float>, _ seed: Float, slot: Int = -1) {
        guard intensity > 0.004, r > 0.001, lights.count < Self.maxLights else { return }
        guard x > -r, x < aspect + r, y > -r, y < 1 + r else { return }
        if keepClockCornerClear && x > aspect - 0.62 && y < 0.33 { return }
        lights.append(GPUBokeh(a: SIMD4(x, y, r, intensity), b: SIMD4(color.x, color.y, color.z, seed),
                               c: SIMD4(Float(slot), 0, 0, 0)))
    }

    func shape(_ s: GPUShape) {
        guard shapes.count < Self.maxShapes, s.c.w > 0.002 else { return }
        shapes.append(s)
    }

    func writeLights(into p: UnsafeMutablePointer<GPUBokeh>, capacity: Int) -> Int {
        let n = min(capacity, lights.count)
        for i in 0..<n { p[i] = lights[i] }
        return n
    }

    func writeShapes(into p: UnsafeMutablePointer<GPUShape>, capacity: Int) -> Int {
        let n = min(capacity, shapes.count)
        for i in 0..<n { p[i] = shapes[i] }
        return n
    }
}
