const std = @import("std");
const types = @import("../core/types.zig");
const auto_icons = @import("../icons/auto.zig");
const icon_resolver = @import("../icons/resolver.zig");
const router = @import("router.zig");
const embedded = @import("../icons/embedded.zig");
const svg = @import("../render/svg.zig");
const png = @import("../render/png.zig");
const raster = @import("../render/raster.zig");

/// shieldcn-zig — server/badge_icon.zig
/// Which icon a badge gets: `?logo=` first, else one picked from the route.
///
/// Either an inline 24×24 path, or the paths of an embedded SVG.
pub const Icon = struct {
    path: ?[]const u8 = null,
    paths: ?[]types.IconPathData = null,
    viewbox_size: f32 = 24.0,
    /// Owns the strings that `paths` points at.
    parsed: ?icon_resolver.ParsedSvg = null,

    pub fn deinit(self: *Icon, allocator: std.mem.Allocator) void {
        if (self.paths) |arr| allocator.free(arr);
        if (self.parsed) |*parsed| parsed.deinit(allocator);
    }

    /// An icon that cannot be loaded is left out; the badge is still drawn.
    fn loadEmbedded(self: *Icon, allocator: std.mem.Allocator, slug: []const u8, is_dark: bool) void {
        const svg_raw = icon_resolver.resolveIcon(slug, is_dark) orelse return;
        self.load(allocator, svg_raw);
    }

    fn load(self: *Icon, allocator: std.mem.Allocator, svg_raw: []const u8) void {
        self.parsed = icon_resolver.parseSvgPaths(allocator, svg_raw) catch return;
        const parsed = &self.parsed.?;
        if (parsed.paths.items.len == 0) return;
        self.viewbox_size = parseViewBoxSize(parsed.view_box);

        self.paths = allocator.dupe(types.IconPathData, parsed.paths.items) catch return;
    }
};

/// A user logo takes precedence; an unknown one gives no icon, not the automatic one.
pub fn resolve(allocator: std.mem.Allocator, route: router.Route) Icon {
    const is_dark = route.query.mode == .dark;
    var icon: Icon = .{};

    if (route.query.logo) |logo| {
        if (auto_icons.getInlineIcon(logo)) |p| {
            icon.path = p;
        } else icon.loadEmbedded(allocator, logo, is_dark);
        return icon;
    }

    // Auto-icon based on provider/topic
    const topic: ?[]const u8 = if (route.segments.len > 1) route.segments[1] else null;
    if (auto_icons.resolveAutoIcon(route.provider, topic)) |result| {
        if (result.inline_slug) |slug| {
            icon.path = auto_icons.getInlineIcon(slug);
        } else if (result.embedded_slug) |slug| icon.loadEmbedded(allocator, slug, is_dark);
    }
    return icon;
}

/// Parse the max dimension from an SVG viewBox string like "0 0 100 100" or "0 1 100 97.53".
/// Returns 24.0 if parsing fails (matching inline icon default).
fn parseViewBoxSize(view_box: ?[]const u8) f32 {
    const vb = view_box orelse return 24.0;
    // Split by space, take last two (width, height), return max
    var it = std.mem.tokenizeScalar(u8, vb, ' ');
    var w: f32 = 24.0;
    var h: f32 = 24.0;
    var i: u8 = 0;
    while (it.next()) |part| : (i += 1) {
        if (i == 2) w = std.fmt.parseFloat(f32, part) catch 24.0;
        if (i == 3) h = std.fmt.parseFloat(f32, part) catch 24.0;
    }
    return @max(w, h);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

/// Draws one icon alone, on a badge with no background and no text.
/// `in_box` is false for an icon that needs a clip-path, which is not applied.
fn expectDrawn(svg_raw: []const u8, in_box: bool) !void {
    const allocator = std.testing.allocator;
    var icon: Icon = .{};
    defer icon.deinit(allocator);
    icon.load(allocator, svg_raw);
    const config: types.BadgeConfig = .{
        .label = "",
        .value = "",
        .style = .ghost,
        .colors = .{ .label_bg = "#000", .label_fg = "#fff", .value_bg = "#000", .value_fg = "#fff", .border = null },
        .icon_paths = icon.paths orelse return error.NoShapes,
        .icon_viewbox_size = icon.viewbox_size,
        .icon_fill_opacity = 0.85,
    };
    const markup = try svg.renderBadgeSvg(allocator, config);
    defer allocator.free(markup);
    if (std.mem.indexOf(u8, markup, "url(#") != null) return error.PaintNeverDefined;
    allocator.free(try png.renderBadgePng(allocator, config));

    const width: u32 = @intFromFloat(@round(svg.badgeWidth(config)));
    var surface = try raster.draw(allocator, markup, width, config.height);
    defer surface.deinit(allocator);
    var inside: f32 = 0;
    var outside: f32 = 0;
    for (surface.pixels, 0..) |pixel, i| {
        const x = i % width;
        const y = i / width;
        // The icon sits at x 12, y 8 and is 16 wide; one pixel of slack for strokes.
        const boxed = x >= 11 and x <= 28 and y >= 7 and y <= 24;
        if (boxed) inside += pixel[3] else outside += pixel[3];
    }
    if (inside < 4) return error.NothingVisible;
    if (in_box and outside > 1) return error.DrawnOutsideItsBox;
}

test "every embedded icon draws inside its box as SVG and PNG" {
    @setEvalBranchQuota(20_000);
    var total: usize = 0;
    var failed: usize = 0;
    inline for (@typeInfo(embedded).@"struct".decls) |decl| {
        if (@typeInfo(@TypeOf(@field(embedded, decl.name))) == .pointer) {
            total += 1;
            // Its background square is 2 pixels wider than the icon, trimmed only by a clip.
            const clipped = std.mem.eql(u8, decl.name, "developer_icons");
            expectDrawn(@field(embedded, decl.name), !clipped) catch |err| {
                std.debug.print("icon {s}: {t}\n", .{ decl.name, err });
                failed += 1;
            };
        }
    }
    if (failed != 0) std.debug.print("{d} of {d} icons failed\n", .{ failed, total });
    try std.testing.expect(total > 300);
    try std.testing.expectEqual(0, failed);
}
