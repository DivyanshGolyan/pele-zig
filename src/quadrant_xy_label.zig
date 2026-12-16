const std = @import("std");
const c = @import("chart_common.zig");
const svg = @import("svg.zig");
const Text = c.Text;
const W = std.Io.Writer;
const A = std.mem.Allocator;
const coords = svg.coords;
pub fn sizeAttr(out: *W, size: f64, base: f64) !void {
    if (size != base) try out.print(" font-size=\"{d}\"", .{size});
}
pub const Label = struct {
    lines: []const Text = &.{},
    w: f64 = 0,
    h: f64 = 0,
    lh: f64 = 0,
    size: f64 = 0,
    pub fn make(a: A, s: Text, size: f64, limit: f64, bold: u8) !Label {
        if (s.len == 0) return .{};
        var lines: std.ArrayList(Text) = .empty;
        var words = std.mem.tokenizeScalar(u8, s, ' ');
        var start: usize = 0;
        var end: usize = 0;
        var width: f64 = 0;
        var widest: f64 = 0;
        while (words.next()) |word| {
            const i = @intFromPtr(word.ptr) - @intFromPtr(s.ptr);
            const next = c.width(word, size, bold);
            const gap = c.width(s[end..i], size, bold);
            if (end > start and width + gap + next > @max(limit, 40)) {
                try lines.append(a, s[start..end]);
                widest = @max(widest, width);
                start = i;
                width = next;
            } else width += gap + next;
            end = i + word.len;
        }
        try lines.append(a, s[start..end]);
        const lh = @round(size * if (lines.items.len > 1) @as(f64, 1.3) else 1.5);
        return .{ .lines = lines.items, .w = @max(widest, width), .h = lh * c.f(lines.items.len), .lh = lh, .size = size };
    }
    pub fn draw(self: Label, out: *W, x: f64, y: f64, role: enum { title, heading, axis, point }) !void {
        if (self.lines.len == 0) return;
        try out.writeAll("<text");
        switch (role) {
            .title => {
                try out.writeAll(" class=\"pele-title\"");
                try sizeAttr(out, self.size, 16);
                try out.writeAll(" font-weight=\"var(--_tw)\"");
            },
            .heading => {
                try out.writeAll(" class=\"pele-label\"");
                try sizeAttr(out, self.size, 16);
                try out.writeAll(" fill=\"var(--_fg)\" stroke=\"none\"");
            },
            .point => try out.writeAll(" class=\"pele-label\""),
            .axis => {},
        }
        var baseline = y - self.h / 2 + self.lh / 2 + self.size * 0.35;
        if (self.lines.len == 1 and role != .title) {
            try coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, baseline });
            try svg.escape(out, self.lines[0]);
        } else {
            try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
            for (self.lines) |line| {
                try coords(out, "<tspan x=\"#\" y=\"#\">", .{ x, baseline });
                try svg.escape(out, line);
                try out.writeAll("</tspan>");
                baseline += self.lh;
            }
        }
        try out.writeAll("</text>");
    }
};
