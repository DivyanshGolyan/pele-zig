const std = @import("std");
const svg = @import("svg.zig");
const measure = @import("metrics.zig").width;
const Text = []const u8;
pub fn f(n: usize) f64 {
    return @floatFromInt(n);
}
pub fn trim(s: Text) Text {
    return std.mem.trim(u8, s, " \r\t\n");
}
pub fn series(i: usize) Text {
    const colors = [_]Text{ "#4c78a8", "#f58518", "#54a24b", "#e45756", "#72b7b2", "#eeca3b", "#b279a2", "#9d755d" };
    inline for (colors, 1..) |color, j| if (i % 8 == j - 1) return std.fmt.comptimePrint("var(--pele-series-{d},{s})", .{ j, color });
    unreachable;
}
pub const Label = struct {
    lines: []const Text = &.{},
    width: f64 = 0,
    height: f64 = 0,
    size: f64 = 16,
    lh: f64 = 24,
    bold: bool = false,
    pub fn draw(self: Label, out: *std.Io.Writer, x: f64, cy: f64, attrs: Text) !void {
        if (self.lines.len == 0) return;
        try out.print("<text{s}", .{attrs});
        var y = cy - self.height / 2 + self.lh / 2 + self.size * 0.35;
        if (!self.bold and self.lines.len == 1) {
            try svg.coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y });
            try svg.escape(out, self.lines[0]);
        } else {
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            for (self.lines) |line| {
                if (line.len != 0) {
                    try svg.coords(out, "<tspan x=\"#\" y=\"#\">", .{ x, y });
                    try svg.escape(out, line);
                    try out.writeAll("</tspan>");
                }
                y += self.lh;
            }
        }
        try out.writeAll("</text>");
    }
    pub fn title(self: Label, out: *std.Io.Writer, width: f64) !void {
        try self.draw(out, width / 2, 8 + self.height / 2, " class=\"pele-title\" font-weight=\"var(--_tw)\"");
    }
    pub fn top(self: Label) f64 {
        return if (self.height > 0) self.height + 24 else 8;
    }
};
pub fn fit(a: std.mem.Allocator, raw: Text, size: f64, max: f64, bold: bool, cut: bool) !Label {
    const style: u8 = @intFromBool(bold);
    var lines: std.ArrayList(Text) = .empty;
    var text = trim(raw);
    if (text.len == 0) return .{};
    if (std.mem.findScalar(u8, text, '<') != null) {
        var buf = try a.dupe(u8, text);
        for (buf, 0..) |ch, i| {
            if (ch != '<' or !std.ascii.startsWithIgnoreCase(buf[i..], "<br")) continue;
            var j = i + 3;
            while (j < buf.len and (buf[j] == ' ' or buf[j] == '\t')) j += 1;
            if (j < buf.len and buf[j] == '/') j += 1;
            if (j < buf.len and buf[j] == '>') {
                @memset(buf[i..j], ' ');
                buf[j] = '\n';
            }
        }
        text = buf;
    }
    var parts = std.mem.splitScalar(u8, text, '\n');
    var widest: f64 = 0;
    while (parts.next()) |part| {
        const line = trim(part);
        var start: usize = 0;
        var end: usize = 0;
        var width: f64 = 0;
        while (end < line.len) {
            var i = end;
            while (i < line.len and std.ascii.isWhitespace(line[i])) i += 1;
            var j = i;
            while (j < line.len and !std.ascii.isWhitespace(line[j])) j += 1;
            const word = measure(line[i..j], size, style);
            const gap = measure(line[end..i], size, style);
            if (end > start and width + gap + word > max) {
                try lines.append(a, line[start..end]);
                widest = @max(widest, width);
                start = i;
                width = 0;
            } else width += gap;
            if (cut and word > max) {
                while (i < j) {
                    const n = std.unicode.utf8ByteSequenceLength(line[i]) catch return error.UnsupportedSyntax;
                    const w = measure(line[i..][0..n], size, style);
                    if (width > 0 and width + w > max) {
                        try lines.append(a, line[start..i]);
                        widest = @max(widest, width);
                        start = i;
                        width = 0;
                    }
                    width += w;
                    i += n;
                }
            } else width += word;
            end = j;
        }
        try lines.append(a, line[start..]);
        widest = @max(widest, width);
    }
    const lh = @round(size * @as(f64, if (lines.items.len > 1) 1.3 else 1.5));
    return .{ .lines = lines.items, .width = widest, .height = lh * f(lines.items.len), .lh = lh, .size = size, .bold = bold };
}
