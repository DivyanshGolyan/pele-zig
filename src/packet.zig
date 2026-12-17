const diag = @import("diagnostic.zig");
const std = @import("std");
const svg = @import("svg.zig");
const c = @import("chart_common.zig");
const Text = c.Text;
const W = std.Io.Writer;
const Field = struct { start: usize, end: usize, label: Text };
fn integer(raw: Text) !usize {
    const s = c.trim(raw);
    for (s) |b| if (!std.ascii.isDigit(b)) return error.UnsupportedSyntax;
    return std.fmt.parseInt(u31, s, 10) catch error.UnsupportedSyntax;
}
fn drawText(out: *W, label: Text, x: f64, y: f64, room: f64, h: f64) !void {
    if (label.len == 0 or room <= 0) return;
    var size: f64 = 14;
    while (size >= 8 and c.width(label, size, 0) > room) size -= 1;
    const cut = size < 8;
    var text = label;
    if (cut) {
        size = 8;
        var low: usize = 0;
        var high = label.len;
        while (low < high) {
            var mid = (low + high + 1) / 2;
            while (mid < label.len and label[mid] & 0xc0 == 0x80) mid += 1;
            if (c.width(std.mem.trimEnd(u8, label[0..mid], " \t"), 8, 0) + c.width("…", 8, 0) <= room) {
                low = mid;
            } else {
                high = mid - 1;
                while (high > 0 and label[high] & 0xc0 == 0x80) high -= 1;
            }
        }
        if (low == 0) return;
        text = std.mem.trimEnd(u8, label[0..low], " \t");
    }
    if (size > h) return;
    try svg.coords(out, "<text x=\"#\" y=\"#\"", .{ x, y + size * 0.35 });
    if (size != 14) try svg.coords(out, " font-size=\"#\"", .{size});
    try out.writeByte('>');
    try svg.escape(out, text);
    if (cut) try out.writeAll("…");
    try out.writeAll("</text>");
}
pub fn render(a: std.mem.Allocator, source: Text, out: *W) !@import("root.zig").Metadata {
    var in = try c.Input.init(a, source, "packet");
    const columns: usize = @intFromFloat(in.num("bitsPerRow", 32, 1, 4096));
    const bit = in.num("bitWidth", 32, 1, 400);
    const h = in.num("rowHeight", 32, 1, 400);
    const gap = @min(in.num("paddingX", 5, 0, 400), bit - 1);
    const dy = in.num("paddingY", 5, 0, 400);
    const numbers: f64 = if (c.eq(in.option("showBits", ""), "false")) 0 else 14;
    const reverse = c.eq(in.option("bitOrder", ""), "descending");
    var fields: std.ArrayList(Field) = .empty;
    var next: usize = 0;
    var budget: usize = 4 * 1024 * 1024;
    while (try in.next()) |line| {
        const colon = std.mem.findScalar(u8, line, ':') orelse return error.UnsupportedSyntax;
        var range = c.trim(line[0..colon]);
        var rest = c.trim(line[colon + 1 ..]);
        const label = c.trim(try c.decode(a, try c.quoted(a, &rest)));
        if (rest.len > 0 and !std.mem.startsWith(u8, rest, "%%")) return error.UnsupportedSyntax;
        const stop = if (c.take(&range, "+")) next + try integer(range) else blk: {
            const dash = std.mem.findScalar(u8, range, '-') orelse range.len;
            const first = try integer(range[0..dash]);
            const last = if (dash == range.len) first else try integer(range[dash + 1 ..]);
            if (last < first) return diag.semantic("Packet block {d} - {d} is invalid. End must be greater than start.", .{ first, last });
            if (first != next) return diag.semantic("Packet block {d} - {d} is not contiguous. It should start from {d}.", .{ first, last, next });
            break :blk last + 1;
        };
        if (stop <= next) return diag.semantic("Packet block {d} is invalid. Cannot have a zero bit field.", .{next});
        if (stop > 10000 * columns) return error.LimitExceeded;
        while (next < stop) {
            const end = @min(stop, (next / columns + 1) * columns);
            if (fields.items.len >= 50000 or label.len > budget) return error.LimitExceeded;
            budget -= label.len;
            try fields.append(a, .{ .start = next, .end = end - 1, .label = label });
            next = end;
        }
    }
    const rows = (next + columns - 1) / columns;
    const stride = numbers + h + dy;
    const rh = if (rows == 0) 0 else c.f(rows) * stride - dy;
    const w = if (rows == 0) 0 else c.f(columns) * bit - gap;
    const tw = c.width(in.title, 16, 1);
    const th: f64 = if (in.title.len == 0) 0 else if (rows == 0) 24 else 36;
    const left = 8 + @max(0, (tw - w) / 2);
    const meta = try in.begin(out, "packet", @ceil(@max(w, tw) + 16), @ceil(rh + th + 16), rows > 0);
    for ([_]bool{ false, true }) |bits| {
        if (rows == 0 or (bits and numbers == 0)) break;
        try out.writeAll(if (bits) "<g class=\"pele-packet-bits\" font-size=\"10\" fill=\"var(--_m)\">" else "<g class=\"pele-packet-fields\" font-size=\"14\" text-anchor=\"middle\">");
        for (fields.items) |field| {
            const first = field.start % columns;
            const count = field.end - field.start + 1;
            const x = left + c.f(if (reverse) columns - first - count else first) * bit;
            const y = 8 + c.f(field.start / columns) * stride + numbers;
            const width = c.f(count) * bit - gap;
            if (!bits) {
                try out.print("<g class=\"pele-node\" data-id=\"{d}-{d}\">", .{ field.start, field.end });
                try svg.coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ x, y, width, h });
                try drawText(out, field.label, x + width / 2, y + h / 2, width - 6, h);
                try out.writeAll("</g>");
                continue;
            }
            if (count == 1) {
                try svg.coords(out, "<text x=\"#\" y=\"#\" text-anchor=\"middle\">#</text>", .{ x + width / 2, y - 4, c.f(field.start) });
            } else {
                try svg.coords(out, "<text x=\"#\" y=\"#\">#</text><text x=\"#\" y=\"#\" text-anchor=\"end\">#</text>", .{ x, y - 4, c.f(if (reverse) field.end else field.start), x + width, y - 4, c.f(if (reverse) field.start else field.end) });
            }
        }
        try out.writeAll("</g>");
    }
    try in.drawTitle(out, meta.width / 2, meta.height - 20);
    try out.writeAll("</svg>");
    return meta;
}
test "packet rows split at bit boundaries and reject gaps and expansion" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buf: [4096]u8 = undefined;
    var out = W.fixed(&buf);
    const a = arena.allocator();
    const meta = try render(a, "packet\n+33:'a'", &out);
    try std.testing.expectEqual(@as(f64, 113), meta.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "data-id=\"32-32\"") != null);
    for ([_]Text{ "packet\n1:'x'", "packet\n+0:'x'" }) |s| try std.testing.expectError(error.SemanticError, render(a, s, &out));
    try std.testing.expectError(error.UnsupportedSyntax, render(a, "packet\n+4294967295:'x'", &out));
    try std.testing.expectError(error.LimitExceeded, render(a, "packet\n+320001:'x'", &out));
}
