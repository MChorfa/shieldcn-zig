const std = @import("std");
const types = @import("../core/types.zig");
const hex_util = @import("../util/hex.zig");
const svg = @import("svg.zig");
const raster = @import("raster.zig");
const Coverage = @import("coverage.zig").Coverage;

/// shieldcn-zig — render/paint.zig
/// What fills a shape in the PNG: one color or a linear gradient.
pub const Stop = struct { offset: f32, rgb: hex_util.Rgb };

/// A `<linearGradient gradientUnits="userSpaceOnUse">` from the badge's SVG.
pub const Linear = struct {
    id: []const u8,
    /// x1, y1, x2, y2.
    line: [4]f32,
    stops: [types.max_gradient_stops]Stop = undefined,
    count: usize = 0,

    /// The color at a point. Channels are mixed as sRGB values, as browsers do by default.
    fn at(self: *const Linear, x: f32, y: f32) [3]f32 {
        if (self.count == 0) return @splat(0);
        const dx = self.line[2] - self.line[0];
        const dy = self.line[3] - self.line[1];
        const length2 = dx * dx + dy * dy;
        const t = if (length2 > 0) ((x - self.line[0]) * dx + (y - self.line[1]) * dy) / length2 else 1;
        var low = self.stops[0];
        if (t <= low.offset) return channels(low.rgb);
        for (self.stops[1..self.count]) |high| {
            if (t <= high.offset) {
                const k = if (high.offset > low.offset) (t - low.offset) / (high.offset - low.offset) else 1;
                var out: [3]f32 = undefined;
                for (&out, channels(low.rgb), channels(high.rgb)) |*o, a, b| o.* = a + (b - a) * k;
                return out;
            }
            low = high;
        }
        return channels(low.rgb);
    }
};

pub const Source = union(enum) { solid: hex_util.Rgb, gradient: *const Linear };

fn channels(rgb: hex_util.Rgb) [3]f32 {
    return .{ unit(rgb.r), unit(rgb.g), unit(rgb.b) };
}

fn unit(v: u8) f32 {
    return @as(f32, @floatFromInt(v)) / 255;
}

pub const Surface = struct {
    width: u32,
    height: u32,
    /// Premultiplied RGBA, 0 to 1.
    pixels: [][4]f32,

    pub fn deinit(self: *Surface, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
    }

    pub fn paint(self: *Surface, shape: Coverage, clip: ?Coverage, source: Source, opacity: f32) void {
        const flat: [3]f32 = switch (source) {
            .solid => |rgb| channels(rgb),
            .gradient => @splat(0),
        };
        for (shape.data, 0..) |c, i| {
            const x = shape.x + i % shape.width;
            const y = shape.y + i / shape.width;
            const p = &self.pixels[y * self.width + x];
            const a = @min(c, 1) * opacity * if (clip) |k| @min(k.at(x, y), 1) else 1;
            const src = switch (source) {
                .solid => flat,
                // Sampled at the middle of the pixel.
                .gradient => |g| g.at(
                    @as(f32, @floatFromInt(x)) + 0.5,
                    @as(f32, @floatFromInt(y)) + 0.5,
                ),
            };
            for (0..3) |k| p[k] = src[k] * a + p[k] * (1 - a);
            p[3] = a + p[3] * (1 - a);
        }
    }
};

/// The gradient line of CSS `linear-gradient(<angle>deg, ...)` in a box of w by h:
/// x1, y1, x2, y2. It runs through the middle and is just long enough to reach the corners.
pub fn gradientLine(angle: f32, w: f32, h: f32) [4]f32 {
    const radians = std.math.degreesToRadians(angle);
    const sin = @sin(radians);
    const cos = @cos(radians);
    const half = (@abs(w * sin) + @abs(h * cos)) / 2;
    return .{ w / 2 - sin * half, h / 2 + cos * half, w / 2 + sin * half, h / 2 - cos * half };
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

const red: hex_util.Rgb = .{ .r = 255, .g = 0, .b = 0 };
const green: hex_util.Rgb = .{ .r = 0, .g = 255, .b = 0 };
const blue: hex_util.Rgb = .{ .r = 0, .g = 0, .b = 255 };

/// A badge of 100 by 32 with no text, so that every pixel is background.
fn blank(angle: f32, stops: []const hex_util.Rgb) types.BadgeConfig {
    var gradient: types.Gradient = .{ .angle = angle, .count = @intCast(stops.len), .stops = undefined };
    @memcpy(gradient.stops[0..stops.len], stops);
    const colors: types.ResolvedColors = .{ .label_bg = "#111111", .label_fg = "#fff", .value_bg = "#3f3f46", .value_fg = "#fff", .border = null };
    return .{ .label = "", .value = "", .pad_x = 50, .colors = colors, .gradient = gradient };
}

fn drawn(config: types.BadgeConfig) !Surface {
    const markup = try svg.renderBadgeSvg(std.testing.allocator, config);
    defer std.testing.allocator.free(markup);
    return raster.draw(std.testing.allocator, markup, 100, 32);
}

/// Red, green, blue and alpha of one pixel, 0 to 255.
fn pixel(surface: Surface, x: usize, y: usize) [4]f32 {
    var out = surface.pixels[y * surface.width + x];
    for (&out) |*v| v.* *= 255;
    return out;
}

/// The CSS rule, written out apart from `gradientLine`: how far along a pixel centre is.
fn cssPosition(degrees: f32, x: usize, y: usize) f32 {
    const a = std.math.degreesToRadians(degrees);
    const length = @abs(100 * @sin(a)) + @abs(32 * @cos(a));
    const dx = @as(f32, @floatFromInt(x)) + 0.5 - 50;
    const dy = @as(f32, @floatFromInt(y)) + 0.5 - 16;
    return std.math.clamp((dx * @sin(a) - dy * @cos(a)) / length + 0.5, 0, 1);
}

test "pixels follow the CSS angle rule" {
    const points = [_][2]usize{ .{ 8, 3 }, .{ 50, 1 }, .{ 91, 3 }, .{ 1, 16 }, .{ 50, 16 }, .{ 98, 16 }, .{ 8, 28 }, .{ 50, 30 }, .{ 91, 28 }, .{ 27, 11 } };
    for ([_]f32{ 0, 45, 90, 135, 180, 300 }) |angle| {
        var surface = try drawn(blank(angle, &.{ red, blue }));
        defer surface.deinit(std.testing.allocator);
        for (points) |p| {
            const t = cssPosition(angle, p[0], p[1]);
            const got = pixel(surface, p[0], p[1]);
            const want = [4]f32{ 255 * (1 - t), 0, 255 * t, 255 };
            for (got, want) |g, w| try std.testing.expectApproxEqAbs(w, g, 1.5);
        }
    }
}

test "the first color is where CSS puts it" {
    // Angle, a pixel near the start of the gradient line, and one near its end.
    const cases = [_]struct { f32, [2]usize, [2]usize }{
        .{ 0, .{ 50, 30 }, .{ 50, 1 } },
        .{ 45, .{ 6, 29 }, .{ 93, 2 } },
        .{ 90, .{ 1, 16 }, .{ 98, 16 } },
        .{ 135, .{ 6, 2 }, .{ 93, 29 } },
        .{ 180, .{ 50, 1 }, .{ 50, 30 } },
    };
    for (cases) |case| {
        var surface = try drawn(blank(case[0], &.{ red, blue }));
        defer surface.deinit(std.testing.allocator);
        const start = pixel(surface, case[1][0], case[1][1]);
        const end = pixel(surface, case[2][0], case[2][1]);
        try std.testing.expect(start[0] > 200 and start[2] < 55);
        try std.testing.expect(end[2] > 200 and end[0] < 55);
    }
}

test "colors are mixed in sRGB, and stops are evenly spaced" {
    var two = try drawn(blank(90, &.{ red, blue }));
    defer two.deinit(std.testing.allocator);
    // Halfway is half of each value. Mixing in linear light would give about 187.
    try std.testing.expectApproxEqAbs(126, pixel(two, 50, 16)[0], 1.5);
    try std.testing.expectApproxEqAbs(129, pixel(two, 50, 16)[2], 1.5);

    var three = try drawn(blank(90, &.{ red, green, blue }));
    defer three.deinit(std.testing.allocator);
    try std.testing.expect(pixel(three, 49, 16)[1] > 248);
    try std.testing.expectApproxEqAbs(128, pixel(three, 25, 16)[1], 4);
    try std.testing.expectApproxEqAbs(128, pixel(three, 75, 16)[2], 4);
}

test "rounded corners stay transparent in every variant" {
    for ([_]types.BadgeStyle{ .default, .outline, .ghost }) |style| {
        var config = blank(90, &.{ red, blue });
        config.style = style;
        var surface = try drawn(config);
        defer surface.deinit(std.testing.allocator);
        for ([_][2]usize{ .{ 0, 0 }, .{ 99, 0 }, .{ 0, 31 }, .{ 99, 31 } }) |corner| {
            try std.testing.expectEqual(0, pixel(surface, corner[0], corner[1])[3]);
        }
        try std.testing.expectEqual(255, pixel(surface, 50, 16)[3]);
    }
}

test "split mode has one gradient and no halves" {
    var config = blank(90, &.{ red, blue });
    var single = try drawn(config);
    defer single.deinit(std.testing.allocator);
    config.split = true;
    var split = try drawn(config);
    defer split.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices([4]f32, single.pixels, split.pixels);
}

test "the gradient id takes the suffix" {
    const inner = try svg.renderBadgeInner(std.testing.allocator, blank(90, &.{ red, blue }), "_2", 40);
    defer std.testing.allocator.free(inner);
    try std.testing.expect(std.mem.indexOf(u8, inner, "<linearGradient id=\"gradient_2\" gradientUnits=\"userSpaceOnUse\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, inner, "fill=\"url(#gradient_2)\"") != null);
}
