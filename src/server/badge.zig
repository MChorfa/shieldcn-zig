const std = @import("std");
const types = @import("../core/types.zig");
const svg = @import("../render/svg.zig");
const png = @import("../render/png.zig");
const audit = @import("../util/audit.zig");
const fmt = @import("../util/format.zig");
const router = @import("router.zig");
const params = @import("params.zig");
const providers = @import("providers.zig");
const response = @import("response.zig");
const badge_group = @import("badge_group.zig");
const badge_icon = @import("badge_icon.zig");
const badge_style = @import("badge_style.zig");

/// shieldcn-zig — server/badge.zig
/// One badge request: route, provider data, look, icon, then SVG, PNG or JSON.
///
/// Past this many characters, a drawn label or message ends in `…`. A provider chooses its
/// text, and an npm license, for example, can be megabytes long.
const max_drawn = 256;

/// Sets the status of `record`; the caller prints it.
pub fn serve(ctx: providers.Context, fd: i32, path: []const u8, record: *audit.AuditRecord) !void {
    const allocator = ctx.allocator;
    var route = router.parseBadgePath(allocator, path) catch {
        record.status = 400;
        response.respondError(allocator, fd, "error", "invalid");
        return;
    };
    defer route.deinit(allocator);

    if (std.mem.eql(u8, route.provider, "group")) return badge_group.serve(allocator, fd, route, record);

    if (!isBadgeFormat(route.format)) {
        record.status = 400;
        response.respondError(allocator, fd, "error", "format");
        return;
    }

    // Resolve badge data via provider registry.
    var badge_data = try providers.resolveBadge(ctx, route);
    defer if (badge_data) |*bd| bd.deinit();
    const resolved = badge_data orelse {
        record.status = 500;
        response.respondError(allocator, fd, "error", "provider");
        return;
    };

    var hex_buf: [7]u8 = undefined;
    const style = badge_style.resolve(route.query, resolved.color, &hex_buf);

    var icon = badge_icon.resolve(allocator, route);
    defer icon.deinit(allocator);

    const config = buildConfig(route.query, resolved, style, icon);
    sendBadge(allocator, fd, route.format, config, record);
}

fn isBadgeFormat(format: []const u8) bool {
    return std.mem.eql(u8, format, "svg") or std.mem.eql(u8, format, "png") or
        std.mem.eql(u8, format, "json");
}

fn buildConfig(
    query: params.BadgeParams,
    resolved: types.BadgeData,
    style: badge_style.Style,
    icon: badge_icon.Icon,
) types.BadgeConfig {
    const label = query.label orelse resolved.label;
    var config = badge_style.baseConfig(query, label, resolved.value, style.colors);
    config.split = style.split;
    config.value_color = query.value_color;
    config.label_text_color = style.label_text;
    config.icon = icon.path;
    config.icon_fill = query.logo_color;
    config.icon_fill_opacity = if (icon.path != null or icon.paths != null) 0.85 else null;
    config.icon_paths = icon.paths;
    config.icon_viewbox_size = icon.viewbox_size;
    return config;
}

fn sendBadge(
    allocator: std.mem.Allocator,
    fd: i32,
    format: []const u8,
    config: types.BadgeConfig,
    record: *audit.AuditRecord,
) void {
    if (std.mem.eql(u8, format, "svg")) {
        const body = drawn(allocator, config, svg.renderBadgeSvg);
        sendBody(allocator, fd, "image/svg+xml", body, "render", record);
    } else if (std.mem.eql(u8, format, "png")) {
        const body = drawn(allocator, config, png.renderBadgePng);
        sendBody(allocator, fd, "image/png", body, "render", record);
    } else {
        const body = jsonBody(allocator, config);
        sendBody(allocator, fd, "application/json", body, "json", record);
    }
}

fn drawn(allocator: std.mem.Allocator, config: types.BadgeConfig, render: anytype) ![]const u8 {
    var short = config;
    short.label = try clip(allocator, config.label);
    defer if (short.label.ptr != config.label.ptr) allocator.free(short.label);
    short.value = try clip(allocator, config.value);
    defer if (short.value.ptr != config.value.ptr) allocator.free(short.value);
    return render(allocator, short);
}

/// `text` itself when it is short enough, or else a copy that the caller frees.
fn clip(allocator: std.mem.Allocator, text: []const u8) ![]const u8 {
    if (text.len <= max_drawn) return text;
    const view = std.unicode.Utf8View.init(text) catch return text; // Drawn as one `?`.
    var it = view.iterator();
    for (0..max_drawn) |_| _ = it.nextCodepointSlice() orelse return text;
    if (it.i == text.len) return text;
    return std.mem.concat(allocator, u8, &.{ text[0..it.i], "…" });
}

/// The text as it is, however long: this is data, not a drawing.
fn jsonBody(allocator: std.mem.Allocator, config: types.BadgeConfig) ![]const u8 {
    return std.fmt.allocPrint(allocator, "{f}", .{std.json.fmt(.{
        .label = config.label,
        .message = config.value,
        .color = config.colors.value_bg,
        .labelColor = config.colors.label_bg,
    }, .{})});
}

/// Send what was rendered and free it, or answer with an error badge named `failure`.
fn sendBody(
    allocator: std.mem.Allocator,
    fd: i32,
    content_type: []const u8,
    rendered: anyerror![]const u8,
    failure: []const u8,
    record: *audit.AuditRecord,
) void {
    const body = rendered catch {
        record.status = 500;
        response.respondError(allocator, fd, "error", failure);
        return;
    };
    defer allocator.free(body);
    response.respond(fd, 200, content_type, body);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "long text is cut between characters, and only when drawn" {
    const allocator = std.testing.allocator;
    const exact = comptime fmt.repeat("é", max_drawn);
    try std.testing.expectEqual(exact, try clip(allocator, exact));
    const cut = try clip(allocator, exact ++ "x");
    defer allocator.free(cut);
    try std.testing.expectEqualStrings(exact ++ "…", cut);

    const huge = &@as([100_000]u8, @splat('a'));
    const config = types.BadgeConfig{ .label = "license", .value = huge, .colors = .{
        .label_bg = "#111",
        .label_fg = "#fff",
        .value_bg = "#111",
        .value_fg = "#fff",
        .border = null,
    } };
    const image = try drawn(allocator, config, svg.renderBadgeSvg);
    defer allocator.free(image);
    try std.testing.expect(std.mem.count(u8, image, "<path") < max_drawn + 20);
    const json = try jsonBody(allocator, config);
    defer allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, huge) != null);
}
