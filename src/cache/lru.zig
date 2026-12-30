const std = @import("std");

/// shieldcn-zig — cache/lru.zig
/// In-memory cache for provider responses. When full, drops the entry unused for longest.
const Entry = struct {
    data: []const u8,
    expires: i64,
    used: u64,
};

pub fn nowMillis() i64 {
    var tv: std.c.timeval = undefined;
    _ = std.c.gettimeofday(&tv, null);
    return @as(i64, tv.sec) * 1000 + @divTrunc(@as(i64, tv.usec), 1000);
}

pub const LruCache = struct {
    allocator: std.mem.Allocator,
    map: std.StringHashMap(Entry),
    max_entries: usize,
    clock: u64 = 0,

    pub fn init(allocator: std.mem.Allocator, max_entries: usize) LruCache {
        return .{ .allocator = allocator, .map = std.StringHashMap(Entry).init(allocator), .max_entries = max_entries };
    }

    pub fn deinit(self: *LruCache) void {
        var it = self.map.iterator();
        while (it.next()) |e| {
            self.allocator.free(e.key_ptr.*);
            self.allocator.free(e.value_ptr.data);
        }
        self.map.deinit();
    }

    fn drop(self: *LruCache, key: []const u8) void {
        const old = self.map.fetchRemove(key) orelse return;
        self.allocator.free(old.key);
        self.allocator.free(old.value.data);
    }

    /// The result is valid until the next put or drop.
    pub fn get(self: *LruCache, key: []const u8, now: i64) ?[]const u8 {
        const e = self.map.getPtr(key) orelse return null;
        if (now >= e.expires) {
            self.drop(key);
            return null;
        }
        self.clock += 1;
        e.used = self.clock;
        return e.data;
    }

    pub fn put(self: *LruCache, key: []const u8, data: []const u8, expires: i64) !void {
        self.drop(key);
        if (self.map.count() >= self.max_entries) {
            var it = self.map.iterator();
            var oldest = it.next() orelse return;
            while (it.next()) |e| if (e.value_ptr.used < oldest.value_ptr.used) {
                oldest = e;
            };
            self.drop(oldest.key_ptr.*);
        }
        const owned_key = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(owned_key);
        const owned_data = try self.allocator.dupe(u8, data);
        errdefer self.allocator.free(owned_data);
        self.clock += 1;
        try self.map.put(owned_key, .{ .data = owned_data, .expires = expires, .used = self.clock });
    }
};

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "entries expire and are replaced" {
    var cache = LruCache.init(std.testing.allocator, 10);
    defer cache.deinit();
    try cache.put("a", "1", 100);
    try std.testing.expectEqualStrings("1", cache.get("a", 99).?);
    try cache.put("a", "2", 200);
    try std.testing.expectEqualStrings("2", cache.get("a", 150).?);
    try std.testing.expectEqual(null, cache.get("a", 200));
    try std.testing.expectEqual(0, cache.map.count());
}

test "a full cache drops the entry unused for longest" {
    var cache = LruCache.init(std.testing.allocator, 2);
    defer cache.deinit();
    try cache.put("a", "1", 100);
    try cache.put("b", "2", 100);
    _ = cache.get("a", 0);
    try cache.put("c", "3", 100);
    try std.testing.expectEqual(null, cache.get("b", 0));
    try std.testing.expectEqualStrings("1", cache.get("a", 0).?);
    try std.testing.expectEqualStrings("3", cache.get("c", 0).?);
}
