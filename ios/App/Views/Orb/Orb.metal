// The orb: a ball wound from silk threads, like the threads of T3. Undyed when nobody speaks, it
// is wound with the colour of who has the floor. A voice crosses the ball, parts its threads and
// lets the light out: the assistant's from the centre outwards, the user's from outside inwards.
//
// Four layers: the light around the ball, the free threads behind it, the ball, and the free
// threads in front. Places are in radiuses of the ball, from its centre.

#include <metal_stdlib>
using namespace metal;

// `OrbUniforms` in OrbMotion.swift.
struct OrbUniforms {
    float2 size, touch, pull, tilt;
    float time, spin, flow, roll;
    float live, user, assistant, acting;
    float unwind, slack, press, swell;
    float flash, shockAge, voiceAge, dark;
    float motion, waiting, running, unused;
    float4 whips[4];
    float4 flights[4];
    float userVoice[32], assistantVoice[32];
};

struct Skein {
    float4 axis, start;
};

// How far the drawing goes around the ball: `OrbView.margin`.
constant float margin = 2.4;
constant int skeinCount = 15;

struct Silk { float3 shade, base, sheen, glow; };

static float hash(float n) { return fract(sin(n * 127.1 + 3.7) * 43758.5453); }

static Silk dye(float user, float assistant, float dark) {
    Silk raw = {mix(float3(.40, .29, .19), float3(.070, .046, .030), dark),
                mix(float3(1.04, .92, .75), float3(.70, .585, .445), dark),
                float3(1.0, .95, .85), float3(1.0, .70, .38)};
    Silk warm = {float3(.22, .008, .004), float3(.92, .135, .012), float3(1.0, .70, .34), float3(1.0, .42, .055)};
    Silk cool = {float3(.001, .030, .062), float3(.006, .205, .250), float3(.46, 1.0, .90), float3(.12, 1.0, .86)};
    return {mix(mix(raw.shade, warm.shade, user), cool.shade, assistant),
            mix(mix(raw.base, warm.base, user), cool.base, assistant),
            mix(mix(raw.sheen, warm.sheen, user), cool.sheen, assistant),
            mix(mix(raw.glow, warm.glow, user), cool.glow, assistant)};
}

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
    return u.swell + .015 * sin(u.time * 1.5) * u.motion
        + u.motion * (voice.y * (.115 * slow + .010 * fast) + voice.x * (.052 * slow + .007 * fast - .012));
}

static float3x3 rolled(constant OrbUniforms& u) {
    float a = u.roll + u.tilt.x, b = u.tilt.y;
    float ca = cos(a), sa = sin(a), cb = cos(b), sb = sin(b);
    return float3x3(float3(ca, sa * sb, -sa * cb), float3(0, cb, sb), float3(sa, -ca * sb, ca * cb));
}

// The light turns slowly, and with the phone, so that the silk always shines somewhere new.
static float3 lightFrom(constant OrbUniforms& u) {
    float t = u.time * .22;
    return normalize(float3(-.42 + .20 * sin(t) + u.tilt.x * 1.2, .66 + .10 * sin(t * 1.7) - u.tilt.y * 1.2, .62));
}

// MARK: The light around the ball

struct Corner {
    float4 position [[position]];
    float2 point;
};

vertex Corner orbCorner(uint index [[vertex_id]], constant float& reach [[buffer(0)]]) {
    float2 corner = float2(index & 1, index >> 1) * 2 - 1;
    return {float4(corner * reach / margin, 0, 1), corner * reach};
}

fragment float4 orbLight(Corner in [[stage_in]], constant OrbUniforms& u [[buffer(0)]]) {
    float2 p = in.point - u.pull;
    float r = length(p);
    float2 voice = voices(1, u);
    float level = max(voice.x, voice.y);
    float edge = 1 + bulge(p, voice, u) - .2 * u.unwind;
    float fade = smoothstep(margin, margin * .55, r);
    float power = .02 * u.live + .055 * max(u.user, u.assistant) + .58 * level + .12 * u.acting + .16 * u.unwind + .55 * u.flash;
    // By day a wide glow would only be haze.
    float off = max(0.0, r - edge), wide = mix(.12, .38, u.dark);
    float halo = ((1 - wide) * exp(-off * mix(6.5, 5.5, u.dark)) + wide * exp(-off * 1.9)) * power * fade * mix(.75, 1.0, u.dark);
    Silk silk = dye(u.user, u.assistant, u.dark);
    float3 light = toScreen(silk.glow);
    halo += (hash(dot(in.position.xy, float2(.129, .782))) - .5) / 255 * step(.002, halo);
    // By day the ball rests on a shadow, with the colour that shines through it in the middle.
    float away = max(u.unwind, u.acting * .5);
    float2 below = (in.point - float2(u.pull.x * .7, -1.04)) * float2(1 - .25 * away, 3.4);
    float ground = (1 - u.dark) * .19 * exp(-dot(below, below) * 1.5) * (1 - .20 * away);
    float pool = .75 * max(u.user, u.assistant);
    float3 shadow = mix(float3(0), light * .72, pool);
    float alpha = max(halo * mix(.95, .40, u.dark), ground);
    return float4(mix(shadow * ground, light * halo, saturate(halo / max(ground, 1e-3))), alpha);
}

// MARK: The free threads

constant int threadPoints = 72;
constant int ballThreads = 52;
constant int voiceThreads = 30;
constant int flightThreads = 16;
// `OrbMotion.flightTime`.
constant float flightTime = .5;

struct Thread {
    float4 position [[position]];
    /// How far from the middle of the thread, out of `reach`, where its glow ends.
    float off, reach;
    float width, blur;
    float depth, fade, heat;
    /// How much a band shows its flat side.
    float facing;
    float3 tangent;
    float2 colours [[flat]];
    float threads [[flat]];
};

struct Path {
    float3 place;
    float fade;
    float heat;
};

// A thread of the ball that leaves it: when a call starts, while the assistant works, on a loud
// syllable, and now and then for no reason.
static Path ballThread(int n, float s, constant OrbUniforms& u) {
    float h1 = hash(n + 41), h2 = hash(n + 97), h3 = hash(n + 151), h4 = hash(n + 211);
    float y = 1 - 2 * (n + .5) / ballThreads, ring = sqrt(1 - y * y), around = n * 2.39996;
    float drift = u.time * .10 * (h1 - .5) + u.spin * .35 * (h2 - .5);
    // It never turns in a plane seen from the side, where it would look like a needle.
    float deep = sin(around + drift) * ring;
    float3 axis = normalize(float3(cos(around + drift) * ring, y, sqrt(deep * deep + .14)));
    // One thread at a time has its end come loose, wave, and tuck itself back.
    float turn = u.time / 4.5, loose = fract(turn), out = 0;
    if (n == int(hash(floor(turn)) * ballThreads / 4) * 4) {
        out = pow(sin(loose * M_PI_F), 2.0) * (1 - u.unwind) * (1 - u.acting);
        axis = normalize(axis * float3(1, 1, .3));
    }
    // While the assistant works, half of the threads gather on five orbits, one farther than the
    // other, and run after each other.
    int orbit = n / 2 % 5;
    float works = n % 2 == 0 ? smoothstep(h2 * .5, h2 * .5 + .5, u.acting) : 0;
    float lean = orbit * 1.2566 + .35 * sin(u.time * .21 + orbit);
    axis = normalize(mix(axis, float3(.80 * cos(lean), .80 * sin(lean), .60), works));
    float3 a = normalize(cross(axis, abs(y) < .9 ? float3(0, 1, 0) : float3(1, 0, 0))), b = cross(axis, a);

    float flies = smoothstep(h1 * .5, h1 * .5 + .5, u.unwind);
    float breath = 1 + .16 * sin(u.time * 4.2 - h3 * 3);
    float lift = flies * (.12 + .66 * h3) * breath + works * (.18 + .135 * orbit + .06 * h3);
    // The more a thread lifts, the shorter the part of it that leaves the ball.
    float whipped = 0, loosened = lift;
    for (int i = 0; i < 4; i++) {
        float4 whip = u.whips[i];
        if (whip.y > .7 || hash(n * 3.7 + whip.x * 11.3) > .15) continue;
        // One end holds, the other is thrown out, and its tip comes late.
        float age = max(0.0, whip.y - .09 * s);
        float strike = smoothstep(0.0, .07, age) * exp(-max(0.0, age - .07) * 6.5) * whip.z;
        whipped = max(whipped, strike);
        lift += strike * (whip.w > .5 ? .62 : .40) * (.5 + h4) * s * s;
        loosened += smoothstep(0.0, .05, whip.y) * smoothstep(.7, .4, whip.y);
    }
    lift += out * s * s * (.34 + .07 * sin(u.time * 2.1 - s * 2.5));
    loosened += out;
    lift = lift * u.motion + u.slack * (.02 + .30 * h3 * h1);

    float direction = n % 3 == 0 ? -1 : 1;
    float span = mix(.95, .34 + .40 * h1, saturate(lift * 2.5 * (flies + works)));
    span = mix(span, .16 + .10 * h1, max(saturate(loosened) * (1 - flies), whipped));
    float goes = direction * (u.spin * (.7 + 1.9 * h2) + .2 * u.flow * h3) + (out > 0 ? loose * 1.6 : 0);
    float runs = u.spin * (2.3 - .25 * orbit) * (orbit % 2 == 0 ? 1 : -1);
    float angle = 6.2832 * ((s - .5) * mix(span, .10 + .15 * h1, works) * (orbit % 2 == 0 ? 1 : mix(1, -1, step(.5, works))) + mix(h4, float(n / 10) / 6, works))
        + mix(goes, runs, works);
    float free = 1 - works;
    float radius = .975 - .20 * u.unwind + lift * (1 + .10 * free * sin(angle * 2 + u.flow * .8 + n));
    float3 place = (a * cos(angle) + b * sin(angle)) * radius
        + axis * lift * .42 * free * sin(angle * 1.5 + n + u.time * .8);
    // Slack threads hang.
    float hang = (s - .5) * 2;
    place.y -= u.slack * h3 * .42 * hang * hang;
    float head = fract(s * .9 - u.flow * (.10 + .10 * h2) * direction + h3);
    float spark = pow(head, 9.0) * smoothstep(1.0, .97, head) * flies + 1.1 * works * pow(s, 5.0);
    return {place, saturate(lift * 8) * smoothstep(0.0, .16, s) * smoothstep(1.0, mix(.84, .96, works), s) * mix(1.0, .2 + .8 * s, works),
            spark * 2.2 + whipped * .5};
}

// The voices outside the ball: the assistant's leaves it, the user's is drawn in.
static Path voiceThread(int n, float s, constant OrbUniforms& u, thread float& isUser) {
    isUser = n % 2;
    float cycle = u.time * 1.85 + hash(n + 311), life = fract(cycle), birth = floor(cycle) * 7 + n;
    float h1 = hash(birth), h2 = hash(birth + 19), h3 = hash(birth + 43);
    float voice = heard(isUser > .5 ? u.userVoice : u.assistantVoice, life * .5, u.voiceAge);
    float out = isUser > .5 ? 1 - life : life;
    float y = 1 - 2 * h1, ring = sqrt(1 - y * y), around = h2 * 6.2832;
    float3 axis = normalize(float3(cos(around) * ring, y, sin(around) * ring + .35));
    float3 a = normalize(cross(axis, abs(axis.y) < .9 ? float3(0, 1, 0) : float3(1, 0, 0))), b = cross(axis, a);
    float angle = h3 * 6.2832 + s * (.35 + .55 * h2) + life * 1.3;
    // The user's threads fall into the ball in a spiral.
    float radius = 1.0 + (.10 + .36 * h3) * pow(out, isUser > .5 ? 1.0 : .7) + (isUser * .35 + .12) * out * s;
    float seen = smoothstep(.16, .60, voice), heat = .25 + .5 * voice;
    // While the assistant works, sparks fly off instead.
    if (isUser < .5 && u.acting > .01) {
        angle = h3 * 6.2832 + s * .22 + life * (1.5 + 2.0 * h2);
        radius = 1.0 + (.15 + .70 * h3) * life;
        seen = u.acting;
        heat = 2.4 * s * s;
    }
    return {(a * cos(angle) + b * sin(angle)) * radius, seen * sin(life * M_PI_F) * sin(s * M_PI_F) * u.motion, heat};
}

// A message that leaves for something on screen, or news that comes from it.
static Path flightThread(int n, float s, constant OrbUniforms& u, thread float& isUser) {
    float4 flight = u.flights[n / 4];
    float age = abs(flight.z), strand = n % 4;
    isUser = flight.z > 0 ? 1 : 0;
    float2 aim = normalize(flight.xy), side = float2(-aim.y, aim.x);
    float bow = (n / 4 % 2 == 0 ? .55 : -.55) * length(flight.xy);
    // It starts from the other side of the ball, so that the ball is seen to give it.
    float3 from = float3(-aim * .30 - side * bow * .6, 1.0), to = float3(flight.xy, .3);
    float3 middle = float3(aim * length(flight.xy) * .5 + side * bow, .9);
    float way = flight.w > .5 ? s : 1 - s;
    float3 place = mix(mix(from, middle, way), mix(middle, to, way), way);
    // Four strands twisted into one, that goes faster and faster.
    float twist = s * 11 - age * 7 + strand * M_PI_F / 2;
    place += (float3(side, 0) * sin(twist) + float3(0, 0, 1) * cos(twist)) * (.012 + .022 * sin(s * M_PI_F));
    float head = 1.05 * pow(age / flightTime, 1.5) - .04 * strand, tail = head - .75;
    float seen = smoothstep(tail, head, s) * smoothstep(head, head - .02, s) * smoothstep(margin, margin * .8, length(place.xy)) * u.motion;
    return {place, seen, .35 + (isUser > .5 ? .7 : 1.6) * smoothstep(head - .30, head, s)};
}

static Path threadPath(int n, float s, constant OrbUniforms& u, thread float2& colours) {
    float isUser;
    Path path;
    if (n < ballThreads) {
        path = ballThread(n, s, u);
        // Some keep the user's colour while the microphone is open.
        float assistant = u.assistant * (n % 5 == 0 ? 1 - .92 * u.user : 1);
        colours = float2(smoothstep(.0, .8, u.user * 1.3 - .3 * hash(n)), smoothstep(.0, .8, assistant * 1.3 - .3 * hash(n)));
    } else if (n < ballThreads + voiceThreads) {
        path = voiceThread(n - ballThreads, s, u, isUser);
        colours = float2(1, 1 - isUser);
    } else {
        path = flightThread(n - ballThreads - voiceThreads, s, u, isUser);
        colours = float2(1, 1 - isUser);
    }
    return path;
}

vertex Thread orbThread(uint index [[vertex_id]], uint number [[instance_id]], constant OrbUniforms& u [[buffer(0)]]) {
    int n = number;
    float s = float(index / 2) / (threadPoints - 1), side = float(index & 1) * 2 - 1;
    float2 colours;
    Path path = threadPath(n, s - .005, u, colours), next = threadPath(n, s + .005, u, colours);
    float3 middle = (path.place + next.place) / 2, tangent = normalize(next.place - path.place + 1e-6);

    // What is said and what happens moves the free threads too.
    float r = length(middle.xy);
    float2 voice = voices(min(r, 1.4), u);
    float push = 1 + bulge(middle.xy, voice, u) * .8 + .14 * shock(r, u);
    float near = middle.z, perspective = 1 / (1 - near * .15);
    float2 along = normalize(tangent.xy + 1e-5), away = float2(-along.y, along.x);
    float2 place = middle.xy * push * perspective + u.pull * (1 + .25 * near);

    Thread out;
    // One in four is a band of several threads, that twists on its way.
    float h = hash(n + 503), size = n < ballThreads + voiceThreads ? .0042 + .0046 * h : .0060;
    out.threads = n < ballThreads && n % 4 == 1 ? 3 + floor(h * 2) : 1;
    out.facing = 1;
    if (out.threads > 1) {
        float3 out3 = normalize(middle), flat = cross(tangent, out3);
        float twist = sin(s * 5 + h * 40 + u.flow * .35) * 1.1;
        out.facing = dot(float3(away, 0), flat * cos(twist) + out3 * sin(twist));
        size = max(size, out.threads * .0062 * abs(out.facing) * smoothstep(0.0, .30, s) * smoothstep(1.0, .70, s));
    }
    // Near threads are thick and bright, far ones thin and dim.
    float close = smoothstep(-1.2, 1.5, near);
    size *= mix(.55, 1.7, close);

    // Threads far from the ball are out of focus. None gets thinner than a pixel: it gets lighter.
    float pixel = margin * 2 / u.size.y;
    out.width = max(size, pixel * .62);
    out.blur = pixel * .8 + .030 * smoothstep(.30, 1.7, abs(near - .45));
    out.reach = out.width + out.blur + (n < ballThreads ? .036 : .060) * (.35 + saturate(path.heat));
    out.off = side * out.reach;
    out.position = float4((place + away * out.off) / margin, 0, 1);
    out.depth = near;
    // A thread that comes straight at the eye would end in a hook.
    out.fade = path.fade * size / (out.width + out.blur * .45) * smoothstep(.10, .45, length(tangent.xy));
    // The words under the ball stay readable. Only a message goes through them.
    if (n < ballThreads + voiceThreads) out.fade *= mix(1.0, .04, smoothstep(-1.04, -1.26, place.y));
    out.heat = path.heat;
    out.tangent = tangent;
    out.colours = colours;
    return out;
}

// `side` is -1 for the threads behind the ball, 1 for those in front.
fragment float4 orbThreadSilk(Thread in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant float& side [[buffer(1)]]) {
    if (in.depth * side < 0 || in.fade < .004) discard_fragment();
    float off = abs(in.off), part = off / in.reach;
    float line = smoothstep(in.width + in.blur, max(0.0, in.width - in.blur), off);
    float glow = exp(-part * part * 5.5) - .004;

    Silk silk = dye(in.colours.x, in.colours.y, u.dark);
    float3 halfway = normalize(lightFrom(u) + float3(0, 0, 1));
    float slope = dot(in.tangent, halfway), across = max(0.0, 1 - slope * slope);
    float shine = pow(across, 30.0) * .55 + pow(across, 6.0) * .15;
    float3 light = silk.base * (.55 + .45 * across) + silk.sheen * shine;
    if (in.threads > 1) {
        float inBand = in.off / in.width * in.threads / 2, fine = in.blur * in.threads / in.width;
        float gap = smoothstep(.22, .50, abs(fract(inBand + in.threads / 2) - .5)) * (1 - smoothstep(.5, 1.8, fine));
        light = silk.base * (.35 + .65 * abs(in.facing)) + silk.sheen * shine * (.4 + 1.1 * abs(in.facing));
        light *= 1 - .75 * gap;
        line *= 1 - .55 * gap;
    }
    light *= mix(.20, 1.1, smoothstep(-1.2, 1.1, in.depth)) * mix(.54, 1.0, u.dark);
    light += silk.glow * in.heat * (1.1 - .5 * part);
    float aura = glow * (.06 + .42 * saturate(in.heat)) * (1 - line);
    float alpha = line + aura * mix(.9, .35, u.dark);
    return float4(toScreen(light) * line + toScreen(silk.glow) * aura, alpha) * in.fade;
}

// MARK: The ball

fragment float4 orbBall(Corner in [[stage_in]], constant OrbUniforms& u [[buffer(0)]], constant Skein* skeins [[buffer(1)]]) {
    float2 p = in.point - u.pull;
    float pixel = margin * 2 / u.size.y;
    // The ball gets longer towards the finger that pulls it.
    float pulled = length(u.pull);
    if (pulled > .001) {
        float2 to = u.pull / pulled;
        p += to * dot(p, to) * (1 / (1 + pulled * .55) - 1) + float2(-to.y, to.x) * dot(p, float2(-to.y, to.x)) * pulled * .35;
    }
    // Its threads sink under the finger.
    float2 fromTouch = in.point - u.touch;
    float dent = u.press * exp(-dot(fromTouch, fromTouch) * 5.5);
    p += fromTouch * dent * .30;
    // A slack ball sags.
    p = float2(p.x * (1 - .05 * u.slack), p.y * (1 + .10 * u.slack) + .06 * u.slack);

    float far = length(p);
    float2 voice = voices(far, u) * float2(u.live);
    float level = max(voice.x, voice.y), wave = shock(far, u);
    p /= 1 + bulge(p, voice, u);
    p -= normalize(p + 1e-5) * wave * .085 * smoothstep(0.0, .3, far);
    float r = length(p), rr = dot(p, p);
    if (r > 1.12) discard_fragment();

    float moving = level * u.motion;
    float lamp = .05 * u.live + .24 * max(u.user, u.assistant) + 1.25 * level + .20 * u.acting + .95 * u.unwind
        + 1.4 * u.flash * exp(-r * .8) + 1.2 * wave;
    float3x3 roll = rolled(u);
    float3 light = roll * lightFrom(u), halfway = normalize(light + roll * float3(0, 0, 1));
    float3 color = 0;
    float alpha = 0, shadow = 1;

    // The skeins, from the outside in.
    for (int i = 0; i < skeinCount && alpha < .985; i++) {
        float n = i, h1 = hash(n + 1), h2 = hash(n + 7), h3 = hash(n + 13);
        float radius = skeins[i].axis.w + moving * .035 * h2;
        if (rr > radius * radius) continue;
        float3 axis = skeins[i].axis.xyz, start = skeins[i].start.xyz, seen = float3(p, sqrt(radius * radius - rr)) / radius;
        float3 q = roll * seen;
        float along = atan2(dot(q, cross(axis, start)), dot(q, start)), across = dot(q, axis);
        float turned = along / 6.2832 + .5;
        // The threads of a skein fly away one after the other, the outer skeins first.
        float gone = smoothstep(n * .035, n * .035 + .48, u.unwind) * (i < 11 ? 1.0 : .45);
        // The voice runs along the threads, and slack ones hang.
        across += moving * .020 * sin(along * 7 + u.flow * 2.3 + n * 2.1) + .012 * sin(along * 2 + u.flow * .25 + n)
            + u.slack * .10 * sin(along * 2 + n * 1.7);
        float width = skeins[i].start.w * (1 - .35 * gone);
        float blur = pixel / max(seen.z, .10);
        const float density = 36;
        // The voice pushes the threads together, six by six, and opens slits between them.
        float bundle = across * density / 6 + .5, open = floor(bundle);
        float slit = .85 * level * (.35 + .65 * u.motion) * hash(open + n * 5.3)
            * smoothstep(-.2, .9, sin(along * 2 + open * 2.3 + n * 1.7 + u.flow * .35)) * smoothstep(.02, .45, seen.z);
        float inBundle = (fract(bundle) - .5) / (1 - slit);
        float threads = (open + inBundle) * 6 + .001, inThread = fract(threads) - .5, yarn = floor(threads);
        float key = yarn * 1.7 + n * 37, hs = hash(key);
        // Too thin to draw, on a small orb and near its edge.
        float fine = 1 - smoothstep(.30, .95, blur * density);
        // The threads touch each other: only a slack or unwound ball lets see through them.
        float body = .75 - (.33 * u.slack + .48 * gone) * (.4 + .9 * hs) * smoothstep(.02, .55, seen.z);
        float strand = mix(body * 2, smoothstep(body + blur * density * .75, body - blur * density * .75, abs(inThread)), fine);
        strand *= smoothstep(.5 + blur * density / 3, .5, abs(inBundle));
        // Whole threads leave the band at its edge.
        float place = abs(mix(across, (yarn + .5) / density, fine)) + .020 * (hs - .5) + .012 * sin(along * 2 + key);
        float soft = max(blur * 1.5, .010 * fine), edge = smoothstep(width + soft, width - soft, place);
        edge *= smoothstep(gone * 1.15 - .15, gone * 1.15, turned + .12 * hs * gone + .001);
        // A band is thinner at its edges, or it would make a step on the outline of the ball.
        float cover = edge * strand * saturate((radius - .010 * smoothstep(.3, 1.0, abs(across) / width) - r) / (pixel * 1.6));
        if (cover < .002) continue;

        float height = inThread / clamp(body, .1, .5);
        float3 normal = normalize(q + axis * height * .95 * fine);
        float3 tangent = normalize(cross(axis, q) + axis * .26 * (hs - .5) + q * .05 * sin(along * 11 + key));
        float lit = saturate(dot(normal, light) * .68 + .30);
        // Silk shines across its threads.
        float slope = dot(tangent, halfway), across2 = max(0.0, 1 - slope * slope);
        float shine = (pow(across2, 70.0) * .95 + pow(across2, 9.0) * .20) * saturate(dot(q, light) * 1.3 + .25);

        // A colour is wound over the one before, skein after skein, with a bright end.
        float order = n / skeinCount * .5, ragged = .34 * hs;
        float user = (u.user - order) * 2.6 - ragged, assistant = (u.assistant - order) * 2.6 - ragged;
        float end = max(exp(-abs(user - turned) * 26) * step(.001, u.user) * step(u.user, .999),
                        exp(-abs(assistant - turned) * 26) * step(.001, u.assistant) * step(u.assistant, .999));
        user = smoothstep(turned - .012, turned + .012, user);
        assistant = smoothstep(turned - .012, turned + .012, assistant);
        // A few threads keep the user's colour while the microphone is open and the assistant speaks.
        if (i < 4 && abs(yarn - .5) < 1) { assistant *= 1 - u.user; end *= 1 - u.user * u.assistant; }
        // A thread of T3 that waits for the user, or that runs, is one of the threads of the ball.
        float quiet = (1 - u.user) * (1 - u.assistant), marked = step(abs(yarn), .5);
        float run = end * 1.3;
        float waiting = marked * saturate(u.waiting - i / 2) * quiet, running = waiting;
        if (i % 2 == 0) { running = 0; } else { waiting = 0; running = marked * saturate(u.running - i / 2) * quiet; }
        user = max(user, waiting);
        if (running > .01) {
            float part = fract(turned - u.time * .11 + h3);
            assistant = max(assistant, running);
            run += running * (.22 + pow(part, 7.0) * 1.2 * smoothstep(1.0, .97, part));
        }
        // Light travels along some threads: slowly at rest, in showers while the assistant works.
        if (hs > .80) {
            float part = fract(turned - u.time * .045 * (.6 + hs) + hash(key + 5));
            run += (1 - u.live) * .75 * pow(part, 12.0) * smoothstep(1.0, .97, part) * u.motion;
        }
        if (u.acting > .01 && hs > .62) {
            float part = fract(turned - u.flow * .15 * (.8 + .5 * hs) + hash(key + 5));
            run += u.acting * pow(part, 6.0) * 2.1 * smoothstep(1.0, .985, part);
        }

        Silk silk = dye(user, assistant, u.dark);
        float3 k = mix(silk.shade, silk.base * (.80 + .40 * hash(key + 2)), lit) + silk.sheen * shine * (.45 + .9 * hash(key + 3));
        k *= mix(.34, 1.0, smoothstep(0.0, .55, seen.z));
        k *= mix(1.0, .42, smoothstep(.35, 1.0, abs(height)) * fine);
        k *= shadow * (1 - .20 * saturate(lamp * .8)) * (1 - .35 * dent);
        // The light inside falls on the deep threads, and hardly comes through the outer ones.
        k += silk.glow * lamp * (.10 + .30 * lit + .60 * smoothstep(.45, 1.0, abs(height)) * fine)
            * (.10 + 1.25 * smoothstep(0.0, 9.0, n)) * (.25 + .75 * seen.z);
        k += silk.glow * run * (.6 + .6 * seen.z);
        color += (1 - alpha) * cover * k;
        alpha += (1 - alpha) * cover;
        shadow *= 1 - .50 * smoothstep(width + .13, width, abs(across)) * (1 - edge);
    }

    // The core: dark when nobody speaks, and lit from the middle by a voice. It is wound too: each of
    // its bands covers a part of the next one.
    Silk silk = dye(u.user, u.assistant, u.dark);
    float core = .985 - .42 * u.unwind, disc = smoothstep(core + pixel, core - pixel * 2, r);
    float heart = exp(-rr * mix(2.6, 6.0, saturate(u.unwind)));
    // An ember of light stays in it when nobody speaks.
    float ember = (.13 + .05 * sin(u.time * 1.5)) * (1 - .8 * u.slack);
    float3 inside = roll * float3(p, sqrt(max(0.0, core * core - rr))) / core;
    float across = 0, relief = 1;
    for (int i = 0; i < 6; i++) {
        float turn = i * 2.4 + u.spin * .5, high = 1 - (i + .5) / 3, ring = sqrt(1 - high * high);
        across = dot(inside, float3(cos(turn) * ring, high, sin(turn) * ring));
        if (abs(across) < .22) { relief = .55 + .45 * smoothstep(.22, .15, abs(across)); break; }
    }
    float wound = mix(1.0, .45 + .55 * abs(sin(across * 75)), 1 - smoothstep(.010, .022, pixel / core)) * relief;
    float3 lit = mix(silk.glow * float3(.75, .55, .40), silk.glow * 1.3, heart);
    color += (1 - alpha) * disc * (silk.shade * .35 * shadow
        + lit * (lamp + ember) * (.25 + 1.6 * heart) * (.25 + .75 * shadow)) * wound;
    alpha += (1 - alpha) * disc;

    color *= (1 - .27 * u.slack) / max(alpha, 1e-3);
    return float4(toScreen(color), 1) * alpha;
}
