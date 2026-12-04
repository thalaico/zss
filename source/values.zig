pub const calc = @import("values/calc.zig");
pub const color = @import("values/color.zig");
pub const groups = @import("values/groups.zig");
pub const parse = @import("values/parse.zig");
pub const types = @import("values/types.zig");
pub const transform = @import("values/transform.zig");

comptime {
    if (@import("builtin").is_test) {
        _ = parse;
        _ = color;
    }
}
