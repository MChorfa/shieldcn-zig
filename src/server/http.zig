const std = @import("std");
const types = @import("../core/types.zig");
const router = @import("router.zig");
const svg = @import("../render/svg.zig");
const png = @import("../render/png.zig");
const group = @import("../render/group.zig");
const themes = @import("../render/themes.zig");
const memo = @import("../db/memo.zig");
const token_pool = @import("../db/token_pool.zig");
const hex_util = @import("../util/hex.zig");
const named = @import("../render/colors.zig");
const fetch = @import("../providers/fetch.zig");
const contrast = @import("../util/contrast.zig");
const audit = @import("../util/audit.zig");
const providers = @import("providers.zig");
const static_provider = @import("../providers/static.zig");
const auto_icons = @import("../icons/auto.zig");
const icon_resolver = @import("../icons/resolver.zig");

/// shieldcn-zig — server/http.zig
/// HTTP server using raw POSIX sockets (Zig 0.16 std.Io.net lacks listen() API).
///
/// Each connection gets a thread, a request and an answer, and is then closed.
/// Parse the max dimension from an SVG viewBox string like "0 0 100 100" or "0 1 100 97.53".
/// Returns 24.0 if parsing fails (matching inline icon default).
fn parseViewBoxSize(view_box: ?[]const u8) f32 {
    const vb = view_box orelse return 24.0;
    // Split by space, take last two (width, height), return max
    var it = std.mem.tokenizeScalar(u8, vb, ' ');
    var w: f32 = 24.0;
    var h: f32 = 24.0;
    var i: u8 = 0;
    while (it.next()) |part| : (i += 1) {
        if (i == 2) w = std.fmt.parseFloat(f32, part) catch 24.0;
        if (i == 3) h = std.fmt.parseFloat(f32, part) catch 24.0;
    }
    return @max(w, h);
}

/// Past this many at once, a client gets a 503 right away.
const max_clients = 64;

pub const Server = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    server_fd: i32,
    /// Guards the memo store and the token pools.
    lock: std.Io.Mutex = .init,
    active: std.atomic.Value(u32) = .init(0),
    memo_store: memo.MemoStore,
    github_tokens: token_pool.TokenPool,
    gitlab_tokens: token_pool.TokenPool,
    /// When true, all network providers (github, gitlab, npm) return "offline"
    /// badges immediately without attempting any HTTP egress. Static badges,
    /// memo, and group providers remain fully functional.
    offline: bool = false,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, host: []const u8, port: u16) !Server {
        // Create socket using raw POSIX syscalls
        const sock_fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
        if (sock_fd < 0) {
            return error.SocketCreateFailed;
        }

        // Enable SO_REUSEADDR
        var opt: c_int = 1;
        _ = std.c.setsockopt(sock_fd, std.c.SOL.SOCKET, std.c.SO.REUSEADDR, &opt, @sizeOf(c_int));

        // Parse address and bind
        const parsed_host = try parseIpv4(host);
        var addr: std.c.sockaddr.in = .{
            .family = std.c.AF.INET,
            .port = std.mem.nativeToBig(u16, port),
            .addr = std.mem.nativeToBig(u32, parsed_host),
        };

        const rc = std.c.bind(sock_fd, @ptrCast(&addr), @sizeOf(std.c.sockaddr.in));
        if (rc < 0) {
            _ = std.c.close(sock_fd);
            return error.BindFailed;
        }

        // Call listen()
        const listen_rc = std.c.listen(sock_fd, 128);
        if (listen_rc < 0) {
            _ = std.c.close(sock_fd);
            return error.ListenFailed;
        }

        fetch.init(allocator);
        return .{
            .allocator = allocator,
            .io = io,
            .server_fd = sock_fd,
            .memo_store = memo.MemoStore.init(allocator),
            .github_tokens = token_pool.TokenPool.init(allocator),
            .gitlab_tokens = token_pool.TokenPool.init(allocator),
        };
    }

    pub fn deinit(self: *Server) void {
        _ = std.c.close(self.server_fd);
        self.memo_store.deinit();
        self.github_tokens.deinit();
        self.gitlab_tokens.deinit();
        fetch.deinit();
    }

    pub fn listen(self: *Server) !void {
        std.log.info("shieldcn server listening", .{});

        while (true) {
            var client_addr: std.c.sockaddr.in = undefined;
            var addr_len: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
            const client_fd = std.c.accept(self.server_fd, @ptrCast(&client_addr), &addr_len);
            if (client_fd < 0) {
                std.log.err("Accept failed", .{});
                continue;
            }

            if (self.active.fetchAdd(1, .acq_rel) >= max_clients) {
                self.refuse(client_fd);
                continue;
            }
            const thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, serveClient, .{ self, client_fd }) catch {
                self.refuse(client_fd);
                continue;
            };
            thread.detach();
        }
    }

    fn refuse(self: *Server, client_fd: i32) void {
        _ = self.active.fetchSub(1, .acq_rel);
        respond(client_fd, 503, "text/plain", "Busy");
        _ = std.c.close(client_fd);
    }

    fn serveClient(self: *Server, client_fd: i32) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer _ = std.c.close(client_fd);
        // Everything a request allocates goes at once, however it ends.
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.handleClient(arena.allocator(), client_fd) catch |err| {
            std.log.err("Client handler error: {}", .{err});
        };
    }

    fn handleClient(self: *Server, allocator: std.mem.Allocator, client_fd: i32) !void {
        var read_buf: [4096]u8 = undefined;
        const request = try readRequest(client_fd, &read_buf);

        const start_ns = audit.monoNs();
        var audit_status: u16 = 200;
        var audit_provider: []const u8 = "";
        var audit_format: []const u8 = "";
        var audit_method: []const u8 = "";
        var audit_path: []const u8 = "";
        defer audit.print(.{
            .method = audit_method,
            .path = audit_path,
            .provider = audit_provider,
            .format = audit_format,
            .status = audit_status,
            .latency_us = audit.elapsedUs(start_ns),
        });

        // Parse request line
        var request_it = std.mem.splitScalar(u8, request, '\r');
        const request_line = request_it.next() orelse {
            audit_status = 400;
            return error.InvalidRequest;
        };
        var parts_it = std.mem.splitScalar(u8, request_line, ' ');
        const method = parts_it.next() orelse {
            audit_status = 400;
            return error.InvalidRequest;
        };
        const raw_path = parts_it.next() orelse {
            audit_status = 400;
            return error.InvalidRequest;
        };
        audit_method = method;
        audit_path = raw_path;

        if (std.mem.eql(u8, method, "PUT")) {
            if (std.mem.startsWith(u8, raw_path, "/memo/")) {
                const name = raw_path["/memo/".len..];
                const key = name[0 .. std.mem.indexOfAny(u8, name, ".?") orelse name.len];

                var body_it = std.mem.splitSequence(u8, request, "\r\n\r\n");
                _ = body_it.next();
                const json_body = body_it.next() orelse "";

                const parsed = std.json.parseFromSlice(struct {
                    label: []const u8,
                    value: []const u8,
                    color: ?[]const u8 = null,
                }, allocator, json_body, .{}) catch {
                    audit_status = 400;
                    respond(client_fd, 400, "application/json", "{\"error\":\"invalid json\"}");
                    return;
                };
                defer parsed.deinit();

                audit_provider = "memo";
                self.lock.lockUncancelable(self.io);
                defer self.lock.unlock(self.io);
                self.memo_store.set(key, parsed.value.label, parsed.value.value, parsed.value.color, null, null) catch {
                    audit_status = 503;
                    respond(client_fd, 503, "application/json", "{\"error\":\"memo store is full\"}");
                    return;
                };
                respond(client_fd, 200, "application/json", "{\"status\":\"ok\"}");
                return;
            } else {
                audit_status = 405;
                respond(client_fd, 405, "text/plain", "Method Not Allowed");
                return;
            }
        }

        if (!std.mem.eql(u8, method, "GET")) {
            audit_status = 405;
            respond(client_fd, 405, "text/plain", "Method Not Allowed");
            return;
        }

        if (std.mem.eql(u8, raw_path, "/health")) {
            audit_provider = "health";
            respond(client_fd, 200, "application/json", "{\"status\":\"ok\"}");
            return;
        }

        // Handle badge routes
        var route = router.parseBadgePath(allocator, raw_path) catch {
            audit_status = 400;
            respondError(allocator, client_fd, "error", "invalid");
            return;
        };
        defer route.deinit(allocator);
        audit_provider = route.provider;
        audit_format = route.format;

        // Group provider: stack N static badges vertically. SVG only.
        if (std.mem.eql(u8, route.provider, "group")) {
            if (!std.mem.eql(u8, route.format, "svg")) {
                audit_status = 400;
                respond(client_fd, 400, "text/plain", "group only supports svg");
                return;
            }
            respondGroup(allocator, client_fd, route) catch {
                audit_status = 500;
                respondError(allocator, client_fd, "error", "group");
            };
            return;
        }

        if (!std.mem.eql(u8, route.format, "svg") and !std.mem.eql(u8, route.format, "png") and !std.mem.eql(u8, route.format, "json")) {
            audit_status = 400;
            respondError(allocator, client_fd, "error", "format");
            return;
        }

        // Resolve badge data via provider registry.
        var badge_data = try providers.resolveBadge(.{
            .allocator = allocator,
            .io = self.io,
            .lock = &self.lock,
            .memo_store = &self.memo_store,
            .github_tokens = &self.github_tokens,
            .gitlab_tokens = &self.gitlab_tokens,
            .offline = self.offline,
        }, route);
        defer if (badge_data) |*bd| bd.deinit();

        if (badge_data == null) {
            audit_status = 500;
            respondError(allocator, client_fd, "error", "provider");
            return;
        }

        const resolved = badge_data.?;
        const label = route.query.label orelse resolved.label;
        const value = resolved.value;

        // WCAG 3.0 mode: ?wcag=3 enables APCA-compliant shade-800 colors.
        const wcag3 = isWcag3(route.query.wcag);

        // Effective color: ?color= query param takes precedence over path color.
        var hex_buf: [7]u8 = undefined;
        const surface_hex: ?[]const u8 = if (route.query.color orelse resolved.color) |c| named.resolve(c, wcag3, &hex_buf) else null;

        var colors = themes.resolveTheme(route.query.variant, route.query.mode, route.query.theme, surface_hex, null, route.query.value_color);

        // Apply the color to the whole badge, as upstream does. `split=true` keeps two halves.
        // branded already used it, destructive is always red, and outline and ghost have
        // no surface to fill, so there it colors the border or the message.
        // labelColor paints the label's half, so it implies two halves.
        const split = route.query.split or route.query.label_color != null;
        const no_surface = !split and (route.query.variant == .outline or route.query.variant == .ghost);
        if (route.query.variant != .branded and route.query.variant != .destructive) {
            if (surface_hex) |hex| {
                if (no_surface) {
                    if (route.query.variant == .outline) colors.border = hex;
                    if (route.query.variant == .ghost and route.query.value_color == null) colors.value_fg = hex;
                } else {
                    colors.label_bg = if (split) "#27272a" else hex;
                    colors.value_bg = hex;
                    if (hex_util.parseHex(hex)) |rgb| {
                        colors.label_fg = if (wcag3) contrast.autoForegroundApca(rgb) else contrast.autoForeground(rgb);
                        if (route.query.value_color == null) colors.value_fg = colors.label_fg;
                    }
                }
            } else if (split) {
                // Split mode without a path color: label bg = secondary, value bg = border.
                colors.label_bg = "#27272a";
                colors.value_bg = "#3f3f46";
                colors.label_fg = "#fafafa";
                colors.value_fg = "#fafafa";
            }
        }

        var label_text = route.query.label_text_color;
        if (route.query.label_color) |hex| {
            colors.label_bg = hex;
            if (label_text == null) if (hex_util.parseHex(hex)) |rgb| {
                label_text = contrast.autoForeground(rgb);
            };
        }

        const preset = types.getSizePreset(route.query.size);

        // Auto-icon resolution: pick a default icon based on provider/topic
        // when no ?logo= is supplied. User logo takes precedence.
        // Handles both inline icons (24×24 paths) and embedded SVGs (multi-path).
        const topic: ?[]const u8 = if (route.segments.len > 1) route.segments[1] else null;
        const is_dark = route.query.mode == .dark;
        var icon_path: ?[]const u8 = null;
        var icon_paths: ?[]types.IconPathData = null;
        var icon_viewbox_size: f32 = 24.0;
        var embedded_parsed: ?icon_resolver.ParsedSvg = null;
        {
            // Determine the slug to look up (user logo or auto-icon)
            const inline_slug: ?[]const u8 = blk: {
                if (route.query.logo) |logo| {
                    if (auto_icons.getInlineIcon(logo)) |_| break :blk logo;
                    // Try embedded for user logo
                    if (icon_resolver.resolveIcon(logo, is_dark)) |svg_raw| {
                        embedded_parsed = icon_resolver.parseSvgPaths(allocator, svg_raw) catch null;
                        if (embedded_parsed) |*parsed| {
                            if (parsed.paths.items.len > 0) {
                                icon_viewbox_size = parseViewBoxSize(parsed.view_box);
                            }
                        }
                        break :blk null;
                    }
                    break :blk null;
                }
                // Auto-icon based on provider/topic
                if (auto_icons.resolveAutoIcon(route.provider, topic)) |result| {
                    if (result.inline_slug) |slug| break :blk slug;
                    if (result.embedded_slug) |slug| {
                        if (icon_resolver.resolveIcon(slug, is_dark)) |svg_raw| {
                            embedded_parsed = icon_resolver.parseSvgPaths(allocator, svg_raw) catch null;
                            if (embedded_parsed) |*parsed| {
                                if (parsed.paths.items.len > 0) {
                                    icon_viewbox_size = parseViewBoxSize(parsed.view_box);
                                }
                            }
                        }
                        break :blk null;
                    }
                }
                break :blk null;
            };
            if (inline_slug) |slug| {
                if (auto_icons.getInlineIcon(slug)) |p| icon_path = p;
            }
            // Convert embedded parsed paths to IconPathData array
            if (embedded_parsed) |*parsed| {
                if (parsed.paths.items.len > 0) {
                    const arr = allocator.alloc(types.IconPathData, parsed.paths.items.len) catch null;
                    if (arr) |a| {
                        for (parsed.paths.items, 0..) |p, i| {
                            a[i] = .{ .d = p.d, .fill = p.fill };
                        }
                        icon_paths = a;
                    }
                }
            }
        }
        // Cleanup embedded icon allocations after rendering.
        defer if (embedded_parsed) |*parsed| parsed.deinit(allocator);
        defer if (icon_paths) |arr| allocator.free(arr);

        const config = types.BadgeConfig{
            .label = label,
            .value = value,
            .colors = colors,
            .style = route.query.variant,
            .size = route.query.size,
            .mode = route.query.mode,
            .font = route.query.font,
            .split = split,
            .status_dot = route.query.status_dot,
            .status_color = null,
            .value_color = route.query.value_color,
            .label_text_color = label_text,
            .label_opacity = route.query.label_opacity,
            .height = route.query.height orelse preset.height,
            .font_size = route.query.font_size orelse preset.font_size,
            .radius = route.query.radius orelse preset.radius,
            .pad_x = route.query.pad_x orelse preset.pad_x,
            .icon_size = route.query.icon_size orelse preset.icon_size,
            .gap = route.query.gap orelse preset.gap,
            .label_gap = route.query.label_gap orelse preset.label_gap,
            .brand_color = route.query.color,
            .gradient = route.query.gradient,
            .icon = icon_path,
            .icon_fill = route.query.logo_color,
            .icon_fill_opacity = if (icon_path != null or icon_paths != null) 0.85 else null,
            .icon_paths = icon_paths,
            .icon_viewbox_size = icon_viewbox_size,
        };

        if (std.mem.eql(u8, route.format, "svg")) {
            const svg_body = svg.renderBadgeSvg(allocator, config) catch {
                audit_status = 500;
                respondError(allocator, client_fd, "error", "render");
                return;
            };
            defer allocator.free(svg_body);
            respond(client_fd, 200, "image/svg+xml", svg_body);
        } else if (std.mem.eql(u8, route.format, "png")) {
            const png_body = png.renderBadgePng(allocator, config) catch {
                audit_status = 500;
                respondError(allocator, client_fd, "error", "render");
                return;
            };
            defer allocator.free(png_body);
            respond(client_fd, 200, "image/png", png_body);
        } else {
            const json_body = std.fmt.allocPrint(allocator, "{f}", .{std.json.fmt(.{
                .label = label,
                .message = value,
                .color = colors.value_bg,
                .labelColor = colors.label_bg,
            }, .{})}) catch {
                audit_status = 500;
                respondError(allocator, client_fd, "error", "json");
                return;
            };
            defer allocator.free(json_body);
            respond(client_fd, 200, "application/json", json_body);
        }
    }

    /// Render a group of static badges from a `/group/a|b|c.svg` route.
    /// Each sub-spec follows the static badge form `label-message-color`.
    fn respondGroup(allocator: std.mem.Allocator, client_fd: i32, route: router.Route) !void {
        if (route.segments.len < 2) {
            respondError(allocator, client_fd, "group", "empty");
            return;
        }

        const spec_blob = route.segments[1];
        var spec_list: std.ArrayList([]const u8) = .empty;
        defer {
            for (spec_list.items) |s| allocator.free(s);
            spec_list.deinit(allocator);
        }
        var spec_it = std.mem.splitScalar(u8, spec_blob, '|');
        while (spec_it.next()) |spec| {
            if (spec.len == 0) continue;
            try spec_list.append(allocator, try allocator.dupe(u8, spec));
        }
        if (spec_list.items.len == 0) {
            respondError(allocator, client_fd, "group", "empty");
            return;
        }

        const colors = themes.resolveTheme(route.query.variant, route.query.mode, route.query.theme, route.query.color, route.query.label_color, route.query.value_color);
        const preset = types.getSizePreset(route.query.size);

        var configs: std.ArrayList(types.BadgeConfig) = .empty;
        defer {
            // Free duped label/value strings before freeing the list.
            for (configs.items) |c| {
                allocator.free(c.label);
                allocator.free(c.value);
            }
            configs.deinit(allocator);
        }

        for (spec_list.items) |spec| {
            // Reuse the static badge parser: it expects segments[1] = spec.
            var segs = [_][]const u8{ "badge", spec };
            var bd = static_provider.parseStaticBadge(allocator, &segs) catch types.BadgeData{ .label = "badge", .value = "invalid" };
            defer bd.deinit();

            // Group badges use a shared background (default variant) — per-spec
            // colors are ignored in horizontal group mode, matching upstream.
            const badge_colors = colors;

            // Dupe label/value — bd.deinit() frees the originals at loop end.
            const label_owned = try allocator.dupe(u8, bd.label);
            errdefer allocator.free(label_owned);
            const value_owned = try allocator.dupe(u8, bd.value);
            errdefer allocator.free(value_owned);

            try configs.append(allocator, .{
                .label = label_owned,
                .value = value_owned,
                .colors = badge_colors,
                .style = route.query.variant,
                .size = route.query.size,
                .mode = route.query.mode,
                .font = route.query.font,
                .split = route.query.split,
                .status_dot = route.query.status_dot,
                .label_opacity = route.query.label_opacity,
                .height = route.query.height orelse preset.height,
                .font_size = route.query.font_size orelse preset.font_size,
                .radius = route.query.radius orelse preset.radius,
                .pad_x = route.query.pad_x orelse preset.pad_x,
                .icon_size = route.query.icon_size orelse preset.icon_size,
                .gap = route.query.gap orelse preset.gap,
                .label_gap = route.query.label_gap orelse preset.label_gap,
                .brand_color = route.query.color,
                .gradient = route.query.gradient,
            });
        }

        const group_svg = try group.renderBadgeGroupSvg(allocator, configs.items, .{ .gap = 4 });
        defer allocator.free(group_svg);
        respond(client_fd, 200, "image/svg+xml", group_svg);
    }
};

fn parseIpv4(host: []const u8) !u32 {
    if (std.mem.eql(u8, host, "0.0.0.0")) return 0;
    if (std.mem.eql(u8, host, "127.0.0.1")) return 0x7F000001;
    if (std.mem.eql(u8, host, "localhost")) return 0x7F000001;

    var parts = std.mem.splitScalar(u8, host, '.');
    var result: u32 = 0;
    var i: u32 = 0;
    while (parts.next()) |part| : (i += 1) {
        if (i >= 4) return error.InvalidIp;
        const num = std.fmt.parseInt(u8, part, 10) catch return error.InvalidIp;
        result = (result << 8) | num;
    }
    if (i != 4) return error.InvalidIp;
    return result;
}

/// Read until the headers, and the body they announce, are complete. TCP may deliver a
/// request in pieces. A client gets 5 seconds in all, so that slow ones cannot use up the threads.
fn readRequest(fd: i32, buf: []u8) ![]const u8 {
    const limit: std.c.timeval = .{ .sec = 5, .usec = 0 };
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, &limit, @sizeOf(std.c.timeval));
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.SNDTIMEO, &limit, @sizeOf(std.c.timeval));
    const start = audit.monoNs();
    var used: usize = 0;
    while (used < buf.len) {
        if (audit.elapsedUs(start) > 5 * std.time.us_per_s) return error.ReadFailed;
        const n = std.c.recv(fd, buf[used..].ptr, buf.len - used, 0);
        if (n <= 0) return error.ReadFailed;
        used += @intCast(n);
        const head = std.mem.indexOf(u8, buf[0..used], "\r\n\r\n") orelse continue;
        if (used >= head + 4 + contentLength(buf[0..head])) return buf[0..used];
    }
    return error.RequestTooLarge;
}

fn contentLength(head: []const u8) usize {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    while (lines.next()) |line| {
        const name = "content-length:";
        if (line.len < name.len or !std.ascii.eqlIgnoreCase(line[0..name.len], name)) continue;
        return std.fmt.parseInt(u32, std.mem.trim(u8, line[name.len..], " \t"), 10) catch 0;
    }
    return 0;
}

/// Ask a running server for /health. Used by `shieldcn health`, for containers with no shell.
pub fn isHealthy(host: []const u8, port: u16) bool {
    const fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    if (fd < 0) return false;
    defer _ = std.c.close(fd);
    const limit: std.c.timeval = .{ .sec = 2, .usec = 0 };
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, &limit, @sizeOf(std.c.timeval));
    const addr: std.c.sockaddr.in = .{
        .family = std.c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, parseIpv4(host) catch return false),
    };
    if (std.c.connect(fd, @ptrCast(&addr), @sizeOf(std.c.sockaddr.in)) != 0) return false;
    const ask = "GET /health HTTP/1.1\r\n\r\n";
    if (std.c.send(fd, ask, ask.len, 0) != ask.len) return false;
    var buf: [256]u8 = undefined;
    const n = std.c.recv(fd, &buf, buf.len, 0);
    return n > 0 and std.mem.startsWith(u8, buf[0..@intCast(n)], "HTTP/1.1 200 ");
}

/// Send an HTTP response with a dynamic-length body. Header is formatted
/// into a stack buffer; header and body are sent in two write(2) calls so
/// arbitrarily large bodies (PNG, badge groups) are supported without a
/// fixed contiguous buffer.
fn respond(fd: i32, status: u16, content_type: []const u8, body: []const u8) void {
    const status_text = switch (status) {
        200 => "200 OK",
        400 => "400 Bad Request",
        404 => "404 Not Found",
        405 => "405 Method Not Allowed",
        500 => "500 Internal Server Error",
        503 => "503 Service Unavailable",
        else => "200 OK",
    };

    var hdr: [256]u8 = undefined;
    const header = std.fmt.bufPrint(
        &hdr,
        "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nCache-Control: max-age=300\r\n\r\n",
        .{ status_text, content_type, body.len },
    ) catch return;

    _ = std.c.send(fd, header.ptr, header.len, 0);
    if (body.len > 0) _ = std.c.send(fd, body.ptr, body.len, 0);
}

fn respondError(allocator: std.mem.Allocator, fd: i32, label: []const u8, value: []const u8) void {
    const colors = types.ResolvedColors{
        .label_bg = "#dc2626",
        .label_fg = "#ffffff",
        .value_bg = "#dc2626",
        .value_fg = "#ffffff",
        .border = null,
    };
    const svg_body = svg.renderSimple(allocator, label, value, colors) catch {
        respond(fd, 500, "text/plain", "Error rendering badge");
        return;
    };
    defer allocator.free(svg_body);
    respond(fd, 200, "image/svg+xml", svg_body);
}

/// Check if ?wcag=3 is set (WCAG 3.0 APCA compliance mode).
fn isWcag3(wcag: ?[]const u8) bool {
    if (wcag) |w| {
        return std.mem.eql(u8, w, "3") or eqlIgnoreCase(w, "3") or eqlIgnoreCase(w, "true");
    }
    return false;
}

fn eqlIgnoreCase(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |ca, cb| {
        if (std.ascii.toLower(ca) != std.ascii.toLower(cb)) return false;
    }
    return true;
}
