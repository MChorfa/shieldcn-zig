const std = @import("std");
const types = @import("../core/types.zig");
const themes = @import("../render/themes.zig");
const named = @import("../render/colors.zig");
const group = @import("../render/group.zig");
const static_provider = @import("../providers/static.zig");
const audit = @import("../util/audit.zig");
const router = @import("router.zig");
const params = @import("params.zig");
const response = @import("response.zig");
const badge_style = @import("badge_style.zig");

/// shieldcn-zig — server/badge_group.zig
/// Group provider: N static badges from a `/group/a|b|c.svg` route. SVG only.
pub fn serve(
    allocator: std.mem.Allocator,
    fd: i32,
    route: router.Route,
    record: *audit.AuditRecord,
) void {
    if (!std.mem.eql(u8, route.format, "svg")) {
        record.status = 400;
        response.respond(fd, 400, "text/plain", "group only supports svg");
        return;
    }
    respondGroup(allocator, fd, route) catch {
        record.status = 500;
        response.respondError(allocator, fd, "error", "group");
    };
}

/// Each sub-spec follows the static badge form `label-message-color`.
fn respondGroup(allocator: std.mem.Allocator, fd: i32, route: router.Route) !void {
    if (route.segments.len < 2) {
        response.respondError(allocator, fd, "group", "empty");
        return;
    }

    const query = route.query;
    var hex_buf: [7]u8 = undefined;
    const colors = groupColors(query, &hex_buf);

    var configs: std.ArrayList(types.BadgeConfig) = .empty;
    defer {
        // Free duped label/value strings before freeing the list.
        for (configs.items) |c| {
            allocator.free(c.label);
            allocator.free(c.value);
        }
        configs.deinit(allocator);
    }

    var spec_it = std.mem.splitScalar(u8, route.segments[1], '|');
    while (spec_it.next()) |spec| {
        if (spec.len == 0) continue;
        try appendSpec(allocator, &configs, spec, route, colors);
    }
    if (configs.items.len == 0) {
        response.respondError(allocator, fd, "group", "empty");
        return;
    }

    const group_svg = try group.renderBadgeGroupSvg(allocator, configs.items, .{ .gap = 4 });
    defer allocator.free(group_svg);
    response.respond(fd, 200, "image/svg+xml", group_svg);
}

/// One look for the whole group. `hex_buf` backs the color, so it must live as long as the result.
fn groupColors(query: params.BadgeParams, hex_buf: *[7]u8) types.ResolvedColors {
    const color = if (query.color) |c| named.resolve(c, query.isWcag3(), hex_buf) else null;
    return themes.resolveTheme(query.variant, query.mode, query.theme, color, query.label_color, query.value_color);
}

/// Parse one sub-spec and append it, with its own copies of the label and value.
fn appendSpec(
    allocator: std.mem.Allocator,
    configs: *std.ArrayList(types.BadgeConfig),
    spec: []const u8,
    route: router.Route,
    colors: types.ResolvedColors,
) !void {
    // Reuse the static badge parser: it expects segments[1] = spec.
    var segs = [_][]const u8{ "badge", spec };
    var bd = static_provider.parseStaticBadge(allocator, &segs) catch
        types.BadgeData{ .label = "badge", .value = "invalid" };
    defer bd.deinit();

    // Dupe label/value — bd.deinit() frees the originals on return.
    const label_owned = try allocator.dupe(u8, bd.label);
    errdefer allocator.free(label_owned);
    const value_owned = try allocator.dupe(u8, bd.value);
    errdefer allocator.free(value_owned);

    // Group badges use a shared background (default variant) — per-spec
    // colors are ignored in horizontal group mode, matching upstream, and so is gradient.
    var query = route.query;
    query.gradient = null;
    try configs.append(allocator, badge_style.baseConfig(query, label_owned, value_owned, colors));
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "a group color is written as hex, also when it is a name" {
    var buf: [7]u8 = undefined;
    const digits = groupColors(.{ .variant = .branded, .color = "ff6b6b" }, &buf);
    try std.testing.expectEqualStrings("#ff6b6b", digits.label_bg);
    const name = groupColors(.{ .variant = .branded, .color = "green" }, &buf);
    try std.testing.expectEqualStrings("#16a34a", name.label_bg);
}
