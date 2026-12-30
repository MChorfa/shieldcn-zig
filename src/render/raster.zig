const std = @import("std");
const hex_util = @import("../util/hex.zig");
const paint = @import("paint.zig");
const types = @import("../core/types.zig");
const Affine = @import("transform.zig").Affine;

/// shieldcn-zig — render/raster.zig
/// Draws the SVG that render/svg.zig writes, so PNG and SVG show the same badge.
///
/// Covers exactly the SVG that file emits: path (fill, stroke, opacity, transform), circle,
/// linear gradients and one rounded clip shape. Anything else is an error, not a blank space.
pub const Surface = paint.Surface;

pub const Error = error{ OutOfMemory, UnsupportedSvg };

const Point = struct { x: f32, y: f32 };
/// `closing` marks the edge that only closes a subpath for filling; a stroke skips it.
const Edge = struct { a: Point, b: Point, closing: bool = false };

// ------------------------------------------------------------------
// SVG walk
// ------------------------------------------------------------------

pub fn draw(allocator: std.mem.Allocator, svg: []const u8, width: u32, height: u32) Error!Surface {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const n = @as(usize, width) * height;
    var surface = Surface{ .width = width, .height = height, .pixels = try allocator.alloc([4]f32, n) };
    errdefer surface.deinit(allocator);
    @memset(surface.pixels, .{ 0, 0, 0, 0 });

    var clip: ?[]const f32 = null;
    var in_clip_def = false;
    var in_mask = false;
    var group_clipped = false;
    var gradients: std.ArrayList(*paint.Linear) = .empty;

    var rest = svg;
    while (std.mem.indexOfScalar(u8, rest, '<')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open, '>') orelse return error.UnsupportedSvg;
        const tag = rest[open + 1 .. close];
        rest = rest[close + 1 ..];
        const name = tag[0 .. std.mem.indexOfAny(u8, tag, " /") orelse tag.len];

        if (tag.len > 0 and tag[0] == '/') {
            if (std.mem.eql(u8, tag, "/clipPath")) in_clip_def = false;
            if (std.mem.eql(u8, tag, "/mask")) in_mask = false;
            if (std.mem.eql(u8, tag, "/g")) group_clipped = false;
        } else if (std.mem.eql(u8, name, "clipPath")) {
            in_clip_def = true;
        } else if (std.mem.eql(u8, name, "mask")) {
            in_mask = true; // Always covers the whole badge, so it changes nothing.
        } else if (std.mem.eql(u8, name, "g")) {
            if (attr(tag, "transform") != null) return error.UnsupportedSvg;
            group_clipped = attr(tag, "clip-path") != null;
        } else if (std.mem.eql(u8, name, "linearGradient")) {
            try gradients.append(arena, try linearGradient(arena, tag));
        } else if (std.mem.eql(u8, name, "stop")) {
            try addStop(gradients.getLastOrNull() orelse return error.UnsupportedSvg, tag);
        } else if (std.mem.eql(u8, name, "path")) {
            if (in_mask) continue;
            const d = attr(tag, "d") orelse return error.UnsupportedSvg;
            const m = try Affine.parse(attr(tag, "transform") orelse "");
            const edges = try flatten(arena, d, m);
            if (in_clip_def) {
                clip = try cover(arena, edges, width, height);
                continue;
            }
            const k = if (group_clipped or attr(tag, "clip-path") != null) clip else null;
            try paintPath(arena, &surface, tag, .{ .edges = edges, .m = m, .clip = k }, gradients.items);
        } else if (std.mem.eql(u8, name, "circle")) {
            const c = Point{ .x = try number(attr(tag, "cx") orelse "0"), .y = try number(attr(tag, "cy") orelse "0") };
            var edges: std.ArrayList(Edge) = .empty;
            try disc(arena, &edges, c, try number(attr(tag, "r") orelse "0"));
            if (try color(attr(tag, "fill"))) |rgb| {
                surface.paint(try cover(arena, edges.items, width, height), null, .{ .solid = rgb }, 1);
            }
        } else if (!std.mem.eql(u8, name, "svg") and !std.mem.eql(u8, name, "defs")) {
            return error.UnsupportedSvg;
        }
    }
    return surface;
}

const Shape = struct { edges: []const Edge, m: Affine, clip: ?[]const f32 };

/// Fill, then stroke, as SVG orders them.
fn paintPath(
    arena: std.mem.Allocator,
    surface: *Surface,
    tag: []const u8,
    shape: Shape,
    gradients: []const *paint.Linear,
) Error!void {
    const opacity = if (attr(tag, "fill-opacity")) |v| try number(v) else 1;
    if (try source(tag, gradients, shape.m)) |fill| {
        surface.paint(try cover(arena, shape.edges, surface.width, surface.height), shape.clip, fill, opacity);
    }
    const rgb = try color(attr(tag, "stroke") orelse return) orelse return;
    const w = try number(attr(tag, "stroke-width") orelse "1") * shape.m.lengthScale();
    const cap = if (attr(tag, "stroke-linecap")) |v| std.mem.eql(u8, v, "round") else false;
    const stroked = try cover(arena, try outline(arena, shape.edges, w, cap), surface.width, surface.height);
    surface.paint(stroked, shape.clip, .{ .solid = rgb }, 1);
}

/// Value of `name="…"`. Requires a space before the name, so `d` does not match `id`.
fn attr(tag: []const u8, comptime name: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, tag, " " ++ name ++ "=\"") orelse return null;
    const start = at + name.len + 3;
    const end = std.mem.indexOfScalarPos(u8, tag, start, '"') orelse return null;
    return tag[start..end];
}

fn number(s: []const u8) Error!f32 {
    return std.fmt.parseFloat(f32, s) catch error.UnsupportedSvg;
}

fn linearGradient(arena: std.mem.Allocator, tag: []const u8) Error!*paint.Linear {
    const units = attr(tag, "gradientUnits") orelse return error.UnsupportedSvg;
    if (!std.mem.eql(u8, units, "userSpaceOnUse")) return error.UnsupportedSvg;
    const out = try arena.create(paint.Linear);
    out.* = .{ .id = attr(tag, "id") orelse return error.UnsupportedSvg, .line = .{
        try number(attr(tag, "x1") orelse return error.UnsupportedSvg),
        try number(attr(tag, "y1") orelse return error.UnsupportedSvg),
        try number(attr(tag, "x2") orelse return error.UnsupportedSvg),
        try number(attr(tag, "y2") orelse return error.UnsupportedSvg),
    } };
    return out;
}

fn addStop(to: *paint.Linear, tag: []const u8) Error!void {
    if (to.count == types.max_gradient_stops) return error.UnsupportedSvg;
    const rgb = try color(attr(tag, "stop-color")) orelse return error.UnsupportedSvg;
    to.stops[to.count] = .{ .offset = try number(attr(tag, "offset") orelse "0"), .rgb = rgb };
    to.count += 1;
}

/// The fill of a path. A gradient is in the path's own coordinates, so a moved path
/// with a gradient is not supported.
fn source(tag: []const u8, gradients: []const *paint.Linear, m: Affine) Error!?paint.Source {
    const fill = attr(tag, "fill");
    if (fill) |v| if (std.mem.startsWith(u8, v, "url(#") and std.mem.endsWith(u8, v, ")")) {
        if (!m.isIdentity()) return error.UnsupportedSvg;
        const id = v["url(#".len .. v.len - 1];
        for (gradients) |g| if (std.mem.eql(u8, g.id, id)) return .{ .gradient = g };
        return error.UnsupportedSvg;
    };
    return if (try color(fill)) |rgb| .{ .solid = rgb } else null;
}

/// Null means "draw nothing". A missing fill is black, as in SVG.
fn color(value: ?[]const u8) Error!?hex_util.Rgb {
    const v = value orelse return .{ .r = 0, .g = 0, .b = 0 };
    if (std.mem.eql(u8, v, "none") or std.mem.eql(u8, v, "transparent")) return null;
    if (std.mem.eql(u8, v, "white")) return .{ .r = 255, .g = 255, .b = 255 };
    if (std.mem.eql(u8, v, "black") or std.mem.eql(u8, v, "currentColor")) return .{ .r = 0, .g = 0, .b = 0 };
    // The other CSS names that the embedded icons use.
    if (std.mem.eql(u8, v, "red")) return .{ .r = 255, .g = 0, .b = 0 };
    if (std.mem.eql(u8, v, "gray")) return .{ .r = 128, .g = 128, .b = 128 };
    if (std.mem.eql(u8, v, "navy")) return .{ .r = 0, .g = 0, .b = 128 };
    return hex_util.parseHex(v) orelse error.UnsupportedSvg;
}

// ------------------------------------------------------------------
// Path data
// ------------------------------------------------------------------

const Scanner = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(self: *Scanner) void {
        while (self.i < self.s.len and (std.ascii.isWhitespace(self.s[self.i]) or self.s[self.i] == ',')) self.i += 1;
    }

    fn command(self: *Scanner) ?u8 {
        self.skip();
        if (self.i >= self.s.len or !std.ascii.isAlphabetic(self.s[self.i])) return null;
        self.i += 1;
        return self.s[self.i - 1];
    }

    /// Handles run-together numbers such as `1.5.5-2`.
    fn next(self: *Scanner) Error!f32 {
        self.skip();
        const start = self.i;
        var dot = false;
        while (self.i < self.s.len) : (self.i += 1) {
            const c = self.s[self.i];
            const after_e = self.i > start and (self.s[self.i - 1] | 0x20) == 'e';
            if (c == '-' or c == '+') {
                if (self.i != start and !after_e) break;
            } else if (c == '.') {
                if (dot) break;
                dot = true;
            } else if (!std.ascii.isDigit(c) and (c | 0x20) != 'e') break;
        }
        return number(self.s[start..self.i]);
    }

    /// Arc flags may have no separator: `a1 1 0 01.5.5`.
    fn flag(self: *Scanner) Error!bool {
        self.skip();
        if (self.i >= self.s.len or (self.s[self.i] != '0' and self.s[self.i] != '1')) return error.UnsupportedSvg;
        self.i += 1;
        return self.s[self.i - 1] == '1';
    }

    fn point(self: *Scanner, from: Point) Error!Point {
        const x = try self.next();
        return .{ .x = from.x + x, .y = from.y + try self.next() };
    }
};

const curve_steps = 12;

const Pen = struct {
    arena: std.mem.Allocator,
    edges: std.ArrayList(Edge) = .empty,
    t: Affine,
    at: Point = .{ .x = 0, .y = 0 },
    start: Point = .{ .x = 0, .y = 0 },

    fn map(self: *const Pen, p: Point) Point {
        const t = self.t;
        return .{ .x = t.a * p.x + t.c * p.y + t.e, .y = t.b * p.x + t.d * p.y + t.f };
    }

    fn line(self: *Pen, to: Point) Error!void {
        try self.edges.append(self.arena, .{ .a = self.map(self.at), .b = self.map(to) });
        self.at = to;
    }

    /// Fill closes every open subpath.
    fn close(self: *Pen) Error!void {
        if (self.at.x == self.start.x and self.at.y == self.start.y) return;
        try self.line(self.start);
        self.edges.items[self.edges.items.len - 1].closing = true;
    }

    fn cubic(self: *Pen, c1: Point, c2: Point, to: Point) Error!void {
        const p = self.at;
        for (1..curve_steps + 1) |i| {
            const t = @as(f32, @floatFromInt(i)) / curve_steps;
            const u = 1 - t;
            const k = [4]f32{ u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t };
            try self.line(.{
                .x = k[0] * p.x + k[1] * c1.x + k[2] * c2.x + k[3] * to.x,
                .y = k[0] * p.y + k[1] * c1.y + k[2] * c2.y + k[3] * to.y,
            });
        }
    }

    fn quad(self: *Pen, c: Point, to: Point) Error!void {
        const p = self.at;
        try self.cubic(mix(p, c, 2.0 / 3.0), mix(to, c, 2.0 / 3.0), to);
    }

    /// SVG 1.1 appendix F.6.5: endpoint to centre form.
    fn arc(self: *Pen, rx0: f32, ry0: f32, degrees: f32, large: bool, sweep: bool, to: Point) Error!void {
        var rx = @abs(rx0);
        var ry = @abs(ry0);
        const from = self.at;
        if (rx == 0 or ry == 0 or (from.x == to.x and from.y == to.y)) return self.line(to);
        const phi = std.math.degreesToRadians(degrees);
        const cos = @cos(phi);
        const sin = @sin(phi);
        const hx = (from.x - to.x) / 2;
        const hy = (from.y - to.y) / 2;
        const x1 = cos * hx + sin * hy;
        const y1 = cos * hy - sin * hx;
        const grow = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
        if (grow > 1) {
            rx *= @sqrt(grow);
            ry *= @sqrt(grow);
        }
        const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        const root = @sqrt(@max(0, (rx * rx * ry * ry - den) / den)) * @as(f32, if (large == sweep) -1 else 1);
        const cx1 = root * rx * y1 / ry;
        const cy1 = -root * ry * x1 / rx;
        const c = Point{ .x = cos * cx1 - sin * cy1 + (from.x + to.x) / 2, .y = sin * cx1 + cos * cy1 + (from.y + to.y) / 2 };
        const a0 = std.math.atan2((y1 - cy1) / ry, (x1 - cx1) / rx);
        var turn = std.math.atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - a0;
        if (sweep and turn < 0) turn += std.math.tau;
        if (!sweep and turn > 0) turn -= std.math.tau;
        for (1..curve_steps) |i| {
            const a = a0 + turn * @as(f32, @floatFromInt(i)) / curve_steps;
            const ex = rx * @cos(a);
            const ey = ry * @sin(a);
            try self.line(.{ .x = c.x + cos * ex - sin * ey, .y = c.y + sin * ex + cos * ey });
        }
        try self.line(to);
    }
};

fn mix(a: Point, b: Point, t: f32) Point {
    return .{ .x = a.x + (b.x - a.x) * t, .y = a.y + (b.y - a.y) * t };
}

fn mirror(p: Point, about: Point) Point {
    return .{ .x = 2 * about.x - p.x, .y = 2 * about.y - p.y };
}

fn flatten(arena: std.mem.Allocator, d: []const u8, t: Affine) Error![]const Edge {
    var pen = Pen{ .arena = arena, .t = t };
    var s = Scanner{ .s = d };
    var cmd: u8 = 0;
    var last_control: ?Point = null;
    var last_kind: u8 = 0;
    const origin = Point{ .x = 0, .y = 0 };

    while (true) {
        s.skip();
        if (s.i >= s.s.len) break;
        // Coordinates with no letter repeat the last command; after a move they are lines.
        cmd = s.command() orelse switch (cmd) {
            0, 'Z', 'z' => return error.UnsupportedSvg,
            'M' => 'L',
            'm' => 'l',
            else => cmd,
        };
        const relative = std.ascii.isLower(cmd);
        const base = if (relative) pen.at else origin;
        const kind = std.ascii.toUpper(cmd);
        var control: ?Point = null;
        switch (kind) {
            'M' => {
                const p = try s.point(base);
                try pen.close();
                pen.at = p;
                pen.start = p;
            },
            'L' => try pen.line(try s.point(base)),
            'H' => try pen.line(.{ .x = base.x + try s.next(), .y = pen.at.y }),
            'V' => try pen.line(.{ .x = pen.at.x, .y = base.y + try s.next() }),
            'Q', 'T' => {
                const c = if (kind == 'Q') try s.point(base) else if (last_control != null and (last_kind == 'Q' or last_kind == 'T')) mirror(last_control.?, pen.at) else pen.at;
                control = c;
                try pen.quad(c, try s.point(base));
            },
            'C', 'S' => {
                const c1 = if (kind == 'C') try s.point(base) else if (last_control != null and (last_kind == 'C' or last_kind == 'S')) mirror(last_control.?, pen.at) else pen.at;
                const c2 = try s.point(base);
                control = c2;
                try pen.cubic(c1, c2, try s.point(base));
            },
            'A' => {
                const rx = try s.next();
                const ry = try s.next();
                const angle = try s.next();
                const large = try s.flag();
                const sweep = try s.flag();
                try pen.arc(rx, ry, angle, large, sweep, try s.point(base));
            },
            'Z' => try pen.line(pen.start),
            else => return error.UnsupportedSvg,
        }
        last_control = control;
        last_kind = kind;
    }
    try pen.close();
    return pen.edges.items;
}

// ------------------------------------------------------------------
// Shapes and coverage
// ------------------------------------------------------------------

fn disc(arena: std.mem.Allocator, edges: *std.ArrayList(Edge), c: Point, r: f32) Error!void {
    const sides = 24;
    var prev = Point{ .x = c.x + r, .y = c.y };
    for (1..sides + 1) |i| {
        const a = std.math.tau * @as(f32, @floatFromInt(i)) / sides;
        const p = Point{ .x = c.x + r * @cos(a), .y = c.y + r * @sin(a) };
        try edges.append(arena, .{ .a = prev, .b = p });
        prev = p;
    }
}

/// A stroke is a box around each segment and a disc at each joint, all wound the same way
/// so that overlaps add up instead of cancelling.
fn outline(arena: std.mem.Allocator, path: []const Edge, width: f32, round_cap: bool) Error![]const Edge {
    var out: std.ArrayList(Edge) = .empty;
    var end: ?Point = null;
    for (path) |e| {
        if (e.closing) continue;
        // An open subpath needs a disc at its start too.
        if (round_cap and (end == null or end.?.x != e.a.x or end.?.y != e.a.y)) try disc(arena, &out, e.a, width / 2);
        end = e.b;
        const dx = e.b.x - e.a.x;
        const dy = e.b.y - e.a.y;
        const len = @sqrt(dx * dx + dy * dy);
        if (len == 0) continue;
        const nx = -dy / len * width / 2;
        const ny = dx / len * width / 2;
        const box = [4]Point{
            .{ .x = e.a.x - nx, .y = e.a.y - ny }, .{ .x = e.b.x - nx, .y = e.b.y - ny },
            .{ .x = e.b.x + nx, .y = e.b.y + ny }, .{ .x = e.a.x + nx, .y = e.a.y + ny },
        };
        for (0..4) |i| try out.append(arena, .{ .a = box[i], .b = box[(i + 1) % 4] });
        try disc(arena, &out, e.b, width / 2);
    }
    return out.items;
}

const rows_per_pixel = 16;
const Crossing = struct {
    x: f32,
    winding: i32,

    fn before(_: void, a: Crossing, b: Crossing) bool {
        return a.x < b.x;
    }
};

/// Fraction of each pixel inside the shape, by the nonzero rule.
fn cover(arena: std.mem.Allocator, edges: []const Edge, width: u32, height: u32) Error![]const f32 {
    const out = try arena.alloc(f32, @as(usize, width) * height);
    @memset(out, 0);
    if (edges.len == 0) return out;
    const hits = try arena.alloc(Crossing, edges.len);
    const max_x: f32 = @floatFromInt(width);

    for (0..@as(usize, height) * rows_per_pixel) |row| {
        const y = (@as(f32, @floatFromInt(row)) + 0.5) / rows_per_pixel;
        var n: usize = 0;
        for (edges) |e| {
            if ((e.a.y <= y) == (e.b.y <= y)) continue;
            hits[n] = .{
                .x = e.a.x + (y - e.a.y) / (e.b.y - e.a.y) * (e.b.x - e.a.x),
                .winding = if (e.b.y > e.a.y) 1 else -1,
            };
            n += 1;
        }
        if (n < 2) continue;
        std.mem.sort(Crossing, hits[0..n], {}, Crossing.before);
        const line = out[row / rows_per_pixel * width ..][0..width];
        var winding: i32 = 0;
        for (hits[0 .. n - 1], hits[1..n]) |h, next| {
            winding += h.winding;
            if (winding != 0) addSpan(line, std.math.clamp(h.x, 0, max_x), std.math.clamp(next.x, 0, max_x));
        }
    }
    return out;
}

fn addSpan(line: []f32, from: f32, to: f32) void {
    if (to <= from) return;
    var x: usize = @intFromFloat(from);
    while (x < line.len and @as(f32, @floatFromInt(x)) < to) : (x += 1) {
        const left: f32 = @floatFromInt(x);
        line[x] += (@min(to, left + 1) - @max(from, left)) / rows_per_pixel;
    }
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

fn alphaSum(svg: []const u8) !f32 {
    var s = try draw(std.testing.allocator, svg, 10, 10);
    defer s.deinit(std.testing.allocator);
    var total: f32 = 0;
    for (s.pixels) |p| total += p[3];
    return total;
}

test "areas match geometry" {
    const near = std.testing.expectApproxEqAbs;
    try near(16, try alphaSum("<path fill=\"#fff\" d=\"M2 2H6V6H2z\"/>"), 0.01);
    try near(8, try alphaSum("<path fill=\"#fff\" fill-opacity=\".5\" d=\"M2 2h4v4h-4z\"/>"), 0.01);
    try near(std.math.pi * 9, try alphaSum("<circle cx=\"5\" cy=\"5\" r=\"3\" fill=\"#fff\"/>"), 0.4);
    try near(std.math.pi * 9, try alphaSum("<path fill=\"#fff\" d=\"M2 5a3 3 0 1 1 6 0a3 3 0 11-6 0\"/>"), 0.4);
    // A hole wound the other way stays open.
    try near(12, try alphaSum("<path fill=\"#fff\" d=\"M2 2H6V6H2zM3 3V5H5V3z\"/>"), 0.01);
    // A 1-pixel stroke around a 4 by 4 square, with round corners.
    try near(16, try alphaSum("<path fill=\"none\" stroke=\"#fff\" d=\"M3 3H7V7H3z\"/>"), 0.3);
}

test "unknown SVG is an error, not a blank badge" {
    try std.testing.expectError(error.UnsupportedSvg, alphaSum("<text>hi</text>"));
    try std.testing.expectError(error.UnsupportedSvg, alphaSum("<path fill=\"url(#g)\" d=\"M0 0H1V1z\"/>"));
}

test "a stroke is scaled with its path and is not closed" {
    const near = std.testing.expectApproxEqAbs;
    // A 4 pixel line, 1 wide after scale(2).
    const line = "<path fill=\"none\" stroke=\"#fff\" stroke-width=\".5\" d=\"M1 2H3\" transform=\"scale(2)\"/>";
    try near(4 + std.math.pi / 8.0, try alphaSum(line), 0.1);
    // Two sides of a square: the third would double back along the diagonal.
    try near(8, try alphaSum("<path fill=\"none\" stroke=\"#fff\" d=\"M2 2H6V6\"/>"), 0.6);
}
