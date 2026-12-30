const std = @import("std");

/// shieldcn-zig — render/coverage.zig
/// How much of each pixel a shape covers.
pub const Point = struct { x: f32, y: f32 };
/// `closing` marks the edge that only closes a subpath for filling; a stroke skips it.
pub const Edge = struct { a: Point, b: Point, closing: bool = false };

/// The box of pixels a shape touches, and nothing outside it. A badge has one shape per
/// character, so a full-size grid for each would cost the square of the text's length.
pub const Coverage = struct {
    x: usize = 0,
    y: usize = 0,
    width: usize = 0,
    height: usize = 0,
    /// Row by row, 0 to 1. Rounding can take it just past 1.
    data: []const f32 = &.{},

    pub fn at(self: *const Coverage, x: usize, y: usize) f32 {
        if (x < self.x or y < self.y or x >= self.x + self.width or y >= self.y + self.height) return 0;
        return self.data[(y - self.y) * self.width + (x - self.x)];
    }
};

const rows_per_pixel = 16;
const Crossing = struct {
    x: f32,
    winding: i32,

    fn before(_: void, a: Crossing, b: Crossing) bool {
        return a.x < b.x;
    }
};

/// The pixels of a `width` by `height` surface that the edges can touch, all zero.
fn box(arena: std.mem.Allocator, edges: []const Edge, width: u32, height: u32) error{OutOfMemory}!Coverage {
    var low = Point{ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var high = Point{ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for (edges) |e| for ([_]Point{ e.a, e.b }) |p| {
        low = .{ .x = @min(low.x, p.x), .y = @min(low.y, p.y) };
        high = .{ .x = @max(high.x, p.x), .y = @max(high.y, p.y) };
    };
    const w: f32 = @floatFromInt(width);
    const h: f32 = @floatFromInt(height);
    const x0: usize = @intFromFloat(@floor(std.math.clamp(low.x, 0, w)));
    const y0: usize = @intFromFloat(@floor(std.math.clamp(low.y, 0, h)));
    const x1: usize = @intFromFloat(@ceil(std.math.clamp(high.x, 0, w)));
    const y1: usize = @intFromFloat(@ceil(std.math.clamp(high.y, 0, h)));
    if (x1 <= x0 or y1 <= y0) return .{};
    const data = try arena.alloc(f32, (x1 - x0) * (y1 - y0));
    @memset(data, 0);
    return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0, .data = data };
}

/// Fraction of each pixel inside the shape, by the nonzero rule.
pub fn cover(arena: std.mem.Allocator, edges: []const Edge, width: u32, height: u32) error{OutOfMemory}!Coverage {
    const out = try box(arena, edges, width, height);
    if (out.data.len == 0) return out;
    const data = @constCast(out.data);
    const hits = try arena.alloc(Crossing, edges.len);
    const max_x: f32 = @floatFromInt(width);

    for (out.y * rows_per_pixel..(out.y + out.height) * rows_per_pixel) |row| {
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
        const line = data[(row / rows_per_pixel - out.y) * out.width ..][0..out.width];
        var winding: i32 = 0;
        for (hits[0 .. n - 1], hits[1..n]) |h, next| {
            winding += h.winding;
            if (winding != 0) addSpan(line, out.x, std.math.clamp(h.x, 0, max_x), std.math.clamp(next.x, 0, max_x));
        }
    }
    return out;
}

/// `line` starts at pixel `x0`.
fn addSpan(line: []f32, x0: usize, from: f32, to: f32) void {
    if (to <= from) return;
    var x: usize = @max(@as(usize, @intFromFloat(from)), x0);
    while (x < x0 + line.len and @as(f32, @floatFromInt(x)) < to) : (x += 1) {
        const left: f32 = @floatFromInt(x);
        line[x - x0] += (@min(to, left + 1) - @max(from, left)) / rows_per_pixel;
    }
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "a shape costs the pixels it touches, not the whole surface" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const p = [_]Point{ .{ .x = 900.5, .y = 3 }, .{ .x = 902, .y = 3 }, .{ .x = 902, .y = 5 }, .{ .x = 900.5, .y = 5 } };
    var edges: [4]Edge = undefined;
    for (&edges, 0..) |*e, i| e.* = .{ .a = p[i], .b = p[(i + 1) % 4] };
    const c = try cover(arena.allocator(), &edges, 1000, 100);
    try std.testing.expectEqual(4, c.data.len);
    try std.testing.expectApproxEqAbs(0.5, c.at(900, 3), 0.001);
    try std.testing.expectApproxEqAbs(1, c.at(901, 4), 0.001);
    for ([_][2]usize{ .{ 899, 3 }, .{ 902, 3 }, .{ 901, 2 }, .{ 901, 5 }, .{ 0, 0 } }) |q| {
        try std.testing.expectEqual(0, c.at(q[0], q[1]));
    }
    // Partly or wholly off the surface.
    try std.testing.expectEqual(2, (try cover(arena.allocator(), &edges, 901, 100)).data.len);
    try std.testing.expectEqual(0, (try cover(arena.allocator(), &edges, 800, 100)).data.len);
    try std.testing.expectEqual(0, (try cover(arena.allocator(), &.{}, 10, 10)).data.len);
}
