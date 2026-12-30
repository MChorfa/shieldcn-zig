const std = @import("std");
const types = @import("../core/types.zig");
const hex_util = @import("../util/hex.zig");

/// shieldcn-zig — icons/extract.zig
/// Reads the drawn shapes of an embedded icon into path data with plain paint.
///
/// This is not an SVG engine. It knows path, rect, circle, use, inherited paint and
/// transforms. Definitions, masks, clips and filters are not applied, and a gradient
/// becomes the average of its stops.
pub const Shape = types.IconPathData;

pub const ParsedSvg = struct {
    view_box: ?[]const u8 = null,
    /// The strings point into the SVG that was parsed, or into `owned`.
    paths: std.ArrayList(Shape) = .empty,
    owned: std.ArrayList([]const u8) = .empty,

    pub fn deinit(self: *ParsedSvg, allocator: std.mem.Allocator) void {
        for (self.owned.items) |s| allocator.free(s);
        self.owned.deinit(allocator);
        self.paths.deinit(allocator);
    }

    fn print(self: *ParsedSvg, allocator: std.mem.Allocator, comptime fmt: []const u8, args: anytype) ![]const u8 {
        const s = try std.fmt.allocPrint(allocator, fmt, args);
        errdefer allocator.free(s);
        try self.owned.append(allocator, s);
        return s;
    }
};

/// What `<svg>` and `<g>` pass down to the shapes inside them.
const Scope = struct {
    fill: ?[]const u8 = null,
    stroke: ?[]const u8 = null,
    stroke_width: ?[]const u8 = null,
    transform: []const u8 = "",
};

const max_depth = 16;

const Walk = struct {
    allocator: std.mem.Allocator,
    svg: []const u8,
    out: *ParsedSvg,
    scopes: [max_depth]Scope = @splat(.{}),
    depth: usize = 0,
    /// How many definition elements we are inside; nothing there is drawn.
    hidden: usize = 0,
    /// Whether any shape names a color itself.
    own_color: bool = false,
    /// Shapes whose color comes from an ancestor.
    ancestral: std.ArrayList(usize) = .empty,

    fn visit(self: *Walk, tag: []const u8) !void {
        const closing = tag.len > 0 and tag[0] == '/';
        const name = tagName(tag);
        const empty = std.mem.endsWith(u8, tag, "/");
        if (isDefinition(name)) {
            if (closing) self.hidden -|= 1 else if (!empty) self.hidden += 1;
            return;
        }
        if (self.hidden > 0) return;
        if (std.mem.eql(u8, name, "svg") or std.mem.eql(u8, name, "g")) {
            if (closing) self.depth -|= 1 else if (!empty) try self.enter(tag, name);
            return;
        }
        if (!closing) try self.shape(tag, name);
    }

    fn shape(self: *Walk, tag: []const u8, name: []const u8) !void {
        if (std.mem.eql(u8, name, "path")) {
            if (attr(tag, "d")) |d| try self.add(tag, d, null);
        } else if (std.mem.eql(u8, name, "rect")) {
            if (try self.rect(tag)) |d| try self.add(tag, d, null);
        } else if (std.mem.eql(u8, name, "circle")) {
            if (try self.circle(tag)) |d| try self.add(tag, d, null);
        } else if (std.mem.eql(u8, name, "use")) {
            // Only a reference to a single path.
            const href = attr(tag, "xlink:href") orelse attr(tag, "href") orelse return;
            if (href.len < 2 or href[0] != '#') return;
            const target = elementById(self.svg, href[1..]) orelse return;
            if (!std.mem.eql(u8, tagName(target), "path")) return;
            if (attr(target, "d")) |d| try self.add(target, d, attr(tag, "fill"));
        }
    }

    fn scope(self: *const Walk) Scope {
        return if (self.depth == 0) .{} else self.scopes[self.depth - 1];
    }

    fn enter(self: *Walk, tag: []const u8, name: []const u8) !void {
        if (self.depth == max_depth) return error.IconTooDeep;
        var next = self.scope();
        if (attr(tag, "fill")) |v| next.fill = v;
        if (attr(tag, "stroke")) |v| next.stroke = v;
        if (attr(tag, "stroke-width")) |v| next.stroke_width = v;
        next.transform = try self.join(next.transform, attr(tag, "transform"));
        if (std.mem.eql(u8, name, "svg")) if (self.out.view_box) |box| {
            next.transform = try self.join(try self.toOrigin(box), next.transform);
        };
        self.scopes[self.depth] = next;
        self.depth += 1;
    }

    /// A viewBox may start away from 0 0; the badge places icons as if it did not. A
    /// shift under one pixel of the default 16 is left alone, so those badges do not change.
    fn toOrigin(self: *Walk, view_box: []const u8) ![]const u8 {
        var it = std.mem.tokenizeAny(u8, view_box, " ,");
        const x = parseNumber(it.next(), 0);
        const y = parseNumber(it.next(), 0);
        const side = @max(parseNumber(it.next(), 0), parseNumber(it.next(), 0));
        if (@max(@abs(x), @abs(y)) * 16 < side) return "";
        return self.out.print(self.allocator, "translate({d} {d})", .{ -x, -y });
    }

    fn join(self: *Walk, outer: []const u8, inner: ?[]const u8) ![]const u8 {
        const in = inner orelse return outer;
        if (in.len == 0) return outer;
        if (outer.len == 0) return in;
        return self.out.print(self.allocator, "{s}{s}", .{ outer, in });
    }

    fn add(self: *Walk, tag: []const u8, d: []const u8, use_fill: ?[]const u8) !void {
        const around = self.scope();
        var out: Shape = .{ .d = d, .transform = try self.join(around.transform, attr(tag, "transform")) };
        const own = attr(tag, "fill") orelse use_fill;
        const fill = own orelse around.fill;
        if (own) |color| {
            if (!isNone(color)) self.own_color = true;
        }
        if (fill != null and isNone(fill.?)) {
            if (!try self.outlineOnly(&out, tag, around)) return;
        } else if (fill != null and isUrl(fill.?)) {
            if (try self.solid(fill.?)) |s| {
                out.fill = s.color;
                out.opacity = s.opacity * elementOpacity(tag);
            }
        } else {
            out.fill = fill;
            if (own == null and fill != null) {
                out.opacity = elementOpacity(tag);
                try self.ancestral.append(self.allocator, self.out.paths.items.len);
            }
        }
        try self.out.paths.append(self.allocator, out);
    }

    /// An icon with one color, set on an ancestor, takes the badge's icon color instead,
    /// as icons with no color do. Among colors of its own, the ancestor's one is kept.
    fn tintMonochrome(self: *Walk) void {
        if (self.own_color) return;
        for (self.ancestral.items) |i| {
            self.out.paths.items[i].fill = null;
            self.out.paths.items[i].opacity = 1;
        }
    }

    /// A stroke is kept only on a shape that is not filled. False if there is none.
    fn outlineOnly(self: *Walk, out: *Shape, tag: []const u8, around: Scope) !bool {
        const stroke = attr(tag, "stroke") orelse around.stroke orelse return false;
        if (isNone(stroke)) return false;
        out.fill = "none";
        out.stroke = if (isUrl(stroke)) (if (try self.solid(stroke)) |s| s.color else return false) else stroke;
        out.stroke_width = parseNumber(attr(tag, "stroke-width") orelse around.stroke_width, 1);
        return true;
    }

    const Solid = struct { color: []const u8, opacity: f32 };

    /// The average of a gradient's stops, each color weighted by its opacity.
    /// Null if there is nothing to average, so the badge's icon color is used.
    fn solid(self: *Walk, url: []const u8) !?Solid {
        const id = std.mem.trimEnd(u8, url["url(#".len..], ")");
        const gradient = elementById(self.svg, id) orelse return null;
        if (std.mem.endsWith(u8, gradient, "/")) return null;
        var sum: [3]f32 = @splat(0);
        var weight: f32 = 0;
        var stops: f32 = 0;
        var rest = self.svg[@intFromPtr(gradient.ptr) - @intFromPtr(self.svg.ptr) + gradient.len ..];
        while (nextTag(&rest)) |tag| {
            if (tag.len > 0 and tag[0] == '/' and std.mem.endsWith(u8, tagName(tag), "Gradient")) break;
            if (!std.mem.eql(u8, tagName(tag), "stop")) continue;
            const rgb = hex_util.parseHex(attr(tag, "stop-color") orelse "#000") orelse continue;
            const opacity = parseNumber(attr(tag, "stop-opacity"), 1);
            for (&sum, [3]u8{ rgb.r, rgb.g, rgb.b }) |*total, channel| {
                total.* += @as(f32, @floatFromInt(channel)) * opacity;
            }
            weight += opacity;
            stops += 1;
        }
        if (weight <= 0) return null;
        var mean: [3]u8 = undefined;
        for (&mean, sum) |*m, total| m.* = @intFromFloat(@round(std.math.clamp(total / weight, 0, 255)));
        const color = try self.out.print(self.allocator, "#{x:0>2}{x:0>2}{x:0>2}", .{ mean[0], mean[1], mean[2] });
        return .{ .color = color, .opacity = weight / stops };
    }

    fn rect(self: *Walk, tag: []const u8) !?[]const u8 {
        const x = parseNumber(attr(tag, "x"), 0);
        const y = parseNumber(attr(tag, "y"), 0);
        const w = parseNumber(attr(tag, "width"), 0);
        const h = parseNumber(attr(tag, "height"), 0);
        if (w <= 0 or h <= 0) return null;
        const corner = attr(tag, "rx") orelse attr(tag, "ry");
        const rx = @min(parseNumber(corner, 0), w / 2);
        const ry = @min(parseNumber(attr(tag, "ry") orelse corner, 0), h / 2);
        // Top edge, then each corner and side clockwise.
        return try self.out.print(
            self.allocator,
            "M{d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}" ++
                "h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}z",
            .{
                x + rx, y,          w - 2 * rx, rx, ry,  rx,  ry,         h - 2 * ry, rx, ry, -rx,
                ry,     2 * rx - w, rx,         ry, -rx, -ry, 2 * ry - h, rx,         ry, rx, -ry,
            },
        );
    }

    fn circle(self: *Walk, tag: []const u8) !?[]const u8 {
        const cx = parseNumber(attr(tag, "cx"), 0);
        const cy = parseNumber(attr(tag, "cy"), 0);
        const r = parseNumber(attr(tag, "r"), 0);
        if (r <= 0) return null;
        return try self.out.print(
            self.allocator,
            "M{d} {d}a{d} {d} 0 1 0 {d} 0a{d} {d} 0 1 0 {d} 0z",
            .{ cx - r, cy, r, r, 2 * r, r, r, -2 * r },
        );
    }
};

fn elementOpacity(tag: []const u8) f32 {
    return parseNumber(attr(tag, "opacity"), 1) * parseNumber(attr(tag, "fill-opacity"), 1);
}

fn isDefinition(name: []const u8) bool {
    const definitions = [_][]const u8{ "defs", "clipPath", "mask", "filter", "script", "symbol" };
    for (definitions) |d| if (std.mem.eql(u8, name, d)) return true;
    return false;
}

fn isNone(paint: []const u8) bool {
    return std.mem.eql(u8, paint, "none") or std.mem.eql(u8, paint, "transparent");
}

fn isUrl(paint: []const u8) bool {
    return std.mem.startsWith(u8, paint, "url(#");
}

fn parseNumber(text: ?[]const u8, default: f32) f32 {
    return std.fmt.parseFloat(f32, text orelse return default) catch default;
}

/// The text between the next `<` and `>`.
fn nextTag(rest: *[]const u8) ?[]const u8 {
    const open = std.mem.indexOfScalar(u8, rest.*, '<') orelse return null;
    const close = std.mem.indexOfScalarPos(u8, rest.*, open, '>') orelse return null;
    const tag = rest.*[open + 1 .. close];
    rest.* = rest.*[close + 1 ..];
    return tag;
}

fn tagName(tag: []const u8) []const u8 {
    const from: usize = if (tag.len > 0 and tag[0] == '/') 1 else 0;
    const end = std.mem.indexOfAnyPos(u8, tag, from, " \t\r\n/") orelse tag.len;
    return tag[from..end];
}

/// Value of `name="…"` in this tag only. Space must precede it, so `d` is not `id`.
fn attr(tag: []const u8, comptime name: []const u8) ?[]const u8 {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, tag, from, name ++ "=\"")) |at| {
        from = at + 1;
        if (at == 0 or !std.ascii.isWhitespace(tag[at - 1])) continue;
        const start = at + name.len + 2;
        const end = std.mem.indexOfScalarPos(u8, tag, start, '"') orelse return null;
        return tag[start..end];
    }
    return null;
}

fn elementById(svg: []const u8, id: []const u8) ?[]const u8 {
    var rest = svg;
    while (nextTag(&rest)) |tag| {
        if (attr(tag, "id")) |found| if (std.mem.eql(u8, found, id)) return tag;
    }
    return null;
}

/// The result borrows from `svg_raw`, which must outlive it.
pub fn parseSvgPaths(allocator: std.mem.Allocator, svg_raw: []const u8) !ParsedSvg {
    var result: ParsedSvg = .{};
    errdefer result.deinit(allocator);
    var walk: Walk = .{ .allocator = allocator, .svg = svg_raw, .out = &result };
    defer walk.ancestral.deinit(allocator);
    var rest = svg_raw;
    while (nextTag(&rest)) |tag| {
        // The viewBox is needed before the shapes are read.
        if (result.view_box == null and std.mem.eql(u8, tagName(tag), "svg")) result.view_box = attr(tag, "viewBox");
        try walk.visit(tag);
    }
    walk.tintMonochrome();
    return result;
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

fn expectShapes(svg: []const u8, expected: []const Shape) !void {
    var parsed = try parseSvgPaths(std.testing.allocator, svg);
    defer parsed.deinit(std.testing.allocator);
    try std.testing.expectEqual(expected.len, parsed.paths.items.len);
    for (expected, parsed.paths.items) |want, got| try std.testing.expectEqualDeep(want, got);
}

test "definitions are not drawn, and attributes stay with their own tag" {
    try expectShapes(
        "<svg><path id=\"a\" d=\"M1 1\"/><path d=\"M2 2\" fill=\"#fff\"/>" ++
            "<defs><clipPath id=\"c\"><path fill=\"#fff\" d=\"M0 0h9v9z\"/></clipPath></defs></svg>",
        &.{ .{ .d = "M1 1" }, .{ .d = "M2 2", .fill = "#fff" } },
    );
}

test "a gradient becomes the average of its stops" {
    try expectShapes(
        "<svg fill=\"url(#g)\"><path d=\"M1 1\"/><path fill=\"url(#h)\" opacity=\".5\" d=\"M2 2\"/>" ++
            "<defs><linearGradient id=\"g\"><stop stop-color=\"#000\"/><stop stop-color=\"#fff\"/></linearGradient>" ++
            "<radialGradient id=\"h\"><stop stop-color=\"#f00\" stop-opacity=\".5\"/><stop stop-opacity=\"0\"/>" ++
            "</radialGradient></defs></svg>",
        &.{
            .{ .d = "M1 1", .fill = "#808080" },
            .{ .d = "M2 2", .fill = "#ff0000", .opacity = 0.125 },
        },
    );
    // Nothing to average: the badge's own icon color is used.
    try expectShapes("<svg><path fill=\"url(#none)\" d=\"M1 1\"/></svg>", &.{.{ .d = "M1 1" }});
}

test "none is not filled, and a stroke is kept only then" {
    try expectShapes(
        "<svg fill=\"none\" stroke=\"#111\"><path d=\"M1 1\" stroke-width=\"5\"/>" ++
            "<path d=\"M2 2\" fill=\"#222\" stroke=\"#333\"/><path d=\"M3 3\" stroke=\"none\"/></svg>",
        &.{
            .{ .d = "M1 1", .fill = "none", .stroke = "#111", .stroke_width = 5 },
            .{ .d = "M2 2", .fill = "#222" },
        },
    );
}

test "an ancestor's color is kept only among other colors" {
    try expectShapes("<svg><g fill=\"#000\"><path d=\"M1 1\" opacity=\".5\"/></g></svg>", &.{.{ .d = "M1 1" }});
    try expectShapes(
        "<svg><g fill=\"#000\"><path d=\"M1 1\" opacity=\".5\"/></g><path fill=\"#f00\" d=\"M2 2\"/></svg>",
        &.{ .{ .d = "M1 1", .fill = "#000", .opacity = 0.5 }, .{ .d = "M2 2", .fill = "#f00" } },
    );
}

test "a viewBox origin is corrected only when it would show" {
    try expectShapes("<svg viewBox=\"1 1 100 100\"><path d=\"M1 1\"/></svg>", &.{.{ .d = "M1 1" }});
    try expectShapes(
        "<svg viewBox=\"-90 -90 64 64\"><path d=\"M1 1\"/></svg>",
        &.{.{ .d = "M1 1", .transform = "translate(90 90)" }},
    );
}

test "rect, circle, use and viewBox origin" {
    try expectShapes(
        "<svg viewBox=\"-2 3 10 10\"><defs><path id=\"p\" d=\"M9 9\"/></defs>" ++
            "<g transform=\"scale(2)\"><use xlink:href=\"#p\" fill=\"#abc\"/></g>" ++
            "<rect width=\"4\" height=\"2\"/><circle cx=\"5\" cy=\"5\" r=\"2\"/></svg>",
        &.{
            .{ .d = "M9 9", .fill = "#abc", .transform = "translate(2 -3)scale(2)" },
            .{
                .d = "M0 0h4a0 0 0 0 1 0 0v2a0 0 0 0 1 -0 0h-4a0 0 0 0 1 -0 -0v-2a0 0 0 0 1 0 -0z",
                .transform = "translate(2 -3)",
            },
            .{ .d = "M3 5a2 2 0 1 0 4 0a2 2 0 1 0 -4 0z", .transform = "translate(2 -3)" },
        },
    );
}
