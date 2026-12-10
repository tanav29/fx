const std = @import("std");
const windows = std.os.windows;

const BOOL = windows.BOOL;
const DWORD = windows.DWORD;
const HANDLE = windows.HANDLE;

const input_handle_id: DWORD = @bitCast(@as(i32, -10));
const output_handle_id: DWORD = @bitCast(@as(i32, -11));
const wait_object_0: DWORD = 0;
const wait_timeout: DWORD = 258;
const infinite_timeout: DWORD = 0xffffffff;
const enable_processed_input: DWORD = 0x0001;
const enable_line_input: DWORD = 0x0002;
const enable_echo_input: DWORD = 0x0004;
const enable_quick_edit_mode: DWORD = 0x0040;
const enable_extended_flags: DWORD = 0x0080;
const enable_virtual_terminal_input: DWORD = 0x0200;
const enable_processed_output: DWORD = 0x0001;
const enable_virtual_terminal_processing: DWORD = 0x0004;

const Coord = extern struct {
    x: i16,
    y: i16,
};

const SmallRect = extern struct {
    left: i16,
    top: i16,
    right: i16,
    bottom: i16,
};

const ConsoleScreenBufferInfo = extern struct {
    size: Coord,
    cursor_position: Coord,
    attributes: u16,
    window: SmallRect,
    maximum_window_size: Coord,
};

extern "kernel32" fn GetStdHandle(handle_id: DWORD) callconv(.winapi) ?HANDLE;
extern "kernel32" fn GetConsoleMode(handle: HANDLE, mode: *DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn SetConsoleMode(handle: HANDLE, mode: DWORD) callconv(.winapi) BOOL;
extern "kernel32" fn GetConsoleScreenBufferInfo(handle: HANDLE, info: *ConsoleScreenBufferInfo) callconv(.winapi) BOOL;
extern "kernel32" fn WaitForSingleObject(handle: HANDLE, milliseconds: DWORD) callconv(.winapi) DWORD;
extern "kernel32" fn ReadFile(handle: HANDLE, buffer: [*]u8, length: DWORD, read: *DWORD, overlapped: ?*anyopaque) callconv(.winapi) BOOL;

pub const Size = struct {
    rows: u16,
    columns: u16,
};

pub const WaitResult = enum {
    readable,
    timed_out,
};

pub const State = struct {
    input: HANDLE,
    output: HANDLE,
    original_input_mode: DWORD,
    original_output_mode: DWORD,
    raw_enabled: bool = false,

    pub fn capture() error{NotAConsole}!State {
        const input = GetStdHandle(input_handle_id) orelse return error.NotAConsole;
        const output = GetStdHandle(output_handle_id) orelse return error.NotAConsole;
        var input_mode: DWORD = 0;
        var output_mode: DWORD = 0;
        if (GetConsoleMode(input, &input_mode) == 0) return error.NotAConsole;
        if (GetConsoleMode(output, &output_mode) == 0) return error.NotAConsole;
        return .{
            .input = input,
            .output = output,
            .original_input_mode = input_mode,
            .original_output_mode = output_mode,
        };
    }

    pub fn enableRawMode(self: *State) error{ConsoleModeFailed}!void {
        const input_mode = rawInputMode(self.original_input_mode);
        const output_mode = self.original_output_mode | enable_processed_output | enable_virtual_terminal_processing;
        if (SetConsoleMode(self.output, output_mode) == 0) return error.ConsoleModeFailed;
        if (SetConsoleMode(self.input, input_mode) == 0) {
            _ = SetConsoleMode(self.output, self.original_output_mode);
            return error.ConsoleModeFailed;
        }
        self.raw_enabled = true;
    }

    pub fn restore(self: *State) void {
        if (!self.raw_enabled) return;
        _ = SetConsoleMode(self.input, self.original_input_mode);
        _ = SetConsoleMode(self.output, self.original_output_mode);
        self.raw_enabled = false;
    }

    pub fn waitInput(self: State, timeout_ms: i32) error{ConsoleWaitFailed}!WaitResult {
        const timeout: DWORD = if (timeout_ms < 0) infinite_timeout else @intCast(timeout_ms);
        return switch (WaitForSingleObject(self.input, timeout)) {
            wait_object_0 => .readable,
            wait_timeout => .timed_out,
            else => error.ConsoleWaitFailed,
        };
    }

    pub fn readInput(self: State, out: []u8) error{ConsoleReadFailed}!usize {
        if (out.len == 0) return 0;
        const requested: DWORD = @intCast(@min(out.len, std.math.maxInt(DWORD)));
        var read: DWORD = 0;
        if (ReadFile(self.input, out.ptr, requested, &read, null) == 0) return error.ConsoleReadFailed;
        return read;
    }

    pub fn size(self: State) error{ConsoleSizeUnavailable}!Size {
        return querySize(self.output);
    }
};

pub fn querySize(output: HANDLE) error{ConsoleSizeUnavailable}!Size {
    var info: ConsoleScreenBufferInfo = undefined;
    if (GetConsoleScreenBufferInfo(output, &info) == 0) return error.ConsoleSizeUnavailable;
    return sizeFromWindow(info.window) orelse error.ConsoleSizeUnavailable;
}

pub fn consoleSize() error{ConsoleSizeUnavailable}!Size {
    const output = GetStdHandle(output_handle_id) orelse return error.ConsoleSizeUnavailable;
    return querySize(output);
}

fn sizeFromWindow(window: SmallRect) ?Size {
    if (window.right < window.left or window.bottom < window.top) return null;
    const columns: u32 = @intCast(@as(i32, window.right) - window.left + 1);
    const rows: u32 = @intCast(@as(i32, window.bottom) - window.top + 1);
    if (rows > std.math.maxInt(u16) or columns > std.math.maxInt(u16)) return null;
    return .{ .rows = @intCast(rows), .columns = @intCast(columns) };
}

fn rawInputMode(original: DWORD) DWORD {
    const disabled = enable_processed_input | enable_line_input | enable_echo_input | enable_quick_edit_mode;
    return (original & ~disabled) | enable_extended_flags | enable_virtual_terminal_input;
}

test "console window dimensions include both edges" {
    const size = sizeFromWindow(.{ .left = 3, .top = 7, .right = 82, .bottom = 30 }).?;
    try std.testing.expectEqual(@as(u16, 24), size.rows);
    try std.testing.expectEqual(@as(u16, 80), size.columns);
}

test "an inverted console window has no dimensions" {
    try std.testing.expect(sizeFromWindow(.{ .left = 10, .top = 0, .right = 9, .bottom = 20 }) == null);
}

test "raw console input enables VT input and disables line editing" {
    const mode = rawInputMode(enable_processed_input | enable_line_input | enable_echo_input | enable_quick_edit_mode | 0x1000);
    try std.testing.expect(mode & enable_virtual_terminal_input != 0);
    try std.testing.expect(mode & enable_extended_flags != 0);
    try std.testing.expect(mode & (enable_processed_input | enable_line_input | enable_echo_input | enable_quick_edit_mode) == 0);
    try std.testing.expect(mode & 0x1000 != 0);
}
