// The orb as a drop of clear glass, with three veils of light in its depth: they follow the skeins
// of the silk ball. When someone speaks, a body of their colour fills the glass behind the veils.
// During a call one veil keeps the user's colour, as the belt of the silk ball does.
//
// The threads of T3 are smaller drops of the same glass, that part from the ball and melt into it.
// All the drops are one surface, so one square is enough for everything.

#include "Orb.h"

// `OrbDrop` in OrbMotion.swift. The first one is the ball.
struct Drop {
    float2 place;
    float size, melt, waits, unused;
};

// The colours of a light, from the deepest to the brightest.
struct Hues { float3 deep, low, mid, high; };

static Hues hues(float user, float assistant, constant OrbUniforms& u) {
    // By day the pearl needs more colour to be seen.
    Hues pearl = {float3(.030, .034, .070), mix(float3(.26, .30, .92), float3(.36, .40, .92), u.dark),
                  mix(float3(1.0, .52, .50), float3(1.0, .70, .66), u.dark), mix(float3(.40, .84, 1.0), float3(.88, .97, 1.0), u.dark)};
    Hues amber = {float3(.140, .012, .016), float3(.86, .035, .110), float3(1.0, .235, .030), float3(1.0, .60, .13)};
    Hues sea = {float3(.003, .030, .100), float3(.050, .110, .80), float3(.006, .52, .66), float3(.12, 1.0, .70)};
    return {mix(mix(pearl.deep, amber.deep, user), sea.deep, assistant), mix(mix(pearl.low, amber.low, user), sea.low, assistant),
            mix(mix(pearl.mid, amber.mid, user), sea.mid, assistant), mix(mix(pearl.high, amber.high, user), sea.high, assistant)};
}

static float3 blend(Hues h, float t) {
    t = saturate(t) * 3;
    return mix(mix(mix(h.deep, h.low, smoothstep(0.0, 1.0, t)), h.mid, smoothstep(1.0, 2.0, t)), h.high, smoothstep(2.0, 3.0, t));
}

// MARK: The surface

struct GlassPoint {
    float4 position [[position]];
    float2 point;
    // The axes on which a voice stretches the ball, the same for each pixel.
    float3 longer [[flat]], corners [[flat]];
};

vertex GlassPoint orbGlassCorner(uint index [[vertex_id]], constant float& reach [[buffer(0)]], constant OrbUniforms& u [[buffer(1)]]) {
    float2 corner = float2(index & 1, index >> 1) * 2 - 1;
    float t = u.flow * .8 + u.time * .35;
    return {float4(corner * reach / margin, 0, 1), corner * reach,
            normalize(float3(sin(t), cos(t * .83), .5 * sin(t * .6 + 1))),
            normalize(float3(cos(t * 1.3 + 2), sin(t * 1.1), .4 * cos(t * .9)))};
}

// What a pixel needs of the drops: only those that are near it.
struct Near {
    Drop drops[8];
    int count;
    float3 longer, corners;
    float2 voice;
};

// How far the skin of the ball is from its centre. A voice shakes it like a drop: longer one way,
// then the other, and three-cornered for a moment.
static float skin(float3 way, thread const Near& near, constant OrbUniforms& u) {
    float a = dot(way, near.longer), b = dot(way, near.corners);
    float longer = 1.5 * a * a - .5, corners = (5 * b * b - 3) * b * .5, pulled = max(0.0, dot(way.xy, u.tug));
    float2 voice = near.voice;
    // Without a call it sinks a little, when nothing holds it together any more.
    float sinks = u.slack * (.035 - .085 * way.y * way.y);
    return 1 + u.swell * .8 + sinks + u.motion * (.010 * sin(u.time * 1.5) + .012 * longer + pulled * pulled
        + voice.y * (.040 + .080 * longer + .026 * corners) + voice.x * (.008 + .070 * longer + .030 * corners));
}

static float surface(float3 q, thread const Near& near, constant OrbUniforms& u) {
    float3 way = q - float3(near.drops[0].place, 0);
    float r = length(way);
    float away = r - skin(way / max(r, 1e-3), near, u) * near.drops[0].size;
    // It gives under the finger.
    float2 off = q.xy - u.touch;
    away += .13 * u.press * exp(-dot(off, off) * 7) * saturate(q.z * 2);
    for (int i = 1; i < near.count; i++) {
        float other = length(q - float3(near.drops[i].place, 0)) - near.drops[i].size, k = near.drops[i].melt;
        float h = max(k - abs(away - other), 0.0) / k;
        away = min(away, other) - h * h * k * .25;
    }
    return away;
}

// MARK: The light

// The lamps of a photographer: a wide soft one above, a strip on the other side, the sky and the floor.
static float3 room(float3 way, float3 key) {
    float3 along = normalize(float3(key.y, -key.x, 0));
    float2 q = float2(dot(way, along), dot(way, normalize(cross(key, along))));
    float window = smoothstep(.0, .3, dot(way, key)) * smoothstep(.62, .38, abs(q.x)) * smoothstep(.30, .16, abs(q.y)) * (.55 + .45 * smoothstep(-.3, .3, q.y));
    float strip = smoothstep(.86, .99, dot(way, normalize(float3(-key.x * 1.2, -key.y * 1.2, .25))));
    float floor = smoothstep(.0, -.95, way.y) * .20, sky = smoothstep(-.1, 1.0, way.y) * .10;
    return float3(1.0, .985, .97) * (window * 1.6 + strip * .8) + float3(.75, .82, 1.0) * (floor + sky);
}

// Light that falls from a soft edge, on a sphere inside the glass.
static float veil(float3 q, Skein skein, float n, float move, constant OrbUniforms& u) {
    float3 axis = skein.axis.xyz, start = skein.start.xyz;
    float along = dot(q, start), side = dot(q, cross(axis, start));
    float across = dot(q, axis) + (.12 + .16 * move) * sin(along * 2.2 + u.flow * .5 + n * 2.1) + (.02 + .09 * move) * sin(side * 3.7 - u.flow * .7 + n);
    float falls = exp(-max(across, 0.0) * 3.4) * smoothstep(-.09, .06, across), edge = exp(-across * across * 130);
    // It is lost in the depth at both ends. While the assistant works, light runs round it.
    float turn = atan2(side, along) + u.spin * .9 + n * 1.9, seen = .5 + .5 * sin(turn);
    float runs = pow(.5 + .5 * sin(turn * 1.0 - u.time * 5), 6.0) * u.acting;
    return (falls * .70 + edge * .50) * seen * seen + (falls * .5 + edge * 1.6) * runs;
}

// The three veils on the way of the light, those in front and those behind.
static float3 veils(float3 from, float3 way, constant Skein* skeins, Hues h, Hues belt, float move, constant OrbUniforms& u) {
    float3 light = 0;
    for (int i = 0; i < 3; i++) {
        float n = i, inner = .88 - .13 * n, b = dot(from, way), c = dot(from, from) - inner * inner, cut = b * b - c;
        // They thin out at the edge of their sphere.
        float soft = smoothstep(0.0, .10, cut);
        if (soft <= 0) continue;
        // A voice reaches the inner veils first, or last.
        float2 voice = voices(inner, u);
        float loud = 1 + 1.4 * max(voice.x, voice.y);
        for (int k = 0; k < 2; k++) {
            float3 q = u.turned * ((from + way * (k == 0 ? -b - sqrt(cut) : -b + sqrt(cut))) / inner);
            float glow = veil(q, skeins[i * 4], n, move, u) * soft;
            float tone = .30 + .16 * n + .30 * sin(dot(q, skeins[i * 4].start.xyz) * 1.5 + n + u.time * .2) + .35 * glow;
            light += blend(i == 0 ? belt : h, tone) * glow * loud * (k == 0 ? 1.25 : .6);
        }
    }
    return light;
}

// A large field of light that folds into itself.
static float3 depth(float3 q, Hues h, constant OrbUniforms& u) {
    float t = u.flow * .22 + u.time * .10, turn = (u.acting * 2.6 + .7) * length(q.xy);
    q.xy = float2(q.x * cos(turn) - q.y * sin(turn), q.x * sin(turn) + q.y * cos(turn));
    for (int i = 0; i < 3; i++) {
        float f = 1 + i * .8;
        q += (.52 / f) * sin(q.yzx * f * 1.7 + float3(t, t * 1.3 + 2, -t * .9 + 4) + i * 1.7);
    }
    float crest = pow(.5 + .5 * sin(q.x * 2.1 + q.y * 1.3 + t), 2.2), back = pow(.5 + .5 * sin(q.y * 2.6 - q.z * 1.5 - t * 1.4), 1.6);
    return blend(h, .16 + .62 * back + .30 * crest) * (.10 + .45 * back + .60 * crest);
}

// MARK: The drawing

fragment float4 orbGlass(GlassPoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant Skein* skeins [[buffer(1)]],
                         constant Drop* drops [[buffer(2)]], constant int& count [[buffer(3)]]) {
    float2 p = in.point;
    float pixel = margin * 2 / u.size.y;
    float grain = (hash(dot(in.position.xy, float2(.129, .782))) - .5) / 255;
    Near near;
    near.drops[0] = drops[0];
    near.count = 1;
    near.longer = in.longer;
    near.corners = in.corners;
    near.voice = voices(1, u);
    float level = max(near.voice.x, near.voice.y), r = length(p - drops[0].place);
    float fade = smoothstep(margin, margin * .55, r), alive = 1 - .85 * u.slack;

    // The light around the drops.
    Hues own = hues(u.user, u.assistant, u);
    float power = (.04 + .10 * max(u.user, u.assistant) + .50 * level + .12 * u.acting + .22 * u.unwind + .30 * u.flash) * alive;
    float off = max(0.0, r - drops[0].size - .1 * level), halo = (.7 * exp(-off * 7) + .3 * exp(-off * 2.2)) * power * fade * mix(.45, .8, u.dark);
    float3 around = toScreen(own.mid) * halo;
    int best = 0;
    float closest = r - drops[0].size;
    for (int i = 1; i < count; i++) {
        Drop drop = drops[i];
        float away = length(p - drop.place) - drop.size;
        if (drop.waits >= 0) {
            float glow = .16 * exp(-max(0.0, away) * 11) * saturate(drop.size * 9) * fade * mix(.45, 1.0, u.dark);
            around += toScreen(hues(drop.waits, 1 - drop.waits, u).mid) * glow;
            halo += glow;
        }
        if (away < drop.melt + .05 && near.count < 8) near.drops[near.count++] = drop;
        if (away < closest) { closest = away; best = i; }
    }
    float4 out = float4(around, halo * mix(.9, .35, u.dark));
    // The ball gathers the light in the middle of its shadow.
    float2 below = (p - float2(drops[0].place.x * .7, -1.10)) * float2(1.0, 4.2);
    float shadow = stands(u) * .24 * exp(-dot(below, below) * 1.7) * (1 - .8 * exp(-dot(below, below) * 7)) * (1 - .6 * u.unwind);
    float3 shade = mix(float3(.09, .10, .16), toScreen(own.mid) * .8, .7 * max(u.user, u.assistant));
    out += float4(shade * shadow, shadow) * (1 - out.a);

    float edge = surface(float3(p, 0), near, u), inside = smoothstep(pixel, -pixel, edge);
    if (inside <= 0) return out + float4(float3(grain), 0) * step(.002, out.a);

    // The front of the glass: by halves, then along the slope.
    float low = 0, high = drops[best].size * 1.3;
    if (surface(float3(p, high), near, u) < 0) high = 1.5;
    for (int i = 0; i < (best == 0 ? 6 : 9); i++) {
        float middle = (low + high) / 2;
        if (surface(float3(p, middle), near, u) < 0) low = middle; else high = middle;
    }
    float z = (low + high) / 2;
    float e = min(.006, drops[best].size * .05);
    float here = surface(float3(p, z), near, u);
    z = clamp(z - here / max((surface(float3(p, z + e), near, u) - here) / e, .15), low - high * .02, high * 1.02);
    float3 P = float3(p, z);
    here = surface(P, near, u);
    float3 N = normalize(float3(surface(P + float3(e, 0, 0), near, u) - here, surface(P + float3(0, e, 0), near, u) - here,
                                max(surface(P + float3(0, 0, e), near, u) - here, 0.0)));
    // The wave of an event runs over the skin.
    N = normalize(N + float3((p - drops[0].place) / max(r, .05) * (shock(r + .09, u) - shock(r - .09, u)) * .55, 0));
    float facing = saturate(N.z), fresnel = .03 + .97 * pow(1 - facing, 5.0);

    // Two drops that melt share their light.
    Drop drop = drops[best];
    float share = drop.waits < 0 ? 0 : saturate(.5 + (r - drops[0].size - closest) / .16);
    float user = mix(u.user, drop.waits, share), assistant = mix(u.assistant, 1 - drop.waits, share);
    Hues h = hues(user, assistant, u);
    // Fallen into drops, the ball still has only one light.
    float3 from = drop.waits < 0 ? P - float3(drops[0].place, 0) : (P - float3(drop.place, 0)) / max(drop.size, .02);
    float2 voice = voices(min(r, 1.0), u);
    float loud = max(voice.x, voice.y), move = (.12 + .88 * level + .5 * u.acting) * alive;

    // Its light, bent by the glass: at the edge, each colour goes its own way.
    float3 behind;
    float3 way = refract(float3(0, 0, -1), N, 1 / 1.34);
    if (share > .5) {
        behind = depth(from * .8 + way * .5, h, u) * .8 + mix(h.mid, h.high, .5) * .60;
    } else {
        // The user's veil is in every call, and wide while their microphone is open.
        Hues belt = hues(max(u.live, u.user), 0, u);
        behind = veils(from, way, skeins, h, belt, move, u);
        if (facing < .8) {
            behind.r = veils(from, refract(float3(0, 0, -1), N, 1 / 1.31), skeins, h, belt, move, u).r;
            behind.b = veils(from, refract(float3(0, 0, -1), N, 1 / 1.375), skeins, h, belt, move, u).b;
        }
        // The pearl turns through its colours, so slowly that one only notices later.
        float speaks = max(user, assistant);
        float3 film = .5 + .5 * cos(6.2832 * (facing * .9 + from.y * .30 + from.x * .15 + u.time * .035 + float3(0, .33, .67)));
        behind *= mix(mix(float3(.80), float3(1.22), film), float3(1), speaks);
        behind += film * h.high * .10 * pow(1 - facing, 2.0) * (1 - speaks);
        // The body of colour, that a voice fills.
        float body = .10 + .16 * speaks + .95 * loud + .30 * u.acting + .35 * u.flash;
        behind += depth(u.turned * (from * .8 + way * 1.1), h, u) * body * (.45 + .55 * facing);
        behind += h.low * (.10 + .4 * loud) * pow(saturate(.45 - from.y * .6), 3.0) + h.mid * (.05 + .5 * loud) * pow(1 - facing, 3.0);
        // A light in the heart while the drops gather, in the colours of the pearl.
        behind *= 1 + .7 * u.unwind;
        behind += h.low * film * u.unwind * .42 * exp(-dot(from.xy, from.xy) * 2.6);
        behind *= 1 + .5 * u.flash;
    }
    behind = mix(behind, float3(dot(behind, float3(.3, .5, .2))) * mix(.75, .32, u.dark), u.slack * .92 * (1 - share));

    float3 key = lightFrom(u), shine = room(reflect(float3(0, 0, -1), N), key) * (1 - .55 * u.slack);
    // Where the glass bends the most, it is bright towards the lamp and across from it.
    float lean = dot(normalize(N.xy + 1e-4), normalize(key.xy)), lit = pow(saturate(lean), 2.0) + .6 * pow(saturate(-lean), 3.0);
    // Each colour has its own rim.
    float3 rim = exp(-pow((edge + float3(.013, .017, .021)) / .011, 2.0)) * (.14 + .95 * lit) * (1 - .5 * u.slack);

    float4 glass;
    if (u.dark > .5) {
        float3 body = h.deep * .16 * (.3 + .7 * pow(1 - facing, 1.5)) + .004;
        glass = float4(toScreen(body + behind * (1 - fresnel) + shine * (fresnel * .8 + .075) + rim * mix(float3(1), h.high, .35)), 1);
    } else {
        // By day it is clear: its light is a colour in the glass, not a lamp in the dark.
        float strength = max3(behind.r, behind.g, behind.b), much = 1 - exp(-strength * 2.3);
        float3 tint = pow(mix(behind / max(strength, 1e-3), float3(1), .06), float3(1 / 1.75)) * (1 - .30 * u.slack);
        // It bends the ground near its edge: dark on the side away from the lamp.
        float bends = exp((edge + .01) * 13) * (.10 + .26 * smoothstep(.5, -.9, lean)) * smoothstep(0.0, -.02, edge);
        float3 color = mix(float3(.945, .950, .955) * (1 - bends * float3(1.0, .92, .80)), tint, much * .94);
        color = mix(color, float3(1), saturate((shine - .05) * (.18 + fresnel * .75)));
        glass = float4(mix(color, float3(1), saturate(rim * 1.05)), 1);
    }
    glass.rgb += grain;
    return glass * inside + out * (1 - inside);
}
