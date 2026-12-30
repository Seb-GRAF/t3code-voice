// The orb as a character: a ball of wool with two eyes, and two lobes that say its mood.
//
// Its figure is a distance to its skin. Once per frame `characterShape` lays the points of a fixed
// mesh on that skin and lights them. The wool is the same mesh again, drawn a few times further
// and further from the skin: each of these layers only looks up where the fibres are. The voices
// dye the wool, the user's from the ground and the assistant's from the top.
//
// The thread is wound around the ball once. The lobes push it out from under.

#include "Orb.h"

struct CharacterEye {
    /// Where it is, as a direction from the middle of the body, and its size.
    float4 place;
    /// How far the upper and the lower lid are closed, how much they slope, and how wide the eye is.
    float4 lids;
};

// `CharacterUniforms` in CharacterMotion.swift.
struct Character {
    /// From the body as it was made to the screen.
    float3x3 turned;
    CharacterEye eyes[2];
    /// Of each lobe: how far it leans out from upright, how far its middle is from the one of the
    /// ball, and how wide it is.
    float3 lobes[2];
    float4 base, shade, tip;
    float2 lean;
    float squash, hop, sad, voice;
};

// MARK: The figure

constant float3 middle = float3(0, -.07, 0), waist = float3(0, -.3, 0);

static float join(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * .25;
}

static float lobe(float3 q, float side, float3 pose) {
    return length(q - middle - float3(side * sin(pose.x), cos(pose.x), .10) * pose.y) - pose.z;
}

static float skin(float3 q, float3 left, float3 right) {
    // A ball, a little heavy at the bottom.
    float3 p = q - middle;
    p.xz *= 1 + .06 * p.y;
    return join(length(p) - .86, min(lobe(q, -1, left), lobe(q, 1, right)), .48);
}

// The body turns around its waist, and its foot stays on the ground.
static float3 fromBody(float3 q, constant OrbUniforms& u, constant Character& c) {
    q = c.turned * (q - waist) + waist;
    float up = (q.y + 1) * (1 - c.squash), wide = 1 + c.squash * .55;
    float2 flat = q.xz * wide + c.lean * up * up * .25;
    return float3(flat.x + u.pull.x, up - 1 + u.pull.y + c.hop, flat.y);
}

static float3 facing(float3 n, float3 q, constant Character& c) {
    n = c.turned * n;
    float up = (c.turned * (q - waist)).y + waist.y + 1, wide = 1 + c.squash * .55;
    n.xz /= wide;
    n.y = (n.y - dot(n.xz, c.lean) * up * .5) / (1 - c.squash);
    return normalize(n);
}

// MARK: What is made once

kernel void characterFibres(texture3d<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
    // How far the nearest fibre is, and which one it is. It repeats on all sides.
    const float cells = 32;
    float3 p = (float3(id) + .5) / out.get_width() * cells, cell = floor(p);
    float nearest = 9, which = 0;
    for (int i = 0; i < 27; i++) {
        float3 n = cell + float3(i % 3, i / 3 % 3, i / 9) - 1;
        float k = dot(fmod(n + cells, cells), float3(1, 37, 1369));
        float d = length(p - n - .5 - .9 * (float3(hash(k), hash(k + .33), hash(k + .71)) - .5));
        if (d < nearest) { nearest = d; which = hash(k + .17); }
    }
    out.write(float4(nearest, which, 0, 1), id);
}

struct Wound {
    float height, shade;
    float3 along;
};

// The turns of the thread: what they turn around, how far from the middle, and how many strands lie side by side.
struct Winding { float3 axis; float off, strands; };

static Winding windingAt(int i) {
    float n = i, h = hash(n + 5), k = hash(n + 21);
    // The last ones go three ways in turn: across the face, over one lobe, over the other.
    if (i < 9) {
        float3 ways[] = {cross(float3(0, -.05, 1), float3(.90, .36, 0)), cross(float3(-.55, .82, .10), float3(-.42, -.45, .80)), cross(float3(.55, .82, .10), float3(.62, -.40, .66))};
        float offs[] = {.10, -.22, .40};
        return {normalize(normalize(ways[i % 3]) + .16 * (float3(h, k, hash(n + 33)) - .5)), offs[i / 3], 5 + floor(k * 1.99)};
    }
    float up = 1 - 2 * (n - 8.5) / 20, ring = sqrt(max(0.0, 1 - up * up)), around = n * 2.39996 * 5 + 1.1;
    return {float3(cos(around) * ring, up, sin(around) * ring), (h - .5) * .8, 5 + floor(k * 2.99)};
}

constant float strand = .040;

static float across(float3 d, Winding one, float n, thread float3& along) {
    float3 side = normalize(cross(one.axis, abs(one.axis.y) < .9 ? float3(0, 1, 0) : float3(1, 0, 0)));
    float turn = atan2(dot(d, cross(one.axis, side)), dot(d, side));
    along = normalize(cross(one.axis, d));
    return asin(clamp(dot(d, one.axis), -1.0, 1.0)) - one.off + .024 * sin(turn * 2 + n) + .007 * sin(turn * 7 + n * 3);
}

// The thread on the body, seen from its middle: the outer turns hide the others.
static Wound wound(float3 d) {
    float3 along;
    float shade = 1;
    for (int i = 0; i < 29; i++) {
        Winding one = windingAt(i);
        float off = across(d, one, i, along), wide = strand * one.strands, edge = abs(off) - wide;
        if (edge > 0) { shade *= 1 - .34 * exp(-edge / .05); continue; }
        // Each turn is a little round, and so is each of its strands.
        float v = fract((off + wide) / (2 * strand)) * 2 - 1, round = sqrt(1 - .94 * v * v), belly = sqrt(1 - .8 * off * off / (wide * wide));
        return {strand * .62 * (round - 1) + .035 * (belly - 1) - .002 * i, shade * mix(.72, 1.0, smoothstep(.25, .80, round)), along};
    }
    return {-.07, .6 * shade, float3(0, 1, 0)};
}

static float3 cubeDirection(uint3 id, float side) {
    float2 p = (float2(id.xy) + .5) / side * 2 - 1;
    float3 faces[] = {{1, -p.y, -p.x}, {-1, -p.y, p.x}, {p.x, 1, p.y}, {p.x, -1, -p.y}, {p.x, -p.y, 1}, {-p.x, -p.y, -1}};
    return normalize(faces[id.z]);
}

// The way the wound thread faces, and the shade between its turns.
kernel void characterWound(texturecube<float, access::write> out [[texture(0)]], uint3 id [[thread_position_in_grid]]) {
    float3 d = cubeDirection(id, out.get_width()), a = normalize(cross(d, abs(d.y) < .9 ? float3(0, 1, 0) : float3(1, 0, 0))), b = cross(d, a);
    const float e = .007;
    Wound here = wound(d);
    float2 slope = float2(wound(normalize(d + a * e)).height - wound(normalize(d - a * e)).height,
                          wound(normalize(d + b * e)).height - wound(normalize(d - b * e)).height) / (2 * e);
    slope *= min(1.0, 1.4 / max(length(slope), 1e-3));
    out.write(float4(normalize(d - a * slope.x - b * slope.y) * .5 + .5, here.shade), id.xy, id.z);
}

struct Point {
    /// Its direction from the middle.
    float3 way;
    /// The way the thread runs there, and how high it stands.
    float4 along;
};

// `CharacterRenderer.cells`.
constant int cells = 24;

kernel void characterPoints(device Point* points [[buffer(0)]], uint id [[thread_position_in_grid]]) {
    int row = cells + 1, i = id;
    // As many points near the corners of the cube as in the middle of its sides.
    float2 p = tan((float2(i % row, i / row % row) / cells * 2 - 1) * M_PI_F / 4);
    float3 faces[] = {{1, -p.y, -p.x}, {-1, -p.y, p.x}, {p.x, 1, p.y}, {p.x, -1, -p.y}, {p.x, -p.y, 1}, {-p.x, -p.y, -1}}, d = normalize(faces[i / (row * row)]);
    Wound wool = wound(d);
    points[i] = {d, float4(wool.along, wool.height)};
}

// MARK: Light

struct Wool {
    float3 normal;
    /// 0 at the root of the fibres, 1 at their tip.
    float high;
    float shade;
    /// How high on the body, from 0 to 1.
    float up;
    /// The voices where the wool is: the user's, then the assistant's.
    float2 voice;
};

static float3 display(float3 light) {
    float most = max3(light.r, light.g, light.b), kept = most < .7 ? most : .7 + .3 * (1 - exp(-(most - .7) / .3));
    light *= kept / max(most, 1e-4);
    return pow(saturate(mix(light, float3(kept), .35 * saturate(most - .9))), 1 / 2.2);
}

struct Colour { float3 base, shade, tip; };

// The wool under the assistant's voice, whatever the colour of the character: its silence looks the
// same on all of them.
constant Colour quiet = {float3(0.619, 0.488, 1.000), float3(0.128, 0.048, 0.488), float3(1)};

// The voices dye the wool: the user's comes up from the ground, the assistant's down from the top,
// and hides it.
static Colour dyed(Wool wool, constant OrbUniforms& u, constant Character& c) {
    float near = saturate((dot(wool.normal, float3(.155, -.434, .888)) + .55) / 1.35);
    float down = smoothstep(0.0, .5, u.assistant * 1.5 - 1 + wool.up);
    float user = saturate(near * (.88 + .5 * wool.voice.x)) * smoothstep(0.0, .5, u.user * 1.5 - wool.up) * (1 - down);
    float assistant = saturate((.42 + .80 * wool.voice.y + .12 * u.acting) * (1.15 - .35 * wool.high)) * down;
    return {mix(mix(mix(c.base.rgb, quiet.base, down), float3(1.0, .34, .05), user), float3(.07, .74, .60), assistant),
            mix(mix(mix(c.shade.rgb, quiet.shade, down), float3(.46, .07, .01), user), float3(.005, .20, .22), assistant),
            mix(mix(mix(c.tip.rgb, quiet.tip, down), float3(1.0, .72, .40), user), float3(.65, 1.0, .92), assistant)};
}

static float3 lit(Wool wool, Colour of, constant OrbUniforms& u) {
    float3 n = wool.normal, key = lightFrom(u);
    float direct = saturate((dot(n, key) + .30) / 1.30), side = saturate(dot(n, float3(.90, .11, .42)) * .5 + .5);
    float open = mix(.50, 1.0, wool.high) * mix(.25, 1.0, wool.shade);
    float bright = (1.30 * direct * direct * (1.6 - .6 * direct) + .17 * side * side + .07 + .07 * n.y + .10 * saturate(n.z)) * open;
    float3 colour = mix(of.base, of.tip, wool.high * wool.high * .22);
    float3 light = mix(of.shade * (.25 + .75 * wool.shade), colour, saturate(bright)) + colour * max(0.0, bright - 1) * .6;
    // Light from behind, through the fibres of the edge.
    float edge = pow(1 - saturate(n.z), 3.0);
    light += mix(of.base, of.tip, .5) * edge * (.10 + .50 * saturate(dot(n, float3(.37, .58, -.73)) + .2)) * wool.high * wool.shade * mix(.55, 1.0, u.dark);
    light += float3(1.0, .42, .08) * saturate(n.z) * .30 * wool.voice.x * open;
    light += float3(.06, .95, .74) * (.02 * u.assistant + .26 * wool.voice.y + .30 * u.flash) * (1.25 - .9 * wool.high) * (.4 + .6 * saturate(n.z));
    return light;
}

// MARK: The shape of a frame

struct Fleece {
    float3 place, normal;
    /// Where it is in the volume of the fibres, and the way they lie there.
    float3 fibre, lie;
    /// The light, as the thread sees it.
    float3 key;
    half3 tip;
    /// And how long the wool is: short near the eyes.
    half4 root;
};

static float3 slope(float3 q, constant Character& c) {
    const float2 e = float2(1, -1) * .012;
    return normalize(e.xyy * skin(q + e.xyy, c.lobes[0], c.lobes[1]) + e.yyx * skin(q + e.yyx, c.lobes[0], c.lobes[1])
        + e.yxy * skin(q + e.yxy, c.lobes[0], c.lobes[1]) + e.xxx * skin(q + e.xxx, c.lobes[0], c.lobes[1]));
}

static float3 onSkin(float3 way, constant Character& c) {
    float away = 1.2;
    for (int i = 0; i < 12; i++) away -= .9 * skin(middle + way * away, c.lobes[0], c.lobes[1]);
    return middle + way * away;
}

kernel void characterShape(uint id [[thread_position_in_grid]], constant Point* points [[buffer(0)]], device Fleece* out [[buffer(1)]],
                           constant OrbUniforms& u [[buffer(2)]], constant Character& c [[buffer(3)]]) {
    Point point = points[id];
    float3 q = onSkin(point.way, c), n = slope(q, c);
    float3 light = lightFrom(u), key = light * c.turned, p = fromBody(q, u, c);

    // Darker in the folds, away from the light, and near the ground.
    float shade = saturate(.30 + .70 * skin(q + n * .16, c.lobes[0], c.lobes[1]) / .16) * saturate(.55 + .45 * skin(q + n * .42, c.lobes[0], c.lobes[1]) / .42);
    shade *= mix(.6, 1.0, saturate(.25 + .75 * skin(q + n * .05 + key * .34, c.lobes[0], c.lobes[1]) / .26));
    shade *= mix(.6, 1.0, smoothstep(-1.0, -.62, p.y - c.hop));

    Fleece fleece;
    fleece.fibre = point.way;
    // The fibres lie along the thread, and a little in all directions.
    float3 at = point.way, lie = point.along.xyz + .3 * float3(sin(at.y * 3.1 + at.z * 2 + 1), -.9 + .7 * sin(at.x * 2.7 + 2), .6 * sin(at.x * 3.3 + at.y * 2.1));
    fleece.lie = lie - n * dot(lie, n);
    fleece.key = key;
    float reach = 1;
    float height = point.along.w;
    for (int i = 0; i < 2; i++) {
        float away = length(at - c.eyes[i].place.xyz) / c.eyes[i].place.w;
        shade *= mix(.62, 1.0, smoothstep(1.0, 1.9, away));
        reach = min(reach, smoothstep(.80, 1.9, away) * .75 + .25);
    }
    n = facing(n, q, c);
    p += n * height;

    // A voice crosses the body as a ring that lifts its wool.
    float r = length(p.xy - u.pull - middle.xy);
    float2 voice = voices(min(r, 1.3), u);
    p += n * u.motion * (.045 * voice.y + .030 * voice.x + .05 * shock(r, u));
    // It gives way under a finger.
    float2 off = p.xy - u.touch;
    p.z -= .22 * u.press * exp(-dot(off, off) * 7) * saturate(n.z);
    fleece.place = p;
    fleece.normal = n;
    float up = saturate((q.y + .92) / 1.7);
    Wool root = {n, 0, shade, up, voice}, tip = {n, 1, shade, up, voice};
    fleece.root = half4(half3(display(lit(root, dyed(root, u, c), u))), reach);
    fleece.tip = half3(display(lit(tip, dyed(tip, u, c), u)));
    out[id] = fleece;
}

// MARK: The wool

struct WoolPoint {
    float4 position [[position]];
    float3 fibre, lie, key;
    half3 root, tip;
    float high [[flat]];
};

static float depthOf(float z) { return .5 - z / 4; }

// `share.x` is how many layers there are, `share.y` how long the wool is.
vertex WoolPoint characterWool(uint index [[vertex_id]], uint layer [[instance_id]], constant Fleece* fleeces [[buffer(0)]], constant float2& share [[buffer(1)]]) {
    Fleece fleece = fleeces[index];
    float high = layer / share.x;
    float3 p = fleece.place + fleece.normal * high * share.y * float(fleece.root.a);
    return {float4(p.xy / margin, depthOf(p.z), 1), fleece.fibre, fleece.lie, fleece.key, fleece.root.rgb, fleece.tip, high};
}

constexpr sampler soft(filter::linear, mip_filter::linear, address::repeat);

fragment float4 characterWoolColour(WoolPoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]],
                                    texture3d<half> fibres [[texture(0)]], texturecube<half> turns [[texture(1)]]) {
    const float dense = 2.3;
    float pixel = margin * 2 / u.size.y, blurred = max(0.0, log2(pixel * 128 * dense));
    half2 fibre = fibres.sample(soft, (in.fibre - in.lie * .05 * in.high) * dense, level(blurred)).rg;
    half tall = .45 + .55 * fibre.g, part = half(in.high) / tall;
    half thick = .62 * (1 - .5 * part), blur = .10 + .10 * half(blurred);
    half cover = in.high == 0 ? 1 : part < 1 ? smoothstep(thick + blur, thick - blur, fibre.r) : 0;
    if (cover < .004) discard_fragment();
    half3 colour = mix(in.root, in.tip, min(part, 1.0h)) * (.93 + .14 * fibre.g);
    // The side of each strand that faces the light, and the shade between two of them.
    float3 d = normalize(in.fibre);
    half4 turn = turns.sample(soft, d, level(max(0.0, log2(pixel * 330))));
    colour *= turn.a * half(1 + .46 * dot(float3(turn.rgb * 2 - 1) - d, in.key));
    return float4(float3(colour), 1) * cover;
}

// MARK: The eyes

struct EyePoint {
    float4 position [[position]];
    float2 point;
    float3 place [[flat]], out [[flat]], up [[flat]], half_ [[flat]];
    float4 lids [[flat]];
};

vertex EyePoint characterEye(uint index [[vertex_id]], uint number [[instance_id]], constant OrbUniforms& u [[buffer(0)]], constant Character& c [[buffer(1)]]) {
    CharacterEye eye = c.eyes[number];
    float3 q = onSkin(eye.place.xyz, c), up = c.turned * float3(0, 1, 0);
    EyePoint out;
    out.out = facing(slope(q, c), q, c);
    out.up = normalize(up - out.out * dot(up, out.out));
    out.half_ = eye.place.w * float3(eye.lids.w, 1, .42);
    out.place = fromBody(q, u, c) + out.out * .012;
    out.lids = eye.lids;
    out.point = out.place.xy + (float2(index & 1, index >> 1) * 2 - 1) * eye.place.w * 1.3;
    out.position = float4(out.point / margin, depthOf(out.place.z), 1);
    return out;
}

// A soft lamp, seen in the eye.
static float lamp(float3 seen, float3 at, float2 size, float blur) {
    float3 z = normalize(at), x = normalize(cross(float3(0, 1, 0), z));
    float deep = dot(seen, z);
    if (deep <= 0) return 0;
    float2 edge = smoothstep(size + blur, size - blur, abs(float2(dot(seen, x), dot(seen, cross(z, x))) / deep));
    return edge.x * edge.y;
}

struct EyeColour {
    float4 colour [[color(0)]];
    float depth [[depth(any)]];
};

fragment EyeColour characterEyeColour(EyePoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant Character& c [[buffer(1)]]) {
    float3 right = cross(in.up, in.out), from = float3(in.point, 2) - in.place;
    float3 a = float3(dot(from, right), dot(from, in.up), dot(from, in.out)) / in.half_, b = -float3(right.z, in.up.z, in.out.z) / in.half_;
    float bb = dot(b, b), ab = dot(a, b), near = dot(a, a) - ab * ab / bb, pixel = margin * 2 / u.size.y, blur = pixel / in.half_.x;
    float cover = smoothstep(1 + blur, 1 - blur, near);
    if (cover < .01) discard_fragment();
    float t = (-ab - sqrt(max(ab * ab - bb * (dot(a, a) - 1), 0.0))) / bb;
    float3 at = a + b * t, n = at / in.half_, world = normalize(right * n.x + in.up * n.y + in.out * n.z);

    // A glossy bead: the lamp above, the ground, and who speaks.
    float3 seen = reflect(float3(0, 0, -1), world), key = lightFrom(u);
    float high = lamp(seen, float3(key.x * 1.4, key.y * 1.35, .85), float2(.30, .34), .08), low = lamp(seen, float3(.9, -.75, .55), float2(.45, .16), .34);
    float3 colour = float3(.0038) + high * .95 + mix(float3(.20, .22, .26), float3(1.0, .30, .035), u.user * .8) * low * (.35 + .8 * c.voice);
    colour += (.04 + .55 * pow(1 - saturate(world.z), 4.0)) * mix(c.base.rgb, float3(.6), .35) * .22;
    colour = display(colour);

    // Its lids are the wool behind it. A content eye is an arc: the lower one pushes it up.
    float x = at.x, y = at.y, upper = in.lids.x, lower = in.lids.y;
    float top = mix(1.25, -.52, upper) + in.lids.z * x * .55 - .16 * x * x * (1 - 1.6 * upper), bottom = mix(-1.30, .58, lower) - .46 * x * x * lower;
    float edge = pixel / in.half_.y * 1.2;
    cover *= smoothstep(top + edge, top - edge, y) * smoothstep(bottom - edge, bottom + edge, y);
    if (cover < .01) discard_fragment();
    return {float4(colour, 1) * cover, depthOf(in.place.z + dot(at * in.half_, float3(right.z, in.up.z, in.out.z)))};
}

// MARK: Around it

// The light of the voices, and by day the shadow it sits on.
fragment float4 characterGround(Corner in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant Character& c [[buffer(1)]]) {
    float2 p = in.point - u.pull;
    float r = length(p - float2(0, -.1)), level_ = max(u.userVoice[6], u.assistantVoice[6]);
    float halo = exp(-max(0.0, r - .75) * 3.2) * (.05 * max(u.user, u.assistant) + .32 * level_ + .08 * u.acting + .25 * u.flash) * smoothstep(margin, margin * .5, r);
    halo *= mix(.7, 1.0, u.dark);
    halo += (hash(dot(in.position.xy, float2(.129, .782))) - .5) / 255 * step(.002, halo);
    float3 light = display(mix(float3(1.0, .30, .035), float3(.06, .95, .74), saturate(u.assistant + 2 * (u.assistantVoice[6] - u.userVoice[6]))));
    float2 below = (in.point - float2(u.pull.x, -.95)) * float2(1.1, 6);
    float far = 1 + 2 * max(0.0, c.hop), wide = dot(below, below);
    float ground = stands(u) * (.24 * exp(-wide * 1.7 / far) + .34 * exp(-wide * 3.0)) / far;
    return float4(light * halo, max(halo * mix(.8, .35, u.dark), ground * (1 - halo)));
}

// `CharacterBall` in CharacterRenderer.swift: a thread of T3, a small ball of the same wool.
struct Ball {
    float2 place;
    float size, waits, grown, seed;
};

static float3 woolOf(float waits) { return mix(float3(.012, .46, .38), float3(.95, .23, .02), waits); }

struct TiePoint {
    float4 position [[position]];
    float off, along;
    float waits [[flat]], grown [[flat]];
};

constant float tieWidth = .013;

// The thread it unwinds from when it starts, and pulls on while it waits.
vertex TiePoint characterTie(uint index [[vertex_id]], uint number [[instance_id]], constant OrbUniforms& u [[buffer(0)]], constant Ball* balls [[buffer(1)]]) {
    Ball ball = balls[number];
    float s = float(index / 2) / 23, side = float(index & 1) * 2 - 1, pixel = margin * 2 / u.size.y;
    float2 from = float2(.60 * sign(ball.place.x), -.45) + u.pull, way = ball.place - from;
    // It leaves the body sideways, then goes up to the ball.
    float hang = (.34 + .03 * sin(u.time * 1.1 + ball.seed)) * (1 - .9 * ball.waits) * sign(way.x);
    float2 slack = float2(hang * way.y, -abs(hang) * .3), at = from + way * s + slack * sin(s * M_PI_F) * (1 - .5 * s), along = way + slack * (M_PI_F * cos(s * M_PI_F) * (1 - .5 * s) - .5 * sin(s * M_PI_F));
    float2 away = normalize(float2(-along.y, along.x)) * (tieWidth + pixel) * side;
    return {float4((at + away) / margin, .9, 1), side * (tieWidth + pixel), s * length(way), ball.waits, ball.grown};
}

fragment float4 characterTieColour(TiePoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]]) {
    float pixel = margin * 2 / u.size.y, across = in.off / tieWidth;
    float line = smoothstep(tieWidth + pixel * .7, tieWidth - pixel * .7, abs(in.off)) * max(in.waits, smoothstep(1.0, .6, in.grown)) * saturate(in.grown * 4);
    float twist = .78 + .22 * sin(in.along * 190 + across * 1.3) - .25 * across * across;
    return float4(display(woolOf(in.waits) * twist * 1.15), 1) * line;
}

struct BallPoint {
    float4 position [[position]];
    float2 point;
    float waits [[flat]], seed [[flat]], pixel [[flat]];
};

vertex BallPoint characterBall(uint index [[vertex_id]], uint number [[instance_id]], constant OrbUniforms& u [[buffer(0)]], constant Ball* balls [[buffer(1)]]) {
    Ball ball = balls[number];
    float2 corner = (float2(index & 1, index >> 1) * 2 - 1) * 1.3;
    return {float4((ball.place + corner * ball.size) / margin, .9, 1), corner, ball.waits, ball.seed, margin * 2 / u.size.y / ball.size};
}

fragment float4 characterBallColour(BallPoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], texture3d<half> fibres [[texture(0)]]) {
    float r = length(in.point), level_ = max(0.0, log2(in.pixel * 30));
    float3 n = normalize(float3(in.point, sqrt(max(.03, 1 - r * r))));
    half2 edge = fibres.sample(soft, float3(atan2(in.point.y, in.point.x) * .7, r * .12, in.seed), level(level_)).rg, fibre = fibres.sample(soft, n * .34 + in.seed, level(level_)).rg;
    float rim = .92 + .16 * edge.g - .22 * edge.r, blur = max(.04, in.pixel), cover = smoothstep(rim + blur, rim - blur, r);
    if (cover < .004) discard_fragment();
    float3 wool = woolOf(in.waits);
    return float4(display(lit({n, .35 + .6 * smoothstep(.6, .1, float(fibre.r)), 1, 0, 0}, {wool, wool * wool * .4, mix(wool, float3(1), .35)}, u)), 1) * cover;
}
