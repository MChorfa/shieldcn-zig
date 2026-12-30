const std = @import("std");
const types = @import("../core/types.zig");
const fetch = @import("fetch.zig");
const fmt = @import("../util/format.zig");
const json = @import("json.zig");

/// shieldcn-zig — providers/npm.zig
/// npm registry API client: version, downloads, license.
pub fn getNpmVersion(allocator: std.mem.Allocator, pkg: []const u8, tag: ?[]const u8, io: std.Io) !?types.BadgeData {
    const dist = tag orelse "latest";
    const encoded = try percentEncodeComponent(allocator, pkg);
    defer allocator.free(encoded);

    const url = try std.fmt.allocPrint(allocator, "https://registry.npmjs.org/{s}/{s}", .{ encoded, dist });
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "npm", url, 3600, null, io);
    defer allocator.free(body);
    return versionBadge(allocator, pkg, body);
}

fn versionBadge(allocator: std.mem.Allocator, pkg: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(json.Value, allocator, body, .{});
    defer parsed.deinit();

    const version = json.string(json.member(parsed.value, "version")) orelse return null;

    const link = try std.fmt.allocPrint(allocator, "https://www.npmjs.com/package/{s}", .{pkg});

    return types.BadgeData{
        .label = "npm",
        .value = try std.fmt.allocPrint(allocator, "v{s}", .{version}),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getNpmDownloads(allocator: std.mem.Allocator, pkg: []const u8, period: []const u8, io: std.Io) !?types.BadgeData {
    const encoded = try percentEncodeComponent(allocator, pkg);
    defer allocator.free(encoded);

    const url = try std.fmt.allocPrint(allocator, "https://api.npmjs.org/downloads/point/{s}/{s}", .{ period, encoded });
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "npm", url, 3600, null, io);
    defer allocator.free(body);
    return downloadsBadge(allocator, pkg, period, body);
}

fn downloadsBadge(allocator: std.mem.Allocator, pkg: []const u8, period: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const count = json.count(json.member(parsed.value, "downloads")) orelse return null;
    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(count, &buf);

    const suffix = if (std.mem.eql(u8, period, "last-week")) "/week" else if (std.mem.eql(u8, period, "last-month")) "/month" else if (std.mem.eql(u8, period, "last-year")) "/year" else "";

    const link = try std.fmt.allocPrint(allocator, "https://www.npmjs.com/package/{s}", .{pkg});

    return types.BadgeData{
        .label = "downloads",
        .value = try std.fmt.allocPrint(allocator, "{s}{s}", .{ formatted, suffix }),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getNpmLicense(allocator: std.mem.Allocator, pkg: []const u8, io: std.Io) !?types.BadgeData {
    const encoded = try percentEncodeComponent(allocator, pkg);
    defer allocator.free(encoded);

    const url = try std.fmt.allocPrint(allocator, "https://registry.npmjs.org/{s}/latest", .{encoded});
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "npm", url, 3600, null, io);
    defer allocator.free(body);
    return licenseBadge(allocator, pkg, body);
}

fn licenseBadge(allocator: std.mem.Allocator, pkg: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const license = json.member(parsed.value, "license");
    // Old packages give an object with the name under "type".
    const name = json.string(license) orelse json.string(json.member(license, "type")) orelse return null;

    const link = try std.fmt.allocPrint(allocator, "https://www.npmjs.com/package/{s}", .{pkg});

    return types.BadgeData{
        .label = "license",
        .value = try allocator.dupe(u8, name),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

const HEX_UPPER = "0123456789ABCDEF";

fn percentEncodeComponent(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var result: std.ArrayList(u8) = .empty;
    errdefer result.deinit(allocator);

    for (input) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try result.append(allocator, c);
        } else {
            try result.append(allocator, '%');
            try result.append(allocator, HEX_UPPER[c >> 4]);
            try result.append(allocator, HEX_UPPER[c & 0x0F]);
        }
    }

    return try result.toOwnedSlice(allocator);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "npm answers are read" {
    const a = std.testing.allocator;
    const page = "https://www.npmjs.com/package/react";
    const latest =
        \\{"name":"react","version":"19.0.0","license":"MIT","dist":{"unpackedSize":1}}
    ;
    try json.expectBadge(versionBadge(a, "react", latest), "npm", "v19.0.0", page);
    try json.expectBadge(licenseBadge(a, "react", latest), "license", "MIT", page);
    const old_style =
        \\{"license":{"type":"Apache-2.0","url":"https://example.com/license"}}
    ;
    try json.expectBadge(licenseBadge(a, "react", old_style), "license", "Apache-2.0", page);
    const counted =
        \\{"downloads":1234567,"start":"2026-11-01","end":"2026-11-30","package":"react"}
    ;
    const month = downloadsBadge(a, "react", "last-month", counted);
    try json.expectBadge(month, "downloads", "1.2M/month", page);
}

test "an npm answer of the wrong shape is no badge" {
    const a = std.testing.allocator;
    for (json.never_a_badge ++ [_][]const u8{"[]"}) |body| {
        try json.expectNoBadge(versionBadge(a, "p", body));
        try json.expectNoBadge(downloadsBadge(a, "p", "last-month", body));
        try json.expectNoBadge(licenseBadge(a, "p", body));
    }
    try json.expectNoBadge(versionBadge(a, "p", "{\"version\":5}"));
    for ([_][]const u8{ "-1", "\"5\"", "1.5", "99999999999999999999", "null" }) |count| {
        const body = try std.fmt.allocPrint(a, "{{\"downloads\":{s}}}", .{count});
        defer a.free(body);
        try json.expectNoBadge(downloadsBadge(a, "p", "last-month", body));
    }
    // Any package author can publish these.
    for ([_][]const u8{ "{}", "{\"name\":\"MIT\"}", "{\"type\":5}", "5", "[\"MIT\"]", "null" }) |it| {
        const body = try std.fmt.allocPrint(a, "{{\"license\":{s}}}", .{it});
        defer a.free(body);
        try json.expectNoBadge(licenseBadge(a, "p", body));
    }
}
