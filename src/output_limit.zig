const std = @import("std");
const Writer = std.Io.Writer;
const Limit = @This();

remaining: usize,
exceeded: bool = false,
out: *Writer,
writer: Writer,

pub fn init(out: *Writer, buffer: []u8, limit: usize) Limit {
    return .{ .remaining = limit, .out = out, .writer = .{ .buffer = buffer, .vtable = &.{ .drain = drain } } };
}

// Pele counts UTF-16 code units. Count leading bytes so a split code point
// contributes exactly once across adjacent writer buffers.
pub fn units(bytes: []const u8) usize {
    var n: usize = 0;
    for (bytes) |c| n += @as(usize, @intFromBool(c & 0xc0 != 0x80)) + @as(usize, @intFromBool(c >= 0xf0));
    return n;
}

fn send(self: *Limit, bytes: []const u8) Writer.Error!void {
    const n = units(bytes);
    if (n > self.remaining) {
        self.exceeded = true;
        return error.WriteFailed;
    }
    self.remaining -= n;
    try self.out.writeAll(bytes);
}

fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
    const self: *Limit = @alignCast(@fieldParentPtr("writer", w));
    try self.send(w.buffered());
    w.end = 0;
    var written: usize = 0;
    for (data[0 .. data.len - 1]) |part| {
        try self.send(part);
        written += part.len;
    }
    const last = data[data.len - 1];
    if (last.len != 0) for (0..splat) |_| try self.send(last);
    return written + last.len * splat;
}

test "split astral characters count twice and repeated output stops at the quota" {
    var storage: [16]u8 = undefined;
    var dest = Writer.fixed(&storage);
    var buffer: [1]u8 = undefined;
    var limit = init(&dest, &buffer, 5);
    for ("🚀ä") |c| try limit.writer.writeByte(c);
    try limit.writer.splatByteAll('a', 2);
    try limit.writer.flush();
    try std.testing.expectEqualStrings("🚀äaa", dest.buffered());
    try limit.writer.writeByte('b');
    try std.testing.expectError(error.WriteFailed, limit.writer.flush());
    try std.testing.expect(limit.exceeded);
}
