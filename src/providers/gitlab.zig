const std = @import("std");
const types = @import("../core/types.zig");
const fetch = @import("fetch.zig");
const fmt = @import("../util/format.zig");
const json = @import("json.zig");

/// shieldcn-zig — providers/gitlab.zig
/// GitLab API client: stars, forks, issues, merge requests, pipeline status.
///
/// URL patterns:
///   /gitlab/stars/{owner}/{repo}.svg
///   /gitlab/forks/{owner}/{repo}.svg
///   /gitlab/issues/{owner}/{repo}.svg
///   /gitlab/merge-requests/{owner}/{repo}.svg
///   /gitlab/pipeline/{owner}/{repo}/{branch}.svg
pub fn getGitLabStars(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/api/v4/projects/{s}%2F{s}",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "gitlab", url, 3600, token, io);
    defer allocator.free(body);
    return starsBadge(allocator, owner, repo, body);
}

fn starsBadge(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const stars = json.count(json.member(parsed.value, "star_count")) orelse return null;

    const link = try std.fmt.allocPrint(allocator, "https://gitlab.com/{s}/{s}", .{ owner, repo });

    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(stars, &buf);

    return types.BadgeData{
        .label = "stars",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitLabForks(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/api/v4/projects/{s}%2F{s}",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "gitlab", url, 3600, token, io);
    defer allocator.free(body);
    return forksBadge(allocator, owner, repo, body);
}

fn forksBadge(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const forks = json.count(json.member(parsed.value, "forks_count")) orelse return null;

    const link = try std.fmt.allocPrint(allocator, "https://gitlab.com/{s}/{s}", .{ owner, repo });

    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(forks, &buf);

    return types.BadgeData{
        .label = "forks",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitLabIssues(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/api/v4/projects/{s}%2F{s}/issues_statistics?state=all",
        .{ owner, repo },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "gitlab", url, 3600, token, io);
    defer allocator.free(body);
    return issuesBadge(allocator, owner, repo, body);
}

fn issuesBadge(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const counts = json.member(json.member(parsed.value, "statistics"), "counts");
    const all = json.count(json.member(counts, "all")) orelse return null;

    const link = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/{s}/{s}/-/issues",
        .{ owner, repo },
    );

    var buf: [64]u8 = undefined;
    const formatted = fmt.formatCount(all, &buf);

    return types.BadgeData{
        .label = "issues",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

pub fn getGitLabMergeRequests(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const url = try mergeRequestsUrl(allocator, owner, repo);
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "gitlab", url, 3600, token, io);
    defer allocator.free(body);
    return mergeRequestsBadge(allocator, owner, repo, body);
}

fn mergeRequestsBadge(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, body: []const u8) !?types.BadgeData {
    var buf: [64]u8 = undefined;
    const formatted = try json.pageCountText(allocator, body, &buf) orelse return null;

    const link = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/{s}/{s}/-/merge_requests",
        .{ owner, repo },
    );

    return types.BadgeData{
        .label = "merge requests",
        .value = try allocator.dupe(u8, formatted),
        .link = link,
        .allocator = allocator,
        .owned_value = true,
        .owned_link = true,
    };
}

/// Open merge requests, one page of them. GitLab has the total in a header, which the fetch
/// does not keep, so past a page the badge says "100+". `view=simple` keeps the page small.
fn mergeRequestsUrl(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8) ![]const u8 {
    return std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/api/v4/projects/{s}%2F{s}/merge_requests?state=opened&view=simple&per_page={d}",
        .{ owner, repo, json.page_size },
    );
}

pub fn getGitLabPipeline(
    allocator: std.mem.Allocator,
    owner: []const u8,
    repo: []const u8,
    branch: []const u8,
    token: ?[]const u8,
    io: std.Io,
) !?types.BadgeData {
    const encoded_branch = try percentEncodeComponent(allocator, branch);
    defer allocator.free(encoded_branch);

    const url = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/api/v4/projects/{s}%2F{s}/pipelines?ref={s}&per_page=1",
        .{ owner, repo, encoded_branch },
    );
    defer allocator.free(url);

    const body = try fetch.providerFetch(allocator, "gitlab", url, 3600, token, io);
    defer allocator.free(body);
    return pipelineBadge(allocator, owner, repo, body);
}

fn pipelineBadge(allocator: std.mem.Allocator, owner: []const u8, repo: []const u8, body: []const u8) !?types.BadgeData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    if (parsed.value != .array or parsed.value.array.items.len == 0) return null;
    const first = parsed.value.array.items[0];
    if (first != .object) return null;
    const status = first.object.get("status") orelse return null;
    if (status != .string) return null;

    const link = try std.fmt.allocPrint(
        allocator,
        "https://gitlab.com/{s}/{s}/-/pipelines",
        .{ owner, repo },
    );

    return types.BadgeData{
        .label = "pipeline",
        .value = try allocator.dupe(u8, status.string),
        .link = link,
        .color = pipelineColor(status.string),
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

fn pipelineColor(status: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, status, "success")) return "22c55e";
    if (std.mem.eql(u8, status, "failed")) return "ef4444";
    if (std.mem.eql(u8, status, "running")) return "3b82f6";
    if (std.mem.eql(u8, status, "pending")) return "f59e0b";
    if (std.mem.eql(u8, status, "canceled")) return "6b7280";
    if (std.mem.eql(u8, status, "skipped")) return "9ca3af";
    return null;
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "GitLab answers are read" {
    const a = std.testing.allocator;
    const project =
        \\{"id":278964,"path_with_namespace":"o/r","star_count":4521,"forks_count":87}
    ;
    const page = "https://gitlab.com/o/r";
    try json.expectBadge(starsBadge(a, "o", "r", project), "stars", "4.5k", page);
    try json.expectBadge(forksBadge(a, "o", "r", project), "forks", "87", page);
    const statistics =
        \\{"statistics":{"counts":{"all":20,"closed":5,"opened":15}}}
    ;
    const issues = issuesBadge(a, "o", "r", statistics);
    try json.expectBadge(issues, "issues", "20", "https://gitlab.com/o/r/-/issues");
    const pipelines =
        \\[{"id":47,"iid":12,"project_id":1,"status":"failed","ref":"main","sha":"a91957a8"}]
    ;
    var badge = (try pipelineBadge(a, "o", "r", pipelines)).?;
    defer badge.deinit();
    try std.testing.expectEqualStrings("failed", badge.value);
    try std.testing.expectEqualStrings("ef4444", badge.color.?);
    try std.testing.expectEqualStrings("https://gitlab.com/o/r/-/pipelines", badge.link.?);
}

test "open merge requests are counted, and a full page says so" {
    const a = std.testing.allocator;
    const url = try mergeRequestsUrl(a, "o", "r");
    defer a.free(url);
    try std.testing.expectEqualStrings("https://gitlab.com/api/v4/projects/o%2Fr" ++
        "/merge_requests?state=opened&view=simple&per_page=100", url);

    const one =
        \\{"id":1,"iid":1,"project_id":3,"title":"t","state":"opened","web_url":"https://x.test"}
    ;
    const page = "https://gitlab.com/o/r/-/merge_requests";
    for ([_]struct { body: []const u8, shown: []const u8 }{
        .{ .body = "[]", .shown = "0" },
        .{ .body = "[" ++ one ++ "," ++ one ++ "," ++ one ++ "]", .shown = "3" },
        .{ .body = "[" ++ comptime fmt.repeat(one ++ ",", 98) ++ one ++ "]", .shown = "99" },
        .{ .body = "[" ++ comptime fmt.repeat(one ++ ",", 99) ++ one ++ "]", .shown = "100+" },
    }) |case| {
        const badge = mergeRequestsBadge(a, "o", "r", case.body);
        try json.expectBadge(badge, "merge requests", case.shown, page);
    }
}

test "a GitLab answer of the wrong shape is no badge" {
    const a = std.testing.allocator;
    for (json.never_a_badge) |body| {
        try json.expectNoBadge(starsBadge(a, "o", "r", body));
        try json.expectNoBadge(forksBadge(a, "o", "r", body));
        try json.expectNoBadge(issuesBadge(a, "o", "r", body));
        try json.expectNoBadge(mergeRequestsBadge(a, "o", "r", body));
        try json.expectNoBadge(pipelineBadge(a, "o", "r", body));
    }
    try json.expectNoBadge(starsBadge(a, "o", "r", "[]"));
    try json.expectNoBadge(starsBadge(a, "o", "r", "{\"star_count\":-1}"));
    try json.expectNoBadge(forksBadge(a, "o", "r", "{\"forks_count\":-1}"));
    for ([_][]const u8{ "5", "{\"counts\":5}", "{\"counts\":{\"all\":-1}}" }) |it| {
        const body = try std.fmt.allocPrint(a, "{{\"statistics\":{s}}}", .{it});
        defer a.free(body);
        try json.expectNoBadge(issuesBadge(a, "o", "r", body));
    }
    for ([_][]const u8{ "[]", "[5]", "[{}]", "[{\"status\":7}]" }) |body| {
        try json.expectNoBadge(pipelineBadge(a, "o", "r", body));
    }
}
