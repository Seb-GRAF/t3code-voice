// The orb as a drop of liquid glass.

#include "Orb.h"

// Light, from the deepest to the brightest.
struct Hues { float3 deep, low, mid, high; };

static Hues hues(float user, float assistant, constant OrbUniforms& u) {
    Hues pearl = {float3(.050, .055, .095), float3(.40, .42, .80), float3(.98, .70, .64), float3(.90, .97, 1.0)};
    Hues amber = {float3(.140, .012, .020), float3(.86, .035, .110), float3(1.0, .235, .030), float3(1.0, .60, .13)};
    Hues sea = {float3(.003, .030, .100), float3(.050, .110, .80), float3(.006, .52, .66), float3(.12, 1.0, .70)};
    Hues h = {mix(mix(pearl.deep, amber.deep, user), sea.deep, assistant), mix(mix(pearl.low, amber.low, user), sea.low, assistant),
              mix(mix(pearl.mid, amber.mid, user), sea.mid, assistant), mix(mix(pearl.high, amber.high, user), sea.high, assistant)};
    return h;
}

static float3 blend(Hues h, float t) {
    t = saturate(t) * 3;
    return mix(mix(mix(h.deep, h.low, smoothstep(0.0, 1.0, t)), h.mid, smoothstep(1.0, 2.0, t)), h.high, smoothstep(2.0, 3.0, t));
}

// MARK: The surface

// How far the skin of the ball is from its centre. A voice shakes it like a drop: longer one way,
// then the other, and three-cornered for a moment.
static float skin(float3 way, float2 voice, constant OrbUniforms& u) {
    float t = u.flow * .8 + u.time * .35;
    float a = dot(way, normalize(float3(sin(t), cos(t * .83), .5 * sin(t * .6 + 1))));
    float b = dot(way, normalize(float3(cos(t * 1.3 + 2), sin(t * 1.1), .4 * cos(t * .9))));
    float longer = 1.5 * a * a - .5, corners = (5 * b * b - 3) * b * .5;
    float pulled = max(0.0, dot(way.xy, u.tug));
    return 1 + u.swell * .8 + u.motion * (.010 * sin(u.time * 1.5) + .012 * longer + pulled * pulled
        + voice.y * (.045 + .085 * longer + .030 * corners) + voice.x * (.010 + .075 * longer + .034 * corners));
}

static float join(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * .25;
}

struct Drops {
    float away;
    /// How much this place is in a small drop, and its colour, from 0 for T3 to 1 for the user.
    float small, waits;
};

static Drops drops(float3 q, constant Knot* beads, int count, float2 voice, constant OrbUniforms& u) {
    float3 way = q - float3(u.pull, 0);
    float r = length(way);
    Drops out = {r - skin(way / max(r, 1e-3), voice, u), 0, 0};
    for (int i = 0; i < count; i++) {
        float bead = length(q - float3(beads[i].place, 0)) - beads[i].size * 1.12, k = .16 + .30 * (1 - beads[i].grown);
        float share = saturate(.5 + (out.away - bead) / (2 * k));
        out.waits = mix(out.waits, beads[i].waits, share);
        out.small = mix(out.small, 1.0, share);
        out.away = join(out.away, bead, k);
    }
    return out;
}

// MARK: The light

// The lamps of a photographer: a wide soft one above, a strip on the other side, and the floor.
static float3 room(float3 way, constant OrbUniforms& u) {
    float3 key = lightFrom(u);
    float2 q = float2(dot(way, normalize(float3(key.y, -key.x, 0))), dot(way, normalize(cross(key, normalize(float3(key.y, -key.x, 0))))));
    float ahead = smoothstep(.0, .3, dot(way, key));
    float window = ahead * smoothstep(.62, .38, abs(q.x)) * smoothstep(.30, .16, abs(q.y)) * (.55 + .45 * smoothstep(-.3, .3, q.y));
    float strip = smoothstep(.86, .99, dot(way, normalize(float3(-key.x * 1.2, -key.y * 1.2, .25))));
    float floor = smoothstep(.0, -.95, way.y) * .20, sky = smoothstep(-.1, 1.0, way.y) * .10;
    return float3(1.0, .985, .97) * (window * 1.6 + strip * .8) + float3(.75, .82, 1.0) * (floor + sky);
}

// A veil of light on a sphere inside the glass: a soft edge, and light that falls from it.
static float veil(float3 q, float3 axis, float3 start, float n, float move, constant OrbUniforms& u) {
    float along = dot(q, start), side = dot(q, cross(axis, start));
    float across = dot(q, axis) + (.12 + .16 * move) * sin(along * 2.2 + u.flow * .5 + n * 2.1) + (.02 + .09 * move) * sin(side * 3.7 - u.flow * .7 + n);
    float falls = exp(-max(across, 0.0) * 3.4) * smoothstep(-.09, .06, across), edge = exp(-across * across * 130);
    // It is lost in the depth at both ends.
    float seen = .5 + .5 * sin(atan2(side, along) + u.spin * .9 + n * 1.9);
    return (falls * .70 + edge * .50) * seen * seen;
}

static float3 veils(float3 P, float3 T, constant Skein* skeins, Hues h, float move, constant OrbUniforms& u) {
    float3 light = 0;
    for (int i = 0; i < 3; i++) {
        float n = i, inner = .88 - .13 * n, b = dot(P, T), c = dot(P, P) - inner * inner, disc = b * b - c;
        // They thin out at the edge of their sphere.
        float soft = smoothstep(0.0, .10, disc);
        if (soft <= 0) continue;
        for (int k = 0; k < 2; k++) {
            float3 q = u.turned * ((P + T * (k == 0 ? -b - sqrt(disc) : -b + sqrt(disc))) / inner);
            float glow = veil(q, skeins[i * 4].axis.xyz, skeins[i * 4].start.xyz, n, move, u) * soft;
            light += blend(h, .30 + .16 * n + .30 * sin(dot(q, skeins[i * 4].start.xyz) * 1.5 + n + u.time * .2) + .35 * glow) * glow * (k == 0 ? 1.25 : .6);
        }
    }
    return light;
}

// Large fields of light that fold into each other.
static float3 fields(float3 q, Hues h, float coil, float level, constant OrbUniforms& u) {
    float t = u.flow * .22 + u.time * .10, turn = (coil * 2.6 + .7) * length(q.xy);
    q.xy = float2(q.x * cos(turn) - q.y * sin(turn), q.x * sin(turn) + q.y * cos(turn));
    for (int i = 0; i < 3; i++) {
        float f = 1 + i * .8;
        q += (.52 / f) * sin(q.yzx * f * 1.7 + float3(t, t * 1.3 + 2, -t * .9 + 4) + i * 1.7);
    }
    float fold = sin(q.x * 2.1 + q.y * 1.3 + t), other = sin(q.y * 2.6 - q.z * 1.5 - t * 1.4);
    // A crest catches the light, and what is behind it is deep.
    float crest = pow(.5 + .5 * fold, 2.2), back = pow(.5 + .5 * other, 1.6);
    return blend(h, .12 + .62 * back + .30 * crest) * (.03 + .34 * back * back + .80 * crest * (.12 + .88 * back));
}

// One drop of light that floats in the middle.
static float3 heart(float3 P, float3 T, Hues h, float2 voice, constant OrbUniforms& u) {
    float t = u.time * .5 + u.flow * .4;
    float3 centre = float3(.07 * sin(t * .7) - u.pull.x * .5, .06 * sin(t * .9 + 1) - u.pull.y * .5, 0);
    float3 to = centre - P;
    float3 way = to - T * dot(to, T);
    float near = length(way), size = .50 + .10 * voices(.3, u).y + .05 * voices(.5, u).x + .04 * sin(u.time * 1.5) * u.motion;
    float3 side = way / max(near, 1e-3);
    float a = dot(side, normalize(float3(sin(t), cos(t * .8), .3)));
    size *= 1 + (.05 + .12 * max(voice.x, voice.y) + .10 * u.acting) * (1.5 * a * a - .5);
    float x = near / size, body = smoothstep(1.06, .86, x), dome = sqrt(saturate(1 - x * x));
    // Its own light is on one side, and folds over it.
    float3 n = normalize(-side * min(x, 1.0) + float3(0, 0, dome));
    float turn = dot(n, normalize(float3(sin(t * .6), .8, .5 + .4 * cos(t * .5)))), wave = .5 + .5 * sin(turn * 3.2 + n.x * 1.7 + t);
    float3 light = blend(h, .30 + .42 * wave + .30 * turn) * (.30 + .85 * wave * (.5 + .5 * turn) + .35 * dome);
    float round = exp(-max(x - .9, 0.0) * 3.2);
    return light * body + mix(h.low, h.mid, .5) * round * round * (1 - body) * .30;
}

fragment float4 orbGlass(Corner in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant Skein* skeins [[buffer(1)]],
                         constant Knot* beads [[buffer(2)]], constant int& count [[buffer(3)]], constant int& study [[buffer(4)]]) {
    float2 p = in.point;
    float pixel = margin * 2 / u.size.y, r = length(p - u.pull);
    float2 voice = voices(min(r, 1.0), u), outer = voices(1, u);
    float level = max(outer.x, outer.y);
    Drops flat = drops(float3(p, 0), beads, count, outer, u);
    float inside = smoothstep(pixel, -pixel, flat.away);
    float grain = (hash(dot(in.position.xy, float2(.129, .782))) - .5) / 255;

    float user = mix(u.user, flat.waits, flat.small), assistant = mix(u.assistant, 1 - flat.waits, flat.small);
    Hues h = hues(user, assistant, u);

    // Around it: its light, and by day the shadow it stands on, with the light that comes through.
    float off = max(0.0, flat.away);
    float power = .05 + .10 * max(u.user, u.assistant) + .50 * level + .12 * u.acting + .30 * u.flash;
    float fade = smoothstep(margin, margin * .55, r);
    float halo = (.7 * exp(-off * 7) + .3 * exp(-off * 2.2)) * power * fade * mix(.5, .8, u.dark);
    float3 around = toScreen(hues(u.user, u.assistant, u).mid) * halo;
    for (int i = 0; i < count; i++) {
        float glow = .16 * exp(-max(0.0, length(p - beads[i].place) - beads[i].size) * 11) * beads[i].grown * fade * mix(.5, 1.0, u.dark);
        around += toScreen(hues(beads[i].waits, 1 - beads[i].waits, u).mid) * glow;
        halo += glow;
    }
    float2 below = (p - float2(u.pull.x * .7, -1.10)) * float2(1.0, 4.2);
    float ground = (1 - u.dark) * .26 * exp(-dot(below, below) * 1.7);
    float caustic = (1 - u.dark) * exp(-dot(below, below) * 9.0) * .55;
    float haloAlpha = halo * mix(.9, .35, u.dark);
    float4 out = float4(around, haloAlpha);
    out = out + float4(float3(.10, .11, .16) * ground, ground) * (1 - out.a);
    out = float4(mix(out.rgb, toScreen(mix(h.high, float3(1), .5)) * max(out.a, caustic), caustic), max(out.a, caustic));
    if (inside <= 0) return out + float4(float3(grain), 0) * step(.002, out.a);

    // The front of the glass: by halves, then along the slope.
    float low = 0, high = 1.5;
    for (int i = 0; i < 6; i++) {
        float middle = (low + high) / 2;
        if (drops(float3(p, middle), beads, count, outer, u).away < 0) low = middle; else high = middle;
    }
    float z = (low + high) / 2;
    const float e = .006;
    for (int i = 0; i < 2; i++) {
        float d = drops(float3(p, z), beads, count, outer, u).away, slope = (drops(float3(p, z + e), beads, count, outer, u).away - d) / e;
        z = clamp(z - d / max(slope, .15), low - .03, high + .03);
    }
    float3 P = float3(p, z);
    float here = drops(P, beads, count, outer, u).away;
    float3 N = normalize(float3(drops(P + float3(e, 0, 0), beads, count, outer, u).away - here,
                                drops(P + float3(0, e, 0), beads, count, outer, u).away - here,
                                drops(P + float3(0, 0, e), beads, count, outer, u).away - here));
    N.z = max(N.z, 0.0);
    float facing = saturate(N.z), fresnel = .03 + .97 * pow(1 - facing, 5.0);

    // Inside a small drop, places are from its own centre.
    float3 inBall = P - float3(u.pull, 0);
    if (flat.small > .5) {
        float best = 9;
        for (int i = 0; i < count; i++) {
            float3 way = P - float3(beads[i].place, 0);
            float d = length(way) - beads[i].size * 1.12;
            if (d < best) { best = d; inBall = way / max(beads[i].size * 1.12, .01); }
        }
    }
    float3 behind = 0, bend = float3(1.31, 1.34, 1.375);
    float move = .12 + .88 * level + .5 * u.acting, loud = max(voice.x, voice.y);
    for (int c = 0; c < 3; c++) {
        float3 T = refract(float3(0, 0, -1), N, 1 / bend[c]);
        if (flat.small > .5) behind[c] = fields(inBall * .8 + T * .5, h, 0, 0, u)[c] * 1.2 + h.mid[c] * .25;
        else if (study == 0) behind[c] = veils(inBall, T, skeins, h, move, u)[c];
        else if (study == 1) behind[c] = fields(u.turned * (inBall * .9 + T * .5), h, u.acting, loud, u)[c] + .5 * fields(u.turned * (inBall * .8 + T * 1.3), h, u.acting, loud, u)[c];
        else behind[c] = heart(inBall, T, h, voice, u)[c];
    }
    if (flat.small < .5) {
        behind *= (study == 1 ? .8 : 1.0) + 1.3 * loud + .5 * u.flash;
        // What the glass gathers at its foot, and along its edge.
        behind += h.low * (.16 + .5 * loud) * pow(saturate(.45 - inBall.y * .6), 3.0) + h.mid * (.05 + .5 * loud) * pow(1 - facing, 3.0);
    }

    float3 shine = room(reflect(float3(0, 0, -1), N), u);
    // The thin line of light that runs along the edge, brightest towards the lamp and across from it.
    float2 key = normalize(lightFrom(u).xy);
    float lean = dot(normalize(N.xy + 1e-4), key), thin = exp(-pow((flat.away + .016) / .011, 2.0));
    float rim = thin * (.18 + .95 * pow(saturate(lean), 2.5) + .55 * pow(saturate(-lean), 3.0));

    float4 glass;
    if (u.dark > .5) {
        float3 light = behind * (1 - fresnel) + shine * (fresnel * .8 + .075) + rim * mix(float3(1), h.high, .35) * .9;
        float3 body = mix(float3(.006, .007, .010), h.deep * .22, .6) * (.4 + .6 * pow(1 - facing, 1.5));
        glass = float4(toScreen(body + light), 1);
    } else {
        // By day it is clear: its light is a colour in the glass, not a lamp in the dark.
        float strength = max3(behind.r, behind.g, behind.b), much = 1 - exp(-strength * 1.9);
        float3 tint = behind / max(strength, 1e-3), paper = float3(.94, .95, .955);
        float3 clear = paper * mix(float3(1), mix(float3(1), h.mid, .35), .5 * (1 - facing)) * (1 - .30 * pow(1 - facing, 2.5));
        float3 color = mix(clear, pow(mix(tint, float3(1), .10), float3(1 / 1.9)), much * .92);
        color = mix(color, float3(1), saturate((shine.r - .05) * (.16 + fresnel * .8)));
        color = mix(color, float3(1), saturate(rim * .95));
        color *= 1 - .22 * exp(-pow((flat.away + .002) / .008, 2.0));
        glass = float4(color, 1);
    }
    glass.rgb += grain;
    return glass * inside + out * (1 - inside);
}
