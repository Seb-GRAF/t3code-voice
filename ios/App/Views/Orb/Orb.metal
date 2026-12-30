// The orb: a ball wound from silk threads, like the threads of T3. Undyed when nobody speaks, it
// is wound with the colour of who has the floor. During a call one belt of it keeps the user's
// colour: dull while their microphone is closed, bright while it is open. A voice crosses the ball
// as rings, parts its threads and lets the light out: the assistant's from the centre outwards,
// the user's from outside inwards.
//
// Five layers: the light around the ball, the free threads behind it, the ball, the free threads
// in front, and the threads of T3, each a knot in orbit at the end of its own thread. Places are
// in radiuses of the ball, from its centre.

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
constant int skeinCount = 15;

struct Silk { float3 shade, base, sheen, glow; };

static float hash(float n) { return fract(sin(n * 127.1 + 3.7) * 43758.5453); }

// Each skein has its own tone of the dye, from -1 to 1.
static Silk dye(float user, float assistant, float tone, constant OrbUniforms& u) {
    float cool = saturate(-tone) * .75, warm = saturate(tone) * .75;
    float3 pearl = mix(mix(float3(.80, .70, .57), float3(.63, .60, .69), cool), float3(.92, .70, .47), warm);
    Silk raw = {pearl * float3(.17, .13, .125), pearl, float3(1.0, .95, .87), float3(1.0, .72, .42)};
    if (u.dark < .5) {
        raw.shade = pearl * float3(.46, .40, .37);
        raw.base = pearl * 1.24;
    }
    raw.base = mix(raw.base, float3(dot(raw.base, float3(.30, .52, .18))) * .52, u.slack * .8);
    Silk amber = {mix(float3(.17, .012, .004), float3(.26, .040, .002), warm),
                  mix(mix(float3(.93, .150, .014), float3(.80, .085, .012), cool), float3(1.0, .33, .030), warm),
                  float3(1.0, .76, .40), float3(1.0, .40, .045)};
    Silk sea = {mix(float3(.001, .024, .055), float3(.000, .040, .046), warm),
                mix(mix(float3(.006, .215, .255), float3(.012, .110, .270), cool), float3(.010, .310, .235), warm),
                float3(.52, 1.0, .92), float3(.10, 1.0, .84)};
    return {mix(mix(raw.shade, amber.shade, user), sea.shade, assistant),
            mix(mix(raw.base, amber.base, user), sea.base, assistant),
            mix(mix(raw.sheen, amber.sheen, user), sea.sheen, assistant),
            mix(mix(raw.glow, amber.glow, user), sea.glow, assistant)};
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
    float power = .03 * u.live + .06 * max(u.user, u.assistant) + .56 * level + .10 * u.acting + .16 * u.unwind + .45 * u.flash;
    // By day a wide glow would only be haze.
    float off = max(0.0, r - edge), wide = mix(.12, .38, u.dark);
    float halo = ((1 - wide) * exp(-off * mix(6.5, 5.5, u.dark)) + wide * exp(-off * 1.9)) * power * fade * mix(.75, 1.0, u.dark);
    Silk silk = dye(u.user, u.assistant, 0, u);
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

// A thread of the ball that leaves it: when a call starts, while the assistant works, and on a
// loud syllable.
static Path ballThread(int n, float s, constant OrbUniforms& u) {
    float h1 = hash(n + 41), h2 = hash(n + 97), h3 = hash(n + 151), h4 = hash(n + 211);
    float y = 1 - 2 * (n + .5) / ballThreads, ring = sqrt(1 - y * y), around = n * 2.39996;
    float drift = u.time * .10 * (h1 - .5) + u.spin * .35 * (h2 - .5);
    // It never turns in a plane seen from the side, where it would look like a needle.
    float deep = sin(around + drift) * ring;
    float3 axis = normalize(float3(cos(around + drift) * ring, y, sqrt(deep * deep + .14)));
    // While the assistant works, half of the threads gather on three rings that turn around the
    // ball like those of a gyroscope, and run after each other.
    int orbit = n / 2 % 3;
    float works = n % 2 == 0 ? smoothstep(h2 * .5, h2 * .5 + .5, u.acting) : 0;
    float lean = orbit * 2.0944 + u.time * (orbit % 2 == 0 ? .55 : -.42);
    axis = normalize(mix(axis, float3(.86 * cos(lean), .86 * sin(lean), .52), works));
    // While a call starts, they all whirl around the same axis, which wanders.
    float flies = smoothstep(h1 * .5, h1 * .5 + .5, u.unwind), whirl = u.time * .9;
    axis = normalize(mix(axis, normalize(float3(.42 * sin(whirl), .80, .55 + .20 * cos(whirl)) + .55 * (float3(h1, h2, h4) - .5)), flies));
    float3 a = normalize(cross(axis, abs(axis.y) < .9 ? float3(0, 1, 0) : float3(1, 0, 0))), b = cross(axis, a);

    float breath = 1 + .16 * sin(u.time * 4.2 - h3 * 3);
    float lift = flies * (.12 + .66 * h3) * breath + works * (.13 + .075 * orbit + .018 * h3);
    // The more a thread lifts, the shorter the part of it that leaves the ball.
    float whipped = 0, loosened = lift;
    for (int i = 0; i < 4; i++) {
        float4 whip = u.whips[i];
        if (whip.y > .7 || hash(n * 3.7 + whip.x * 11.3) > .15) continue;
        // One end holds, the other is thrown out, and its tip comes late.
        float age = max(0.0, whip.y - .09 * s);
        float strike = smoothstep(0.0, .07, age) * exp(-max(0.0, age - .07) * 6.5) * whip.z;
        whipped = max(whipped, strike);
        lift += strike * (whip.w > .5 ? .50 : .34) * (.5 + h4) * s * s;
        loosened += smoothstep(0.0, .05, whip.y) * smoothstep(.7, .4, whip.y);
    }
    lift = lift * u.motion + u.slack * (.02 + .26 * h3 * h1);

    float direction = n % 3 == 0 ? -1 : 1;
    float span = mix(.95, .34 + .40 * h1, saturate(lift * 2.5 * (flies + works)));
    span = mix(span, .16 + .10 * h1, max(saturate(loosened) * (1 - flies), whipped));
    float goes = direction * (u.spin * (.7 + 1.9 * h2) + .2 * u.flow * h3);
    float runs = u.spin * (2.6 - .35 * orbit) * (orbit % 2 == 0 ? 1 : -1);
    float angle = 6.2832 * ((s - .5) * mix(span, .16 + .12 * h1, works) * (orbit % 2 == 0 ? 1 : mix(1, -1, step(.5, works))) + mix(h4, float(n / 6) / 9, works))
        + mix(goes, runs, works);
    float free = 1 - works;
    float radius = .975 - .20 * u.unwind + lift * (1 + .10 * free * sin(angle * 2 + u.flow * .8 + n));
    float3 place = (a * cos(angle) + b * sin(angle)) * radius
        + axis * lift * .42 * free * sin(angle * 1.5 + n + u.time * .8);
    // Slack threads hang.
    float hang = (s - .5) * 2;
    place.y -= u.slack * h3 * .42 * hang * hang;
    float head = fract(s * .9 - u.flow * (.10 + .10 * h2) * direction + h3);
    float spark = pow(head, 9.0) * smoothstep(1.0, .97, head) * flies + 1.0 * works * pow(s, 5.0);
    return {place, saturate(lift * 8) * smoothstep(0.0, .16, s) * smoothstep(1.0, mix(.84, .96, works), s) * mix(1.0, .1 + .9 * s, works),
            spark * 2.2 + whipped * .5};
}

// The voices outside the ball, as loops of silk close to it: the assistant's lift off, the user's
// are wound in.
static Path voiceThread(int n, float s, constant OrbUniforms& u, thread float& isUser) {
    isUser = n % 2;
    float cycle = u.time * 1.5 + hash(n + 311), life = fract(cycle), birth = floor(cycle) * 7 + n;
    float h1 = hash(birth), h2 = hash(birth + 19), h3 = hash(birth + 43);
    float voice = heard(isUser > .5 ? u.userVoice : u.assistantVoice, life * .5, u.voiceAge);
    float out = isUser > .5 ? 1 - life : life;
    // Nearly facing the eye, so that the loop follows the outline of the ball.
    float3 axis = normalize(float3((h1 - .5) * .9, (h2 - .5) * .9, 1));
    float3 a = normalize(cross(axis, float3(0, 1, 0))), b = cross(axis, a);
    float angle = h3 * 6.2832 + s * (1.1 + 1.3 * h2) + life * .9;
    float radius = 1.02 + (.07 + .24 * h3) * pow(out, isUser > .5 ? 1.0 : .7);
    return {(a * cos(angle) + b * sin(angle)) * radius,
            smoothstep(.20, .65, voice) * sin(life * M_PI_F) * pow(saturate(sin(s * M_PI_F)), 1.5) * u.motion, .15 + .45 * voice};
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
    float h = hash(n + 503), size = n < ballThreads + voiceThreads ? .0034 + .0036 * h : .0060;
    out.threads = n < ballThreads && n % 4 == 1 ? 3 + floor(h * 2) : 1;
    out.facing = 1;
    if (out.threads > 1) {
        float3 out3 = normalize(middle), flat = cross(tangent, out3);
        float twist = sin(s * 5 + h * 40 + u.flow * .35) * 1.1;
        out.facing = dot(float3(away, 0), flat * cos(twist) + out3 * sin(twist));
        size = max(size, out.threads * .0050 * abs(out.facing) * smoothstep(0.0, .30, s) * smoothstep(1.0, .70, s));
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

    Silk silk = dye(in.colours.x, in.colours.y, 0, u);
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
    float2 outwards = p / max(far, 1e-4), voice = voices(far, u) * u.live;
    float level = max(voice.x, voice.y), wave = shock(far, u);
    // Each syllable is a ring that crosses the ball: it lifts the threads, and they lean on its sides.
    float2 ahead = voices(far + .07, u), behind = voices(max(far - .07, 0.0), u);
    float leans = (ahead.x + ahead.y - behind.x - behind.y) * u.live * u.motion * smoothstep(0.0, .25, far);
    p /= 1 + bulge(p, voice, u);
    p -= outwards * (wave * .085 + leans * .030) * smoothstep(0.0, .3, far);
    float r = length(p), rr = dot(p, p);
    if (r > 1.12) discard_fragment();

    float moving = level * u.motion;
    float lamp = .05 * u.live + .22 * max(u.user, u.assistant) + 1.25 * level + .20 * u.acting + .95 * u.unwind
        + 1.4 * u.flash * exp(-r * .8) + 1.2 * wave;
    float3 light = lightFrom(u), eye = u.turned * float3(0, 0, 1), push = u.turned * float3(outwards, 0) * (leans * 1.1 + wave * .5);
    float3 key = u.turned * light, halfway = normalize(key + eye);
    float2 behindLight = normalize(float2(-light.x, -light.y * .8));
    float dayRim = mix(.35, 1.0, u.dark);
    float3 color = 0;
    float alpha = 0, shadow = 1;

    // The skeins, from the outside in.
    for (int i = 0; i < skeinCount && alpha < .985; i++) {
        float n = i, h2 = hash(n + 7), radius = skeins[i].axis.w + moving * .035 * h2;
        if (rr > radius * radius) continue;
        float3 axis = skeins[i].axis.xyz, start = skeins[i].start.xyz, seen = float3(p, sqrt(radius * radius - rr)) / radius;
        float3 q = u.turned * seen;
        float across = dot(q, axis), width = skeins[i].start.w;
        // Neither the band nor its shadow is here.
        if (abs(across) > width + .22) continue;
        float along = atan2(dot(q, cross(axis, start)), dot(q, start)), turned = along / 6.2832 + .5;
        // The threads of a skein fly away one after the other, the outer skeins first.
        float gone = smoothstep(n * .035, n * .035 + .48, u.unwind) ;
        // Its loose end is a point.
        width *= (1 - .35 * gone) * mix(1.0, sqrt(saturate((turned - gone * 1.4 + .15) * 2.6)), saturate(gone * 6));
        // The voice runs along the threads, and slack ones hang.
        across += moving * .020 * sin(along * 7 + u.flow * 2.3 + n * 2.1) + .012 * sin(along * 2 + u.flow * .25 + n)
            + u.slack * .10 * sin(along * 2 + n * 1.7);
        float blur = pixel / max(seen.z, .10);
        const float density = 60, inOne = 8;
        // The voice pushes the threads together, eight by eight, and opens slits between them.
        float bundle = across * density / inOne + .5, open = floor(bundle);
        float slit = .85 * level * (.35 + .65 * u.motion) * hash(open + n * 5.3)
            * smoothstep(-.2, .9, sin(along * 2 + open * 2.3 + n * 1.7 + u.flow * .35)) * smoothstep(.02, .45, seen.z);
        float inBundle = (fract(bundle) - .5) / (1 - slit);
        float threads = (open + inBundle) * inOne + .001, inThread = fract(threads) - .5, yarn = floor(threads);
        float number = yarn * 1.7 + n * 37, hs = hash(number);
        // Too thin to draw, on a small orb and near its edge.
        float fine = 1 - smoothstep(.30, .95, blur * density);
        // The threads touch each other: only a slack or unwound ball lets see through them.
        float body = .75 - (.33 * u.slack + .48 * gone) * (.4 + .9 * hs) * smoothstep(.02, .55, seen.z);
        float strand = mix(min(1.0, body * 2), smoothstep(body + blur * density * .75, body - blur * density * .75, abs(inThread)), fine);
        strand *= smoothstep(.5 + blur * density / 4, .5, abs(inBundle));
        // Whole threads leave the band at its edge.
        float place = abs(mix(across, (yarn + .5) / density, fine)) + .016 * (hs - .5) + .012 * sin(along * 2 + number);
        float soft = max(blur * 1.5, .008 * fine), edge = smoothstep(width + soft, width - soft, place);
        edge *= smoothstep(gone * 1.4 - .15, gone * 1.4, turned + .40 * (hs - .5) * gone + .001);
        // A band is thinner at its edges, or it would make a step on the outline of the ball.
        float cover = edge * strand * saturate((radius - .010 * smoothstep(.3, 1.0, abs(across) / width) - r) / (pixel * 1.6));
        if (cover > .002) {
            // Round without a sharp edge, or the lines would shimmer against the pixels.
            float inside = clamp(inThread / clamp(body, .1, .5), -1.0, 1.0) * M_PI_F, valley = (.5 - .5 * cos(inside)) * fine;
            // A band is a little round too, so that the light turns over it.
            float3 normal = normalize(q + axis * (sin(inside) * .42 * fine + across / width * .30) + push);
            float3 tangent = normalize(cross(axis, q) + axis * (.20 * (hs - .5) + .10 * sin(along * 3 + number)) + q * .05 * sin(along * 11 + number));
            float lit = smoothstep(-.45, 1.05, dot(normal, key));
            // Silk shines across its threads: a wide satin light, and a narrow one that breaks into glints.
            float slope = dot(tangent, halfway), satin = max(0.0, 1 - slope * slope);
            float faces = saturate(dot(normal, key) * 1.25 + .20);
            float shine = (pow(satin, 90.0) * (.35 + 1.25 * hs * hs) + pow(satin, 11.0) * .26) * faces;

            // A colour is wound over the one before, skein after skein, with a bright end.
            float order = n / skeinCount * .5, ragged = .34 * hs;
            float user = (u.user - order) * 2.6 - ragged, assistant = (u.assistant - order) * 2.6 - ragged;
            float end = max(exp(-abs(user - turned) * 26) * step(.001, u.user) * step(u.user, .999),
                            exp(-abs(assistant - turned) * 26) * step(.001, u.assistant) * step(u.assistant, .999));
            user = smoothstep(turned - .012, turned + .012, user);
            assistant = smoothstep(turned - .012, turned + .012, assistant);
            float run = end * 1.3, belt = 0;
            // The belt.
            if (i == 0) {
                user = max(user, smoothstep(turned - .012, turned + .012, u.live * 1.4 - ragged));
                assistant = 0;
                end = 0;
                belt = user;
                run = u.user * (.10 + .55 * voice.x);
            }
            // Light travels along some threads: slowly at rest, in showers while the assistant works.
            if (hs > .84) {
                float part = fract(turned - u.time * .045 * (.6 + hs) + hash(number + 5));
                run += (1 - u.live) * .55 * pow(part, 14.0) * smoothstep(1.0, .97, part) * u.motion;
            }
            if (u.acting > .01 && hs > .74) {
                float part = fract(turned - u.flow * .15 * (.8 + .5 * hs) + hash(number + 5));
                run += u.acting * pow(part, 8.0) * 1.9 * smoothstep(1.0, .985, part) * (1 - belt);
            }

            Silk silk = dye(user, assistant, hash(n + 23) * 2 - 1, u);
            float3 dyed = silk.base * (.86 + .28 * hash(number + 2));
            // A closed microphone leaves its belt without light.
            float dull = belt * (1 - u.user);
            dyed *= 1 - .30 * dull;
            float3 k = mix(silk.shade, dyed, lit * (.55 + .45 * lit)) + silk.sheen * shine * (.75 - .30 * dull);
            // Undyed silk has the colours of a pearl.
            float undyed = (1 - user) * (1 - assistant) * (1 - u.slack);
            k += undyed * faces * pow(satin, 5.0) * .085 * cos(6.2832 * (slope * 1.3 + seen.z * .8 + float3(.02, .36, .68)));
            k *= mix(.42, 1.0, smoothstep(0.0, .60, seen.z));
            // The light behind the ball catches the silk on its edge.
            float rim = pow(1 - seen.z, 3.2) * saturate(dot(seen.xy, behindLight) * 1.1 + .15);
            k += mix(silk.base, silk.sheen, .35) * rim * .55 * dayRim;
            k *= 1 - .58 * valley * valley;
            k *= shadow * (1 - .20 * saturate(lamp * .8)) * (1 - .35 * dent);
            // The light inside falls on the deep threads, and hardly comes through the outer ones.
            k += silk.glow * lamp * (.10 + .30 * lit + .60 * valley * valley)
                * (.10 + 1.25 * smoothstep(0.0, 9.0, n)) * (.25 + .75 * seen.z) * (1 - .8 * dull);
            k += silk.glow * run * (.6 + .6 * seen.z);
            color += (1 - alpha) * cover * k;
            alpha += (1 - alpha) * cover;
        }
        // A band lies on those under it, and its shadow falls away from the light.
        float side = across - dot(axis, key) * -.045;
        shadow *= 1 - .62 * smoothstep(width + .13, width - .02, abs(side)) * (1 - edge) * (1 - gone);
    }

    // The core: dark when nobody speaks, and lit from the middle by a voice. It is wound too: each of
    // its bands covers a part of the next one.
    Silk silk = dye(u.user, u.assistant, 0, u);
    // Once unwound, it is only light.
    float core = .985 - .42 * u.unwind, disc = smoothstep(core + pixel, core - pixel * 2 - .40 * u.unwind, r);
    float heart = exp(-rr * mix(2.6, 6.0, saturate(u.unwind)));
    // An ember of light stays in it when nobody speaks.
    float ember = (.13 + .05 * sin(u.time * 1.5)) * (1 - .8 * u.slack);
    float3 seen = float3(p, sqrt(max(0.0, core * core - rr))) / core, inside = u.turned * seen;
    float across = 0, relief = 1, satin = 0;
    for (int i = 0; i < 6; i++) {
        float turn = i * 2.4 + u.spin * .5, high = 1 - (i + .5) / 3, ring = sqrt(1 - high * high);
        float3 axis = float3(cos(turn) * ring, high, sin(turn) * ring);
        across = dot(inside, axis);
        if (abs(across) < .22) {
            float slope = dot(normalize(cross(axis, inside)), halfway);
            satin = pow(max(0.0, 1 - slope * slope), 14.0);
            relief = .55 + .45 * smoothstep(.22, .15, abs(across));
            break;
        }
    }
    float wound = mix(mix(1.0, .50 + .50 * abs(sin(across * 95)), 1 - smoothstep(.008, .018, pixel / core)) * relief, 1.0, u.unwind);
    float3 lit = mix(silk.glow * float3(.75, .55, .40), silk.glow * 1.3, heart);
    float falls = smoothstep(-.3, 1.0, dot(inside, key));
    color += (1 - alpha) * disc * ((mix(silk.shade * .6, silk.base * .62, falls) + silk.sheen * satin * .20 * falls) * shadow * (1 - .8 * u.unwind)
        + lit * (lamp + ember) * (.25 + 1.6 * heart) * (.25 + .75 * shadow)) * wound;
    alpha += (1 - alpha) * disc;

    color /= max(alpha, 1e-3);
    return float4(toScreen(color), 1) * alpha;
}

// MARK: The threads of T3

struct KnotPoint {
    float4 position [[position]];
    float off, reach;
    float width, fade, heat;
    float3 tangent;
    float waits [[flat]];
};

constant int knotPoints = 128;

// The loop of a thread in the lists: `KnotLoop` in Knot.swift.
static float2 knotLoop(Knot knot, float s) {
    float angle = s * 6.2832, slow = knot.slow * angle, fast = knot.fast * angle;
    float2 p = float2(sin(slow + knot.lean) + knot.depth * sin(fast - knot.lean),
                      (knot.depth * cos(fast - knot.lean) - cos(slow + knot.lean)) * knot.height) / (1 + knot.depth);
    float c = cos(knot.lean), d = sin(knot.lean);
    return float2(p.x * c + p.y * d, p.y * c - p.x * d);
}

// The thread it is tied with: it leaves the ball along its surface, and goes on as the loop.
static float2 knotTie(Knot knot, float s, constant OrbUniforms& u) {
    float2 at = knot.place + knotLoop(knot, 0) * knot.size;
    float reach = length(at), from = .95 + bulge(knot.place, voices(1, u), u);
    float angle = atan2(at.y, at.x) - (1 - s) * (1 - s * .35) * .95;
    float2 on = float2(cos(angle), sin(angle)) * mix(from, reach, pow(s, 2.2));
    return mix(on, at, smoothstep(.55, 1.0, s)) + u.pull * (1 - s);
}

vertex KnotPoint orbKnot(uint index [[vertex_id]], uint number [[instance_id]], constant OrbUniforms& u [[buffer(0)]], constant Knot* knots [[buffer(1)]]) {
    Knot knot = knots[number / 2];
    bool isTie = number % 2 == 0;
    float s = float(index / 2) / (knotPoints - 1), side = float(index & 1) * 2 - 1;
    float2 one, two;
    if (isTie) {
        one = knotTie(knot, s - .004, u);
        two = knotTie(knot, s + .004, u);
    } else {
        // It ties itself while it leaves the ball.
        float drawn = s * saturate(knot.grown * 1.25 - .25);
        one = knot.place + knotLoop(knot, drawn - .002) * knot.size;
        two = knot.place + knotLoop(knot, drawn + .002) * knot.size;
    }
    float2 along = normalize(two - one + 1e-6), away = float2(-along.y, along.x);
    float pixel = margin * 2 / u.size.y;
    // Light runs to the ball from the thread that works, and stays on the one that waits.
    float part = isTie ? fract(-s - knot.light * 1.4) : fract(s * 2 - knot.light);
    float runs = pow(part, isTie ? 5.0 : 3.5) * smoothstep(1.0, .94, part);
    KnotPoint out;
    out.width = isTie ? mix(.0034, .0052, 1 - s) : .0066 * saturate(knot.grown * 2);
    out.heat = mix(runs * 1.25, .16 + .20 * (.5 + .5 * sin(u.time * 2.6)), knot.waits);
    out.reach = out.width + pixel * 1.5 + (isTie ? .018 : .026) * (.4 + out.heat);
    out.off = side * out.reach;
    out.position = float4(((one + two) / 2 + away * out.off) / margin, 0, 1);
    out.fade = saturate(knot.grown * 4) * (isTie ? smoothstep(0.0, .22, s) * (.45 + .55 * max(runs, knot.waits * .4)) : 1);
    out.tangent = float3(along, 0);
    out.waits = knot.waits;
    return out;
}

fragment float4 orbKnotSilk(KnotPoint in [[stage_in]], constant OrbUniforms& u [[buffer(0)]]) {
    float pixel = margin * 2 / u.size.y, off = abs(in.off), part = off / in.reach;
    float line = smoothstep(in.width + pixel * .8, max(0.0, in.width - pixel * .8), off);
    Silk silk = dye(1, 1 - in.waits, .3, u);
    float slope = dot(in.tangent, normalize(lightFrom(u) + float3(0, 0, 1))), satin = 1 - slope * slope;
    // Round, with the light on its upper side.
    float round = 1 - .45 * part * part;
    float3 light = silk.base * mix(1.0, 1.55, u.dark) * round + silk.sheen * pow(satin, 12.0) * .30 * u.dark;
    light += silk.glow * in.heat * mix(.30, 1.0, u.dark);
    float aura = (exp(-part * part * 5.0) - .007) * (.10 + .40 * saturate(in.heat)) * (1 - line);
    float alpha = line + aura * mix(.8, .4, u.dark);
    return float4(toScreen(light) * line + toScreen(silk.glow) * aura, alpha) * in.fade;
}
