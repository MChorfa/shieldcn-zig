const std = @import("std");
const types = @import("../core/types.zig");
const auto_icons = @import("../icons/auto.zig");
const icon_resolver = @import("../icons/resolver.zig");
const router = @import("router.zig");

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
        self.parsed = icon_resolver.parseSvgPaths(allocator, svg_raw) catch return;
        const parsed = &self.parsed.?;
        if (parsed.paths.items.len == 0) return;
        self.viewbox_size = parseViewBoxSize(parsed.view_box);

        const arr = allocator.alloc(types.IconPathData, parsed.paths.items.len) catch return;
        for (parsed.paths.items, arr) |p, *out| out.* = .{ .d = p.d, .fill = p.fill };
        self.paths = arr;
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
