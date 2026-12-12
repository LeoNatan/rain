//
//  Shaders.metal
//  rain
//
//  Rain on a fogged window at night.
//  Glass space: x = 0…aspect, y = 0…1 (top → bottom). uv = 0…1, y down.
//

#include <metal_stdlib>
using namespace metal;

// Must match RainRenderer.swift
struct Uniforms {
    float4 a; // aspect, time, dt, fogInit
    float4 b; // drawableW, drawableH, waterW, waterH
    float4 c; // photoAspect, hasPhoto, photoExposure, refraction
    float4 d; // fogTau, wetTau, fogStrength, seed
    float4 e; // vanishX fraction, horizon, haze warmth, skyline seed
    float4 f; // parallax: street offset (uv), bokeh offset (glass units)
    float4 k; // parallax: glass offset (uv), glass zoom, street zoom
    float4 g; // neon clock region: x, y, width, height (glass units)
    float4 h; // neon clock brightness (flicker), clock enabled, heavy rain, drop squash (raked pane)
    float4 m; // scene: kind (0 Street, 1 River, 2 Tokyo, 3 Skyscrapers, 4 Landing, 5 Airport, 6 Traffic, 7 photo scenes: Plovdiv, San Francisco, Golden Gate), shape-layer weights: sharp, soft, haze
    float4 n; // display: EDR headroom (1 = SDR only), film tone curve (1) or as shot (0), -, -
    float4 o; // trees (photo scenes): left tree's anchor (photo fractions), reach (photo heights), present
    float4 p; // right tree's, the same
    float4 q; // left tree's sway (photo heights): whole tree, three limbs
    float4 r; // right tree's, the same
    float4 w; // twigs: left tree's two modes, right tree's two
};

bool isTraffic(float kind) { return kind > 5.5 && kind < 6.5; }
struct DropInstance  { float4 a; float4 b; }; // a: x, y, radius, stretch
struct BokehInstance { float4 a; float4 b; float4 c; }; // a: x, y, radius, intensity | b: rgb, seed | c: slot (−1 none), -, -, -
struct ShapeInstance { float4 a; float4 b; float4 c; float4 d; }; // p0p1 | p2p3 | rgb, intensity | kind, width, pattern, reflection

constant float2 kQuad[4] = { float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0), float2(1.0, 1.0) };

// ───────────────────────── noise ─────────────────────────

float hash12(float2 p) {
    float3 p3 = fract(float3(p.xyx) * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

float3 hash32(float2 p) {
    float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yzz) * p3.zyx);
}

float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash12(i);
    float b = hash12(i + float2(1.0, 0.0));
    float c = hash12(i + float2(0.0, 1.0));
    float d = hash12(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float fbm(float2 p, int octaves) {
    float v = 0.0, amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        v += amp * vnoise(p);
        p = p * 2.03 + float2(17.1, 9.7);
        amp *= 0.5;
    }
    return v;
}

float3 aces(float3 x) {
    return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

float2 glassToClip(float2 g, float aspect) {
    return float2(g.x / aspect * 2.0 - 1.0, 1.0 - g.y * 2.0);
}

// ───────────────────────── fullscreen ─────────────────────────

struct FSOut {
    float4 position [[position]];
    float2 uv;
};

vertex FSOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 p = float2(float((vid << 1) & 2), float(vid & 2));
    FSOut o;
    o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
    o.uv = float2(p.x, 1.0 - p.y);
    return o;
}

// ───────────────────────── 1. scene ─────────────────────────

float3 proceduralStreet(float2 g, float aspect, float4 P) {
    float vanish = P.x;
    float horizon = P.y;
    float warmth = P.z;
    float sk = P.w;
    float y = g.y;
    float xn = g.x / aspect;
    float side = saturate(abs(xn - vanish) / max(vanish, 1.0 - vanish));

    // sky: blue-black with city haze at the horizon (sodium-warm or LED-cool)
    float3 hazeColor = mix(float3(0.020, 0.028, 0.050), float3(0.060, 0.030, 0.012), warmth);
    float haze = exp(-abs(y - horizon) * 7.0);
    float3 col = mix(float3(0.004, 0.006, 0.012), float3(0.010, 0.010, 0.016), y);
    col += hazeColor * haze;

    // out-of-focus building masses, taller away from the vanishing point
    float skyline = horizon - (0.06 + 0.42 * side * side) * (0.7 + 0.6 * fbm(float2(g.x * 1.7 + sk, 2.3), 3));
    float building = smoothstep(skyline - 0.05, skyline + 0.05, y) * (1.0 - smoothstep(horizon, horizon + 0.12, y));
    float3 facade = float3(0.010, 0.009, 0.010)
                  + hazeColor * 0.75 * pow(fbm(g * float2(2.5, 1.8) + 4.0 + sk, 3), 3.0);
    col = mix(col, facade, building * 0.9);

    // wet asphalt reflecting the haze in soft vertical streaks
    float road = smoothstep(horizon - 0.01, horizon + 0.10, y);
    float streak = fbm(float2(g.x * 4.0 + sk, y * 0.6 + 1.0), 3);
    float3 asphalt = float3(0.012, 0.011, 0.012)
                   + hazeColor * haze * 1.5
                   + hazeColor * 0.5 * streak * (1.0 - side * 0.5) * exp(-(y - horizon) * 2.0);
    return mix(col, asphalt, road);
}

// River: night sky, a far skyline of lit windows, dark water, the window ledge.
float3 riverBackground(float2 g, float t, float4 P) {
    float hz = P.x, sk = P.y;
    float y = g.y;
    float3 col = float3(0.004, 0.007, 0.016) * (1.2 - y);
    col += float3(0.04, 0.024, 0.012) * exp(-abs(y - hz) * 9.0);

    // skyline: blocks of different heights with softened edges
    float bx = g.x * 9.0;
    float h0 = fbm(float2(floor(bx) / 9.0 * 3.0 + 2.0 + sk, 5.0), 2);
    float h1 = fbm(float2(floor(bx + 1.0) / 9.0 * 3.0 + 2.0 + sk, 5.0), 2);
    float skyLine = hz - (0.05 + 0.20 * mix(h0, h1, smoothstep(0.88, 1.0, fract(bx))));
    float bld = smoothstep(skyLine - 0.004, skyLine + 0.004, y) * (1.0 - smoothstep(hz - 0.003, hz + 0.003, y));
    float win = smoothstep(0.6, 0.85, fbm(float2(g.x * 35.0, y * 45.0) + sk, 2)) * bld;
    col = col * (1.0 - bld * 0.75) + bld * float3(0.006, 0.006, 0.008) + win * float3(0.08, 0.055, 0.028);

    // water with slow horizontal ripples catching the city glow
    float water = smoothstep(hz - 0.002, hz + 0.004, y);
    float dy = max(y - hz, 0.0);
    float ripple = fbm(float2(g.x * 4.0, pow(dy, 0.6) * 120.0 + t * 0.35), 3);
    float3 wcol = float3(0.003, 0.007, 0.011) + float3(0.03, 0.018, 0.01) * exp(-dy * 8.0) * ripple;
    col = mix(col, wcol, water);

    // the window ledge along the bottom of the frame
    col *= 1.0 - smoothstep(0.925, 0.945, y) * 0.75;
    return col;
}

// Rain hitting the river: rings spreading on the water and tiny splashes.
// Worked out on the water plane, so perspective flattens the rings by itself.
float rainRings(float2 g, float aspect, float t, float hz, float heavy) {
    const float camH = 8.0, f = 0.9;
    float dy = max(g.y - hz, 0.006);
    float onWater = step(hz + 0.006, g.y) * (1.0 - step(0.925, g.y));
    float z = camH * f / dy;                         // metres to that point of the water
    float x = (g.x - aspect * 0.5) * z / f;
    float fade = 1.0 - smoothstep(40.0, 90.0, z);
    float total = 0.0;
    for (int layer = 0; layer < 2; layer++) {
        float fl = float(layer);
        float cell = 1.1 + fl * 0.45;
        float2 w = float2(x, z) / cell + float2(fl * 17.3, fl * 5.1);
        float2 id = floor(w);
        float2 fp = fract(w);
        float3 h = hash32(id + 7.0 * fl);
        float2 c = 0.25 + 0.5 * h.xy;
        float period = (0.7 + 1.0 * h.z) * mix(1.0, 0.45, heavy);   // heavy rain: twice as many drops
        float phase = hash12(id * 1.7 + 3.0 + fl);
        float age = fract(t / period + phase) * period;   // seconds since the drop landed
        float d = length((fp - c) * cell);                 // metres from the impact
        float r = age * 0.75;
        float life = saturate(1.0 - age / 0.7);
        float wd = max(fwidth(d) * 1.2, 0.015);
        float ring = (1.0 - smoothstep(0.0, wd, abs(d - r))) * life * life;
        float ring2 = (1.0 - smoothstep(0.0, wd, abs(d - r * 0.55))) * life * life * 0.5;
        float splash = (1.0 - smoothstep(0.0, max(fwidth(d) * 1.5, 0.03), d)) * saturate(1.0 - age / 0.08);
        total += ring + ring2 + splash * 1.5;
    }
    return total * fade * onWater;
}

// Tokyo: a dark canyon of buildings, purple haze glowing above the street.
float3 tokyoBackground(float2 g, float4 P) {
    float vx = P.x, vy = P.y;
    float3 col = float3(0.006, 0.004, 0.010);
    float dvp = length(float2((g.x - vx) / 0.45, (g.y - vy + 0.25) / 0.45));
    col += exp(-dvp * 2.2) * float3(0.09, 0.03, 0.12);
    float road = smoothstep(vy - 0.005, vy + 0.03, g.y);
    return col * (1.0 - road * 0.3) + road * float3(0.004, 0.004, 0.007);
}

// Skyscrapers: a deep blue-black night sky, a narrow city glow low on the horizon
// and faint clouds catching it. Below the horizon there is only the dark gap between
// buildings (the facades themselves fill the view).
float3 towersBackground(float2 g, float t, float4 P) {
    float hz = P.y;
    float y = g.y;
    float up = saturate((hz - y) / hz);
    float3 col = float3(0.0015, 0.0025, 0.008) * (0.5 + 0.5 * up)
               + float3(0.010, 0.014, 0.030) * exp(-abs(y - hz) * 9.0)
               + float3(0.016, 0.009, 0.004) * exp(-abs(y - hz) * 30.0);
    float clouds = smoothstep(0.5, 0.8, fbm(float2(g.x * 1.6 + 3.0 + t * 0.004, y * 5.0 + 1.0), 4))
                 * exp(-max(hz - y, 0.0) * 6.0) * step(y, hz);
    col += clouds * float3(0.010, 0.011, 0.018);
    float below = smoothstep(hz - 0.002, hz + 0.02, y);
    return mix(col, float3(0.0015, 0.002, 0.004) + float3(0.005, 0.006, 0.010) * exp(-(y - hz) * 16.0), below);
}

// Landing: low cloud lit from below by the city and the airfield, a dark, wet field.
float3 landingBackground(float2 g, float t, float4 P) {
    float hz = P.x;
    float y = g.y;
    float clouds = fbm(float2(g.x * 1.2 + 3.0 + P.y + t * 0.003, y * 3.5 + 2.0 + P.y * 0.37), 5);
    float up = saturate((hz - y) / hz);
    float3 col = float3(0.004, 0.005, 0.009) * (0.5 + 0.5 * up)
               + float3(0.045, 0.032, 0.025) * exp(-max(hz - y, 0.0) * 4.0) * (0.5 + 0.8 * clouds) * step(y, hz);
    float field = smoothstep(hz - 0.003, hz + 0.01, y);
    float wet = 0.6 + 0.4 * fbm(float2(g.x * 6.0, y * 40.0), 3);
    float3 ground = float3(0.003, 0.004, 0.005) + float3(0.016, 0.013, 0.012) * exp(-(y - hz) * 7.0) * wet;
    return mix(col, ground, field);
}

// Airport: low cloud lit from below by the floodlit apron (sodium-warm, LED-cool or a mix),
// the wet concrete catching the glow. P = (horizon, seed, warmth, -).
float3 airportBackground(float2 g, float t, float4 P) {
    float hz = P.x, seed = P.y, warm = P.z;
    float y = g.y;
    float clouds = fbm(float2(g.x * 1.1 + seed + t * 0.003, y * 3.2 + seed * 0.3), 5);
    float3 glow = mix(float3(0.034, 0.034, 0.040), float3(0.060, 0.034, 0.018), warm);
    float up = saturate((hz - y) / hz);
    float3 sky = float3(0.003, 0.004, 0.008) * (0.4 + 0.6 * up)
               + glow * exp(-max(hz - y, 0.0) * 3.5) * (0.45 + 0.9 * clouds);
    float field = smoothstep(hz - 0.002, hz + 0.006, y);
    float wet = 0.55 + 0.45 * fbm(float2(g.x * 5.0 + 3.0, y * 30.0), 3);
    float3 ground = float3(0.004, 0.004, 0.005) + glow * 0.35 * exp(-(y - hz) * 6.0) * (0.7 + 0.3 * wet);
    return mix(sky, ground, field);
}

// Traffic: a three-lane street seen from the driver's seat, and the same street behind us
// in the rear-view mirror. Camera constants and mirror geometry must match TrafficWorld.swift.
constant float kTrafficCamH = 1.15;
constant float kTrafficFocal = 0.92;
constant float kMirrorFocal = 0.30;

float4 trafficMirror(float aspect) {          // centre xy, half size xy (glass units)
    // up in the top-right corner, wide enough that the neon clock sits in its right half
    float hw = min(aspect * 0.16, 0.27);
    return float4(aspect - 0.035 - hw, 0.115, hw, 0.085);
}

float sdRoundBox(float2 p, float2 b, float r) {
    float2 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

// The mirror with its stalk up to the headliner (signed distance, < 0 inside).
float mirrorHousing(float2 g, float aspect) {
    float4 M = trafficMirror(aspect);
    float box = sdRoundBox(g - M.xy, M.zw, 0.04);
    float stalk = sdRoundBox(g - float2(M.x, (M.y - 0.05) * 0.5), float2(0.02, (M.y + 0.05) * 0.5), 0.005);
    return min(box, stalk);
}

float mirrorGlass(float2 g, float aspect) {
    float4 M = trafficMirror(aspect);
    return sdRoundBox(g - M.xy, M.zw - 0.012, 0.03);
}

// The street from a camera at (vx, hz) with focal length f. dir = +1 looking ahead, −1 looking back
// (the lane markings then run the other way). pix: one pixel in glass units.
float3 trafficStreet(float2 g, float vx, float hz, float f, float warm, float sk, float odo, float dir, float pix) {
    float2 q = (g - float2(vx, hz)) * (kTrafficFocal / f);   // in the main camera's units
    float y = q.y;
    float side = saturate(abs(q.x) / 0.9);
    float3 hazeColor = mix(float3(0.020, 0.028, 0.050), float3(0.060, 0.030, 0.012), warm);
    float haze = exp(-abs(y) * 7.0);
    float3 col = mix(float3(0.004, 0.006, 0.012), float3(0.010, 0.010, 0.016), saturate(y + 0.5)) + hazeColor * haze;

    float skyline = -(0.05 + 0.38 * side * side) * (0.7 + 0.6 * fbm(float2(q.x * 1.7 + sk, 2.3), 3));
    float building = smoothstep(skyline - 0.05, skyline + 0.05, y) * (1.0 - smoothstep(0.0, 0.10, y));
    float3 facade = float3(0.010, 0.009, 0.010)
                  + hazeColor * 0.75 * pow(fbm(float2(q.x * 2.5, y * 1.8) + 4.0 + sk, 3), 3.0);
    col = mix(col, facade, building * 0.9);

    float road = smoothstep(-0.01, 0.08, y);
    float streak = fbm(float2(q.x * 4.0 + sk, y * 0.6 + 1.0), 3);
    float3 asphalt = float3(0.012, 0.011, 0.012) + hazeColor * haze * 1.6
                   + hazeColor * 0.6 * streak * (1.0 - side * 0.4) * exp(-y * 2.0);
    col = mix(col, asphalt, road);

    // lane markings: dashed between the three lanes, solid along the edges, softly out of focus
    if (y > 0.003) {
        float gd = kTrafficCamH * kTrafficFocal / y;            // ground distance (m)
        float wx = q.x * gd / kTrafficFocal;                    // across the road (m)
        float soft = pix * kTrafficFocal / f + 0.004;           // blur, in main-camera glass units
        float wpx = soft * gd / kTrafficFocal;
        float sz = soft * gd * gd / (kTrafficCamH * kTrafficFocal);
        float z = odo + dir * gd;
        float mc = fract((z - 1.5) / 9.0 + 0.5) * 9.0 - 4.5;   // 3 m dash, 6 m gap
        float dash = 1.0 - smoothstep(1.5 - sz, 1.5 + sz, abs(mc));
        dash = mix(dash, 0.333, saturate(sz * 0.5));
        float lanesL = saturate((0.09 + wpx - abs(wx + 1.75)) / (2.0 * wpx))
                     + saturate((0.09 + wpx - abs(wx - 1.75)) / (2.0 * wpx));
        float edges = saturate((0.10 + wpx - abs(wx + 5.35)) / (2.0 * wpx))
                    + saturate((0.10 + wpx - abs(wx - 5.35)) / (2.0 * wpx));
        float lit = 0.10 + 0.10 * exp(-gd / 14.0) + 0.30 * exp(-gd / 50.0);
        float marks = (lanesL * dash + edges) * lit * (1.0 - smoothstep(140.0, 200.0, gd)) * smoothstep(0.003, 0.01, y);
        col += marks * (float3(0.9, 0.88, 0.82) * 0.6 + hazeColor * 4.0);
    }
    return col;
}

/// Where a point of the view falls on the photo (photo fractions): the photo covers the view, cropped to fit.
float2 photoUV(float2 uv, float viewAspect, float photoAspect) {
    float2 p = uv - 0.5;
    if (viewAspect > photoAspect) p.y *= photoAspect / viewAspect;
    else                          p.x *= viewAspect / photoAspect;
    return p + 0.5;
}

float3 photoSample(texture2d<float> photo, sampler s, float2 uv, float viewAspect, float photoAspect) {
    return photo.sample(s, photoUV(uv, viewAspect, photoAspect)).rgb;
}

// Where the point of the photo showing the trees at `pu` was before they swayed (TreeSway.swift).
// The left one is the tree left of the middle, the right
// one right of it. Every mode bends about the tree's anchor, shaped like a cantilever's static
// deflection, so the tips move most; the three limbs share the crown by direction from the anchor,
// the two twig modes by a fixed fine noise.
float2 unswayed(float2 pu, float photoAspect, constant Uniforms& U) {
    bool right = pu.x > 0.5;
    float4 shape = right ? U.p : U.o;
    float4 modes = right ? U.r : U.q;
    float2 twigs = right ? U.w.zw : U.w.xy;
    float2 rel = float2((pu.x - shape.x) * photoAspect, pu.y - shape.y);       // photo heights
    float dist = max(length(rel), 1e-4);
    float sN = saturate(dist / shape.z);
    float bend = sN * sN * (6.0 - 4.0 * sN + sN * sN) / 3.0;                  // 1 at the tip
    float limbBend = saturate((sN - 0.25) / 0.75);
    limbBend *= limbBend;
    float twigBend = sN * sN * sN;
    float3 share = (0.5 + 0.5 * cos(atan2(rel.y, rel.x) * 6.0 + float3(0.0, 2.094, 4.189) + (right ? 1.3 : 0.0)))
                 * (2.0 / 3.0);                                               // sums to 1
    float2 fine = pu * float2(photoAspect, 1.0) * 28.0;
    float2 n = float2(vnoise(fine), vnoise(fine + 31.7)) - 0.5;
    float amount = modes.x * bend + dot(modes.yzw, share) * limbBend + dot(twigs, n) * 2.0 * twigBend;
    float2 d = float2(-rel.y, rel.x) / dist * amount;                         // sideways about the anchor
    return pu - float2(d.x / photoAspect, d.y);
}

// The trees where they have swayed to: premultiplied colour and alpha at a point of the photo.
float4 swayingTrees(texture2d<float> trees, sampler s, float2 pu, float photoAspect, constant Uniforms& U) {
    return trees.sample(s, unswayed(pu, photoAspect, U));
}

// Neon tube sign: white-hot core, coloured glow and a wide haze.
// R = lit tubes, G = switched-off tubes (the unused AM/PM): dark glass that
// still catches a trace of light.
float3 neonClock(float2 gs, constant Uniforms& U,
                 texture2d<float> c0, texture2d<float> c1, texture2d<float> c2, texture2d<float> c3,
                 sampler s) {
    if (U.h.y < 0.5) return float3(0.0);
    float2 cuv = (gs - U.g.xy) / U.g.zw;
    if (any(cuv < 0.0) || any(cuv > 1.0)) return float3(0.0);
    float2 core = c0.sample(s, cuv).rg;
    float2 glow1 = c1.sample(s, cuv).rg;
    float glow2 = c2.sample(s, cuv).r;
    float haze = c3.sample(s, cuv).r;
    const float3 tube = float3(0.15, 0.78, 1.0);     // cyan
    const float3 hot = float3(1.0, 0.95, 0.92);
    float3 lit = core.x * (tube * 1.9 + hot * 1.1 * core.x)
               + glow1.x * tube * 2.2
               + glow2 * tube * 1.6
               + haze * tube * 1.2;
    float3 off = core.y * (tube * 0.06 + 0.018) + glow1.y * tube * 0.02;
    return lit * U.h.x + off;
}

fragment float4 sceneFragment(FSOut in [[stage_in]],
                              constant Uniforms& U [[buffer(0)]],
                              texture2d<float> photo [[texture(0)]],
                              texture2d<float> clock0 [[texture(1)]],
                              texture2d<float> clock1 [[texture(2)]],
                              texture2d<float> clock2 [[texture(3)]],
                              texture2d<float> clock3 [[texture(4)]],
                              texture2d<float> shapesSharp [[texture(5)]],
                              texture2d<float> shapesSoft [[texture(6)]],
                              texture2d<float> shapesHaze [[texture(7)]],
                              texture2d<float> trees [[texture(8)]],
                              sampler s [[sampler(0)]]) {
    float aspect = U.a.x;
    float t = U.a.y;
    float kind = U.m.x;
    float2 uvS = (in.uv - 0.5) / U.k.w + 0.5 + U.f.xy;   // parallax: far street
    float2 g = float2(uvS.x * aspect, uvS.y);
    // Traffic: the rear-view mirror shows the street behind us. It hangs inside the car,
    // so it stays put on screen; the composite picks this patch up as the mirror's glass.
    float2 gScreen = float2(in.uv.x * aspect, in.uv.y);
    bool inMirror = isTraffic(kind) && mirrorHousing(gScreen, aspect) < 0.006;
    float3 col;
    if (inMirror) {
        float4 M = trafficMirror(aspect);
        col = trafficStreet(gScreen, M.x, M.y + 0.006, kMirrorFocal, U.e.z, U.d.w * 100.0 + 37.0, U.e.w, -1.0, 2.0 / U.b.y);
    } else if (kind < 0.5) {
        col = U.c.y > 0.5 ? photoSample(photo, s, uvS, aspect, U.c.x) * U.c.z : proceduralStreet(g, aspect, U.e);
    } else if (kind < 1.5) {
        col = riverBackground(g, t, U.e);
    } else if (kind < 2.5) {
        col = tokyoBackground(g, U.e);
    } else if (kind < 3.5) {
        col = towersBackground(g, t, U.e);
    } else if (kind < 4.5) {
        col = landingBackground(g, t, U.e);
    } else if (kind < 5.5) {
        col = airportBackground(g, t, U.e);
    } else if (kind < 6.5) {
        col = trafficStreet(g, aspect * U.e.x, U.e.y, kTrafficFocal, U.e.z, U.d.w * 100.0, U.e.w, 1.0, 2.0 / U.b.y);
    } else {
        // photo scenes: the lens-blurred photograph (linear HDR), its lamps drawn as bokeh on top
        col = photoSample(photo, s, uvS, aspect, U.c.x) * U.c.z;
        if (U.o.w > 0.5) {
            float4 tree = swayingTrees(trees, s, photoUV(uvS, aspect, U.c.x), U.c.x, U);
            col = col * (1.0 - tree.a) + tree.rgb * U.c.z;
        }
    }

    // neon tubes, panels and reflection streaks, out of focus at three radii
    if (inMirror) {
        // the cars behind us, dark against the street in the mirror (a little softer than the street ahead)
        col *= 1.0 - 0.85 * saturate(mix(shapesSharp.sample(s, in.uv).a, shapesSoft.sample(s, in.uv).a, 0.4));
    } else if (kind > 0.5) {
        float4 softA = shapesSoft.sample(s, in.uv);
        float3 soft = softA.rgb;
        float3 layer = shapesSharp.sample(s, in.uv).rgb * U.m.y + soft * U.m.z
                     + shapesHaze.sample(s, in.uv).rgb * U.m.w;
        if (kind < 1.5) {
            float hz = U.e.x;
            float water = smoothstep(hz, hz + 0.01, g.y);
            // the rain-stirred surface breaks the reflections up
            layer *= mix(1.0, 0.65 + 0.7 * vnoise(float2(g.x * 180.0, g.y * 900.0 + t * 2.0)), water);
            col += rainRings(g, aspect, t, hz, U.h.z) * (soft * 2.4 + 0.004);
        }
        if (kind > 2.5 && kind < 3.5) {
            // building silhouettes (alpha of the facade layer) hide the sky and the city behind them
            float cover = saturate(shapesSharp.sample(s, in.uv).a);
            col = mix(col, float3(0.002, 0.003, 0.005), cover);
        }
        if (kind > 4.5 && kind < 6.5) {
            // the airframes / car bodies (alpha of the opaque shapes) hide what is behind them
            col *= 1.0 - saturate(isTraffic(kind) ? softA.a : shapesSharp.sample(s, in.uv).a);
        }
        col += layer;
    }
    // the sign hangs just behind the glass: it drifts with the bokeh layer
    float2 gs = float2(in.uv.x * aspect, in.uv.y) - U.f.zw;
    if (isTraffic(kind)) {
        // Traffic: the clock is a display in the rear-view mirror (right half), no parallax
        if (inMirror) col += neonClock(gScreen, U, clock0, clock1, clock2, clock3, s) * 0.8;
    } else {
        col += neonClock(gs, U, clock0, clock1, clock2, clock3, s);
    }
    return float4(col, 1.0);
}

// ───────────────────────── bokeh ─────────────────────────

struct BokehVOut {
    float4 position [[position]];
    float2 local;
    float3 color;
    float intensity;
    float2 catDir;
    float seed;
    float2 g;        // glass position
    float2 centre;   // the disc's centre, glass position
    float hidden;    // photo scenes: how far the trees hide the light (0…1)
    float clip;      // Traffic: 1 street light (hidden behind the mirror), 2 mirror light (only in its glass)
    float aspect;
};

// Photo scenes: every light is in the city, behind the trees, which hide it where they sway to.
// The rays from a light to the lens pass the tree through a patch only the size of the aperture
// around its line of sight, and the disc is that patch magnified: about 1/16 of it, with the focus
// on the glass (~0.5 m) and the tree ~8 m away. So a branch hides a disc whole or not at all. An
// edge crossing the patch cuts the disc with a straight line that sweeps across it in a frame or
// two; that patch is half a pixel of the matte, whose edges are soft over a few, so it cannot be
// drawn faithfully: the disc fades instead, long enough to read as a fade (kTreeFade). Judged at the
// disc's centre on the trees' sharp matte (the photo's alpha, tools/plovdiv/trees.py), not their
// lens-blurred layer, with a narrow threshold.
constant float kTreeFade = 0.12;                        // seconds
constant int kLightSlots = 16384;                       // RainRenderer.lightSlots

float treeCoverAt(float2 centre, float aspect, texture2d<float> photo, sampler s, constant Uniforms& U) {
    float2 uv = float2(centre.x / aspect, centre.y);
    float2 uvS = (uv - 0.5) / U.k.w + 0.5 + U.f.xy;
    float tree = photo.sample(s, unswayed(photoUV(uvS, aspect, U.c.x), U.c.x, U), level(0)).a;
    return smoothstep(0.42, 0.58, tree);
}

// Before the lights are drawn: each moves towards the trees' verdict at kTreeFade's pace, from where
// its slot was last frame (a light without one takes the verdict as it is).
kernel void treeCoverKernel(uint i [[thread_position_in_grid]],
                            const device BokehInstance* inst [[buffer(0)]],
                            constant Uniforms& U [[buffer(1)]],
                            const device float* coverBefore [[buffer(2)]],   // last frame's, by slot
                            device float* coverNow [[buffer(3)]],            // this frame's, by slot
                            device float* hidden [[buffer(4)]],              // this frame's, by light
                            constant uint& count [[buffer(5)]],
                            texture2d<float> photo [[texture(0)]],
                            sampler s [[sampler(0)]]) {
    if (i >= count) return;
    BokehInstance b = inst[i];
    float aspect = U.a.x;
    float target = treeCoverAt(b.a.xy + U.f.zw, aspect, photo, s, U);   // parallax: lights
    int slot = int(b.c.x);
    float h = target;
    if (slot >= 0 && slot < kLightSlots) {
        float step = U.a.z / kTreeFade;
        float was = coverBefore[slot];
        h = was + clamp(target - was, -step, step);
        coverNow[slot] = h;
    }
    hidden[i] = h;
}

vertex BokehVOut bokehVertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             const device BokehInstance* inst [[buffer(0)]],
                             constant Uniforms& U [[buffer(1)]],
                             const device float* hidden [[buffer(2)]]) {         // photo scenes: treeCoverKernel
    BokehInstance b = inst[iid];
    float aspect = U.a.x;
    float2 corner = kQuad[vid] * 1.15;
    bool traffic = isTraffic(U.m.x);
    bool inMirror = traffic && b.b.w >= 10.0;               // the mirror hangs in the car: no parallax
    float2 g = b.a.xy + (inMirror ? float2(0.0) : U.f.zw) + corner * b.a.z;   // parallax: lights
    BokehVOut o;
    o.position = float4(glassToClip(g, aspect), 0.0, 1.0);
    o.local = corner;
    o.color = b.b.rgb;
    o.intensity = b.a.w;
    o.seed = b.b.w;
    o.catDir = (b.a.xy - float2(aspect * 0.5, 0.5)) / float2(aspect * 0.5, 0.5);
    o.g = g;
    o.centre = g - corner * b.a.z;
    o.hidden = U.o.w > 0.5 ? hidden[iid] : 0.0;
    o.clip = traffic ? (inMirror ? 2.0 : 1.0) : 0.0;
    o.aspect = aspect;
    return o;
}

// Distance to a rounded polygonal aperture (1.0 = edge).
float apertureDist(float2 p, float blades, float rot, float roundness) {
    float r = length(p);
    float seg = 2.0 * M_PI_F / blades;
    float a = atan2(p.y, p.x) + rot + 64.0 * M_PI_F;
    float local = fmod(a, seg) - 0.5 * seg;
    float poly = r * cos(0.5 * seg) / cos(local);
    return mix(poly, r, roundness);
}

// Drawn in the scene pass, after the scene: the scene's uniforms, sampler and textures are still bound.
fragment float4 bokehFragment(BokehVOut in [[stage_in]],
                              constant Uniforms& U [[buffer(0)]],
                              texture2d<float> photo [[texture(0)]],
                              sampler s [[sampler(0)]]) {
    if (in.clip > 0.5) {
        if (in.clip < 1.5 ? mirrorHousing(in.g, in.aspect) < 0.0 : mirrorGlass(in.g, in.aspect) > 0.0) discard_fragment();
    }
    float2 p = in.local;
    float cat = length(in.catDir);
    float2 cdir = cat > 1e-3 ? in.catDir / cat : float2(0.0);
    float catAmt = smoothstep(0.35, 1.3, cat) * 0.55;     // mechanical vignetting → cat's-eye
    float rot = in.seed * 6.2831;
    const float3 chroma = float3(1.012, 1.0, 0.986);      // lateral chromatic fringe

    float3 col = float3(0.0);
    for (int c = 0; c < 3; c++) {
        float2 q = p * chroma[c];
        float d1 = apertureDist(q, 7.0, rot, 0.65);
        float d2 = length(q + cdir * catAmt);
        float d = max(d1, d2);
        float body = 1.0 - smoothstep(0.965, 1.035, d);
        float rim = smoothstep(0.55, 0.97, d) * 0.55;               // brighter outline (spherical aberration)
        float rings = 1.0 + 0.035 * sin(d * 38.0 + in.seed * 20.0); // "onion rings" of aspheric optics
        float dust = 0.93 + 0.07 * vnoise(q * 9.0 + in.seed * 50.0);
        col[c] = body * (0.72 + rim) * rings * dust;
    }
    col *= in.color * in.intensity;
    col *= 1.0 - in.hidden;                                // photo scenes: the trees (bokehVertex)
    return float4(col, 1.0);
}

// ───────────────────────── neon shapes & streaks ─────────────────────────

struct ShapeVOut {
    float4 position [[position]];
    float2 g;
    float2 uv;
    float2 p0;
    float2 p1;
    float4 color;
    float4 info;
};

vertex ShapeVOut shapeVertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             const device ShapeInstance* inst [[buffer(0)]],
                             constant Uniforms& U [[buffer(1)]]) {
    ShapeInstance sh = inst[iid];
    float aspect = U.a.x;
    // drifts with the bokeh layer (Traffic's mirror shapes hang in the car: they don't)
    float2 off = (isTraffic(U.m.x) && sh.d.w > 1.5) ? float2(0.0) : U.f.zw;
    float2 pos, uv;
    if (sh.d.x > 0.5 && sh.d.x < 1.5) {        // tube: a capsule around p0→p1
        float2 p0 = sh.a.xy, p1 = sh.a.zw;
        float2 dir = p1 - p0;
        float len = length(dir);
        dir = len > 1e-6 ? dir / len : float2(1.0, 0.0);
        float2 nrm = float2(-dir.y, dir.x);
        float h = sh.d.y;                      // = 2 × half width: room for the soft edge
        float2 corner = kQuad[vid];
        float2 base = corner.x < 0.0 ? p0 - dir * h : p1 + dir * h;
        pos = base + nrm * corner.y * h;
        uv = corner;
    } else {                                   // panel / streak: corners p0 p1 p2 p3, strip order 0 1 3 2
        float2 P[4] = { sh.a.xy, sh.a.zw, sh.b.zw, sh.b.xy };
        pos = P[vid];
        uv = float2((vid == 1 || vid == 3) ? 1.0 : 0.0, vid >= 2 ? 1.0 : 0.0);
    }
    ShapeVOut o;
    o.g = pos + off;
    o.position = float4(glassToClip(o.g, aspect), 0.0, 1.0);
    o.uv = uv;
    o.p0 = sh.a.xy + off;
    o.p1 = sh.a.zw + off;
    o.color = sh.c;
    o.info = sh.d;
    return o;
}

float3 crownColor(float i) {   // must match TowersWorld.crownColors
    if (i < 1.5) return float3(1.0, 0.85, 0.55);
    if (i < 2.5) return float3(0.6, 0.8, 1.0);
    if (i < 3.5) return float3(1.0, 1.0, 1.0);
    if (i < 4.5) return float3(0.3, 0.6, 1.0);
    return float3(1.0, 0.3, 0.5);
}

// A skyscraper facade: a grid of windows, some lit (warm homes, cool offices,
// whole lit office floors), switching on and off over minutes; a lit crown on top.
// color = (seed, share of lit windows, share of lit office floors, brightness),
// info  = (3 + haze/2, columns, floors, crown colour index or 0).
float4 facadeColor(ShapeVOut in, float t) {
    float haze = (in.info.x - 3.0) * 2.0;
    float cols = in.info.y, floors = in.info.z, crown = in.info.w;
    float seed = in.color.x, pLit = in.color.y, office = in.color.z, bright = in.color.w;
    float2 c = float2(in.uv.x * cols, (1.0 - in.uv.y) * floors);
    float2 i = floor(c), fr = fract(c);
    float win = smoothstep(0.12, 0.2, fr.x) * (1.0 - smoothstep(0.8, 0.88, fr.x))
              * smoothstep(0.18, 0.28, fr.y) * (1.0 - smoothstep(0.75, 0.85, fr.y));
    bool litFloor = hash12(float2(i.y * 1.7 + seed, seed * 3.1)) < office;
    float period = 60.0 + 180.0 * hash12(i + seed * 0.37);              // each window has its own evening
    float epoch = floor((t + period * hash12(i * 1.9 + seed)) / period);
    float hw = hash12(float2(i.x * 3.1 + seed * 7.0 + epoch * 13.7, i.y * 1.3 + seed));
    float lit = litFloor ? step(hw, 0.92) : step(hw, pLit);
    float tint = hash12(float2(i.x + seed * 2.0, i.y * 2.3));
    float3 col = (litFloor || tint < 0.35) ? float3(0.78, 0.90, 1.0)
               : (tint > 0.93 ? float3(0.70, 1.0, 0.82) : float3(1.0, 0.70, 0.38));
    float level = 0.55 + 0.45 * hash12(float2(i.x * 0.7 + 3.0, i.y * 0.9 + seed * 5.0));
    float3 e = win * lit * level * col * bright * 1.35;
    if (crown > 0.5 && c.y > floors - 3.2) e += crownColor(crown) * bright * 0.9;
    // near-black glass catching a trace of the city glow, and a little blue distance haze
    e += float3(0.004, 0.005, 0.009) * (1.0 - in.uv.y) * 0.25 * (1.0 - haze)
       + float3(0.006, 0.008, 0.016) * haze * 0.35;
    return float4(e, 1.0);
}

fragment float4 shapeFragment(ShapeVOut in [[stage_in]], constant Uniforms& U [[buffer(0)]]) {
    float kind = in.info.x;
    float pattern = in.info.z;
    float t = U.a.y;
    if (kind > 2.5 && kind < 3.5) return facadeColor(in, t);
    if (kind > 4.5) {                          // solid: an airframe, a car body, opaque
        if (isTraffic(U.m.x)) {                // Traffic: the mirror's cars stay in the mirror, the rest outside it
            if (in.info.w > 1.5 ? mirrorGlass(in.g, U.a.x) > 0.004 : mirrorHousing(in.g, U.a.x) < 0.0) discard_fragment();
        }
        return float4(in.color.rgb * in.color.a, 1.0);
    }
    // in the Airport scene everything else glows on top of the airframes without hiding the scene
    float coverage = (U.m.x > 4.5 && U.m.x < 6.5) ? 0.0 : 1.0;
    if (kind > 3.5) {                          // soft glare: landing lights in the rain
        float2 d = (in.uv - 0.5) * 2.0;
        return float4(in.color.rgb * in.color.a * exp(-dot(d, d) * 3.0), coverage);
    }
    float m = 1.0;
    if (kind > 0.5 && kind < 1.5) {
        float2 pa = in.g - in.p0, ba = in.p1 - in.p0;
        float hh = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-10), 0.0, 1.0);
        float d = length(pa - ba * hh);
        float hw = in.info.y * 0.5;
        m = 1.0 - smoothstep(hw * 0.5, hw * 1.9, d);
    } else if (kind > 1.5) {                   // water streak: fades away, shimmers
        m = exp(-in.uv.y * 1.8) * smoothstep(0.5, 0.8, vnoise(float2(in.g.x * 40.0, in.g.y * 320.0 + t * 1.5)));
    } else if (pattern > 0.0) {                // lettering
        m = 0.45 + 0.55 * smoothstep(0.35, 0.6, vnoise(float2(in.g.x * 500.0, in.g.y * pattern)));
    } else if (pattern < -0.5) {               // LED screen: two complementary colour fields + scanlines
        float split = smoothstep(0.3, 0.7, vnoise(float2(in.g.x * 8.0, in.g.y * 10.0 + t * 0.2)));
        m = (pattern > -1.5 ? split : 1.0 - split) * (0.7 + 0.3 * sin(in.g.y * 1400.0));
    }
    if (in.info.w > 0.5) {                     // reflection in the wet road
        m *= 0.4 + 0.6 * smoothstep(0.4, 0.7, vnoise(float2(in.g.x * 60.0, in.g.y * 6.0)));
    }
    if (U.h.y > 0.5) {                         // keep the neon clock's corner calm
        float aspect = U.a.x;
        float corner = smoothstep(aspect - 0.75, aspect - 0.45, in.g.x) * (1.0 - smoothstep(0.26, 0.42, in.g.y));
        m *= 1.0 - 0.75 * corner;
    }
    return float4(in.color.rgb * in.color.a * m, coverage);
}

// ───────────────────────── 3. water height field ─────────────────────────

struct DropVOut {
    float4 position [[position]];
    float2 local;
    float r;
    float stretch;
};

vertex DropVOut dropVertex(uint vid [[vertex_id]],
                           uint iid [[instance_id]],
                           const device DropInstance* inst [[buffer(0)]],
                           constant Uniforms& U [[buffer(1)]]) {
    DropInstance d = inst[iid];
    float aspect = U.a.x;
    float r = max(d.a.z, 1e-5);
    float st = d.a.w;
    float2 c = kQuad[vid];
    const float ext = 1.65;
    float2 local = float2(c.x * ext * 1.1,
                          c.y < 0.0 ? c.y * ext * st * 1.15 : c.y * ext * (1.0 + (st - 1.0) * 0.3));
    float2 g = d.a.xy + local * r * float2(1.0, U.h.w);   // squashed on a raked windscreen (Traffic)
    DropVOut o;
    o.position = float4(glassToClip(g, aspect), 0.0, 1.0);
    o.local = local;
    o.r = r;
    o.stretch = st;
    return o;
}

// Metaball kernel: surface of a lone drop sits exactly at value 1.0.
fragment float4 dropFragment(DropVOut in [[stage_in]]) {
    float2 p = in.local;
    float st = in.stretch;
    float py = p.y < 0.0 ? p.y / st : p.y / (1.0 + (st - 1.0) * 0.3); // tail above, round front below
    float taper = 1.0 + max(-py, 0.0) * (st - 1.0) * 0.6;
    float px = p.x * taper;
    float d2 = (px * px + py * py) / (1.6 * 1.6);
    if (d2 >= 1.0) discard_fragment();
    float k = 1.0 - d2;
    float b = k * k * k / 0.2267;
    return float4(b, b * in.r, 0.0, 0.0);
}

// ───────────────────────── 4. condensation memory ─────────────────────────

fragment float4 fogFragment(FSOut in [[stage_in]],
                            constant Uniforms& U [[buffer(0)]],
                            texture2d<float> prevFog [[texture(0)]],
                            texture2d<float> water [[texture(1)]],
                            sampler s [[sampler(0)]]) {
    float2 uv = in.uv;
    float aspect = U.a.x;
    float2 g = float2(uv.x * aspect, uv.y);
    float dt = U.a.z;

    // condensation is uneven: patches, and heavier towards the bottom of the pane
    float maxFog = mix(0.55, 1.0, smoothstep(0.25, 0.75, fbm(g * 1.3 + 7.3, 4)));
    maxFog *= mix(0.85, 1.0, uv.y);

    float2 prev = prevFog.sample(s, uv).rg;
    float fog = prev.r;
    float wet = prev.g;
    if (U.a.w > 0.5) {
        fog = maxFog * (0.85 + 0.15 * vnoise(g * 20.0));
        wet = 0.0;
    }

    float w = water.sample(s, uv).r;

    // re-fogging: exponential approach, slower where the glass is still wet
    float rate = mix(0.6, 1.4, fbm(g * 2.7 + 3.1, 3)) * (1.0 - wet * 0.85);
    fog += (maxFog - fog) * (1.0 - exp(-dt * rate / U.d.x));

    // water (and the halo around it) wipes condensation away
    fog *= 1.0 - smoothstep(0.3, 0.95, w);
    wet = max(wet * exp(-dt / U.d.y), smoothstep(0.5, 1.0, w));

    return float4(saturate(fog), saturate(wet), 0.0, 1.0);
}

// ───────────────────────── 5. composite ─────────────────────────

// Falling rain between the window and the river: thin streaks, only visible
// where there is light behind them.
float rainCurtain(float2 g, float t, float heavy) {
    // Each streak is a drop smeared by the exposure: ~2–3 % of the screen height,
    // falling at roughly half a screen per second. The far layer is slower,
    // shorter and fainter, which gives the curtain some depth.
    // Heavy rain: far more streaks, a little faster.
    // Every column gets its own independent rhythm, speed and phase, and every
    // single drop its own offset, length and chance to be missing — so streaks
    // never line up into horizontal rows.
    const float speeds[2]  = { 0.55, 0.36 };     // screen heights per second
    const float lengths[2] = { 0.028, 0.017 };   // screen heights
    const float columns[2] = { 300.0, 460.0 };   // streak columns across the screen height
    const float gains[2]   = { 1.0, 0.55 };
    float threshold = mix(0.72, 0.12, heavy);    // share of columns that carry rain: ~28 % light, ~88 % heavy
    float total = 0.0;
    for (int L = 0; L < 2; L++) {
        float fl = float(L);
        float2 p = float2(g.x + g.y * mix(0.05, 0.08, heavy), g.y);
        float column = floor(p.x * columns[L]);
        float lx = fract(p.x * columns[L]) - 0.5;
        float3 ch = hash32(float2(column, 11.0 + fl * 3.0));       // presence, rhythm, speed
        float phase = hash12(float2(column * 1.37 + 5.3, 7.1 + fl));
        float rep = (2.5 + 2.0 * ch.y) * mix(1.0, 1.6, heavy);    // drops per screen height
        float speed = speeds[L] * (0.8 + 0.4 * ch.z) * mix(1.0, 1.15, heavy);
        float w = (p.y - t * speed) * rep + phase * 17.0;
        float k = floor(w);                                        // which drop of this column
        float3 dh = hash32(float2(column * 0.731 + k * 1.913, 3.7 + fl));
        float start = dh.x * 0.55;                                 // drop's own place in its cycle
        float len = lengths[L] * rep * (0.7 + 0.6 * dh.y);         // and its own length
        float v = fract(w) - start;
        float streak = smoothstep(0.0, len * 0.3, v) * (1.0 - smoothstep(len * 0.55, len, v));
        float present = step(mix(0.3, 0.12, heavy), dh.z);         // some drops are simply missing
        float line = 1.0 - smoothstep(0.08, 0.35, abs(lx));
        total += streak * present * line * step(threshold, ch.x) * (0.4 + 0.6 * ch.x) * gains[L];
    }
    return total;
}

struct Bead { float2 n; float mask; };

// Tiny droplets: condensation beads on the fog, or residue left in fresh trails.
Bead microDrop(float2 g, float scale, float seed, float aspect, float wetMode,
               texture2d<float> fogT, sampler s) {
    float2 p = g * scale;
    float2 id = floor(p);
    float2 f = fract(p) - 0.5;
    float3 h = hash32(id + seed);
    float rad = mix(0.12, 0.34, h.z * h.z);
    float2 c = (h.xy - 0.5) * (1.0 - 2.0 * rad);
    float2 cg = (id + 0.5 + c) / scale;
    float2 fw = fogT.sample(s, float2(cg.x / aspect, cg.y), level(0.0)).rg;
    float presence = wetMode > 0.5 ? fw.g * (1.0 - fw.r) : smoothstep(0.25, 0.8, fw.r);
    float exists = step(hash12(id * 1.37 + seed + 3.3), presence * 0.8);
    float2 d = (f - c) / rad;
    float l = length(d);
    // l jumps at cell borders: unclamped, fwidth there would smear a bead tint along every border (a faint grid)
    float aa = min(fwidth(l), 0.25) + 1e-4;
    Bead b;
    b.mask = (1.0 - smoothstep(1.0 - aa, 1.0 + aa, l)) * exists;
    b.n = d * 0.85;
    return b;
}

float3 shadeBead(float3 base, Bead b, float2 uv, float2 toUV, float strength,
                 texture2d<float> scene, sampler s) {
    if (b.mask <= 0.0) return base;
    float nz = sqrt(saturate(1.0 - dot(b.n, b.n)));
    float edge = 1.0 - nz;
    float3 col = scene.sample(s, uv - b.n * toUV * 0.02, level(0.0)).rgb;
    col *= 1.0 - smoothstep(0.25, 0.85, edge) * 0.85;
    return mix(base, col * 1.05, b.mask * strength);
}

// Traffic: inside our car, in front of the windscreen — the top of the dashboard, the
// steering wheel's rim (out of focus, the lens is on the glass) and the rear-view mirror.
// The rear window, seen in the mirror: it is wet too. Drops scattered over the glass and a few
// rivulets running down it, all well out of focus (the lens is on the windscreen, the rear
// window is ~3 m away through the mirror). Returns a refraction offset (glass units) in xy,
// how much water is there in z (for extra blur) and a darkening in w (the drops' rims).
float4 rearWindowWater(float2 g, float t) {
    float2 off = float2(0.0);
    float water = 0.0, dark = 0.0;
    // drops, two sizes
    for (int L = 0; L < 2; L++) {
        float scale = L == 0 ? 55.0 : 95.0;
        float2 q = g * scale + float(L) * 17.3;
        float2 id = floor(q);
        float2 f = fract(q) - 0.5;
        float3 h = hash32(id + 3.1 + float(L) * 9.7);
        if (h.x > 0.6) continue;
        float r = mix(0.16, 0.36, h.z);
        float2 d = (f - (h.xy - 0.5) * (1.0 - 2.0 * r) * 0.9) / r;
        float l = length(d);
        float m = 1.0 - smoothstep(0.55, 1.05, l);
        off += d * m * (0.0035 / scale * 55.0);
        water += m;
        dark += smoothstep(0.45, 0.95, l) * m;
    }
    // rivulets: a drop sliding down, wobbling, leaving a wet trail above it
    float cx = g.x * 38.0;
    float col = floor(cx);
    float3 hc = hash32(float2(col, 7.3));
    if (hc.x < 0.3) {
        float span = 0.26;
        float speed = 0.025 + 0.05 * hc.y;
        float head = -0.04 + fract(t * speed / span + hc.z) * span;
        float wob = fract(cx) - 0.5 + 0.12 * sin(g.y * 70.0 + hc.z * 40.0);
        float above = head - g.y;
        float trail = step(0.0, above) * exp(-above * 9.0) * (1.0 - smoothstep(0.06, 0.16, abs(wob)));
        float by = (g.y - head) / 0.007;
        float bead = exp(-by * by) * (1.0 - smoothstep(0.12, 0.3, abs(wob)));
        off += float2(sign(wob) * trail * 0.0025, 0.0) + float2(wob, g.y - head) * bead * 0.02;
        water += trail * 0.6 + bead;
        dark += bead * smoothstep(0.1, 0.3, abs(wob)) * 0.5;
    }
    return float4(off, saturate(water), saturate(dark));
}

float3 trafficInterior(float3 col, float2 uv, float aspect, float t,
                       texture2d<float> scene, texture2d<float> blurT, sampler s) {
    float2 g = float2(uv.x * aspect, uv.y);
    // how much light the street throws into the car (a few taps of the blurred scene, uniform:
    // every pixel reads the same three texels, so this is cheap)
    float3 street = blurT.sample(s, float2(0.3, 0.45)).rgb + blurT.sample(s, float2(0.5, 0.5)).rgb
                  + blurT.sample(s, float2(0.7, 0.45)).rgb;
    float spill = dot(street, float3(0.111));

    // the A-pillar on the left: a dark, out-of-focus strut running from the top-left corner
    // down towards the dashboard; beyond it a sliver of the side window
    float pillarX = (0.02 + 0.10 * g.y) * aspect / 1.78;            // its inner edge at this height
    float pillar = (1.0 - smoothstep(pillarX - 0.012, pillarX + 0.012, g.x))
                 * smoothstep(pillarX - 0.075, pillarX - 0.05, g.x);
    float side = 1.0 - smoothstep(pillarX - 0.075, pillarX - 0.05, g.x);
    col *= 1.0 - side * 0.55;                                         // tinted side glass
    col = mix(col, float3(0.016, 0.016, 0.018) + spill * 0.05, pillar * 0.93);

    // the top of the dashboard, low and dark
    float xn = uv.x * 2.0 - 1.0;
    float dashTop = 0.905 - 0.015 * (1.0 - xn * xn);
    float dash = smoothstep(dashTop - 0.012, dashTop + 0.025, g.y);
    col = mix(col, float3(0.012, 0.012, 0.014) + spill * 0.02 * (1.0 - smoothstep(0.0, 0.08, g.y - dashTop)), dash * 0.94);

    float2 wc = float2(0.25 * aspect, 1.16), wr = float2(0.30 * aspect, 0.39);
    float2 e = (g - wc) / wr;
    float el = length(e);
    const float th = 0.115 / 0.39, b = 0.045;
    float ring = (1.0 - smoothstep(1.0 - b, 1.0 + b, el)) * smoothstep(1.0 - th - b, 1.0 - th + b, el);
    float shine = smoothstep(0.90, 0.97, el) * (1.0 - smoothstep(0.97, 1.02, el)) * saturate(-e.y);
    col = mix(col, float3(0.015, 0.014, 0.015), ring * 0.95)
        + shine * ring * min(spill * 6.0, 1.0) * 0.08 * float3(0.9, 0.85, 0.8);
    float2 ig = (g - float2(wc.x, 0.95)) / float2(0.16, 0.045);
    col += exp(-dot(ig, ig)) * 0.035 * float3(0.6, 0.85, 1.0);     // instruments glowing behind the wheel

    float housing = 1.0 - smoothstep(-0.012, 0.012, mirrorHousing(g, aspect));
    col = mix(col, float3(0.012, 0.012, 0.013), housing * 0.96);
    float glassM = 1.0 - smoothstep(-0.005, 0.003, mirrorGlass(g, aspect));
    float2 px = 1.0 / float2(float(scene.get_width()), float(scene.get_height()));
    float3 refl = float3(0.0);
    if (glassM > 0.0) {
        float4 w = rearWindowWater(g, t);
        float2 ruv = uv + w.xy / float2(aspect, 1.0);
        float rad = 0.8 + 2.2 * w.z;                         // water blurs the view behind it
        for (int i = 0; i < 6; i++) {
            float a = float(i) * 1.0472 + 0.4;
            refl += scene.sample(s, ruv + px * rad * float2(cos(a), sin(a))).rgb;
        }
        refl = refl / 6.0 * (1.0 - 0.55 * w.w);
        // a light film of condensation on the rear window: a faint milky lift
        refl = refl * 0.92 + dot(refl, float3(0.333)) * 0.08 + 0.004;
    }
    return mix(col, refl * 0.6, glassM);
}

// The pane's own static noise, baked once per drawable size instead of every pixel of every
// frame: r = smudges on the glass (5-octave fbm), gb = the wet film's ripple. Pane uv space.
fragment float4 paneFragment(FSOut in [[stage_in]], constant Uniforms& U [[buffer(0)]]) {
    float2 g = float2(in.uv.x * U.a.x, in.uv.y);
    return float4(fbm(g * 4.0 + 11.0, 5), vnoise(g * 55.0), vnoise(g * 55.0 + 5.2), 1.0);
}

fragment float4 compositeFragment(FSOut in [[stage_in]],
                                  constant Uniforms& U [[buffer(0)]],
                                  texture2d<float> scene [[texture(0)]],
                                  texture2d<float> blurT [[texture(1)]],
                                  texture2d<float> water [[texture(2)]],
                                  texture2d<float> fogT  [[texture(3)]],
                                  texture2d<float> paneT [[texture(4)]],
                                  sampler s [[sampler(0)]]) {
    float2 uv = in.uv;                                   // screen: the scene behind the glass
    float2 uvG = (uv - 0.5) / U.k.z + 0.5 + U.k.xy;      // parallax: the pane, nearest layer
    float aspect = U.a.x;
    float t = U.a.y;
    float2 g = float2(uvG.x * aspect, uvG.y);
    float2 toUV = float2(1.0 / aspect, 1.0);
    float2 wt = 1.0 / U.b.zw;

    // ── water surface from the metaball field
    float2 w0 = water.sample(s, uvG).rg;
    float hL = water.sample(s, uvG - float2(wt.x, 0.0)).r;
    float hR = water.sample(s, uvG + float2(wt.x, 0.0)).r;
    float hU = water.sample(s, uvG - float2(0.0, wt.y)).r;
    float hD = water.sample(s, uvG + float2(0.0, wt.y)).r;
    float2 grad = float2((hR - hL) / (2.0 * wt.x * aspect), (hD - hU) / (2.0 * wt.y));
    float h = w0.r;
    float rLocal = w0.g / max(w0.r, 1e-4);
    float aa = max(fwidth(h), 1e-3) * 0.8;
    float dropMask = smoothstep(1.0 - aa, 1.0 + aa, h);
    float3 n = normalize(float3(-grad * rLocal * 0.5, 1.0));

    // ── glass: clear / wet film / condensation
    float2 fw = fogT.sample(s, uvG).rg;
    float wet = fw.g;
    float4 pane = paneT.sample(s, uvG);                  // static noise of the pane (see paneFragment)
    float smudge = pane.r;
    float fog = saturate(fw.r * U.d.z * (0.78 + 0.35 * smudge));

    float2 film = (pane.gb - 0.5) * 0.005 * wet * toUV;
    float3 clearCol = scene.sample(s, uv + film).rgb * (1.0 - 0.15 * wet);

    float3 blurCol = blurT.sample(s, uv).rgb;
    float lum = dot(blurCol, float3(0.2126, 0.7152, 0.0722));
    // rain falling outside, between the window and the lights (every scene)
    // Streaks are lit by what is behind them; bright neon is compressed so the
    // light rain stays light in front of Tokyo's signs too.
    float3 rainLight = blurCol / (1.0 + lum * 1.5);
    clearCol += rainCurtain(float2(uv.x * aspect, uv.y), t, U.h.z) * rainLight * mix(1.1, 2.6, U.h.z);
    float3 fogCol = blurCol * 0.8 + lum * 0.12 + float3(0.008, 0.010, 0.013); // milky scatter
    float3 glass = mix(clearCol, fogCol, fog);

    Bead b1 = microDrop(g,  90.0,  0.0, aspect, 0.0, fogT, s);
    Bead b2 = microDrop(g, 160.0, 13.7, aspect, 0.0, fogT, s);
    Bead b3 = microDrop(g, 210.0, 41.3, aspect, 1.0, fogT, s);
    glass = shadeBead(glass, b1, uv, toUV, 0.9, scene, s);
    glass = shadeBead(glass, b2, uv, toUV, 0.7, scene, s);
    glass = shadeBead(glass, b3, uv, toUV, 0.8, scene, s);

    // ── drops: each is a tiny inverted lens showing the sharp street
    float2 refr = uv - n.xy * toUV * (U.c.w + rLocal * 2.0);
    float3 dropCol = scene.sample(s, refr).rgb * 1.08;
    float edge = 1.0 - n.z;
    dropCol *= 1.0 - smoothstep(0.18, 0.7, edge) * 0.88;            // dark rim (total internal reflection)
    float3 L = normalize(float3(-0.35, -0.75, 0.55));
    float spec = pow(saturate(dot(n, L)), 140.0);
    dropCol += spec * (0.03 + lum * 0.8);
    float lower = saturate(n.y * 1.5) * smoothstep(0.12, 0.45, edge) * (1.0 - smoothstep(0.5, 0.8, edge));
    dropCol += lower * blurCol * 0.7;                                // back-light gathered at the lower edge

    float3 col = mix(glass, dropCol, dropMask);
    if (isTraffic(U.m.x)) col = trafficInterior(col, uv, aspect, t, scene, blurT, s);

    // ── camera
    float3 x;
    if (U.n.y > 0.5) {
        x = col * 1.1;
        col = aces(x);
    } else {
        // as shot (photo scenes): the photo's own levels, the scene's exposure undone, untouched
        // up to 0.9; above it the brightest channel rolls off toward white, the others scaled
        // with it, so a hue stays as it is
        x = col / U.c.z;
        float peak = max(x.r, max(x.g, x.b));
        // (tanh's argument capped: with fast math it is NaN from about 44 on, a strobe's peak of 5.3,
        // and the NaN came out black; tanh(10) is already 1 in float)
        float rolled = peak > 0.9 ? 0.9 + 0.1 * tanh(min((peak - 0.9) / 0.1, 10.0)) : peak;
        col = x * (rolled / max(peak, 1e-4));
    }
    float headroom = U.n.x;
    if (headroom > 1.001) {
        // HDR display: unchanged up to SDR white, then a soft shoulder up to the headroom,
        // so lamps and headlights shine above the paper-white of the scene (hue kept)
        float peak = max(x.r, max(x.g, x.b));
        float over = 1.0 - exp(-max(peak - 1.0, 0.0) * 0.3);
        col += (headroom - 1.0) * over * (x / max(peak, 1e-4));
    }
    float2 vc = (uv - 0.5) * float2(aspect, 1.0) / max(aspect, 1.0);
    col *= 1.0 - smoothstep(0.25, 0.85, length(vc)) * 0.45;
    float grain = hash12(in.position.xy + fract(t * 7.13) * 1000.0) - 0.5;
    col = max(col + grain * 0.004, 0.0);
    return float4(col, 1.0);
}
