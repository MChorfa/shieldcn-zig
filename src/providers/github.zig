const std = @import("std");
const types = @import("../core/types.zig");
const fetch = @import("fetch.zig");
const fmt = @import("../util/format.zig");

/// The most contributors GitHub returns at once.
const contributors_page = 100;

/// shieldcn-zig — providers/github.zig
/// GitHub API client: stars, forks, issues, pulls, release, commits, contributors.
///
/// URL patterns:
///   /github/stars/{owner}/{repo}.svg
///   /github/forks/{owner}/{repo}.svg
///   /github/issues/{owner}/{repo}.svg
///   /github/pulls/{owner}/{repo}.svg
///   /github/release/{owner}/{repo}.svg
///   /github/commits/{owner}/{repo}.svg
///   /github/contributors/{owner}/{repo}.svg
pub fn getGitHubStars(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/{s}",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const stars = parsed.value.object.get("stargazers_count") orelse return null;
    if (stars != .integer) return null;

    const link = try std.fmt.allocPrint(allocator, "https://github.com/{s}/{s}/stargazers", .{ owner, repo });

    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(@intCast(stars.integer), &buf);

    return types.BadgeData{
        .label = "stars",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitHubForks(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/{s}",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const forks = parsed.value.object.get("forks_count") orelse return null;
    if (forks != .integer) return null;

    const link = try std.fmt.allocPrint(allocator, "https://github.com/{s}/{s}/network/members", .{ owner, repo });

    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(@intCast(forks.integer), &buf);

    return types.BadgeData{
        .label = "forks",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitHubIssues(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    return openCount(allocator, owner, repo, "issue", "issues", token, io);
}

pub fn getGitHubPulls(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    return openCount(allocator, owner, repo, "pr", "pulls", token, io);
}

/// Count open issues or pull requests. `open_issues_count` on the repository adds the two
/// together, so ask the search API, which can tell them apart.
fn openCount(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    kind: []const u8,
    label: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try openCountUrl(allocator, owner, repo, kind);
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    const count = try searchTotal(allocator, body) orelse return null;
    const link = try std.fmt.allocPrint(allocator, "https://github.com/{s}/{s}/{s}", .{ owner, repo, label });

    var buf: [64]u8 = undefined;
    return types.BadgeData{
        .label = label,
        .value = try allocator.dupe(u8, fmt.formatCount(count, &buf)),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

fn openCountUrl(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, kind: []const u8) ![]const u8 {
    return std.fmt.allocPrint(
        allocator,
        "https://api.github.com/search/issues?q=repo:{s}/{s}+is:{s}+is:open&per_page=1",
        .{ owner, repo, kind },
    );
}

/// Null when GitHub ran out of time and the total may be too low.
fn searchTotal(allocator: std.mem.Allocator, body: []const u8) !?u64 {
    const Search = struct { total_count: u64, incomplete_results: bool };
    const parsed = try std.json.parseFromSlice(Search, allocator, body, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    return if (parsed.value.incomplete_results) null else parsed.value.total_count;
}

/// One page is enough to tell a small project's number. Past that, say "100+" and not a wrong one.
fn contributorsText(allocator: std.mem.Allocator, body: []const u8, buf: []u8) !?[]const u8 {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();
    if (parsed.value != .array) return null;
    const count = parsed.value.array.items.len;
    return if (count >= contributors_page) std.fmt.comptimePrint("{d}+", .{contributors_page}) else fmt.formatCount(count, buf);
}

pub fn getGitHubRelease(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/{s}/releases/latest",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const tag_name = parsed.value.object.get("tag_name") orelse return null;
    if (tag_name != .string) return null;

    const html_url = parsed.value.object.get("html_url") orelse return null;
    if (html_url != .string) return null;

    return types.BadgeData{
        .label = "release",
        .value = try allocator.dupe(u8, tag_name.string),
        .link = try allocator.dupe(u8, html_url.string),
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitHubCommits(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/{s}",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const commits = parsed.value.object.get("pushed_at") orelse return null;
    if (commits != .string) return null;

    // Parse the date and show relative time or just the date
    const date = commits.string;

    const link = try std.fmt.allocPrint(allocator, "https://github.com/{s}/{s}/commits", .{ owner, repo });

    return types.BadgeData{
        .label = "commits",
        .value = try allocator.dupe(u8, date),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitHubContributors(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://api.github.com/repos/{s}/{s}/contributors?per_page={d}",
        .{ owner, repo, contributors_page },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "github", url, 3600, token, io);
    defer allocator.free(body);

    var buf: [64]u8 = undefined;
    const formatted = try contributorsText(allocator, body, &buf) orelse return null;

    const link = try std.fmt.allocPrint(allocator, "https://github.com/{s}/{s}/graphs/contributors", .{ owner, repo });

    return types.BadgeData{
        .label = "contributors",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "issues and pulls are counted apart" {
    const a = std.testing.allocator;
    const url = try openCountUrl(a, "o", "r", "pr");
    defer a.free(url);
    try std.testing.expectEqualStrings("https://api.github.com/search/issues?q=repo:o/r+is:pr+is:open&per_page=1", url);

    const body =
        \\{"total_count":18,"incomplete_results":false,"items":[{"number":1,"pull_request":{}}]}
    ;
    try std.testing.expectEqual(18, (try searchTotal(a, body)).?);
    try std.testing.expectEqual(null, try searchTotal(a, "{\"total_count\":3,\"incomplete_results\":true,\"items\":[]}"));
    try std.testing.expectError(error.MissingField, searchTotal(a, "{\"message\":\"Validation Failed\"}"));
}

test "contributors are counted, and a full page says so" {
    const a = std.testing.allocator;
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("3", (try contributorsText(a, "[{\"id\":1},{\"id\":2},{\"id\":3}]", &buf)).?);
    try std.testing.expectEqualStrings("99", (try contributorsText(a, "[" ++ "0," ** 98 ++ "0]", &buf)).?);
    try std.testing.expectEqualStrings("100+", (try contributorsText(a, "[" ++ "0," ** 99 ++ "0]", &buf)).?);
    try std.testing.expectEqual(null, try contributorsText(a, "{\"message\":\"Not Found\"}", &buf));
}
