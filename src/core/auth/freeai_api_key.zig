//! The Free.ai API key fx saves when a person pastes one.
//!
//! The key lives beside the profile in `~/.fx/freeai-api-key`, readable only by
//! its owner (mode 0600), and is read back only for a request to Free.ai. It is
//! kept apart from the AI Gateway's stored key so signing out of one never
//! touches the other.

const std = @import("std");
const builtin = @import("builtin");
const debug_trace = @import("../shared/debug_trace.zig");
const host = @import("../hosts/host.zig");
const host_target = @import("../hosts/target.zig");
const io_mod = @import("../shared/io.zig");
const profile_paths = @import("../shared/profile_paths.zig");
const secret = @import("secret.zig");
const session_presence = @import("session_presence.zig");

const Allocator = std.mem.Allocator;

pub const env_name = "FREEAI_API_KEY";
pub const settings_url = "https://www.freeai.com/settings/api";
const max_key_file_bytes: usize = 8 * 1024;

/// Names the store `save` writes to, for the success line.
pub fn backendLabel() []const u8 {
    if (comptime host_target.is_wasm or host_target.is_windows) return "unsupported store";
    return "profile file";
}

pub fn presence() host.SecretStorePresence {
    if (comptime host_target.is_wasm or host_target.is_windows) return .missing;
    const home = io_mod.homeDir() orelse return .unavailable;
    var home_dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{}) catch
        return .unavailable;
    defer home_dir.close(io_mod.getIo());
    var fx_dir = home_dir.openDir(io_mod.getIo(), profile_paths.rootName(), .{
        .follow_symlinks = false,
    }) catch |err| return if (err == error.FileNotFound) .missing else .unavailable;
    defer fx_dir.close(io_mod.getIo());
    var current = (session_presence.openCurrent(fx_dir, profile_paths.freeai_api_key_file_name) catch
        return .unavailable) orelse return .missing;
    defer current.file.close(io_mod.getIo());

    const stat = current.stat;
    if (stat.kind != .file or stat.permissions.toMode() & 0o077 != 0 or stat.size > max_key_file_bytes) return .unavailable;

    var read_buf: [512]u8 = undefined;
    defer std.crypto.secureZero(u8, &read_buf);
    var r = current.file.reader(io_mod.getIo(), &read_buf);
    var total_bytes: usize = 0;
    var has_non_whitespace = false;
    while (true) {
        var chunk: [256]u8 = undefined;
        defer std.crypto.secureZero(u8, &chunk);
        const n = r.interface.readSliceShort(&chunk) catch return .unavailable;
        total_bytes += n;
        if (total_bytes > max_key_file_bytes) return .unavailable;
        if (!has_non_whitespace and std.mem.trim(u8, chunk[0..n], " \t\r\n").len > 0) {
            has_non_whitespace = true;
        }
        if (n < chunk.len) break;
    }
    return if (has_non_whitespace) .present else .missing;
}

/// Caller owns the returned slice and must zero and free it with `secret.zeroAndFree`.
pub fn load(alloc: Allocator) host.SecretStoreLoadError!?[]u8 {
    if (comptime host_target.is_wasm or host_target.is_windows) return null;
    const home = io_mod.homeDir() orelse {
        debug_trace.logf("freeai_api_key", "load failed step=home err=HomeNotSet", .{});
        return error.StoredKeyUnreadable;
    };
    var home_dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{ .iterate = true }) catch |err| {
        debug_trace.logf("freeai_api_key", "load failed step=open_home err={t}", .{err});
        return error.StoredKeyUnreadable;
    };
    defer home_dir.close(io_mod.getIo());

    var fx_dir = home_dir.openDir(io_mod.getIo(), profile_paths.rootName(), .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => {
            debug_trace.logf("freeai_api_key", "load failed step=open_profile err={t}", .{err});
            return error.StoredKeyUnreadable;
        },
    };
    defer fx_dir.close(io_mod.getIo());

    return loadFromDir(alloc, &fx_dir);
}

fn loadFromDir(alloc: Allocator, fx_dir: *std.Io.Dir) host.SecretStoreLoadError!?[]u8 {
    var current = (session_presence.openCurrent(fx_dir.*, profile_paths.freeai_api_key_file_name) catch |err| {
        debug_trace.logf("freeai_api_key", "load failed step=open_file err={t}", .{err});
        return error.StoredKeyUnreadable;
    }) orelse return null;
    defer current.file.close(io_mod.getIo());

    const stat = current.stat;
    if (stat.kind != .file or stat.permissions.toMode() & 0o077 != 0) {
        debug_trace.logf("freeai_api_key", "load failed step=permissions err=StoredKeyInsecure", .{});
        return error.StoredKeyInsecure;
    }

    if (stat.size > max_key_file_bytes) return error.StoredKeyUnreadable;
    const bytes = io_mod.readFileToEnd(alloc, &current.file, max_key_file_bytes + 1) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            debug_trace.logf("freeai_api_key", "load failed step=read err={t}", .{err});
            return error.StoredKeyUnreadable;
        },
    };
    var borrowed = false;
    defer if (!borrowed) secret.zeroAndFree(alloc, bytes);

    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    if (trimmed.len == 0) return null;
    if (trimmed.len == bytes.len) {
        borrowed = true;
        return bytes;
    }
    return try alloc.dupe(u8, trimmed);
}

pub fn save(alloc: Allocator, value: []const u8) host.SecretStoreWriteError!void {
    if (comptime host_target.is_wasm or host_target.is_windows) return error.StoredKeyWriteFailed;
    // A pasted key often carries a newline or spaces; loads trim the same way,
    // so a key that is only whitespace would save but never load.
    const key = std.mem.trim(u8, value, " \t\r\n");
    if (key.len == 0 or key.len > max_key_file_bytes) return error.StoredKeyWriteFailed;
    for (key) |byte| if (byte <= 0x20 or byte >= 0x7f) return error.StoredKeyWriteFailed;
    return storeInProfile(alloc, key);
}

pub fn delete() host.SecretStoreWriteError!bool {
    if (comptime host_target.is_wasm or host_target.is_windows) return false;
    const home = io_mod.homeDir() orelse return writeFailed("home", error.HomeNotSet);
    var home_dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return writeFailed("open_home", err),
    };
    defer home_dir.close(io_mod.getIo());

    var fx_dir = home_dir.openDir(io_mod.getIo(), profile_paths.rootName(), .{
        .iterate = true,
        .follow_symlinks = false,
    }) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return writeFailed("open_profile", err),
    };
    defer fx_dir.close(io_mod.getIo());

    fx_dir.deleteFile(io_mod.getIo(), profile_paths.freeai_api_key_file_name) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return writeFailed("delete", err),
    };
    const durable: io_mod.DurableOps = .{};
    durable.sync_dir(durable.ctx, fx_dir) catch |err| {
        return writeFailed("sync_dir", err);
    };
    return true;
}

fn storeInProfile(alloc: Allocator, value: []const u8) host.SecretStoreWriteError!void {
    const home = io_mod.homeDir() orelse return writeFailed("home", error.HomeNotSet);
    var home_dir = io_mod.VerifiedDir{
        .dir = std.Io.Dir.openDirAbsolute(io_mod.getIo(), profile_paths.rootParent(home), .{ .iterate = true }) catch |err| {
            return writeFailed("open_home", err);
        },
    };
    defer home_dir.close();

    var fx_dir = io_mod.openOrCreateVerifiedPrivateDir(&home_dir, profile_paths.rootName()) catch |err| {
        return writeFailed("open_profile", err);
    };
    defer fx_dir.close();

    io_mod.durableReplaceVerified(alloc, &fx_dir, profile_paths.freeai_api_key_file_name, value) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return writeFailed("replace", err),
    };
}

fn writeFailed(step: []const u8, err: anyerror) host.SecretStoreWriteError {
    debug_trace.logf("freeai_api_key", "store failed step={s} err={s}", .{ step, @errorName(err) });
    return error.StoredKeyWriteFailed;
}

const TestEnv = struct {
    alloc: Allocator,
    map: std.process.Environ.Map,

    fn install(alloc: Allocator, home: []const u8) !*TestEnv {
        const self = try alloc.create(TestEnv);
        errdefer alloc.destroy(self);
        self.* = .{
            .alloc = alloc,
            .map = std.process.Environ.Map.init(alloc),
        };
        errdefer self.map.deinit();
        try self.map.put("FX_DISABLE_KEYCHAIN", "1");
        try self.map.put("HOME", home);
        io_mod.setEnvironMap(&self.map);
        return self;
    }

    fn deinit(self: *TestEnv) void {
        io_mod.resetEnvironForTest();
        self.map.deinit();
        const alloc = self.alloc;
        alloc.destroy(self);
    }
};

test "freeai key saves, loads, checks presence, and deletes" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "");
    defer alloc.free(home);
    const env = try TestEnv.install(alloc, home);
    defer env.deinit();

    try std.testing.expectEqual(host.SecretStorePresence.missing, presence());
    try std.testing.expect((try load(alloc)) == null);
    try std.testing.expect(!(try delete()));

    const written = "freeai-test-key";
    try save(alloc, written);

    try std.testing.expectEqual(host.SecretStorePresence.present, presence());
    const stat = try tmp.dir.statFile(std.testing.io, ".fx/" ++ profile_paths.freeai_api_key_file_name, .{});
    try std.testing.expect(stat.permissions.toMode() & 0o777 == 0o600);

    const read_back = (try load(alloc)) orelse return error.TestUnexpectedMissingFreeaiKey;
    defer secret.zeroAndFree(alloc, read_back);
    try std.testing.expectEqualStrings(written, read_back);

    try std.testing.expect(try delete());
    try std.testing.expectEqual(host.SecretStorePresence.missing, presence());
    try std.testing.expect((try load(alloc)) == null);
    try std.testing.expect(!(try delete()));
}

test "freeai key save trims the key and refuses an empty or whitespace-only value" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "");
    defer alloc.free(home);
    const env = try TestEnv.install(alloc, home);
    defer env.deinit();

    try save(alloc, "  hand-edited-freeai-key\n");
    const file_bytes = try tmp.dir.readFileAlloc(std.testing.io, ".fx/" ++ profile_paths.freeai_api_key_file_name, alloc, .limited(256));
    defer alloc.free(file_bytes);
    try std.testing.expectEqualStrings("hand-edited-freeai-key", file_bytes);

    try std.testing.expectError(error.StoredKeyWriteFailed, save(alloc, ""));
    try std.testing.expectError(error.StoredKeyWriteFailed, save(alloc, "   "));

    const read_back = (try load(alloc)) orelse return error.TestUnexpectedMissingFreeaiKey;
    defer secret.zeroAndFree(alloc, read_back);
    try std.testing.expectEqualStrings("hand-edited-freeai-key", read_back);
}

test "freeai key presence treats whitespace-only files as missing" {
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "");
    defer alloc.free(home);
    const env = try TestEnv.install(alloc, home);
    defer env.deinit();

    try tmp.dir.createDir(std.testing.io, ".fx", .default_dir);
    for ([_][]const u8{ "\n\n", "  \t \r\n " }) |blank| {
        try tmp.dir.writeFile(std.testing.io, .{
            .sub_path = ".fx/" ++ profile_paths.freeai_api_key_file_name,
            .data = blank,
            .flags = .{ .permissions = .fromMode(0o600) },
        });
        try std.testing.expectEqual(host.SecretStorePresence.missing, presence());
        try std.testing.expect((try load(alloc)) == null);
    }
}

test "freeai key load refuses a readable-by-others file" {
    if (comptime builtin.target.os.tag == .windows or builtin.target.os.tag == .wasi) return error.SkipZigTest;
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try io_mod.dirRealpathAlloc(alloc, tmp.dir, "");
    defer alloc.free(home);
    const env = try TestEnv.install(alloc, home);
    defer env.deinit();

    try save(alloc, "freeai-secret-value");
    for ([_]std.posix.mode_t{ 0o640, 0o604, 0o644 }) |mode| {
        var file = try tmp.dir.openFile(std.testing.io, ".fx/" ++ profile_paths.freeai_api_key_file_name, .{ .mode = .read_write });
        try file.setPermissions(std.testing.io, std.Io.File.Permissions.fromMode(mode));
        file.close(std.testing.io);

        try std.testing.expectEqual(host.SecretStorePresence.unavailable, presence());
        try std.testing.expectError(error.StoredKeyInsecure, load(alloc));
    }
}
