// The macOS visualization's effects (VisualRenderer.swift), fxmp's own. The app
// compiles this file when the visualization is first shown, as Metal 2.0, which
// macOS 10.13 has.
//
// Every effect draws light into a half-float picture at its own pace: `paint_…`
// fills the picture, reading the last one where the effect leaves trails, and some
// add points or lines on top. Then the picture (two during a change of effects)
// gets a glow and goes to the screen in `finish`.

#include <metal_stdlib>
using namespace metal;

// VisualUniforms in VisualRenderer.swift, in the same order.
struct Uniforms {
    float time;
    float k;        // How many 1/60 s this picture stands for.
    float aspect;
    float hue;      // Wanders slowly, 0..1.
    float bass;     // 1 is usual, as for mid and treble.
    float mid;
    float treble;
    float beat;     // 1 on a beat, then falling.
    float level;
    float flow;     // Time that runs faster while the bass is loud.
    float gain;     // Makes a quiet track's wave as large as a loud one's.
    float scroll;   // Rows of the history since the start.
    float height;   // Of the picture, in pixels.
    float width;
    float beats;    // Beats so far, moving over smoothly.
    float energy;   // 0 in silence, 1 while music plays.
};

constant int BANDS = 64;
constant int WAVE = 512;
constant float HISTORY = 256.0;

constexpr sampler smooth(filter::linear, address::clamp_to_edge);
constexpr sampler around(filter::linear, s_address::clamp_to_edge, t_address::repeat);

struct Screen {
    float4 position [[position]];
    float2 uv;
};

// One triangle over the whole picture.
vertex Screen screen(uint id [[vertex_id]]) {
    float2 uv = float2((id << 1) & 2, id & 2);
    Screen out;
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2(uv.x, 1.0 - uv.y);
    return out;
}

// MARK: tools

// The middle is 0, up is +y, the short side runs from -1 to 1.
static float2 centred(float2 uv, float aspect) {
    return float2((uv.x * 2.0 - 1.0) * aspect, 1.0 - uv.y * 2.0);
}

static float2 uncentred(float2 p, float aspect) {
    return float2(p.x / aspect * 0.5 + 0.5, 0.5 - p.y * 0.5);
}

static float2x2 turn(float a) {
    float s = sin(a), c = cos(a);
    return float2x2(float2(c, s), float2(-s, c));
}

static float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

static float noise(float2 p) {
    float2 i = floor(p), f = fract(p);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(hash(i), hash(i + float2(1, 0)), u.x),
               mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), u.x), u.y);
}

static float fbm(float2 p, int octaves) {
    float sum = 0.0, amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += amp * noise(p);
        p = float2x2(float2(1.6, 1.2), float2(-1.2, 1.6)) * p + 17.0;
        amp *= 0.5;
    }
    return sum;
}

// Colours that go round smoothly (linear light); `t` once round is 0..1.
static float3 rainbow(float t) {
    float3 c = 0.5 + 0.5 * cos(6.28318 * (t + float3(0.0, 0.33, 0.67)));
    return c * c;
}

// Three neighbouring colours: calmer than the whole rainbow.
static float3 mood(float t, float hue) {
    return rainbow(hue + 0.16 * sin(6.28318 * t));
}

static float band(constant float *bands, float at) {
    float x = clamp(at, 0.0, 1.0) * float(BANDS - 1);
    int i = min(int(x), BANDS - 2);
    return mix(bands[i], bands[i + 1], x - float(i));
}

static float2 wave_at(constant float2 *wave, float at) {
    float x = clamp(at, 0.0, 1.0) * float(WAVE - 1);
    int i = min(int(x), WAVE - 2);
    return mix(wave[i], wave[i + 1], x - float(i));
}

// The spectrum `age` rows ago (the texture's rows are written in turn).
static float past(texture2d<float> history, float at, float row) {
    return history.sample(around, float2((at * float(BANDS - 1) + 0.5) / float(BANDS), (row + 0.5) / HISTORY)).r;
}

// Turns a colour's hue a little (for trails that change as they age).
static float3 shift_hue(float3 c, float a) {
    const float3 grey = float3(0.57735);
    return c * cos(a) + cross(grey, c) * sin(a) + grey * dot(grey, c) * (1.0 - cos(a));
}

// MARK: Nebula: the wave bent into a ring, blown outwards through a slow wind

fragment float4 paint_nebula(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float *bands [[buffer(1)]],
                             constant float2 *wave [[buffer(2)]],
                             texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    // The wind: the curl of a noise field, so nothing piles up in it.
    float2 q = p * 1.35 + float2(u.time * 0.05, -u.time * 0.035);
    const float e = 0.08;
    float n = fbm(q, 3);
    float2 wind = float2(fbm(q + float2(0, e), 3) - n, n - fbm(q + float2(e, 0), 3)) / e;
    float2 from = p * (1.0 - 0.0105 * u.k * (0.55 + 0.5 * u.bass));
    from = turn(0.0028 * u.k * sin(u.flow * 0.21)) * from;
    from -= wind * 0.0062 * u.k * (0.5 + 0.6 * u.mid);
    float2 at = uncentred(from, u.aspect);
    float2 px = float2(1.0 / u.width, 1.0 / u.height);
    float3 old = last.sample(smooth, at).rgb * 0.6;
    old += (last.sample(smooth, at + px * float2(1.2, 0.4)).rgb + last.sample(smooth, at - px * float2(1.2, 0.4)).rgb +
            last.sample(smooth, at + px * float2(-0.4, 1.2)).rgb + last.sample(smooth, at - px * float2(-0.4, 1.2)).rgb) * 0.1;
    old = max(shift_hue(old, 0.011 * u.k), 0.0) * pow(0.973, u.k);
    old = max(old - 0.0006 * u.k, 0.0);

    // The ring: the wave there and back again, so its ends meet.
    float r = length(p);
    float a = atan2(p.y, p.x) / 6.28318 + 0.5;
    float along = 1.0 - abs(2.0 * fract(a + u.time * 0.013) - 1.0);
    float2 w = wave_at(wave, along * 0.8) * u.gain;
    float radius = 0.40 + 0.05 * sin(u.flow * 0.37) + 0.24 * (w.x + w.y) * 0.5 + 0.05 * u.beat;
    float d = abs(r - radius);
    float thin = 1.6 / u.height;
    float line = smoothstep(thin * 2.4, 0.0, d) + 0.10 * exp(-d * 32.0);
    float3 ink = rainbow(u.hue + 0.30 * along + 0.10 * sin(u.time * 0.17));
    float3 light = ink * line * (0.35 + 0.5 * u.energy) * u.k * 0.42;
    // Sparks where the treble is.
    float2 cell = floor(p * 26.0);
    float when = floor(u.time * 7.0), since = fract(u.time * 7.0);
    float spark = step(0.9985 - 0.0025 * u.treble, hash(cell + when * 7.0)) * u.energy;
    float2 inside = fract(p * 26.0) - 0.5;
    light += spark * exp(-dot(inside, inside) * 34.0) * sin(3.14159 * since) * rainbow(u.hue + 0.45) * 0.22 * u.k;
    return float4(old + light, 1.0);
}

// MARK: Tunnel: the last seconds of the spectrum on the walls

fragment float4 paint_tunnel(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float *bands [[buffer(1)]],
                             texture2d<float> history [[texture(1)]]) {
    float2 p = centred(in.uv, u.aspect);
    // The way ahead bends.
    float2 bend = 0.34 * float2(sin(u.flow * 0.19), cos(u.flow * 0.143));
    float r0 = max(length(p - bend), 1e-3);
    p -= bend * exp(-r0 * 1.1);
    float r = max(length(p), 1e-3);
    // Between a circle and a rounded square, turning.
    float2 s = turn(u.flow * 0.07) * p;
    float square = pow(pow(abs(s.x), 6.0) + pow(abs(s.y), 6.0), 1.0 / 6.0);
    r = mix(r, square * 1.08, 0.5 + 0.5 * sin(u.time * 0.09));
    float depth = 0.62 / max(r, 0.012);
    float a = atan2(p.y, p.x) / 6.28318 + 0.5 + depth * 0.018 * sin(u.time * 0.11) + u.time * 0.008;

    const float sides = 48.0, rows = 6.0;
    float side = a * sides;
    float along = depth * 14.0 + 1.0;
    // Lamps ride towards the viewer with the sound they were lit by.
    float row = (u.scroll - along * 1.9) / rows;
    float2 cell = float2(floor(side), floor(row));
    float2 f = float2(fract(side), fract(row));
    float at = abs(fract((cell.x + 0.5) / sides) * 2.0 - 1.0);
    float v = past(history, at * 0.94, (cell.y + 0.5) * rows);
    bool lit_yet = along * 1.9 < HISTORY - 12.0;
    v = lit_yet ? v : 0.0;
    float2 edge = min(f, 1.0 - f);
    // Lamps get smaller than a pixel far away: their gaps blur out there.
    float2 soft = float2(fwidth(a) > 0.5 ? 0.02 : fwidth(a) * sides, 0.62 * 14.0 * 1.9 / rows / (r * r) * 2.0 / u.height);
    float2 mask2 = smoothstep(float2(0.07) - soft, float2(0.07) + soft + 0.015, edge);
    float lamp = mix(mask2.x * mask2.y, 0.72, clamp(max(soft.x, soft.y) * 1.6, 0.0, 1.0));

    float3 tint = rainbow(u.hue + 0.26 * at + 0.004 * cell.y);
    float glow = smoothstep(0.34, 1.0, v);
    glow *= glow * 1.5;
    float fog = exp(-depth * 0.17);
    // Each lamp is brightest in its middle.
    float2 middle = 1.0 - abs(f * 2.0 - 1.0);
    float body = mix(0.30 + 0.70 * smoothstep(0.0, 1.0, middle.x * middle.y * 1.6), 0.55, clamp(soft.y, 0.0, 1.0));
    float3 wall = tint * (0.012 + glow * body) * lamp;
    wall += glow * glow * 0.045 * body * lamp;
    // A ring of light runs along with each beat.
    float ring = exp(-abs(depth - 6.0 * u.beat - 0.4) * 1.2) * u.beat;
    wall += tint * ring * 0.35 * lamp;
    float3 c = wall * fog;
    // The far end shines with the bass.
    c += rainbow(u.hue + 0.12) * exp(-r * r * 130.0) * (0.15 + 0.6 * u.bass * u.energy);
    return float4(c, 1.0);
}

// MARK: Kaleidoscope: a folded fractal, mirrored

fragment float4 paint_kaleidoscope(Screen in [[stage_in]],
                                   constant Uniforms &u [[buffer(0)]],
                                   constant float *bands [[buffer(1)]],
                                   texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    float r = length(p);
    float sector = 3.14159 / 6.0;
    float a = atan2(p.y, p.x) + u.flow * 0.045;
    a = abs(fmod(a + 100.0 * sector, 2.0 * sector) - sector);
    float2 q = r * float2(cos(a), sin(a));
    q *= 1.05 - 0.07 * u.beat;
    q = turn(u.flow * 0.03) * q + 0.35 * float2(sin(u.flow * 0.051), cos(u.flow * 0.043));

    float2 c = float2(0.86 + 0.10 * sin(u.flow * 0.067), 0.62 + 0.09 * cos(u.flow * 0.081));
    float3 sum = float3(0.0);
    float near = 1e3, last_len = 0.0, smoothness = 0.0;
    float2 z = q * 1.25;
    for (int i = 0; i < 7; i++) {
        float m = max(dot(z, z), 0.02);
        z = abs(z) / m - c;
        float len = length(z);
        float line = abs(z.x + 0.35 * z.y);
        float v = band(bands, (float(i) + 0.5) / 7.5);
        sum += mood(float(i) * 0.11 + 0.1 * len, u.hue) * exp(-line * 9.0) * (0.06 + 1.1 * v * v);
        smoothness += exp(-1.0 / max(abs(last_len - len), 1e-3));
        near = min(near, abs(len - 0.7));
        last_len = len;
    }
    float3 body = mood(smoothness * 0.13 + 0.3, u.hue + 0.45) * smoothness * 0.030;
    float3 col = body + sum * 0.62;
    col += rainbow(u.hue + 0.08) * exp(-near * 26.0) * (0.10 + 0.35 * u.beat);
    col *= smoothstep(2.4, 0.35, r);
    // A short memory softens the finest detail as it moves.
    float3 old = last.sample(smooth, in.uv).rgb;
    return float4(mix(col, old, pow(0.62, u.k)), 1.0);
}

// MARK: Aurora: curtains over a lake, as high as their part of the spectrum

static float3 aurora_sky(float2 p, constant Uniforms &u, constant float *bands) {
    float3 c = mix(float3(0.004, 0.014, 0.030), float3(0.001, 0.002, 0.010), smoothstep(-0.2, 1.0, p.y));
    c += float3(0.004, 0.020, 0.018) * exp(-max(p.y + 0.35, 0.0) * 3.0);
    // Stars.
    float2 g = p * 34.0;
    float star = hash(floor(g));
    if (star > 0.955) {
        float2 o = fract(g) - 0.5 - 0.3 * (float2(hash(floor(g) + 3.0), hash(floor(g) + 5.0)) - 0.5);
        float twinkle = 0.55 + 0.45 * sin(u.time * (1.0 + 3.0 * hash(floor(g) + 9.0)) + star * 400.0);
        c += float3(0.7, 0.85, 1.0) * exp(-dot(o, o) * 260.0) * twinkle * (star - 0.955) * 16.0;
    }
    for (int i = 0; i < 4; i++) {
        float layer = float(i);
        float x = p.x * (0.60 + 0.12 * layer) + layer * 3.7;
        float drift = u.flow * (0.045 + 0.012 * layer);
        float foot = -0.20 + 0.15 * layer + 0.34 * (noise(float2(x * 1.15 + drift, layer * 9.0 + u.time * 0.05)) - 0.5)
            + 0.07 * sin(x * 3.1 + drift * 4.0);
        float h = p.y - foot;
        float at = abs(2.0 * fract(0.35 * noise(float2(x * 0.8 - drift, 40.0 + layer)) + 0.22 * p.x + 0.13 * layer) - 1.0);
        float loud = band(bands, 0.04 + 0.80 * at);
        float rays = 0.35 + 0.65 * noise(float2(x * 17.0 + 3.0 * sin(drift * 3.0) + h * 0.7, u.time * 0.32 + layer * 5.0));
        rays *= rays * (0.55 + 0.75 * noise(float2(x * 52.0, u.time * 0.7 + layer)));
        float tall = 0.07 + 0.34 * loud * loud * loud + 0.035 * u.beat;
        float veil = smoothstep(-0.035, 0.012, h) * exp(-max(h, 0.0) / tall);
        float3 low = float3(0.06, 1.0, 0.42), high = float3(0.62, 0.12, 0.95);
        float3 tint = mix(low, high, smoothstep(0.1, 1.9, h / tall));
        tint = max(shift_hue(tint, 1.5 * sin(6.28318 * u.hue) * 0.55), 0.0);
        // The bright hem at the foot.
        float hem = exp(-abs(h - 0.012) * 55.0);
        c += tint * (veil * rays * (0.05 + 0.60 * loud * loud) + hem * rays * 0.09 * (0.2 + loud));
    }
    return c;
}

fragment float4 paint_aurora(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float *bands [[buffer(1)]],
                             texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    const float shore = -0.46;
    float2 view = p;
    float water = 0.0;
    if (p.y < shore) {
        float away = 0.10 / max(shore - p.y, 0.004);
        float ripple = (noise(float2(p.x * 9.0 * min(away, 3.0) + u.time * 0.3, away * 26.0 - u.time * 1.4)) - 0.5);
        view.y = 2.0 * shore - p.y + ripple * (0.10 + 0.10 * u.bass * u.energy) * smoothstep(0.0, 0.25, shore - p.y);
        view.x += ripple * 0.05;
        water = 1.0;
    }
    float3 c = aurora_sky(view, u, bands);
    // Hills against the sky, and upside down in the lake.
    float hill = shore + 0.035 + 0.17 * pow(noise(float2(view.x * 1.3 + 7.0, 1.0)), 1.6) + 0.025 * noise(float2(view.x * 9.0, 4.0));
    float land = smoothstep(hill + 3.0 / u.height, hill - 3.0 / u.height, view.y);
    c = mix(c, float3(0.0010, 0.0025, 0.0045), land);
    c *= water > 0.0 ? 0.55 : 1.0;
    c += water * float3(0.0, 0.004, 0.007);
    float3 old = last.sample(smooth, in.uv).rgb;
    return float4(mix(c, old, pow(0.45, u.k)), 1.0);
}

// MARK: Liquid: slow glossy paint, stirred by the bass

static float liquid_height(float2 p, constant Uniforms &u, thread float2 &swirl) {
    float t = u.flow * 0.055;
    float2 q = float2(fbm(p + float2(0.0, t), 3), fbm(p + float2(5.2, 1.3 - t), 3));
    swirl = q;
    float2 s = p + 2.3 * q + float2(1.7 - t * 0.6, 9.2);
    return fbm(s, 4);
}

fragment float4 paint_liquid(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             constant float *bands [[buffer(1)]],
                             texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    float r = length(p);
    // Rings from the middle, with the beat.
    float ripple = 0.020 * u.beat * sin(r * 13.0 - (1.0 - u.beat) * 9.0) * exp(-r * 1.1);
    float2 q = p * 1.15 + p * ripple * 3.0;
    float2 swirl, spare;
    float h = liquid_height(q, u, swirl);
    const float e = 0.012;
    float hx = liquid_height(q + float2(e, 0), u, spare);
    float hy = liquid_height(q + float2(0, e), u, spare);
    float bump = 0.62 + 0.30 * u.bass * u.energy;
    float3 n = normalize(float3((h - hx) / e * bump, (h - hy) / e * bump, 1.0));
    float3 sun = normalize(float3(0.5 * sin(u.time * 0.11), 0.75, 0.62));
    float lit = max(dot(n, sun), 0.0);
    float3 half_way = normalize(sun + float3(0, 0, 1));
    float shine = pow(max(dot(n, half_way), 0.0), 70.0);
    float edge = pow(1.0 - n.z, 1.6);
    float3 deep = mood(swirl.x * 1.4, u.hue) * 0.30;
    float3 bright = mood(swirl.y * 1.3 + 0.35, u.hue + 0.30);
    float3 c = mix(deep * 0.35, bright, smoothstep(0.36, 0.68, h)) * (0.10 + 0.85 * lit * lit);
    // Veins of light where the folds are, one part of the spectrum in each.
    float vein = band(bands, fract(swirl.x * 1.9) * 0.8);
    c += bright * exp(-abs(h - 0.5) * 42.0) * vein * vein * 1.5;
    c += float3(1.0, 0.96, 0.9) * shine * (0.45 + 0.5 * u.treble * u.energy);
    c += rainbow(u.hue + 0.6) * edge * 0.10;
    c *= 1.15 - 0.32 * r;
    float3 old = last.sample(smooth, in.uv).rgb;
    return float4(mix(max(c, 0.0), old, pow(0.35, u.k)), 1.0);
}

// MARK: trails, for the effects drawn with points and lines

fragment float4 paint_galaxy(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    float2 from = turn(-0.0045 * u.k) * p * (1.0 - 0.0035 * u.k);
    float3 old = last.sample(smooth, uncentred(from, u.aspect)).rgb * pow(0.90, u.k);
    old = max(old - 0.0004, 0.0);
    // The core.
    float2 tilt = turn(-0.42) * p * float2(1.0, 1.75);
    float r = length(tilt);
    float3 core = mix(float3(1.0, 0.66, 0.44), rainbow(u.hue + 0.05), 0.25);
    float3 c = core * (exp(-r * 9.0) * (0.030 + 0.040 * u.bass * u.energy) + exp(-r * 2.6) * 0.006) * u.k;
    // Dust far behind.
    c += mood(fbm(p * 1.4 + 3.0, 3), u.hue + 0.5) * pow(fbm(p * 1.9 + float2(u.time * 0.01, 9.0), 4), 3.0) * 0.012 * u.k;
    return float4(old + c, 1.0);
}

fragment float4 paint_orbits(Screen in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]],
                             texture2d<float> last [[texture(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    float r = length(p);
    float2 from = turn(u.k * (0.0075 * sin(u.flow * 0.13) + 0.004 * r)) * p * (1.0 - 0.016 * u.k * (0.5 + 0.45 * u.bass));
    float2 at = uncentred(from, u.aspect);
    float3 old = last.sample(smooth, at).rgb;
    old = max(shift_hue(old, -0.020 * u.k), 0.0) * pow(0.885, u.k);
    return float4(max(old - 0.0007 * u.k, 0.0), 1.0);
}

struct Dot {
    float4 position [[position]];
    float3 colour;
    float2 at;
};

static float2 corner(uint id) {
    return float2((id & 1) ? 1.0 : -1.0, (id & 2) ? 1.0 : -1.0);
}

// A star of the galaxy: its place follows from its number and the time alone.
vertex Dot star(uint id [[vertex_id]], uint n [[instance_id]],
                constant Uniforms &u [[buffer(0)]],
                constant float *bands [[buffer(1)]]) {
    float2 seed = float2(float(n) * 0.731 + 1.0, float(n % 977) * 1.37 + 2.0);
    float a = hash(seed), b = hash(seed + 11.0), c = hash(seed + 23.0), d = hash(seed + 41.0);
    float far = 0.05 + 1.25 * pow(a, 0.75);
    float arm = floor(b * 3.0) / 3.0;
    float loose = (c - 0.5) * (d - 0.5) * 4.0;
    float v = band(bands, clamp(far / 1.35, 0.0, 1.0) * 0.86);
    float angle = 6.28318 * arm + 3.1 * log(far + 0.16) + loose * 0.75 - u.flow * 0.085 / (0.22 + far);
    float2 p = far * float2(cos(angle), sin(angle));
    p *= 1.0 + 0.06 * v * (0.4 + d) + 0.03 * u.beat;
    p.y += (hash(seed + 71.0) - 0.5) * 0.10 * (0.3 + 1.4 * v);
    p = turn(0.42) * (p * float2(1.0, 0.57));
    float big = d * d * d * d;
    float size = (0.0016 + 0.0052 * big) * (0.8 + 0.9 * v);
    size = max(size, 1.1 / u.height);
    Dot out;
    out.at = corner(id);
    float2 at = p * 1.02 + out.at * size;
    out.position = float4(at.x / u.aspect, at.y, 0.0, 1.0);
    float3 warm = float3(1.0, 0.62, 0.40), cool = mood(b + 0.2, u.hue + 0.62);
    float3 tint = mix(warm, cool, smoothstep(0.05, 0.75, far));
    out.colour = tint * (0.05 + 0.85 * v * v) * (0.35 + big * 2.6) * (0.10 + 0.90 * smoothstep(0.05, 0.55, far)) * u.k * 0.40;
    return out;
}

fragment float4 dot_light(Dot in [[stage_in]]) {
    float d = length(in.at);
    return float4(in.colour * smoothstep(1.0, 0.0, d), 1.0);
}

// A point of the curve, without the hiss: the mean of the samples around it.
static float2 orbit_at(constant float2 *wave, int i, int late) {
    float2 sum = float2(0.0);
    float much = 0.0;
    for (int j = -6; j <= 6; j++) {
        float w = 1.0 - abs(float(j)) / 7.0;
        float2 a = wave[clamp(i + j, 0, WAVE - 1)], b = wave[clamp(i + late + j, 0, WAVE - 1)];
        sum += w * float2(a.x + 0.35 * b.y, b.y - 0.35 * a.x);
        much += w;
    }
    return sum / much;
}

// The sound against itself a moment later, as an oscilloscope draws it, in three
// copies turned by a third.
vertex Dot orbit(uint id [[vertex_id]], uint copy [[instance_id]],
                 constant Uniforms &u [[buffer(0)]],
                 constant float2 *wave [[buffer(2)]]) {
    const int late = 36, points = WAVE - late - 4;
    int i = clamp(int(id / 2), 0, points - 1);
    float turned = 2.0944 * float(copy) + u.flow * 0.11;
    float grow = 1.30 * u.gain * (1.0 + 0.12 * u.beat);
    float2x2 way = turn(turned);
    float2 here = way * orbit_at(wave, i, late) * grow;
    float2 next = way * orbit_at(wave, i + 1, late) * grow;
    here += 0.17 * float2(cos(turned), sin(turned));
    next += 0.17 * float2(cos(turned), sin(turned));
    float2 along = next - here;
    float len = max(length(along), 1e-5);
    float2 across = float2(-along.y, along.x) / len;
    float half_width = max(0.0058, 1.6 / u.height);
    float side = (id & 1) ? 1.0 : -1.0;
    here += across * side * half_width;
    Dot out;
    out.at = float2(side, 0.0);
    out.position = float4(here.x / u.aspect, here.y, 0.0, 1.0);
    float t = float(i) / float(points);
    float ends = smoothstep(0.0, 0.08, t) * smoothstep(1.0, 0.92, t);
    // As on a tube: where the beam moves fast it leaves less light.
    float light = clamp(0.030 / (len + 0.012), 0.12, 1.5);
    out.colour = mood(t * 0.7 + float(copy) * 0.33, u.hue + 0.12 * float(copy)) * light * ends * u.k * 0.62 * u.energy;
    return out;
}

fragment float4 line_light(Dot in [[stage_in]]) {
    float d = abs(in.at.x);
    return float4(in.colour * (1.0 - d * d), 1.0);
}

// MARK: Landscape: the spectrum's last seconds as hills at dusk

fragment float4 paint_landscape(Screen in [[stage_in]],
                                constant Uniforms &u [[buffer(0)]]) {
    float2 p = centred(in.uv, u.aspect);
    const float horizon = 0.05;
    float up = p.y - horizon;
    float3 warm = rainbow(u.hue + 0.02), cold = rainbow(u.hue + 0.42);
    float3 c = mix(warm * 0.20, cold * 0.012, smoothstep(0.0, 0.75, up));
    c += warm * 0.16 * exp(-abs(up) * 9.0) * (0.7 + 0.5 * u.bass * u.energy);
    float2 g = p * 40.0;
    float star = hash(floor(g));
    if (star > 0.965 && up > 0.1) {
        float2 o = fract(g) - 0.5;
        c += exp(-dot(o, o) * 200.0) * (star - 0.965) * 14.0 * smoothstep(0.1, 0.5, up);
    }
    // The sun, in slices towards its foot.
    float2 s = p - float2(0.0, horizon + 0.25);
    float size = 0.35 + 0.018 * u.beat;
    float disc = smoothstep(size + 2.0 / u.height, size - 2.0 / u.height, length(s));
    float t = clamp((s.y + size) / (2.0 * size), 0.0, 1.0);
    float cut = fract(t * 11.0 - u.time * 0.12);
    float gap = 0.62 * (1.0 - smoothstep(0.0, 0.62, t));
    disc *= smoothstep(gap - 0.05, gap + 0.05, cut);
    float3 sun = mix(rainbow(u.hue + 0.95) * 1.1, rainbow(u.hue + 0.12) * 1.5 + 0.15, t);
    c = mix(c, sun * 0.85, disc * step(horizon - 0.02, p.y));
    c += warm * 0.13 * exp(-max(length(s) - size, 0.0) * 6.0);
    // What the ground leaves open at the horizon is haze.
    return float4(p.y < horizon ? warm * 0.10 : c, 1.0);
}

struct Ground {
    float4 position [[position]];
    float2 grid;
    float height;
    float far;
};

constant int GROUND_COLUMNS = 96;
constant int GROUND_ROWS = 72;

// A strip of ground, from the farthest (0) to the nearest, so each covers what is
// behind it.
vertex Ground ground(uint id [[vertex_id]], uint strip [[instance_id]],
                     constant Uniforms &u [[buffer(0)]],
                     texture2d<float> history [[texture(1)]]) {
    const float step_rows = 3.0;
    float moved = fract(u.scroll / step_rows);
    float row = float(GROUND_ROWS) - float(strip) - float(id & 1) + moved;
    float x = float(id / 2) / float(GROUND_COLUMNS) * 2.0 - 1.0;
    float old = row * step_rows;
    float out_from_road = smoothstep(0.045, 0.30, abs(x));
    float v = past(history, clamp((abs(x) - 0.05) * 0.95, 0.0, 1.0), u.scroll - old);
    v = old < HISTORY - 8.0 ? v : 0.0;
    float z = 0.42 + row * 0.115;
    float h = out_from_road * (0.04 + 1.05 * v * v);
    // Flat right under the viewer, who would otherwise look inside a hill.
    h *= smoothstep(float(GROUND_ROWS), float(GROUND_ROWS) * 0.55, row) * smoothstep(1.0, 9.0, row);
    float3 world = float3(x * 5.6, h - 0.72, z);
    Ground out;
    float px = world.x / z, py = world.y / z * 1.05 + 0.05;
    out.position = float4(px / u.aspect * 1.05, py, 0.0, 1.0);
    // Perspective for what is drawn on it.
    out.position *= z;
    out.grid = float2(float(id / 2), floor(u.scroll / step_rows) - (row - moved));
    out.height = h;
    out.far = row / float(GROUND_ROWS);
    return out;
}

fragment float4 paint_ground(Ground in [[stage_in]],
                             constant Uniforms &u [[buffer(0)]]) {
    float2 width = max(fwidth(in.grid), 1e-4);
    float2 d = abs(fract(in.grid - 0.5) - 0.5) / width;
    float2 lines = clamp(1.35 - d, 0.0, 1.0) * clamp(1.4 - width * 1.6, 0.0, 1.0);
    float line = max(lines.x, lines.y);
    float2 halo2 = exp(-abs(fract(in.grid - 0.5) - 0.5) * 9.0);
    float halo = max(halo2.x, halo2.y);
    float h = clamp(in.height, 0.0, 1.2);
    float3 low = rainbow(u.hue + 0.50), high = rainbow(u.hue + 0.93);
    float3 tint = mix(low, high, smoothstep(0.05, 0.75, h));
    float3 c = tint * 0.012 + float3(0.002, 0.001, 0.006);
    c += tint * halo * (0.035 + 0.22 * h);
    c += tint * line * (0.30 + 1.3 * h + 0.25 * u.beat);
    float fog = smoothstep(1.0, 0.35, in.far);
    float3 haze = rainbow(u.hue + 0.02) * 0.10;
    return float4(mix(haze, c, fog), 1.0);
}

// MARK: to the screen

// Two pictures while one effect turns into the other: the new one grows out of
// soft spots.
fragment float4 blend(Screen in [[stage_in]],
                      constant Uniforms &u [[buffer(0)]],
                      constant float &done [[buffer(3)]],
                      texture2d<float> before [[texture(0)]],
                      texture2d<float> after [[texture(1)]]) {
    float2 p = centred(in.uv, u.aspect);
    float n = fbm(p * 1.7 + u.beats, 3) / 0.875;
    float t = smoothstep(0.0, 0.45, done * 1.45 - n);
    return mix(before.sample(smooth, in.uv), after.sample(smooth, in.uv), t);
}

// What is bright, at a quarter of the size.
fragment float4 bright(Screen in [[stage_in]], texture2d<float> picture [[texture(0)]]) {
    float2 px = 1.0 / float2(picture.get_width(), picture.get_height());
    float3 c = float3(0.0);
    for (int i = 0; i < 4; i++) {
        float3 s = picture.sample(smooth, in.uv + px * float2((i & 1) ? 1.0 : -1.0, (i & 2) ? 1.0 : -1.0)).rgb;
        // One very bright pixel must not flicker as a big spot.
        c += s / (1.0 + 0.35 * max(s.r, max(s.g, s.b)));
    }
    c *= 0.25;
    float top = max(c.r, max(c.g, c.b));
    return float4(c * smoothstep(0.10, 0.75, top), 1.0);
}

fragment float4 blur(Screen in [[stage_in]],
                     constant float2 &way [[buffer(3)]],
                     texture2d<float> picture [[texture(0)]]) {
    float2 px = way / float2(picture.get_width(), picture.get_height());
    float3 c = picture.sample(smooth, in.uv).rgb * 0.1964;
    const float3 at = float3(1.4117, 3.2941, 5.1764);
    const float3 much = float3(0.2969, 0.0945, 0.0104);
    for (int i = 0; i < 3; i++) {
        c += (picture.sample(smooth, in.uv + px * at[i]).rgb + picture.sample(smooth, in.uv - px * at[i]).rgb) * much[i];
    }
    return float4(c, 1.0);
}

fragment float4 finish(Screen in [[stage_in]],
                       constant Uniforms &u [[buffer(0)]],
                       constant float &shown [[buffer(3)]],
                       texture2d<float> picture [[texture(0)]],
                       texture2d<float> glow [[texture(1)]]) {
    float3 c = picture.sample(smooth, in.uv).rgb + glow.sample(smooth, in.uv).rgb * 0.75;
    float2 v = in.uv - 0.5;
    c *= (1.0 - 0.55 * dot(v, v)) * shown;
    // Bright light goes to white instead of being cut off (Narkowicz' ACES curve).
    c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
    c = pow(c, 1.0 / 2.2);
    // Against bands in the dark parts.
    c += (hash(in.position.xy + fract(u.time) * 61.0) - 0.5) / 255.0;
    return float4(c, 1.0);
}
