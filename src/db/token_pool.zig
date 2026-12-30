const std = @import("std");

/// shieldcn-zig — db/token_pool.zig
/// API tokens for one provider, loaded from the environment at start-up.
///
/// Requests take them in turn. Rate limits are not tracked per token; fetch.zig
/// backs off the provider when it refuses a request.
pub const Token = struct {
    value: []const u8, // "ghp_..." token string
};

pub const TokenPool = struct {
    allocator: std.mem.Allocator,
    tokens: std.ArrayList(Token),
    current_index: usize = 0,

    pub fn init(allocator: std.mem.Allocator) TokenPool {
        return .{
            .allocator = allocator,
            .tokens = std.ArrayList(Token).empty,
        };
    }

    pub fn deinit(self: *TokenPool) void {
        for (self.tokens.items) |token| {
            self.allocator.free(token.value);
        }
        self.tokens.deinit(self.allocator);
    }

    /// Add a new token to the pool. Value is copied.
    pub fn add(self: *TokenPool, value: []const u8) !void {
        const owned = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(owned);
        try self.tokens.append(self.allocator, .{ .value = owned });
    }

    /// Add each token in a comma-separated list, such as the value of GITHUB_TOKEN.
    pub fn addList(self: *TokenPool, list: []const u8) !void {
        var it = std.mem.tokenizeAny(u8, list, ", \t\r\n");
        while (it.next()) |value| try self.add(value);
    }

    /// Take the next token in turn. Returns null if there are none.
    pub fn next(self: *TokenPool) ?*Token {
        if (self.tokens.items.len == 0) return null;
        const token = &self.tokens.items[self.current_index];
        self.current_index = (self.current_index + 1) % self.tokens.items.len;
        return token;
    }
};

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "TokenPool add and next" {
    const allocator = std.testing.allocator;
    var pool = TokenPool.init(allocator);
    defer pool.deinit();

    try pool.add("ghp_test_token_1");
    try pool.add("ghp_test_token_2");

    try std.testing.expectEqual(@as(usize, 2), pool.tokens.items.len);

    const token = pool.next().?;
    try std.testing.expectEqualStrings("ghp_test_token_1", token.value);
}

test "addList splits on commas and ignores blanks" {
    var pool = TokenPool.init(std.testing.allocator);
    defer pool.deinit();
    try pool.addList(" a, b,,");
    try std.testing.expectEqual(2, pool.tokens.items.len);
    try std.testing.expectEqualStrings("b", pool.tokens.items[1].value);
}

test "next takes each token in turn and wraps around" {
    var pool = TokenPool.init(std.testing.allocator);
    defer pool.deinit();
    try std.testing.expectEqual(null, pool.next());
    try pool.addList("a,b,c");
    for ([_][]const u8{ "a", "b", "c", "a", "b" }) |want| {
        try std.testing.expectEqualStrings(want, pool.next().?.value);
    }
}
