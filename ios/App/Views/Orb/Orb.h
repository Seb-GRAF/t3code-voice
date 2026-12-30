// What the shaders of the orb share, whatever it is made of.

#pragma once

#include <metal_stdlib>
using namespace metal;

// `OrbUniforms` in OrbMotion.swift.
struct OrbUniforms {
    float3x3 turned;
    float2 size, touch, pull, tug;
    float2 tilt;
    float time, spin;
    float flow, live, user, assistant;
    float acting, unwind, slack, press;
    float swell, flash, shockAge, voiceAge;
    float dark, motion, unused, unused2;
    float4 whips[4];
    float4 flights[4];
    float userVoice[32], assistantVoice[32];
};

struct Skein {
    float4 axis, start;
};

// `OrbKnot` in OrbMotion.swift.
struct Knot {
    float2 place;
    float size, angle;
    float slow, fast, depth, lean;
    float height, waits, grown, light;
};

// How far the drawing goes around the ball: `OrbView.margin`.
constant float margin = 2.4;
static float hash(float n) { return fract(sin(n * 127.1 + 3.7) * 43758.5453); }

// Light to screen. The colour of a thin edge, not its share of the pixel, goes through the curve.
static float3 toScreen(float3 light) {
    float3 even = light / (1 + .30 * max3(light.r, light.g, light.b)), each = light / (1 + .25 * light);
    return pow(mix(even, each, .35), float3(1 / 2.2));
}

// A voice as it was `delay` seconds ago.
static float heard(constant float* voice, float delay, float age) {
    float index = clamp(delay * 60 - age, 0.0, 30.0);
    int whole = int(index);
    return mix(voice[whole], voice[whole + 1], index - whole);
}

// The voices where they have arrived, `r` from the centre: x the user's, y the assistant's.
static float2 voices(float r, constant OrbUniforms& u) {
    return float2(heard(u.userVoice, max(0.0, 1.35 - r) * .20, u.voiceAge),
                  heard(u.assistantVoice, r * .20, u.voiceAge));
}

// The wave of an event, from the centre to far outside.
static float shock(float r, constant OrbUniforms& u) {
    float off = (r - u.shockAge * 3.4) * 4.2;
    return exp(-off * off) * exp(-u.shockAge * 2.6) * u.motion;
}

// How much larger the ball is in this direction.
static float bulge(float2 p, float2 voice, constant OrbUniforms& u) {
    float angle = atan2(p.y, p.x), t = u.flow;
    float slow = .5 + .3 * sin(angle * 2 + t * .7) + .2 * sin(angle * 3 - t * 1.1 + 2);
    float fast = sin(angle * 5 + t * 1.6) * .5 + sin(angle * 8 - t * 2.3 + 1) * .5;
    // A thread that waits for the user pulls the ball towards it.
    float pulled = max(0.0, dot(p, u.tug)) / max(length(p), .2);
    return u.swell + (.017 * sin(u.time * 1.5) + pulled * pulled) * u.motion
        + u.motion * (voice.y * (.115 * slow + .010 * fast) + voice.x * (.052 * slow + .007 * fast - .012));
}

// The light turns slowly, and with the phone, so that the silk always shines somewhere new.
static float3 lightFrom(constant OrbUniforms& u) {
    float t = u.time * .22;
    return normalize(float3(-.46 + .20 * sin(t) + u.tilt.x * 1.6, .70 + .10 * sin(t * 1.7) - u.tilt.y * 1.6, .60));
}

// By day the orb stands on a shadow, unless it is small: then it is in the bar, over the keyboard.
static float stands(constant OrbUniforms& u) { return (1 - u.dark) * step(400, u.size.y); }

struct Corner {
    float4 position [[position]];
    float2 point;
};
