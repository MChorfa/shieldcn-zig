const std = @import("std");

/// shieldcn-zig — render/transform.zig
/// The SVG `transform` attribute, as far as the badge and its icons use it.
pub const Affine = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    pub fn isIdentity(m: Affine) bool {
        return std.meta.eql(m, Affine{});
    }

    /// How much a length such as a stroke width grows.
    pub fn lengthScale(m: Affine) f32 {
        return @sqrt(@abs(m.a * m.d - m.b * m.c));
    }

    /// `m` after `inner`: the point goes through `inner` first.
    fn times(m: Affine, inner: Affine) Affine {
        return .{
            .a = m.a * inner.a + m.c * inner.b,
            .b = m.b * inner.a + m.d * inner.b,
            .c = m.a * inner.c + m.c * inner.d,
            .d = m.b * inner.c + m.d * inner.d,
            .e = m.a * inner.e + m.c * inner.f + m.e,
            .f = m.b * inner.e + m.d * inner.f + m.f,
        };
    }

    /// A list of translate, scale and matrix, applied right to left. Anything else is an error.
    pub fn parse(text: []const u8) error{UnsupportedSvg}!Affine {
        var total: Affine = .{};
        var rest = std.mem.trim(u8, text, " ,");
        while (rest.len > 0) {
            const open = std.mem.indexOfScalar(u8, rest, '(') orelse return error.UnsupportedSvg;
            const close = std.mem.indexOfScalarPos(u8, rest, open, ')') orelse return error.UnsupportedSvg;
            total = total.times(try one(std.mem.trim(u8, rest[0..open], " ,"), rest[open + 1 .. close]));
            rest = std.mem.trim(u8, rest[close + 1 ..], " ,");
        }
        return total;
    }

    fn one(name: []const u8, arguments: []const u8) error{UnsupportedSvg}!Affine {
        var v: [6]f32 = undefined;
        var n: usize = 0;
        var it = std.mem.tokenizeAny(u8, arguments, " ,");
        while (it.next()) |word| : (n += 1) {
            if (n == v.len) return error.UnsupportedSvg;
            v[n] = std.fmt.parseFloat(f32, word) catch return error.UnsupportedSvg;
        }
        if (std.mem.eql(u8, name, "translate") and (n == 1 or n == 2)) {
            return .{ .e = v[0], .f = if (n == 2) v[1] else 0 };
        }
        if (std.mem.eql(u8, name, "scale") and (n == 1 or n == 2)) {
            return .{ .a = v[0], .d = if (n == 2) v[1] else v[0] };
        }
        if (std.mem.eql(u8, name, "matrix") and n == 6) {
            return .{ .a = v[0], .b = v[1], .c = v[2], .d = v[3], .e = v[4], .f = v[5] };
        }
        return error.UnsupportedSvg;
    }
};

test "transforms apply right to left" {
    const m = try Affine.parse("translate(10 20)scale(2) matrix(-1 0 0 1 5,0)");
    try std.testing.expectEqualDeep(Affine{ .a = -2, .d = 2, .e = 20, .f = 20 }, m);
    try std.testing.expectEqual(2, m.lengthScale());
    try std.testing.expectError(error.UnsupportedSvg, Affine.parse("rotate(45)"));
    try std.testing.expectError(error.UnsupportedSvg, Affine.parse("translate("));
}
