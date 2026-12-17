struct Ink {
    float along; float length; float across; float side; float width; float spread;
    vec2 pos; vec2 dir; vec2 normal; float seed; float time; float px; vec4 color; vec3 paper;
    float nib;
    float tileAlong; float tileAcross; float tileCap;
    float live; float age;
    float turn;
    vec2 heading;
    vec3 path; vec3 own;
};
uint inkBits(uint x) {
    x ^= x >> 16u; x *= 0x7feb352du; x ^= x >> 15u; x *= 0x846ca68bu; x ^= x >> 16u;
    return x;
}
float inkHash(float n) {
    return float(inkBits(uint(int(floor(n * 256.0 + 0.5)))) >> 8u) / 16777216.0;
}
float inkHash2(vec2 p) {
    ivec2 q = ivec2(floor(p * 256.0 + 0.5));
    return float(inkBits(uint(q.x) ^ inkBits(uint(q.y) + 0x9e3779b9u)) >> 8u) / 16777216.0;
}
float inkNoise(vec2 p) {
    vec2 i = floor(p), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(inkHash2(i), inkHash2(i + vec2(1.0, 0.0)), u.x),
               mix(inkHash2(i + vec2(0.0, 1.0)), inkHash2(i + vec2(1.0, 1.0)), u.x), u.y);
}
vec3 inkHue(float h) {
    return clamp(abs(fract(h + vec3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0) - 1.0, 0.0, 1.0);
}
float inkBody(Ink s) {
    float h = s.width * 0.5 / s.px;
    return clamp((1.0 - s.across) * h + 0.5, 0.0, 1.0) * min(2.0 * h, 1.0);
}
// The material kit of the ink material dialect: helper functions every material pen may
// call, declared after the prelude's `Ink` struct and base helpers
// (`custom_shader/ink_material.rs`) and before the pen's own source. Lengths are in points
// or in half-widths of the stroke (`s.across` units); sizes in page space come from `s.nib`,
// the pen's width, so a pattern keeps its scale where the stroke tapers. A
// parameter a function divides by, or takes as the width of a smoothstep or as an exponent,
// is held to a small positive minimum, so no value of it gives a division by zero.

// The pen's tile at the fragment, straight colour and alpha (a layer for inkOver), laid along
// the stroke: one repeat is the tile's length in units times `s.nib / 56` points long, times
// `scale`, and starts `shift` repeats further along (add `s.time` to `shift` to make it run).
// Across, the tile's body band (y 22 to 78) is the stroke's body, so a stroke that tapers
// squeezes the tile; what the tile draws outside the band shows up to `across` 1.79, which
// the pen's `spread` must reach. Past an end of the stroke's line the tile goes on straight
// and is cut round: the body ends one half-width past the end. Outside the tile, and for a
// pen without a tile, alpha is 0.
vec4 inkTileAt(Ink s, float scale, float shift) {
    scale = max(scale, 0.01);
    float repeat = max(zoi_target.z, 1.0) * s.nib / 56.0 * scale;
    vec2 uv = vec2(s.tileAlong / repeat + shift, 0.5 + 0.28 * s.tileAcross);
    // Texels of the tile (256 over its 100 units, of which the body takes 56) per target
    // pixel, along and across: the level whose texels are a pixel large.
    float texels = 143.36 * s.px / max(min(s.nib * scale, s.width), 0.001);
    vec4 t = textureLod(zoi_tile, uv, log2(max(texels, 1.0)));
    float px = 2.0 * s.px / max(s.width, 0.001);
    float rim = length(vec2(s.tileCap, s.tileAcross / max(s.spread, 1.0)));
    float keep = s.tileCap > 0.0 ? 1.0 - smoothstep(1.0 - px, 1.0, rim) : 1.0;
    float inside = step(abs(uv.y - 0.5), 0.5);
    return vec4(t.rgb / max(t.a, 0.0001), t.a * keep * inside);
}
// The pen's tile at its own size and place: inkTileAt(s, 1.0, 0.0).
vec4 inkTile(Ink s) {
    return inkTileAt(s, 1.0, 0.0);
}
// Sample `i` of the stroke's path (engine data): xy the point of the centre line on the page
// in points, zw the unit direction there times the half-width there.
vec4 inkPathSample(Ink s, float i) {
    int at = int(s.path.x + i + 0.5);
    return texelFetch(zoi_pathTex, ivec2(at & 1023, at >> 10), 0);
}
// The stroke's centre line `along` points from its start, as inkPathSample gives it, blended
// between the two samples around it. Before the start and past the end the line goes on
// straight.
vec4 inkPathRaw(Ink s, float along) {
    float gap = max(s.path.z, 0.0001);
    float i = clamp(floor(along / gap), 0.0, max(s.path.y - 2.0, 0.0));
    float a0 = i * gap;
    float a1 = min(a0 + gap, s.length);
    float t = clamp((along - a0) / max(a1 - a0, 0.0001), 0.0, 1.0);
    vec4 p = mix(inkPathSample(s, i), inkPathSample(s, i + 1.0), t);
    p.xy += p.zw / max(length(p.zw), 0.0001) * (along - clamp(along, 0.0, s.length));
    return p;
}
// Where the stroke is `along` points from its start, for any `along` (not only the fragment's
// own): xy the point of its centre line on the page in points (compare with `s.pos`), zw the
// unit direction it runs in there. Before the start and past the end the line goes on straight.
vec4 inkPathAt(Ink s, float along) {
    vec4 p = inkPathRaw(s, along);
    return vec4(p.xy, p.zw / max(length(p.zw), 0.0001));
}
// The stroke's width `along` points from its start, in points.
float inkWidthAt(Ink s, float along) {
    return 2.0 * length(inkPathRaw(s, along).zw);
}
// The fragment in the rigid frame of the stroke's point `along` points from its start, in
// points: x along the stroke's direction at that point, y across it towards `side` 1, from
// the point `across` half-widths off the centre line there. Every fragment measures from the
// same point in the same frame, so what is drawn from the result (a ring `length(q) - r`, a
// box, a picture) keeps its shape around bends and corners.
vec2 inkLocal(Ink s, float along, float across) {
    vec4 a = inkPathRaw(s, along);
    float hw = max(length(a.zw), 0.0001);
    vec2 d = a.zw / hw;
    // What a pen changed of the fragment's own place (inkWarp, inkSquash), as a move in the
    // fragment's frame.
    vec2 moved = vec2(s.tileAlong, s.tileAcross * s.width * 0.5) - s.own.xy;
    vec2 v = s.pos - a.xy + s.dir * moved.x + vec2(-s.dir.y, s.dir.x) * moved.y;
    return vec2(dot(v, d), dot(v, vec2(-d.y, d.x)) - across * hw * s.width / max(s.own.z, 0.0001));
}
// The page's up as a vector in the fragment's own stroke frame (x along `s.dir`, y towards
// `side` 1): add multiples of it to a place in that frame to move up the page.
vec2 inkPageUp(Ink s) {
    return vec2(-s.dir.y, -s.dir.x);
}
// The page's right in the fragment's own stroke frame (see inkPageUp).
vec2 inkPageRight(Ink s) {
    return vec2(s.dir.x, -s.dir.y);
}
// The page's up in the rigid frame inkLocal gives for `along`.
vec2 inkPageUpAt(Ink s, float along) {
    vec2 d = inkPathAt(s, along).zw;
    return vec2(-d.y, -d.x);
}
// The page's right in the rigid frame inkLocal gives for `along`.
vec2 inkPageRightAt(Ink s, float along) {
    vec2 d = inkPathAt(s, along).zw;
    return vec2(d.x, -d.y);
}
// The `angle` that stands an inkPlant picture planted at `along` upright on the page
// (subtract 1.5707963 for inkSprite).
float inkUpright(Ink s, float along) {
    vec2 up = inkPageUpAt(s, along);
    // Never an x of exactly zero, whose sign some GPUs read as the other half turn.
    return atan(up.y, up.x + 0.000001);
}
// One picture of the pen's tile, straight colour and alpha (a layer for inkOver), for a tile
// that holds `grid.x` columns by `grid.y` rows of pictures in cells of equal size; `index`
// counts from 0 along the first row, then the next. `at` is the fragment relative to the
// picture's centre in points, in the frame `angle` (radians) turns in (inkLocal gives one);
// the picture is `size` nibs tall and as wide as its cell makes it. Alpha is 0 outside the
// picture and for a pen without a tile. Samples stay inside the picture's cell at every size.
// The grid is the tile's view box: '0 0 (100 * columns) (100 * rows)', 1 to 8 columns by 1 to
// 4 rows (up to 32 pictures), every cell a square of 100 x 100. `index` may be computed, a
// flip-book of n pictures being floor(mod(s.time * 8.0, n)). In the texture a picture is 256
// pixels in one row of up to four and in any grid that holds a bitmap stored finer than 128
// pixels a picture (2048 x 1024 for 8 x 4 photographs), and 128 pixels in every other grid.
vec4 inkPicture(Ink s, float index, vec2 grid, vec2 at, float size, float angle) {
    grid = max(floor(grid), vec2(1.0));
    float tall = max(size, 0.001) * s.nib;
    float wide = tall * max(zoi_target.z, 1.0) * grid.y / (grid.x * 100.0);
    float c = cos(angle);
    float sn = sin(angle);
    vec2 q = vec2((c * at.x + sn * at.y) / wide, (c * at.y - sn * at.x) / tall) + 0.5;
    // Texels of a cell, and the level whose texels are a target pixel large: at most the one
    // that still has two texels a cell.
    vec2 cellPx = vec2(textureSize(zoi_tile, 0)) / grid;
    float lod = min(log2(max(cellPx.y * s.px / tall, 1.0)), max(log2(min(cellPx.x, cellPx.y)) - 1.0, 0.0));
    // A texel of the coarser level read is kept between the sample and the cell's border, so
    // no neighbouring picture is blended in.
    vec2 margin = min(exp2(ceil(lod)) / cellPx, vec2(0.5));
    float n = clamp(floor(index), 0.0, grid.x * grid.y - 1.0);
    // The row from the middle of the index's step, so a quotient a GPU rounds down a hair
    // (6 / 3) still gives its row; the column is what is left.
    float row = floor((n + 0.5) / grid.x);
    vec2 cell = vec2(n - row * grid.x, row);
    vec2 uv = (cell + clamp(q, margin, 1.0 - margin)) / grid;
    vec4 t = textureLod(zoi_tile, uv, lod);
    float inside = step(abs(q.x - 0.5), 0.5) * step(abs(q.y - 0.5), 0.5);
    return vec4(t.rgb / max(t.a, 0.0001), t.a * inside);
}
// One picture of a tile that holds a grid of them (inkPicture: two rows of four square ones
// are viewBox '0 0 400 200' with grid vec2(4.0, 2.0), four rows of eight '0 0 800 400' with
// vec2(8.0, 4.0); leave a few units of margin inside each cell) by its
// centre. The centre is the point `along` points from the stroke's start and `across`
// half-widths from the centre line there (towards `side` 1), and the picture sits rigidly in
// that point's frame (inkLocal): at `angle` 0 its x runs along the stroke there and its top
// points to `side` -1, and it turns towards `side` 1 as `angle` (radians) grows. The picture
// must stay inside the pen's `spread`; a fragment draws it only for the slots near its own
// `along`, so past a hairpin the far part of a large picture is not drawn.
vec4 inkSpriteGrid(Ink s, float index, vec2 grid, float along, float across, float size, float angle) {
    return inkPicture(s, index, grid, inkLocal(s, along, across), size, angle);
}
// One picture of a tile that holds `count` pictures side by side (three square ones: viewBox
// '0 0 300 100'): inkSpriteGrid with one row.
vec4 inkSprite(Ink s, float index, float count, float along, float across, float size, float angle) {
    return inkSpriteGrid(s, index, vec2(count, 1.0), along, across, size, angle);
}
// One picture of a tile that holds a grid of them (inkPicture) standing on a point by the
// middle of its lower edge: the point is `along` points from the stroke's start and `across`
// half-widths from the centre line, and the picture grows from it, rigidly in that point's
// frame, at `angle` radians from the stroke's direction there (0 along the stroke, 1.57
// straight out towards `side` 1, -1.57 towards `side` -1; inkUpright gives the angle that is
// up the page). Changing `angle` swings the picture around that point.
vec4 inkPlantGrid(Ink s, float index, vec2 grid, float along, float across, float size, float angle) {
    float mid = 0.5 * max(size, 0.001) * s.nib;
    vec2 at = inkLocal(s, along, across) - mid * vec2(cos(angle), sin(angle));
    return inkPicture(s, index, grid, at, size, angle + 1.5707963);
}
// One picture of a tile that holds `count` pictures side by side, standing on a point:
// inkPlantGrid with one row.
vec4 inkPlant(Ink s, float index, float count, float along, float across, float size, float angle) {
    return inkPlantGrid(s, index, vec2(count, 1.0), along, across, size, angle);
}
// The stroke as seen by a picture squeezed about the point (`along` points from the start,
// `across` half-widths off the centre line) to `squeeze.x` of its width and `squeeze.y` of
// its height (1 leaves an axis as it is; a wing flap, a petal turning over): pass the result
// to inkSprite or inkPlant with the same place. `angle` is the picture's as inkSprite takes
// it (for inkPlant, its angle plus 1.5707963).
Ink inkSquash(Ink s, float along, float across, float angle, vec2 squeeze) {
    vec2 dir = inkPathAt(s, along).zw;
    vec2 d = inkLocal(s, along, across);
    float c = cos(angle);
    float sn = sin(angle);
    vec2 q = vec2(c * d.x + sn * d.y, c * d.y - sn * d.x);
    vec2 m = q / max(squeeze, vec2(0.05)) - q;
    vec2 l = vec2(c * m.x - sn * m.y, sn * m.x + c * m.y);
    vec2 page = dir * l.x + vec2(-dir.y, dir.x) * l.y;
    Ink w = s;
    w.tileAlong += dot(page, s.dir);
    w.tileAcross += dot(page, vec2(-s.dir.y, s.dir.x)) / max(s.width * 0.5, 0.001);
    return w;
}
// Signed distance, in the units of `p`, to a box of half-size `size` around the origin with
// its corners rounded by `r` (negative inside).
float inkBox(vec2 p, vec2 size, float r) {
    vec2 d = abs(p) - size + r;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - r;
}
// Coverage 0-1 of the box of inkBox, its edge soft over `soft` either side.
float inkBoxFill(vec2 p, vec2 size, float r, float soft) {
    soft = max(soft, 0.0001);
    return 1.0 - smoothstep(-soft, soft, inkBox(p, size, r));
}
// The distance from `p` to the segment from `a` to `b`.
float inkSegment(vec2 p, vec2 a, vec2 b) {
    vec2 ab = b - a;
    float h = clamp(dot(p - a, ab) / max(dot(ab, ab), 0.0001), 0.0, 1.0);
    return length(p - a - ab * h);
}
// A round puff (steam, smoke, a soft dot) of `radius` around the origin of `p`: `color`,
// darker towards its rim, at `strength` 0-1, with an edge `soft` wide.
vec4 inkPuff(vec2 p, float radius, vec3 color, float strength, float soft) {
    radius = max(radius, 0.001);
    float d = length(p) / radius;
    float m = 1.0 - smoothstep(1.0 - max(soft, 0.0001) / radius, 1.0, d);
    return vec4(mix(color, color * 0.55, smoothstep(0.5, 1.0, d)), m * clamp(strength, 0.0, 1.0));
}
// Where a thing that sets off at `from` and stops at `to` (points from the stroke's start)
// is `t` seconds after it set off, when the trip takes `secs`: it gathers speed, travels and
// slows to a stop. Pass `s.age` minus a delay as `t`; the pen's `settle` must cover both.
float inkTravel(float t, float from, float to, float secs) {
    float u = clamp(t / max(secs, 0.01), 0.0, 1.0);
    return mix(from, to, u < 0.5 ? 2.0 * u * u : 1.0 - 2.0 * (1.0 - u) * (1.0 - u));
}
// 0 on the outside of a sharp joint and in the round caps, where `along` stands still and
// what is drawn by it smears into arcs; 1 everywhere else. Call it at the top of inkMain, not
// inside an `if`: it reads how `along` changes from one pixel to the next.
float inkCalm(Ink s) {
    return smoothstep(0.25, 0.7, length(vec2(dFdx(s.tileAlong), dFdy(s.tileAlong))) / s.px);
}
// 1 inside the pen's `spread` falling to 0 over the last `w` half-widths before it: multiply
// what reaches far out (a shadow, sparks, a glow) by it so it ends softly.
float inkEdge(Ink s, float w) {
    w = max(w, 0.01);
    return 1.0 - smoothstep(s.spread - w, s.spread - 0.25 * w, s.across);
}
// Slots along the stroke, one every `period` nibs, to place one thing in each: for the slot
// `nth` slots after the fragment's own (0 its own, -1 the one before), x where its middle
// is in points from the stroke's start, y a random number 0-1 of the slot (the same for
// every fragment, another for every stroke), z the slot's number from the start. A thing
// that reaches into neighbouring slots is drawn for `nth` -1, 0 and 1 and stacked.
vec3 inkSlot(Ink s, float period, float nth) {
    float len = max(period, 0.05) * s.nib;
    float n = floor(s.tileAlong / len) + nth;
    return vec3((n + 0.5) * len, inkHash2(vec2(n, floor(s.seed * 4096.0) + 0.5)), n);
}
// How far a thing `along` points from the stroke's start has grown, 0 to 1: it starts when
// the sweep of inkGrow (`speed` points a second after the pen lifts) reaches it and takes
// `seconds`. 0 while the stroke is being written, 1 for a settled stroke. The pen's `settle`
// must cover the stroke's length over `speed` plus `seconds`.
float inkGrowAt(Ink s, float along, float speed, float seconds) {
    return clamp((s.age - along / max(speed, 0.001)) / max(seconds, 0.01), 0.0, 1.0);
}
// `t` 0 to 1 eased so a thing that grows by it shoots a little past its size and settles.
float inkPop(float t) {
    t = clamp(t, 0.0, 1.0) - 1.0;
    return 1.0 + 2.70158 * t * t * t + 1.70158 * t * t;
}
// 1 at the pen's tip falling to 0 `reach` points behind it, while the stroke is being written;
// 0 for every other stroke.
float inkTip(Ink s, float reach) {
    return s.live * clamp(1.0 - (s.length - s.along) / max(reach, 0.01), 0.0, 1.0);
}
// 0 when the pen lifts rising smoothly to 1 `seconds` later; 0 while the stroke is being
// written, 1 for a settled stroke. The pen's `settle` must be at least `seconds`.
float inkSettle(Ink s, float seconds) {
    return smoothstep(0.0, max(seconds, 0.01), s.age);
}
// A mask that sweeps from the stroke's start to its end after the pen lifts, `speed` points a
// second, with a soft edge one nib wide: 1 behind the sweep, 0 ahead of it. 0 while the stroke
// is being written (nothing has grown yet), 1 for a settled stroke. The pen's `settle` must
// be at least the stroke's length over `speed`; what has not grown by then appears at once.
float inkGrow(Ink s, float speed) {
    return clamp((s.age * max(speed, 0.0) - s.along) / s.nib, 0.0, 1.0);
}
// The stroke as seen from a centre line moved sideways by `offset` (in half-widths, positive
// towards `side` 1) and with its width multiplied by `scale`: every layer called with the
// result follows the moved line, its body, its tile and its ends. `offset` may change along
// the stroke (a wave, a zigzag); the line keeps its thickness where it runs at a slant. The
// moved line must stay inside the pen's `spread` (|offset| + scale <= spread); a `scale` of 0
// is a line of no width, which draws nothing. Call it at the top of inkMain, not inside an
// `if`: it reads how `offset` changes from one pixel to the next.
Ink inkWarp(Ink s, float offset, float scale) {
    scale = max(scale, 0.0001);
    // How many points the moved line goes sideways per point along the stroke. Where `along`
    // stands still (a cap, the outside of a joint) the line keeps its distance.
    vec2 ga = vec2(dFdx(s.along), dFdy(s.along));
    vec2 go = vec2(dFdx(offset), dFdy(offset)) * s.width * 0.5;
    float g2 = dot(ga, ga);
    float k = g2 > 0.04 * s.px * s.px ? clamp(dot(go, ga) / g2, -4.0, 4.0) : 0.0;
    vec2 perp = vec2(-s.dir.y, s.dir.x);
    vec2 d = s.normal * s.across - perp * offset;
    float v = (s.tileAcross - offset) / sqrt(1.0 + k * k);
    Ink w = s;
    w.tileAcross = v / scale;
    w.tileCap = s.tileCap / scale;
    w.across = length(vec2(w.tileCap, w.tileAcross));
    w.side = v < 0.0 ? -1.0 : 1.0;
    d -= s.dir * k * dot(d, perp);
    w.normal = d / max(length(d), 0.0001);
    w.width = s.width * scale;
    w.spread = max((s.spread - abs(offset)) / scale, 1.0);
    return w;
}
// inkNoise of `p` moved by `shift`, exact for a shift of any size (a speed times `s.time`):
// the whole cells of the shift are added to the cell, not to the position.
float inkNoiseAt(vec2 p, vec2 shift) {
    p += fract(shift);
    vec2 i = floor(p) + floor(shift), f = fract(p);
    vec2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(inkHash2(i), inkHash2(i + vec2(1.0, 0.0)), u.x),
               mix(inkHash2(i + vec2(0.0, 1.0)), inkHash2(i + vec2(1.0, 1.0)), u.x), u.y);
}
// Cloudy noise 0-1: four octaves of inkNoise.
float inkFbm(vec2 p) {
    float a = 0.5;
    float v = 0.0;
    for (int i = 0; i < 4; i++) {
        v += a * inkNoise(p);
        p = p * 2.03 + vec2(17.1, 9.2);
        a *= 0.5;
    }
    return v / 0.9375;
}
// 1 on light paper, 0 on dark paper.
float inkLightPaper(Ink s) {
    return smoothstep(0.4, 0.8, dot(s.paper, vec3(0.299, 0.587, 0.114)));
}
// `col`, deepened on light paper when it is too pale to see there.
vec3 inkSeen(Ink s, vec3 col) {
    float lum = dot(col, vec3(0.299, 0.587, 0.114));
    float k = inkLightPaper(s) * smoothstep(0.5, 0.85, lum);
    return mix(col, col * col * 0.8, k);
}
// A gradient through three colours: `a` at t = 0, `b` at 0.5, `c` at 1.
vec3 inkRamp(float t, vec3 a, vec3 b, vec3 c) {
    t = clamp(t, 0.0, 1.0);
    return mix(mix(a, b, clamp(t * 2.0, 0.0, 1.0)), c, clamp(t * 2.0 - 1.0, 0.0, 1.0));
}
// Straight-alpha `top` over `under`.
vec4 inkOver(vec4 top, vec4 under) {
    float a = top.a + under.a * (1.0 - top.a);
    return vec4((top.rgb * top.a + under.rgb * under.a * (1.0 - top.a)) / max(a, 0.0001), a);
}
// `base` lit as a rounded bar from the upper left; `shine` 0 matte to 1 glossy.
vec3 inkLit(Ink s, vec3 base, float shine) {
    float a = clamp(s.across, 0.0, 1.0);
    vec3 n = normalize(vec3(s.normal * a, sqrt(max(1.0 - a * a, 0.0)) + 0.2));
    vec3 l = normalize(vec3(-0.5, -0.65, 0.6));
    float diff = max(dot(n, l), 0.0);
    float spec = pow(max(dot(n, normalize(l + vec3(0.0, 0.0, 1.0))), 0.0), mix(10.0, 70.0, clamp(shine, 0.0, 1.0)));
    return base * (0.32 + 0.78 * diff) + vec3(1.0, 0.98, 0.92) * spec * shine;
}
// 1 in a band `w` half-widths wide at the edge of the body.
float inkRim(Ink s, float w) {
    w = max(w, 0.01);
    return smoothstep(1.0 - w, 1.0 - 0.35 * w, s.across) * inkBody(s);
}
// 1 in the body, falling to 0 at `reach` half-widths beyond it.
float inkGlow(Ink s, float reach) {
    float d = max(s.across - 1.0, 0.0) / max(reach, 0.01);
    return exp(-3.5 * d * d) * (1.0 - smoothstep(0.8, 1.0, d));
}
// Cells: x the distance to the nearest cell centre, y the distance to the nearest border,
// z a random number per cell.
vec3 inkCells(vec2 p) {
    vec2 id = floor(p);
    vec2 f = fract(p);
    float d1 = 8.0;
    float d2 = 8.0;
    float h = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            vec2 g = vec2(float(i), float(j));
            vec2 c = g + vec2(inkHash2(id + g + 1.5), inkHash2(id + g + 9.5));
            float d = length(f - c);
            if (d < d1) {
                d2 = d1;
                d1 = d;
                h = inkHash2(id + g + 4.5);
            } else if (d < d2) {
                d2 = d;
            }
        }
    }
    return vec3(d1, (d2 - d1) * 0.5, h);
}
// Units repeating along the stroke every `period` half-widths: x, y the position inside the
// unit in half-widths, z a random number per unit.
vec3 inkRepeat(Ink s, float period) {
    period = max(period, 0.2);
    float t = s.along / (max(s.width, 0.01) * 0.5 * period);
    return vec3((fract(t) - 0.5) * period, s.across * s.side, inkHash(floor(t) + s.seed * 91.0));
}
// The distance, in half-widths, from a jagged line that wanders `amp` half-widths either
// side of the centre line, `freq` turns per nib, and jumps nine times a second.
float inkJag(Ink s, float amp, float freq) {
    float t = s.along / s.nib * freq;
    float k = floor(s.time * 9.0);
    float j = inkNoise(vec2(t, s.seed * 37.0 + k * 0.37)) - 0.5 + 0.5 * (inkNoise(vec2(t * 2.7, s.seed * 11.0 + k * 0.91)) - 0.5);
    return abs(s.across * s.side - j * 2.0 * amp);
}
// Signed distance of a unit-sized shape at `p` (negative inside). `kind`: 0 disc, 1 five-point
// star, 2 heart, 3 five-petal flower, 4 snowflake, 5 diamond, 6 four-point sparkle, 7 leaf,
// 8 drop, 9 chain link (an oval ring, long side along x).
float inkShape(int kind, vec2 p) {
    float r = length(p);
    if (kind == 1) {
        vec2 k1 = vec2(0.809016994, -0.587785252);
        vec2 k2 = vec2(-0.809016994, -0.587785252);
        vec2 q = vec2(abs(p.x), -p.y);
        q -= 2.0 * max(dot(k1, q), 0.0) * k1;
        q -= 2.0 * max(dot(k2, q), 0.0) * k2;
        q.x = abs(q.x);
        q.y -= 1.0;
        vec2 ba = 0.45 * vec2(0.587785252, 0.809016994) - vec2(0.0, 1.0);
        float h = clamp(dot(q, ba) / dot(ba, ba), 0.0, 1.0);
        return length(q - ba * h) * sign(q.y * ba.x - q.x * ba.y);
    }
    if (kind == 2) {
        vec2 q = vec2(abs(p.x) * 0.6, -p.y * 0.6 + 0.55);
        if (q.y + q.x > 1.0) {
            return (length(q - vec2(0.25, 0.75)) - 0.35355339) / 0.6;
        }
        vec2 a = q - vec2(0.0, 1.0);
        vec2 b = q - 0.5 * max(q.x + q.y, 0.0);
        return sqrt(min(dot(a, a), dot(b, b))) * sign(q.x - q.y) / 0.6;
    }
    if (kind == 3) {
        float a = atan(p.y, p.x);
        return r - mix(0.38, 1.0, pow(abs(cos(2.5 * a)), 0.55));
    }
    if (kind == 4) {
        float a = atan(p.y, p.x);
        float seg = 6.2831853 / 6.0;
        a = abs(mod(a + seg * 0.5, seg) - seg * 0.5);
        vec2 q = vec2(cos(a), sin(a)) * r;
        float arm = max(abs(q.y) - 0.07, q.x - 1.0);
        vec2 b = q - vec2(0.55, 0.0);
        float twig = max(abs(b.y - abs(b.x) * 0.9) - 0.06, abs(b.x) - 0.22);
        return min(arm, twig);
    }
    if (kind == 5) {
        return (abs(p.x) * 1.25 + abs(p.y) - 1.0) * 0.7;
    }
    if (kind == 6) {
        return (pow(abs(p.x), 0.55) + pow(abs(p.y), 0.55) - 1.0) * 0.6;
    }
    if (kind == 7) {
        return length(vec2(abs(p.x) + 0.55, p.y)) - 1.14;
    }
    if (kind == 8) {
        float t = clamp((p.y + 1.0) / 1.35, 0.0, 1.0);
        float body = abs(p.x) - 0.62 * sqrt(t);
        float ball = length(p - vec2(0.0, 0.35)) - 0.62;
        return p.y > 0.35 ? ball : max(body, -p.y - 1.0);
    }
    if (kind == 9) {
        vec2 q = vec2(p.x * 0.72, p.y * 1.15);
        return (abs(length(q) - 0.62) - 0.24) / 1.15;
    }
    return r - 1.0;
}
// Layers: each returns a finished straight-alpha colour; inkOver stacks them.

// The body as a rounded bar lit from the upper left: `mid` with a `dark` rim and underside
// and a `light` highlight.
vec4 inkBar(Ink s, vec3 dark, vec3 mid, vec3 light, float shine) {
    vec3 col = inkLit(s, mid, shine);
    float up = -s.normal.y * s.across;
    col = mix(col, light, smoothstep(0.2, 0.5, up) * (1.0 - smoothstep(0.55, 0.9, up)) * 0.55 * shine);
    col = mix(col, dark, inkRim(s, 0.24) * 0.9);
    return vec4(col, inkBody(s));
}
// A soft glow reaching `reach` half-widths beyond the body.
vec4 inkHalo(Ink s, vec3 color, float reach, float strength) {
    return vec4(inkSeen(s, color), inkGlow(s, reach) * strength);
}
// Tongues of flame rising up the page from the body, `light` at their base to `dark` at
// their tips, `height` half-widths tall.
vec4 inkFire(Ink s, vec3 dark, vec3 mid, vec3 light, float height, float speed) {
    vec2 q = s.pos * vec2(0.55, 0.32) / s.nib;
    float n = inkNoiseAt(q * 1.8, vec2(0.0, s.time * speed)) * 0.55 + inkNoiseAt(q * 4.2 + vec2(3.0, 0.0), vec2(0.0, s.time * speed * 1.6)) * 0.45;
    float lift = mix(0.3 * height, height, smoothstep(-0.4, 0.8, -s.normal.y));
    float h = max(s.across - 0.75, 0.0) / max(lift, 0.01);
    float tongue = smoothstep(0.0, 0.4, 1.3 * n + 0.3 - h * 1.15) * (1.0 - smoothstep(0.8, 1.0, h));
    float heat = clamp(1.0 - h * 1.1 + (n - 0.5) * 0.5, 0.0, 1.0);
    return vec4(inkRamp(heat, dark, mid, light), tongue);
}
// A lightning line with forks that jump, wandering `amp` half-widths either side of the
// centre line.
vec4 inkBolts(Ink s, vec3 color, float amp) {
    float k = floor(s.time * 10.0);
    float t = s.along / s.nib;
    float y = s.across * s.side;
    float j1 = (inkNoise(vec2(t * 0.55, s.seed * 37.0 + k * 0.37)) - 0.5) * 2.0 + (inkNoise(vec2(t * 1.9, k * 0.91)) - 0.5) * 0.9;
    float j2 = (inkNoise(vec2(t * 0.75 + 31.0, s.seed * 17.0 + k * 0.53)) - 0.5) * 2.0 + (inkNoise(vec2(t * 2.4 + 7.0, k * 0.29)) - 0.5) * 0.9;
    float d1 = abs(y - j1 * amp);
    float d2 = abs(y - j2 * amp * 1.7);
    float fork = step(0.5, inkNoise(vec2(t * 0.22 + 9.0, k * 0.61)));
    float trunk = 1.0 - smoothstep(0.4, 0.55, d1);
    float branch = fork * (1.0 - smoothstep(0.2, 0.32, d2));
    float line = max(trunk, branch);
    float hot = max(1.0 - smoothstep(0.12, 0.34, d1), fork * (1.0 - smoothstep(0.05, 0.16, d2)));
    float aura = (exp(-d1 * 1.25) * 0.5 + fork * exp(-d2 * 2.0) * 0.3) * (0.8 + 0.2 * sin(s.time * 23.0 + s.seed * 9.0));
    vec3 deep = mix(color, color * 0.55, inkLightPaper(s));
    vec3 col = mix(inkSeen(s, color), deep, line);
    col = mix(col, mix(color, vec3(1.0), mix(0.9, 0.3, inkLightPaper(s))), hot * mix(1.0, 0.7, inkLightPaper(s)));
    float edge = 1.0 - smoothstep(s.spread - 0.9, s.spread - 0.15, s.across);
    return vec4(col, clamp(max(line, aura), 0.0, 1.0) * edge);
}
// Shapes (inkShape kinds) scattered over the page in cells of `cell` points, each of radius
// `size` points, rising `drift` cells a second.
vec4 inkScatter(Ink s, int shape, vec3 color, float cell, float size, float drift) {
    cell = max(cell, 0.5);
    size = max(size, 0.01);
    float rise = s.time * drift;
    vec2 p = s.pos / cell + vec2(0.0, fract(rise));
    vec2 id = floor(p) + vec2(0.0, floor(rise));
    vec2 f = fract(p);
    float best = 0.0;
    float tint = 0.0;
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            vec2 g = vec2(float(i), float(j));
            float h = inkHash2(id + g);
            vec2 c = g + vec2(inkHash2(id + g + 7.5), inkHash2(id + g + 3.5));
            float r = size / cell * (0.6 + 0.4 * inkHash2(id + g + 5.5));
            float ang = h * 6.2831853 + s.time * drift * (h - 0.5) * 3.0;
            vec2 q = (f - c) / r;
            q = vec2(q.x * cos(ang) - q.y * sin(ang), q.x * sin(ang) + q.y * cos(ang));
            float d = inkShape(shape, q);
            float v = (1.0 - smoothstep(-0.1, 0.04, d)) * step(0.3, h) * (0.8 + 0.2 * sin(s.time * 3.0 + h * 40.0));
            if (v > best) {
                best = v;
                tint = h;
            }
        }
    }
    vec3 col = inkSeen(s, mix(color * 0.8, mix(color, vec3(1.0), 0.35), tint));
    float keep = 1.0 - smoothstep(s.spread - 1.1, s.spread - 0.3, s.across);
    return vec4(col, best * keep);
}
// The stroke as a string of lit shapes (inkShape kinds), one every `period` half-widths.
vec4 inkChain(Ink s, int shape, vec3 dark, vec3 light, float period) {
    period = max(period, 0.2);
    vec3 r = inkRepeat(s, period);
    vec2 q = r.xy / min(1.0, period * 0.5);
    float d = inkShape(shape, q);
    float inside = 1.0 - smoothstep(-0.1, 0.02, d);
    float z = sqrt(clamp(-d * 1.6, 0.0, 1.0));
    vec3 n = normalize(vec3(s.dir * q.x + s.normal * s.side * q.y, z + 0.25));
    vec3 l = normalize(vec3(-0.5, -0.65, 0.6));
    vec3 tint = mix(dark, light, 0.25 + 0.75 * max(dot(n, l), 0.0));
    tint = mix(tint, tint * (0.8 + 0.4 * r.z), 0.6);
    tint += vec3(1.0) * pow(max(dot(n, normalize(l + vec3(0.0, 0.0, 1.0))), 0.0), 36.0) * 0.8;
    tint = mix(tint, dark * 0.6, smoothstep(-0.22, 0.0, d));
    return vec4(tint, inside * (1.0 - smoothstep(s.spread - 0.2, s.spread, s.across)));
}
// Pointed spikes standing on the body, up to `len` half-widths long, `density` per nib.
vec4 inkSpikes(Ink s, vec3 color, float len, float density) {
    float t = s.along / s.nib * density + s.side * 13.7;
    float id = floor(t);
    float u = fract(t) - 0.5;
    float h = inkHash(id + s.seed * 53.0);
    float l = len * (0.35 + 0.65 * h);
    float lean = (inkHash(id * 1.7 + 4.0) - 0.5) * 0.5;
    float y = max(s.across - 0.85, 0.0);
    float w = 0.42 * (1.0 - y / max(l, 0.01));
    float m = (1.0 - smoothstep(w - 0.08, w + 0.02, abs(u - lean * y / max(l, 0.01)))) * step(y, l) * step(0.25, h);
    vec3 col = inkSeen(s, mix(color, mix(color, vec3(1.0), 0.5), y / max(l, 0.01)));
    return vec4(col, m * step(0.85, s.across));
}
// Drips hanging down the page from the body, up to `len` half-widths long.
vec4 inkDrips(Ink s, vec3 dark, vec3 light, float len) {
    float cell = s.nib * 0.95;
    float x = s.pos.x / cell;
    float id = floor(x);
    float u = fract(x) - 0.5;
    float h = inkHash(id + 3.0);
    float l = len * (0.3 + 0.7 * h) * (0.9 + 0.1 * sin(s.time * 1.3 + h * 30.0));
    float below = smoothstep(0.15, 0.45, s.normal.y);
    float y = max(s.across - 0.7, 0.0) * max(s.normal.y, 0.25);
    float neck = 0.2 + 0.14 * smoothstep(l - 0.9, l - 0.25, y);
    float m = (1.0 - smoothstep(neck - 0.05, neck + 0.02, abs(u))) * (1.0 - smoothstep(l - 0.12, l, y)) * step(0.35, h) * below;
    float shade = 1.0 - smoothstep(0.0, neck, abs(u + 0.07));
    float keep = 1.0 - smoothstep(s.spread - 0.5, s.spread - 0.1, s.across);
    return vec4(mix(dark, light, 0.3 + 0.7 * shade), m * keep * step(0.7, s.across));
}
// The body as two twisted strands in colours `a` and `b`, a turn every `period` half-widths.
vec4 inkTwist(Ink s, vec3 a, vec3 b, float period) {
    float y = s.across * s.side;
    float t = (s.along / (s.nib * 0.5) + y * 0.9) / max(period, 0.2);
    float k = fract(t);
    float strand = step(0.5, fract(t * 0.5));
    float bulge = max(sin(k * 3.14159265), 0.0);
    vec3 col = mix(a, b, strand) * (0.45 + 0.65 * bulge);
    col *= 0.55 + 0.45 * sqrt(max(1.0 - s.across * s.across, 0.0));
    col += vec3(1.0, 0.98, 0.94) * pow(bulge, 6.0) * smoothstep(0.1, 0.5, -s.normal.y * s.across) * 0.35;
    col = mix(col, min(a, b) * 0.4, inkRim(s, 0.2) * 0.8);
    return vec4(col, inkBody(s));
}
// Crests rolling along the upper side of the body, `height` half-widths tall, with `light`
// foam at their tips.
vec4 inkWaves(Ink s, vec3 dark, vec3 mid, vec3 light, float height) {
    float x = s.pos.x / s.nib;
    float up = smoothstep(0.0, 0.5, -s.normal.y);
    float y = max(s.across - 0.6, 0.0) * max(-s.normal.y, 0.3);
    float roll = x * 0.9 - s.time * 0.5;
    float crest = height * (0.35 + 0.65 * pow(abs(sin(roll * 3.14159265)), 0.7)) * (0.7 + 0.3 * inkNoiseAt(vec2(x * 0.7, 0.0), vec2(0.0, s.time * 0.4)));
    float m = (1.0 - smoothstep(crest - 0.25, crest, y)) * up;
    float foam = smoothstep(crest - 0.75, crest - 0.2, y);
    vec3 col = mix(mix(dark, mid, clamp(y / max(height, 0.01) + 0.25, 0.0, 1.0)), inkSeen(s, light), foam);
    float keep = 1.0 - smoothstep(s.spread - 0.5, s.spread - 0.1, s.across);
    return vec4(col, m * keep * step(0.6, s.across));
}
// The shadow the stroke casts on the paper to its lower right, `offset` nibs away.
vec4 inkShadow(Ink s, float offset, float softness, float strength) {
    softness = max(softness, 0.01);
    float hw = max(s.width * 0.5, 0.01);
    vec2 v = s.normal * s.across * hw - vec2(0.45, 0.6) * offset * s.nib;
    float d = length(v) / hw;
    float m = 1.0 - smoothstep(1.0 - softness, 1.0 + softness, d);
    float keep = 1.0 - smoothstep(s.spread - 0.4, s.spread - 0.05, s.across);
    vec3 col = mix(vec3(0.02, 0.03, 0.08), s.paper * 0.25, 0.3);
    return vec4(col, m * strength * keep);
}
// Flashing flakes over the body; `amount` is the share of cells that hold one.
vec4 inkGlitter(Ink s, vec3 color, float amount) {
    vec2 p = s.pos * 5.0 / s.nib;
    vec2 id = floor(p);
    vec2 f = fract(p) - 0.5;
    float h = inkHash2(id);
    float h2 = inkHash2(id + 17.0);
    float flash = pow(0.5 + 0.5 * sin(s.time * (2.0 + 5.0 * h2) + h * 50.0), 6.0);
    float on = step(1.0 - amount, h);
    float facet = 1.0 - smoothstep(0.25, 0.5, max(abs(f.x * cos(h * 6.28) - f.y * sin(h * 6.28)), abs(f.x * sin(h * 6.28) + f.y * cos(h * 6.28))));
    vec3 tint = mix(color, inkHue(h2), 0.35);
    vec3 col = mix(tint * 0.75, vec3(1.0), flash * 0.9);
    return vec4(col, facet * on * (0.55 + 0.45 * flash) * inkBody(s));
}
// A border `size` half-widths wide around the body in the `border` colour, with a line of
// the `outline` colour at its outer edge.
vec4 inkSticker(Ink s, vec3 border, vec3 outline, float size) {
    float edge = 1.0 + size;
    float inner = 1.0 - smoothstep(edge - 0.12, edge, s.across);
    float line = smoothstep(edge - 0.3, edge - 0.18, s.across) * inner;
    return vec4(mix(border, outline, line), inner);
}
