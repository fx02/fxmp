// The effects of the visualization, ported from apple/macos/Resources/visual.metal
// (what they do is described there). VisualRenderer.kt puts the first section before
// each of the others: a vertex shader where gl_Position is set, a fragment shader else.
//
// Pictures keep Metal's coordinates, (0, 0) at the top left; `seen` turns them.
precision highp float;
precision highp sampler2D;

uniform struct Uniforms {
    float time, k, aspect, hue, bass, mid, treble, beat, level, flow, gain, scroll, height, width, beats, energy;
} u;
uniform sampler2D bands, wave, history;

const int BANDS = 64;
const int WAVE = 512;
const float HISTORY = 256.0;

vec4 seen(sampler2D picture, vec2 uv) {
    return texture(picture, vec2(uv.x, 1.0 - uv.y));
}

// smoothstep, also with its edges the other way round, which GLSL leaves open.
float ramp(float a, float b, float x) {
    float t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

vec2 ramp(vec2 a, vec2 b, vec2 x) {
    vec2 t = clamp((x - a) / (b - a), 0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
}

// The middle is 0, up is +y, the short side runs from -1 to 1.
vec2 centred(vec2 uv, float aspect) {
    return vec2((uv.x * 2.0 - 1.0) * aspect, 1.0 - uv.y * 2.0);
}

vec2 uncentred(vec2 p, float aspect) {
    return vec2(p.x / aspect * 0.5 + 0.5, 0.5 - p.y * 0.5);
}

mat2 turn(float a) {
    float s = sin(a), c = cos(a);
    return mat2(vec2(c, s), vec2(-s, c));
}

float hash(vec2 p) {
    vec3 q = fract(vec3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float noise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x),
               mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

float fbm(vec2 p, int octaves) {
    float sum = 0.0, amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += amp * noise(p);
        p = mat2(vec2(1.6, 1.2), vec2(-1.2, 1.6)) * p + 17.0;
        amp *= 0.5;
    }
    return sum;
}

// Colours that go round smoothly (linear light); `t` once round is 0..1.
vec3 rainbow(float t) {
    vec3 c = 0.5 + 0.5 * cos(6.28318 * (t + vec3(0.0, 0.33, 0.67)));
    return c * c;
}

// Three neighbouring colours: calmer than the whole rainbow.
vec3 mood(float t, float hue) {
    return rainbow(hue + 0.16 * sin(6.28318 * t));
}

float band(float at) {
    float x = clamp(at, 0.0, 1.0) * float(BANDS - 1);
    int i = min(int(x), BANDS - 2);
    return mix(texelFetch(bands, ivec2(i, 0), 0).r, texelFetch(bands, ivec2(i + 1, 0), 0).r, x - float(i));
}

vec2 wave_at(float at) {
    float x = clamp(at, 0.0, 1.0) * float(WAVE - 1);
    int i = min(int(x), WAVE - 2);
    return mix(texelFetch(wave, ivec2(i, 0), 0).rg, texelFetch(wave, ivec2(i + 1, 0), 0).rg, x - float(i));
}

// The spectrum `age` rows ago (the texture's rows are written in turn).
float past(float at, float row) {
    return texture(history, vec2((at * float(BANDS - 1) + 0.5) / float(BANDS), (row + 0.5) / HISTORY)).r;
}

// Turns a colour's hue a little (for trails that change as they age).
vec3 shift_hue(vec3 c, float a) {
    const vec3 grey = vec3(0.57735);
    return c * cos(a) + cross(grey, c) * sin(a) + grey * dot(grey, c) * (1.0 - cos(a));
}

//# screen
out vec2 uv;

// One triangle over the whole picture.
void main() {
    vec2 at = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
    gl_Position = vec4(at * 2.0 - 1.0, 0.0, 1.0);
    uv = vec2(at.x, 1.0 - at.y);
}

//# paint_nebula
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

void main() {
    vec2 p = centred(uv, u.aspect);
    // The wind: the curl of a noise field, so nothing piles up in it.
    vec2 q = p * 1.35 + vec2(u.time * 0.05, -u.time * 0.035);
    const float e = 0.08;
    float n = fbm(q, 3);
    vec2 wind = vec2(fbm(q + vec2(0, e), 3) - n, n - fbm(q + vec2(e, 0), 3)) / e;
    vec2 from = p * (1.0 - 0.0105 * u.k * (0.55 + 0.5 * u.bass));
    from = turn(0.0028 * u.k * sin(u.flow * 0.21)) * from;
    from -= wind * 0.0062 * u.k * (0.5 + 0.6 * u.mid);
    vec2 at = uncentred(from, u.aspect);
    vec2 px = vec2(1.0 / u.width, 1.0 / u.height);
    vec3 old = seen(last, at).rgb * 0.6;
    old += (seen(last, at + px * vec2(1.2, 0.4)).rgb + seen(last, at - px * vec2(1.2, 0.4)).rgb +
            seen(last, at + px * vec2(-0.4, 1.2)).rgb + seen(last, at - px * vec2(-0.4, 1.2)).rgb) * 0.1;
    old = max(shift_hue(old, 0.011 * u.k), 0.0) * pow(0.973, u.k);
    old = max(old - 0.0006 * u.k, 0.0);

    // The ring: the wave there and back again, so its ends meet.
    float r = length(p);
    float a = atan(p.y, p.x) / 6.28318 + 0.5;
    float along = 1.0 - abs(2.0 * fract(a + u.time * 0.013) - 1.0);
    vec2 w = wave_at(along * 0.8) * u.gain;
    float radius = 0.40 + 0.05 * sin(u.flow * 0.37) + 0.24 * (w.x + w.y) * 0.5 + 0.05 * u.beat;
    float d = abs(r - radius);
    float thin = 1.6 / u.height;
    float line = ramp(thin * 2.4, 0.0, d) + 0.10 * exp(-d * 32.0);
    vec3 ink = rainbow(u.hue + 0.30 * along + 0.10 * sin(u.time * 0.17));
    vec3 light = ink * line * (0.35 + 0.5 * u.energy) * u.k * 0.42;
    // Sparks where the treble is.
    vec2 cell = floor(p * 26.0);
    float when = floor(u.time * 7.0), since = fract(u.time * 7.0);
    float spark = step(0.9985 - 0.0025 * u.treble, hash(cell + when * 7.0)) * u.energy;
    vec2 inside = fract(p * 26.0) - 0.5;
    light += spark * exp(-dot(inside, inside) * 34.0) * sin(3.14159 * since) * rainbow(u.hue + 0.45) * 0.22 * u.k;
    pixel = vec4(old + light, 1.0);
}

//# paint_tunnel
in vec2 uv;
out vec4 pixel;

void main() {
    vec2 p = centred(uv, u.aspect);
    // The way ahead bends.
    vec2 bend = 0.34 * vec2(sin(u.flow * 0.19), cos(u.flow * 0.143));
    float r0 = max(length(p - bend), 1e-3);
    p -= bend * exp(-r0 * 1.1);
    float r = max(length(p), 1e-3);
    // Between a circle and a rounded square, turning.
    vec2 s = turn(u.flow * 0.07) * p;
    float square = pow(pow(abs(s.x), 6.0) + pow(abs(s.y), 6.0), 1.0 / 6.0);
    r = mix(r, square * 1.08, 0.5 + 0.5 * sin(u.time * 0.09));
    float depth = 0.62 / max(r, 0.012);
    float a = atan(p.y, p.x) / 6.28318 + 0.5 + depth * 0.018 * sin(u.time * 0.11) + u.time * 0.008;

    const float sides = 48.0, rows = 6.0;
    float side = a * sides;
    float along = depth * 14.0 + 1.0;
    // Lamps ride towards the viewer with the sound they were lit by.
    float row = (u.scroll - along * 1.9) / rows;
    vec2 cell = vec2(floor(side), floor(row));
    vec2 f = vec2(fract(side), fract(row));
    float at = abs(fract((cell.x + 0.5) / sides) * 2.0 - 1.0);
    float v = past(at * 0.94, (cell.y + 0.5) * rows);
    bool lit_yet = along * 1.9 < HISTORY - 12.0;
    v = lit_yet ? v : 0.0;
    vec2 edge = min(f, 1.0 - f);
    // Lamps get smaller than a pixel far away: their gaps blur out there.
    vec2 soft = vec2(fwidth(a) > 0.5 ? 0.02 : fwidth(a) * sides, 0.62 * 14.0 * 1.9 / rows / (r * r) * 2.0 / u.height);
    vec2 mask2 = ramp(vec2(0.07) - soft, vec2(0.07) + soft + 0.015, edge);
    float lamp = mix(mask2.x * mask2.y, 0.72, clamp(max(soft.x, soft.y) * 1.6, 0.0, 1.0));

    vec3 tint = rainbow(u.hue + 0.26 * at + 0.004 * cell.y);
    float glow = ramp(0.34, 1.0, v);
    glow *= glow * 1.5;
    float fog = exp(-depth * 0.17);
    // Each lamp is brightest in its middle.
    vec2 middle = 1.0 - abs(f * 2.0 - 1.0);
    float body = mix(0.30 + 0.70 * ramp(0.0, 1.0, middle.x * middle.y * 1.6), 0.55, clamp(soft.y, 0.0, 1.0));
    vec3 wall = tint * (0.012 + glow * body) * lamp;
    wall += glow * glow * 0.045 * body * lamp;
    // A ring of light runs along with each beat.
    float ring = exp(-abs(depth - 6.0 * u.beat - 0.4) * 1.2) * u.beat;
    wall += tint * ring * 0.35 * lamp;
    vec3 c = wall * fog;
    // The far end shines with the bass.
    c += rainbow(u.hue + 0.12) * exp(-r * r * 130.0) * (0.15 + 0.6 * u.bass * u.energy);
    pixel = vec4(c, 1.0);
}

//# paint_kaleidoscope
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

void main() {
    vec2 p = centred(uv, u.aspect);
    float r = length(p);
    float sector = 3.14159 / 6.0;
    float a = atan(p.y, p.x) + u.flow * 0.045;
    a = abs(mod(a + 100.0 * sector, 2.0 * sector) - sector);
    vec2 q = r * vec2(cos(a), sin(a));
    q *= 1.05 - 0.07 * u.beat;
    q = turn(u.flow * 0.03) * q + 0.35 * vec2(sin(u.flow * 0.051), cos(u.flow * 0.043));

    vec2 c = vec2(0.86 + 0.10 * sin(u.flow * 0.067), 0.62 + 0.09 * cos(u.flow * 0.081));
    vec3 sum = vec3(0.0);
    float near = 1e3, last_len = 0.0, smoothness = 0.0;
    vec2 z = q * 1.25;
    for (int i = 0; i < 7; i++) {
        float m = max(dot(z, z), 0.02);
        z = abs(z) / m - c;
        float len = length(z);
        float line = abs(z.x + 0.35 * z.y);
        float v = band((float(i) + 0.5) / 7.5);
        sum += mood(float(i) * 0.11 + 0.1 * len, u.hue) * exp(-line * 9.0) * (0.06 + 1.1 * v * v);
        smoothness += exp(-1.0 / max(abs(last_len - len), 1e-3));
        near = min(near, abs(len - 0.7));
        last_len = len;
    }
    vec3 body = mood(smoothness * 0.13 + 0.3, u.hue + 0.45) * smoothness * 0.030;
    vec3 col = body + sum * 0.62;
    col += rainbow(u.hue + 0.08) * exp(-near * 26.0) * (0.10 + 0.35 * u.beat);
    col *= ramp(2.4, 0.35, r);
    // A short memory softens the finest detail as it moves.
    vec3 old = seen(last, uv).rgb;
    pixel = vec4(mix(col, old, pow(0.62, u.k)), 1.0);
}

//# paint_aurora
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

vec3 aurora_sky(vec2 p) {
    vec3 c = mix(vec3(0.004, 0.014, 0.030), vec3(0.001, 0.002, 0.010), ramp(-0.2, 1.0, p.y));
    c += vec3(0.004, 0.020, 0.018) * exp(-max(p.y + 0.35, 0.0) * 3.0);
    // Stars.
    vec2 g = p * 34.0;
    float star = hash(floor(g));
    if (star > 0.955) {
        vec2 o = fract(g) - 0.5 - 0.3 * (vec2(hash(floor(g) + 3.0), hash(floor(g) + 5.0)) - 0.5);
        float twinkle = 0.55 + 0.45 * sin(u.time * (1.0 + 3.0 * hash(floor(g) + 9.0)) + star * 400.0);
        c += vec3(0.7, 0.85, 1.0) * exp(-dot(o, o) * 260.0) * twinkle * (star - 0.955) * 16.0;
    }
    for (int i = 0; i < 4; i++) {
        float layer = float(i);
        float x = p.x * (0.60 + 0.12 * layer) + layer * 3.7;
        float drift = u.flow * (0.045 + 0.012 * layer);
        float foot = -0.20 + 0.15 * layer + 0.34 * (noise(vec2(x * 1.15 + drift, layer * 9.0 + u.time * 0.05)) - 0.5)
            + 0.07 * sin(x * 3.1 + drift * 4.0);
        float h = p.y - foot;
        float at = abs(2.0 * fract(0.35 * noise(vec2(x * 0.8 - drift, 40.0 + layer)) + 0.22 * p.x + 0.13 * layer) - 1.0);
        float loud = band(0.04 + 0.80 * at);
        float rays = 0.35 + 0.65 * noise(vec2(x * 17.0 + 3.0 * sin(drift * 3.0) + h * 0.7, u.time * 0.32 + layer * 5.0));
        rays *= rays * (0.55 + 0.75 * noise(vec2(x * 52.0, u.time * 0.7 + layer)));
        float tall = 0.07 + 0.34 * loud * loud * loud + 0.035 * u.beat;
        float veil = ramp(-0.035, 0.012, h) * exp(-max(h, 0.0) / tall);
        vec3 low = vec3(0.06, 1.0, 0.42), high = vec3(0.62, 0.12, 0.95);
        vec3 tint = mix(low, high, ramp(0.1, 1.9, h / tall));
        tint = max(shift_hue(tint, 1.5 * sin(6.28318 * u.hue) * 0.55), 0.0);
        // The bright hem at the foot.
        float hem = exp(-abs(h - 0.012) * 55.0);
        c += tint * (veil * rays * (0.05 + 0.60 * loud * loud) + hem * rays * 0.09 * (0.2 + loud));
    }
    return c;
}

void main() {
    vec2 p = centred(uv, u.aspect);
    const float shore = -0.46;
    vec2 view = p;
    float water = 0.0;
    if (p.y < shore) {
        float away = 0.10 / max(shore - p.y, 0.004);
        float ripple = (noise(vec2(p.x * 9.0 * min(away, 3.0) + u.time * 0.3, away * 26.0 - u.time * 1.4)) - 0.5);
        view.y = 2.0 * shore - p.y + ripple * (0.10 + 0.10 * u.bass * u.energy) * ramp(0.0, 0.25, shore - p.y);
        view.x += ripple * 0.05;
        water = 1.0;
    }
    vec3 c = aurora_sky(view);
    // Hills against the sky, and upside down in the lake.
    float hill = shore + 0.035 + 0.17 * pow(noise(vec2(view.x * 1.3 + 7.0, 1.0)), 1.6) + 0.025 * noise(vec2(view.x * 9.0, 4.0));
    float land = ramp(hill + 3.0 / u.height, hill - 3.0 / u.height, view.y);
    c = mix(c, vec3(0.0010, 0.0025, 0.0045), land);
    c *= water > 0.0 ? 0.55 : 1.0;
    c += water * vec3(0.0, 0.004, 0.007);
    vec3 old = seen(last, uv).rgb;
    pixel = vec4(mix(c, old, pow(0.45, u.k)), 1.0);
}

//# paint_liquid
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

float liquid_height(vec2 p, out vec2 swirl) {
    float t = u.flow * 0.055;
    vec2 q = vec2(fbm(p + vec2(0.0, t), 3), fbm(p + vec2(5.2, 1.3 - t), 3));
    swirl = q;
    vec2 s = p + 2.3 * q + vec2(1.7 - t * 0.6, 9.2);
    return fbm(s, 4);
}

void main() {
    vec2 p = centred(uv, u.aspect);
    float r = length(p);
    // Rings from the middle, with the beat.
    float ripple = 0.020 * u.beat * sin(r * 13.0 - (1.0 - u.beat) * 9.0) * exp(-r * 1.1);
    vec2 q = p * 1.15 + p * ripple * 3.0;
    vec2 swirl, spare;
    float h = liquid_height(q, swirl);
    const float e = 0.012;
    float hx = liquid_height(q + vec2(e, 0), spare);
    float hy = liquid_height(q + vec2(0, e), spare);
    float bump = 0.62 + 0.30 * u.bass * u.energy;
    vec3 n = normalize(vec3((h - hx) / e * bump, (h - hy) / e * bump, 1.0));
    vec3 sun = normalize(vec3(0.5 * sin(u.time * 0.11), 0.75, 0.62));
    float lit = max(dot(n, sun), 0.0);
    vec3 halfway = normalize(sun + vec3(0, 0, 1));
    float shine = pow(max(dot(n, halfway), 0.0), 70.0);
    float edge = pow(1.0 - n.z, 1.6);
    vec3 deep = mood(swirl.x * 1.4, u.hue) * 0.30;
    vec3 bright = mood(swirl.y * 1.3 + 0.35, u.hue + 0.30);
    vec3 c = mix(deep * 0.35, bright, ramp(0.36, 0.68, h)) * (0.10 + 0.85 * lit * lit);
    // Veins of light where the folds are, one part of the spectrum in each.
    float vein = band(fract(swirl.x * 1.9) * 0.8);
    c += bright * exp(-abs(h - 0.5) * 42.0) * vein * vein * 1.5;
    c += vec3(1.0, 0.96, 0.9) * shine * (0.45 + 0.5 * u.treble * u.energy);
    c += rainbow(u.hue + 0.6) * edge * 0.10;
    c *= 1.15 - 0.32 * r;
    vec3 old = seen(last, uv).rgb;
    pixel = vec4(mix(max(c, 0.0), old, pow(0.35, u.k)), 1.0);
}

//# paint_galaxy
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

void main() {
    vec2 p = centred(uv, u.aspect);
    vec2 from = turn(-0.0045 * u.k) * p * (1.0 - 0.0035 * u.k);
    vec3 old = seen(last, uncentred(from, u.aspect)).rgb * pow(0.90, u.k);
    old = max(old - 0.0004, 0.0);
    // The core.
    vec2 tilt = turn(-0.42) * p * vec2(1.0, 1.75);
    float r = length(tilt);
    vec3 core = mix(vec3(1.0, 0.66, 0.44), rainbow(u.hue + 0.05), 0.25);
    vec3 c = core * (exp(-r * 9.0) * (0.030 + 0.040 * u.bass * u.energy) + exp(-r * 2.6) * 0.006) * u.k;
    // Dust far behind.
    c += mood(fbm(p * 1.4 + 3.0, 3), u.hue + 0.5) * pow(fbm(p * 1.9 + vec2(u.time * 0.01, 9.0), 4), 3.0) * 0.012 * u.k;
    pixel = vec4(old + c, 1.0);
}

//# paint_orbits
in vec2 uv;
out vec4 pixel;
uniform sampler2D last;

void main() {
    vec2 p = centred(uv, u.aspect);
    float r = length(p);
    vec2 from = turn(u.k * (0.0075 * sin(u.flow * 0.13) + 0.004 * r)) * p * (1.0 - 0.016 * u.k * (0.5 + 0.45 * u.bass));
    vec2 at = uncentred(from, u.aspect);
    vec3 old = seen(last, at).rgb;
    old = max(shift_hue(old, -0.020 * u.k), 0.0) * pow(0.885, u.k);
    pixel = vec4(max(old - 0.0007 * u.k, 0.0), 1.0);
}

//# star
out vec2 v_at;
out vec3 v_colour;

vec2 corner(int id) {
    return vec2((id & 1) == 1 ? 1.0 : -1.0, (id & 2) == 2 ? 1.0 : -1.0);
}

void main() {
    int id = gl_VertexID, n = gl_InstanceID;
    vec2 seed = vec2(float(n) * 0.731 + 1.0, float(n % 977) * 1.37 + 2.0);
    float a = hash(seed), b = hash(seed + 11.0), c = hash(seed + 23.0), d = hash(seed + 41.0);
    float far = 0.05 + 1.25 * pow(a, 0.75);
    float arm = floor(b * 3.0) / 3.0;
    float loose = (c - 0.5) * (d - 0.5) * 4.0;
    float v = band(clamp(far / 1.35, 0.0, 1.0) * 0.86);
    float angle = 6.28318 * arm + 3.1 * log(far + 0.16) + loose * 0.75 - u.flow * 0.085 / (0.22 + far);
    vec2 p = far * vec2(cos(angle), sin(angle));
    p *= 1.0 + 0.06 * v * (0.4 + d) + 0.03 * u.beat;
    p.y += (hash(seed + 71.0) - 0.5) * 0.10 * (0.3 + 1.4 * v);
    p = turn(0.42) * (p * vec2(1.0, 0.57));
    float big = d * d * d * d;
    float size = (0.0016 + 0.0052 * big) * (0.8 + 0.9 * v);
    size = max(size, 1.1 / u.height);
    v_at = corner(id);
    vec2 at = p * 1.02 + v_at * size;
    gl_Position = vec4(at.x / u.aspect, at.y, 0.0, 1.0);
    vec3 warm = vec3(1.0, 0.62, 0.40), cool = mood(b + 0.2, u.hue + 0.62);
    vec3 tint = mix(warm, cool, ramp(0.05, 0.75, far));
    v_colour = tint * (0.05 + 0.85 * v * v) * (0.35 + big * 2.6) * (0.10 + 0.90 * ramp(0.05, 0.55, far)) * u.k * 0.40;
}

//# dot_light
in vec2 v_at;
in vec3 v_colour;
out vec4 pixel;

void main() {
    float d = length(v_at);
    pixel = vec4(v_colour * ramp(1.0, 0.0, d), 1.0);
}

//# orbit
out vec2 v_at;
out vec3 v_colour;

vec2 orbit_at(int i, int late) {
    vec2 sum = vec2(0.0);
    float much = 0.0;
    for (int j = -6; j <= 6; j++) {
        float w = 1.0 - abs(float(j)) / 7.0;
        vec2 a = texelFetch(wave, ivec2(clamp(i + j, 0, WAVE - 1), 0), 0).rg, b = texelFetch(wave, ivec2(clamp(i + late + j, 0, WAVE - 1), 0), 0).rg;
        sum += w * vec2(a.x + 0.35 * b.y, b.y - 0.35 * a.x);
        much += w;
    }
    return sum / much;
}

void main() {
    int id = gl_VertexID, copy = gl_InstanceID;
    const int late = 36, points = WAVE - late - 4;
    int i = clamp(id / 2, 0, points - 1);
    float turned = 2.0944 * float(copy) + u.flow * 0.11;
    float grow = 1.30 * u.gain * (1.0 + 0.12 * u.beat);
    mat2 way = turn(turned);
    vec2 here = way * orbit_at(i, late) * grow;
    vec2 next = way * orbit_at(i + 1, late) * grow;
    here += 0.17 * vec2(cos(turned), sin(turned));
    next += 0.17 * vec2(cos(turned), sin(turned));
    vec2 along = next - here;
    float len = max(length(along), 1e-5);
    vec2 across = vec2(-along.y, along.x) / len;
    float half_width = max(0.0058, 1.6 / u.height);
    float side = (id & 1) == 1 ? 1.0 : -1.0;
    here += across * side * half_width;
    v_at = vec2(side, 0.0);
    gl_Position = vec4(here.x / u.aspect, here.y, 0.0, 1.0);
    float t = float(i) / float(points);
    float ends = ramp(0.0, 0.08, t) * ramp(1.0, 0.92, t);
    // As on a tube: where the beam moves fast it leaves less light.
    float light = clamp(0.030 / (len + 0.012), 0.12, 1.5);
    v_colour = mood(t * 0.7 + float(copy) * 0.33, u.hue + 0.12 * float(copy)) * light * ends * u.k * 0.62 * u.energy;
}

//# line_light
in vec2 v_at;
in vec3 v_colour;
out vec4 pixel;

void main() {
    float d = abs(v_at.x);
    pixel = vec4(v_colour * (1.0 - d * d), 1.0);
}

//# paint_landscape
in vec2 uv;
out vec4 pixel;

void main() {
    vec2 p = centred(uv, u.aspect);
    const float horizon = 0.05;
    float up = p.y - horizon;
    vec3 warm = rainbow(u.hue + 0.02), cold = rainbow(u.hue + 0.42);
    vec3 c = mix(warm * 0.20, cold * 0.012, ramp(0.0, 0.75, up));
    c += warm * 0.16 * exp(-abs(up) * 9.0) * (0.7 + 0.5 * u.bass * u.energy);
    vec2 g = p * 40.0;
    float star = hash(floor(g));
    if (star > 0.965 && up > 0.1) {
        vec2 o = fract(g) - 0.5;
        c += exp(-dot(o, o) * 200.0) * (star - 0.965) * 14.0 * ramp(0.1, 0.5, up);
    }
    // The sun, in slices towards its foot.
    vec2 s = p - vec2(0.0, horizon + 0.25);
    float size = 0.35 + 0.018 * u.beat;
    float disc = ramp(size + 2.0 / u.height, size - 2.0 / u.height, length(s));
    float t = clamp((s.y + size) / (2.0 * size), 0.0, 1.0);
    float cut = fract(t * 11.0 - u.time * 0.12);
    float gap = 0.62 * (1.0 - ramp(0.0, 0.62, t));
    disc *= ramp(gap - 0.05, gap + 0.05, cut);
    vec3 sun = mix(rainbow(u.hue + 0.95) * 1.1, rainbow(u.hue + 0.12) * 1.5 + 0.15, t);
    c = mix(c, sun * 0.85, disc * step(horizon - 0.02, p.y));
    c += warm * 0.13 * exp(-max(length(s) - size, 0.0) * 6.0);
    // What the ground leaves open at the horizon is haze.
    pixel = vec4(p.y < horizon ? warm * 0.10 : c, 1.0);
}

//# ground
out vec2 v_grid;
out float v_height;
out float v_far;

const int GROUND_COLUMNS = 96;
const int GROUND_ROWS = 72;

void main() {
    int id = gl_VertexID, strip = gl_InstanceID;
    const float step_rows = 3.0;
    float moved = fract(u.scroll / step_rows);
    float row = float(GROUND_ROWS) - float(strip) - float(id & 1) + moved;
    float x = float(id / 2) / float(GROUND_COLUMNS) * 2.0 - 1.0;
    float old = row * step_rows;
    float out_from_road = ramp(0.045, 0.30, abs(x));
    float v = past(clamp((abs(x) - 0.05) * 0.95, 0.0, 1.0), u.scroll - old);
    v = old < HISTORY - 8.0 ? v : 0.0;
    float z = 0.42 + row * 0.115;
    float h = out_from_road * (0.04 + 1.05 * v * v);
    // Flat right under the viewer, who would otherwise look inside a hill.
    h *= ramp(float(GROUND_ROWS), float(GROUND_ROWS) * 0.55, row) * ramp(1.0, 9.0, row);
    vec3 world = vec3(x * 5.6, h - 0.72, z);
    float px = world.x / z, py = world.y / z * 1.05 + 0.05;
    gl_Position = vec4(px / u.aspect * 1.05, py, 0.0, 1.0);
    // Perspective for what is drawn on it.
    gl_Position *= z;
    v_grid = vec2(float(id / 2), floor(u.scroll / step_rows) - (row - moved));
    v_height = h;
    v_far = row / float(GROUND_ROWS);
}

//# paint_ground
in vec2 v_grid;
in float v_height;
in float v_far;
out vec4 pixel;

void main() {
    vec2 width = max(fwidth(v_grid), 1e-4);
    vec2 d = abs(fract(v_grid - 0.5) - 0.5) / width;
    vec2 lines = clamp(1.35 - d, 0.0, 1.0) * clamp(1.4 - width * 1.6, 0.0, 1.0);
    float line = max(lines.x, lines.y);
    vec2 halo2 = exp(-abs(fract(v_grid - 0.5) - 0.5) * 9.0);
    float halo = max(halo2.x, halo2.y);
    float h = clamp(v_height, 0.0, 1.2);
    vec3 low = rainbow(u.hue + 0.50), high = rainbow(u.hue + 0.93);
    vec3 tint = mix(low, high, ramp(0.05, 0.75, h));
    vec3 c = tint * 0.012 + vec3(0.002, 0.001, 0.006);
    c += tint * halo * (0.035 + 0.22 * h);
    c += tint * line * (0.30 + 1.3 * h + 0.25 * u.beat);
    float fog = ramp(1.0, 0.35, v_far);
    vec3 haze = rainbow(u.hue + 0.02) * 0.10;
    pixel = vec4(mix(haze, c, fog), 1.0);
}

//# blend
in vec2 uv;
out vec4 pixel;
uniform float value;
uniform sampler2D before, after;

void main() {
    vec2 p = centred(uv, u.aspect);
    float n = fbm(p * 1.7 + u.beats, 3) / 0.875;
    float t = ramp(0.0, 0.45, value * 1.45 - n);
    pixel = mix(seen(before, uv), seen(after, uv), t);
}

//# bright
in vec2 uv;
out vec4 pixel;
uniform sampler2D picture;

void main() {
    vec2 px = 1.0 / vec2(textureSize(picture, 0));
    vec3 c = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        vec3 s = seen(picture, uv + px * vec2((i & 1) == 1 ? 1.0 : -1.0, (i & 2) == 2 ? 1.0 : -1.0)).rgb;
        // One very bright pixel must not flicker as a big spot.
        c += s / (1.0 + 0.35 * max(s.r, max(s.g, s.b)));
    }
    c *= 0.25;
    float top = max(c.r, max(c.g, c.b));
    pixel = vec4(c * ramp(0.10, 0.75, top), 1.0);
}

//# blur
in vec2 uv;
out vec4 pixel;
uniform vec2 way;
uniform sampler2D picture;

void main() {
    vec2 px = way / vec2(textureSize(picture, 0));
    vec3 c = seen(picture, uv).rgb * 0.1964;
    const vec3 at = vec3(1.4117, 3.2941, 5.1764);
    const vec3 much = vec3(0.2969, 0.0945, 0.0104);
    for (int i = 0; i < 3; i++) {
        c += (seen(picture, uv + px * at[i]).rgb + seen(picture, uv - px * at[i]).rgb) * much[i];
    }
    pixel = vec4(c, 1.0);
}

//# finish
in vec2 uv;
out vec4 pixel;
uniform float value;
uniform sampler2D picture, glow;

void main() {
    vec3 c = seen(picture, uv).rgb + seen(glow, uv).rgb * 0.75;
    vec2 v = uv - 0.5;
    c *= (1.0 - 0.55 * dot(v, v)) * value;
    // Bright light goes to white instead of being cut off (Narkowicz' ACES curve).
    c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
    c = pow(c, vec3(1.0 / 2.2));
    // Against bands in the dark parts.
    c += (hash(gl_FragCoord.xy + fract(u.time) * 61.0) - 0.5) / 255.0;
    pixel = vec4(c, 1.0);
}
