const std = @import("std");

/// shieldcn-zig — net/egress.zig
/// Hosts the server may call. This checks the first URL only: std.http follows up to 3
/// redirects by itself. Requests that carry a token do not follow any, see fetch.zig.
const ALLOWED_HOSTS = [_][]const u8{
    "registry.npmjs.org",
    "api.npmjs.org",
    "api.github.com",
    "gitlab.com",
};

/// True for an https URL whose host is on the list exactly.
pub fn isAllowedHost(url: []const u8) bool {
    const uri = std.Uri.parse(url) catch return false;
    if (!std.mem.eql(u8, uri.scheme, "https") or uri.user != null) return false;
    const host = (uri.host orelse return false).percent_encoded;
    for (ALLOWED_HOSTS) |allowed| {
        if (std.ascii.eqlIgnoreCase(host, allowed)) return true;
    }
    return false;
}

/// True for one path segment that can go into an API URL as it is.
pub fn isPlainName(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '_', '-', ':' => {},
        else => return false,
    };
    return true;
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "isAllowedHost matches the host, not the text" {
    try std.testing.expect(isAllowedHost("https://registry.npmjs.org/react/latest"));
    for ([_][]const u8{
        "https://evil.com/data",
        "https://evil.com/?x=api.github.com",
        "https://api.github.com.evil.com/",
        "https://api.github.com@evil.com/",
        "http://api.github.com/",
        "not a url",
    }) |bad| try std.testing.expect(!isAllowedHost(bad));
}

test "the list is the four provider hosts" {
    try std.testing.expectEqual(4, ALLOWED_HOSTS.len);
    for ([_][]const u8{ "registry.npmjs.org", "api.npmjs.org", "api.github.com", "gitlab.com" }, 0..) |host, i| {
        try std.testing.expectEqualStrings(host, ALLOWED_HOSTS[i]);
    }
}

test "isPlainName rejects path tricks" {
    try std.testing.expect(isPlainName("next.js"));
    for ([_][]const u8{ "", "..", "a/b", "a?b", "a%2Fb", "a b" }) |bad| try std.testing.expect(!isPlainName(bad));
}
