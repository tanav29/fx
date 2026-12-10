const std = @import("std");

pub const Permissions = enum(std.os.windows.DWORD) {
    default_file = 0,
    _,

    pub const default_dir: @This() = .default_file;
    pub const executable_file: @This() = .default_file;
    pub const has_executable_bit = false;

    pub fn fromMode(_: anytype) @This() {
        return .default_file;
    }

    pub fn toMode(self: @This()) std.posix.mode_t {
        return if (self.isReadOnly()) 0o444 else 0o666;
    }

    pub fn toAttributes(self: @This()) std.os.windows.FILE.ATTRIBUTE {
        return @bitCast(@intFromEnum(self));
    }

    pub fn readOnly(self: @This()) bool {
        return self.isReadOnly();
    }

    pub fn setReadOnly(self: @This(), read_only: bool) @This() {
        const attributes = @intFromEnum(self);
        return @enumFromInt(if (read_only) attributes | 1 else attributes & ~@as(std.os.windows.DWORD, 1));
    }

    fn isReadOnly(self: @This()) bool {
        return @intFromEnum(self) & 1 != 0;
    }
};

pub const std_options_FilePermissions = Permissions;

test "Windows permissions use inherited access control and preserve the read-only attribute" {
    try std.testing.expectEqual(Permissions.default_file, Permissions.fromMode(0o600));
    try std.testing.expect(!Permissions.default_file.readOnly());
    try std.testing.expect(Permissions.default_file.setReadOnly(true).readOnly());
    try std.testing.expect(!Permissions.default_file.setReadOnly(true).setReadOnly(false).readOnly());
}
