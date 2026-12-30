const std = @import("std");
const types = @import("../core/types.zig");
const colors = @import("../render/colors.zig");

/// shieldcn-zig — server/params.zig
/// Query string normalization and badge param extraction.
pub const BadgeParams = struct {
    variant: types.BadgeStyle = .default,
    // Default size is `default` (height=32) to match upstream shieldcn output.
    size: types.BadgeSize = .default,
    mode: types.ColorMode = .dark,
    font: types.BadgeFont = .inter,
    split: bool = false,
    status_dot: bool = false,
    logo: ?[]const u8 = null,
    logo_color: ?[]const u8 = null,
    color: ?[]const u8 = null,
    label_color: ?[]const u8 = null,
    value_color: ?[]const u8 = null,
    label_text_color: ?[]const u8 = null,
    label: ?[]const u8 = null,
    // shadcn label opacity (upstream uses fill-opacity=".7").
    label_opacity: f32 = 0.7,
    gradient: ?[]const u8 = null,
    height: ?u32 = null,
    font_size: ?u32 = null,
    radius: ?u32 = null,
    pad_x: ?u32 = null,
    icon_size: ?u32 = null,
    gap: ?u32 = null,
    label_gap: ?u32 = null,
    theme: ?[]const u8 = null,
    tag: ?[]const u8 = null,
    period: ?[]const u8 = null,
    /// WCAG 3.0 compliance mode. When "3", uses APCA-compliant shade-800
    /// background colors and APCA-based foreground selection.
    /// Default is "off" (upstream-compatible shade-600 colors).
    wcag: ?[]const u8 = null,
};

/// Parse query string into BadgeParams. Keys are compared case-insensitively.
pub fn parseQueryString(allocator: std.mem.Allocator, query: []const u8) !BadgeParams {
    var params = BadgeParams{};

    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        if (pair.len == 0) continue;

        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const key = pair[0..eq];
        const val = if (eq + 1 < pair.len) pair[eq + 1 ..] else "";

        const decoded = try decodeUrlComponent(allocator, val);

        if (eqlIgnoreCase(key, "variant")) {
            if (types.BadgeStyle.fromString(decoded)) |v| params.variant = v;
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "size")) {
            if (types.BadgeSize.fromString(decoded)) |v| params.size = v;
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "mode")) {
            if (types.ColorMode.fromString(decoded)) |v| params.mode = v;
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "font")) {
            if (types.BadgeFont.fromString(decoded)) |v| params.font = v;
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "split")) {
            params.split = eqlIgnoreCase(decoded, "true");
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "statusDot")) {
            params.status_dot = eqlIgnoreCase(decoded, "true");
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "logo")) {
            set(allocator, &params.logo, decoded);
        } else if (eqlIgnoreCase(key, "logoColor")) {
            try setColor(allocator, &params.logo_color, decoded);
        } else if (eqlIgnoreCase(key, "color")) {
            try setColorName(allocator, &params.color, decoded);
        } else if (eqlIgnoreCase(key, "labelColor")) {
            try setColor(allocator, &params.label_color, decoded);
        } else if (eqlIgnoreCase(key, "valueColor")) {
            try setColor(allocator, &params.value_color, decoded);
        } else if (eqlIgnoreCase(key, "labelTextColor")) {
            try setColor(allocator, &params.label_text_color, decoded);
        } else if (eqlIgnoreCase(key, "label")) {
            set(allocator, &params.label, decoded);
        } else if (eqlIgnoreCase(key, "labelOpacity")) {
            params.label_opacity = std.fmt.parseFloat(f32, decoded) catch params.label_opacity;
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "gradient")) {
            set(allocator, &params.gradient, decoded);
        } else if (eqlIgnoreCase(key, "height")) {
            params.height = size(decoded, 256);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "fontSize")) {
            params.font_size = size(decoded, 128);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "radius")) {
            params.radius = size(decoded, 128);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "padX")) {
            params.pad_x = size(decoded, 256);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "iconSize")) {
            params.icon_size = size(decoded, 256);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "gap")) {
            params.gap = size(decoded, 256);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "labelGap")) {
            params.label_gap = size(decoded, 256);
            allocator.free(decoded);
        } else if (eqlIgnoreCase(key, "theme")) {
            set(allocator, &params.theme, decoded);
        } else if (eqlIgnoreCase(key, "tag")) {
            set(allocator, &params.tag, decoded);
        } else if (eqlIgnoreCase(key, "period")) {
            set(allocator, &params.period, decoded);
        } else if (eqlIgnoreCase(key, "wcag")) {
            set(allocator, &params.wcag, decoded);
        } else {
            allocator.free(decoded);
        }
    }

    return params;
}

/// Takes ownership of `value`. A repeated key replaces the earlier one.
fn set(allocator: std.mem.Allocator, field: *?[]const u8, value: []const u8) void {
    if (field.*) |old| allocator.free(old);
    field.* = value;
}

/// Keep a color only if it is one, as hex. These values are written into the SVG.
fn setColor(allocator: std.mem.Allocator, field: *?[]const u8, value: []const u8) !void {
    defer allocator.free(value);
    var buf: [7]u8 = undefined;
    const hex = colors.resolve(value, false, &buf) orelse return;
    set(allocator, field, try allocator.dupe(u8, hex));
}

/// The same check, but keeps the name, because `wcag` picks the shade later.
fn setColorName(allocator: std.mem.Allocator, field: *?[]const u8, value: []const u8) !void {
    var buf: [7]u8 = undefined;
    if (colors.resolve(value, false, &buf) == null) return allocator.free(value);
    set(allocator, field, value);
}

fn size(text: []const u8, max: u32) ?u32 {
    const n = std.fmt.parseInt(u32, text, 10) catch return null;
    return std.math.clamp(n, 1, max);
}

fn eqlIgnoreCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        const la = std.ascii.toLower(ca);
        const lb = std.ascii.toLower(cb);
        if (la != lb) return false;
    }
    return true;
}

/// Simple percent-decode for URL query values.
fn decodeUrlComponent(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);

    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        if (input[i] == '%' and i + 2 < input.len) {
            const hi = input[i + 1];
            const lo = input[i + 2];
            const byte = std.fmt.parseInt(u8, &[_]u8{ hi, lo }, 16) catch {
                try result.append(allocator, input[i]);
                continue;
            };
            try result.append(allocator, byte);
            i += 2;
        } else if (input[i] == '+') {
            try result.append(allocator, ' ');
        } else {
            try result.append(allocator, input[i]);
        }
    }

    if (!std.unicode.utf8ValidateSlice(result.items)) return error.InvalidPath;
    return try result.toOwnedSlice(allocator);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "parseQueryString basic params" {
    const allocator = std.testing.allocator;
    const params = try parseQueryString(allocator, "variant=branded&color=ff6b6b&split=true");
    defer {
        if (params.logo) |l| allocator.free(l);
        if (params.logo_color) |l| allocator.free(l);
        if (params.color) |l| allocator.free(l);
        if (params.label_color) |l| allocator.free(l);
        if (params.value_color) |l| allocator.free(l);
        if (params.label_text_color) |l| allocator.free(l);
        if (params.label) |l| allocator.free(l);
        if (params.gradient) |l| allocator.free(l);
        if (params.theme) |l| allocator.free(l);
        if (params.tag) |l| allocator.free(l);
        if (params.period) |l| allocator.free(l);
        if (params.wcag) |l| allocator.free(l);
    }

    try std.testing.expectEqual(types.BadgeStyle.branded, params.variant);
    try std.testing.expectEqualStrings("ff6b6b", params.color.?);
    try std.testing.expect(params.split);
}

test "decodeUrlComponent" {
    const allocator = std.testing.allocator;
    const decoded = try decodeUrlComponent(allocator, "hello%20world%21");
    defer allocator.free(decoded);
    try std.testing.expectEqualStrings("hello world!", decoded);
}

test "colors that are not colors are dropped" {
    const allocator = std.testing.allocator;
    const q = "color=%22%3E%3Cx&valueColor=%23%22/%3E%3Cscript&labelColor=0000ff&labelTextColor=red&labelTextColor=blue";
    const p = try parseQueryString(allocator, q);
    defer allocator.free(p.label_color.?);
    defer allocator.free(p.label_text_color.?);
    try std.testing.expectEqual(null, p.color);
    try std.testing.expectEqual(null, p.value_color);
    try std.testing.expectEqualStrings("#0000ff", p.label_color.?);
    try std.testing.expectEqualStrings("#2563eb", p.label_text_color.?);
}

test "sizes are bounded" {
    const p = try parseQueryString(std.testing.allocator, "height=4000000000&fontSize=0&radius=x");
    try std.testing.expectEqual(256, p.height.?);
    try std.testing.expectEqual(1, p.font_size.?);
    try std.testing.expectEqual(null, p.radius);
}
