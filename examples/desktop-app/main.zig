extern "user32" fn GetSystemMetrics(index: c_int) callconv(.winapi) c_int;

pub fn main() !void {
    if (GetSystemMetrics(0) <= 0) return error.NoDisplay;
}
