const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const Text = []const u8;
const Writer = std.Io.Writer;
const Span = struct { text: Text, style: u8 };

pub fn markdown(s: Text) bool {
    return s.len >= 2 and s[0] == '`' and s[s.len - 1] == '`';
}

pub fn hasBold(s: Text) bool {
    return markdown(s) and (std.mem.find(u8, s, "**") != null or std.mem.find(u8, s, "__") != null);
}

const Spans = struct {
    rest: Text,
    rich: bool,
    style: u8 = 0,

    fn next(self: *Spans) ?Span {
        while (self.rest.len > 0) {
            const s = self.rest;
            const i = if (self.rich) std.mem.findAny(u8, s, "*_") orelse s.len else s.len;
            if (i > 0) {
                self.rest = s[i..];
                return .{ .text = s[0..i], .style = self.style };
            }
            const n: usize = if (s.len > 1 and s[0] == s[1]) 2 else 1;
            const flag: u8 = if (n == 2) 1 else 2;
            self.rest = s[n..];
            if (self.style & flag == 0 and std.mem.find(u8, self.rest, s[0..n]) == null) return .{ .text = s[0..n], .style = self.style };
            self.style ^= flag;
        }
        return null;
    }
};

const Lines = struct {
    rest: ?Text,
    rich: bool,
    size: f64,
    font: u8 = 0,

    fn init(raw: Text, size: f64) Lines {
        const rich = markdown(raw);
        return .{ .rest = if (rich) raw[1 .. raw.len - 1] else raw, .rich = rich, .size = size };
    }
    fn next(self: *Lines) ?Text {
        const rest = self.rest orelse return null;
        const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        const s = std.mem.trim(u8, rest[0..end], " \t\r");
        self.rest = if (end < rest.len) rest[end + 1 ..] else null;
        if (self.rich or std.mem.findScalar(u8, s, ' ') == null) return s;
        var words = std.mem.tokenizeScalar(u8, s, ' ');
        var width: f64 = 0;
        var last: usize = 0;
        while (words.next()) |word| {
            const at = @intFromPtr(word.ptr) - @intFromPtr(s.ptr);
            width += metrics.width(s[last .. at + word.len], self.size, self.font);
            if (last != 0 and width > metrics.flowchartWrap()) {
                self.rest = rest[@intFromPtr(word.ptr) - @intFromPtr(rest.ptr) ..];
                return s[0..last];
            }
            last = at + word.len;
        }
        return s;
    }
};

pub const Size = struct { w: f64 = 0, h: f64 = 0, lh: f64 = 0, count: usize = 0, shared: u8 = 0 };

pub fn measure(raw: Text, size: f64) Size {
    return measureStyled(raw, size, 0);
}
pub fn measureStyled(raw: Text, size: f64, font: u8) Size {
    if (raw.len == 0) return .{};
    var lines = Lines.init(raw, size);
    lines.font = font;
    var m = Size{ .shared = 3 };
    while (lines.next()) |line| {
        var spans = Spans{ .rest = line, .rich = lines.rich };
        var w: f64 = 0;
        while (spans.next()) |span| {
            m.shared &= span.style;
            w += metrics.width(span.text, size, span.style | font);
        }
        if (line.len == 0) m.shared = 0;
        m.w = @max(m.w, w);
        m.count += 1;
    }
    m.lh = @round(size * @as(f64, if (m.count == 1) 1.5 else 1.3));
    m.h = m.lh * @as(f64, @floatFromInt(m.count));
    return m;
}

fn attrs(out: *Writer, style: u8) !void {
    if (style & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
    if (style & 2 != 0) try out.writeAll(" font-style=\"italic\"");
}

pub fn draw(out: *Writer, raw: Text, size: f64, x: f64, y: f64, attributes: Text) !void {
    if (raw.len == 0) return;
    const m = measure(raw, size);
    var lines = Lines.init(raw, size);
    var baseline = y - m.h / 2 + m.lh / 2 + size * 0.35;
    try out.writeAll("<text");
    try out.writeAll(attributes);
    const plain = m.count == 1 and (!lines.rich or std.mem.findAny(u8, raw, "*_") == null) and std.mem.trim(u8, raw, " \t").len != 0;
    if (plain) {
        try svg.coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, baseline });
        try svg.escape(out, lines.next().?);
    } else {
        try attrs(out, m.shared);
        try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        while (lines.next()) |line| {
            var spans = Spans{ .rest = if (line.len == 0) " " else line, .rich = lines.rich };
            var first = true;
            while (spans.next()) |span| {
                try out.writeAll("<tspan");
                if (first) try svg.coords(out, " x=\"#\" y=\"#\"", .{ x, baseline });
                first = false;
                try attrs(out, span.style & ~m.shared);
                try out.writeByte('>');
                try svg.escape(out, span.text);
                try out.writeAll("</tspan>");
            }
            baseline += m.lh;
        }
    }
    try out.writeAll("</text>");
}

pub fn withoutIcons(a: std.mem.Allocator, text: Text) !Text {
    if (std.mem.find(u8, text, ":fa-") == null) return text;
    var bytes: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (std.mem.startsWith(u8, text[i..], "fa")) {
            var j = i + 2;
            if (j < text.len and std.mem.findScalar(u8, "bklrs", text[j]) != null) j += 1;
            if (std.mem.startsWith(u8, text[j..], ":fa-")) {
                const start = j + 4;
                j = start;
                while (j < text.len and (std.ascii.isAlphanumeric(text[j]) or text[j] == '-' or text[j] == '_')) j += 1;
                if (j > start) {
                    i = j + @as(usize, @intFromBool(j < text.len and text[j] == ' '));
                    continue;
                }
            }
        }
        try bytes.append(a, text[i]);
        i += 1;
    }
    const result = std.mem.trim(u8, bytes.items, " \t");
    return if (result.len == 0) " " else result;
}
