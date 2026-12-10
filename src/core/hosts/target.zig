const builtin = @import("builtin");

pub const is_wasm = builtin.target.os.tag == .wasi;
pub const is_windows = builtin.target.os.tag == .windows;
