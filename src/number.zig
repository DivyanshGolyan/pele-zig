const std = @import("std");

pub fn write(out: *std.Io.Writer, value: f64) !void {
    const scaled = value * 100;
    if (std.math.isNan(scaled)) return out.writeAll("NaN");
    if (std.math.isInf(scaled)) return out.writeAll(if (scaled < 0) "-Infinity" else "Infinity");

    // Math.round breaks exact ties toward positive infinity.
    const base = @trunc(scaled);
    const fraction = scaled - base;
    const rounded = if (fraction >= 0.5) base + 1 else if (fraction < -0.5) base - 1 else base;
    if (rounded == 0) return out.writeByte('0');
    if (rounded < 0) try out.writeByte('-');
    const magnitude = @abs(rounded);
    if (magnitude >= 1e11) {
        const large = magnitude / 100;
        if (large < 1e21) return out.print("{d}", .{large});
        var buf: [32]u8 = undefined;
        const exp = std.fmt.bufPrint(&buf, "{e}", .{large}) catch unreachable;
        const split = std.mem.findScalar(u8, exp, 'e').? + 1;
        try out.writeAll(exp[0..split]);
        try out.writeByte('+');
        return out.writeAll(exp[split..]);
    }
    const cents: u64 = @intFromFloat(magnitude);
    try out.print("{d}", .{cents / 100});
    if (cents % 100 == 0) return;
    try out.writeByte('.');
    try out.writeByte('0' + @as(u8, @intCast(cents / 10 % 10)));
    if (cents % 10 != 0) try out.writeByte('0' + @as(u8, @intCast(cents % 10)));
}

test "Pele SVG coordinates" {
    const cases = [_]struct { f64, []const u8 }{
        .{ -0.005, "0" },                   .{ -0.005000000000000001, "-0.01" },
        .{ -1.125, "-1.12" },               .{ 1.125, "1.13" },
        .{ 1.005, "1" },                    .{ -1.2, "-1.2" },
        .{ 0.03, "0.03" },                  .{ 1000000000.125, "1000000000.13" },
        .{ 1e21, "999999999999999900000" }, .{ 1e22, "1e+22" },
    };
    for (cases) |case| {
        var buf: [64]u8 = undefined;
        var out = std.Io.Writer.fixed(&buf);
        try write(&out, case[0]);
        try std.testing.expectEqualStrings(case[1], out.buffered());
    }
}
