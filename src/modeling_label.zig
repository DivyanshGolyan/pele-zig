const std = @import("std");
const svg = @import("svg.zig");
const measure = @import("metrics.zig").width;
const Str = []const u8;
const Label = @This();
lines: []const Str = &.{},
w: f64 = 0,
h: f64 = 0,
size: f64 = 0,
style: u8 = 0,

pub fn f(n: usize) f64 {
    return @floatFromInt(n);
}
pub fn trim(s: Str) Str {
    return std.mem.trim(u8, s, " \t\r\n");
}

pub fn init(a: std.mem.Allocator, text: Str, size: f64, max: f64, style: u8) !Label {
    if (text.len == 0) return .{};
    var lines: std.ArrayList(Str) = .empty;
    var width: f64 = 0;
    var rest = text;
    while (true) {
        var end: usize = 0;
        var skip: usize = 0;
        while (end < rest.len) : (end += 1) {
            if (rest[end] == '\n') {
                skip = 1;
                break;
            }
            if (rest[end] == '\\' or rest[end] == '<') {
                for ([_]Str{ "\\n", "<br>", "<br/>", "<br />" }) |sep| if (std.ascii.startsWithIgnoreCase(rest[end..], sep)) {
                    skip = sep.len;
                    break;
                };
                if (skip != 0) break;
            }
        }
        const segment = rest[0..end];
        var words = std.mem.tokenizeAny(u8, segment, " \t");
        var start: usize = 0;
        var prev: usize = 0;
        var w: f64 = 0;
        while (words.next()) |word| {
            const pos = words.index - word.len;
            const next = w + measure(segment[prev..words.index], size, style);
            if (w > 0 and next > max) {
                try lines.append(a, segment[start..prev]);
                width = @max(width, measure(segment[start..prev], size, style));
                start = pos;
                w = measure(word, size, style);
            } else w = next;
            prev = words.index;
        }
        try lines.append(a, segment[start..]);
        width = @max(width, measure(segment[start..], size, style));
        if (skip == 0) break;
        rest = rest[end + skip ..];
    }
    return .{ .lines = lines.items, .size = size, .style = style, .w = width, .h = f(lines.items.len) * @round(size * @as(f64, if (lines.items.len > 1) 1.3 else 1.5)) };
}
pub fn draw(l: Label, o: *std.Io.Writer, x: f64, y: f64, attrs: Str) !void {
    if (l.lines.len == 0) return;
    try o.writeAll("<text");
    try o.writeAll(attrs);
    const step = l.h / f(l.lines.len);
    var top = y - l.h / 2;
    if (l.lines.len == 1 and l.style == 0) {
        try svg.coords(o, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, top + step / 2 + l.size * 0.35 });
        try svg.escape(o, l.lines[0]);
    } else {
        try o.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        for (l.lines) |line| {
            if (line.len > 0) {
                try svg.coords(o, "<tspan x=\"#\" y=\"#\">", .{ x, top + step / 2 + l.size * 0.35 });
                try svg.escape(o, line);
                try o.writeAll("</tspan>");
            }
            top += step;
        }
    }
    try o.writeAll("</text>");
}
pub fn marker(o: *std.Io.Writer, x: f64, y: f64, dx: f64, dy: f64) !void {
    const bx = x - dx * 8;
    const by = y - dy * 8;
    try svg.coords(o, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ x, y, bx - dy * 3.36, by + dx * 3.36, bx + dy * 3.36, by - dx * 3.36 });
}

pub const Input = struct { body: Str, title: Str = "" };
pub fn input(source: Str) !Input {
    if (source.len > 2 * 1024 * 1024) return error.UnsupportedSyntax;
    const text = trim(source);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var title: Str = "";
    var front = false;
    while (lines.index) |start| {
        const raw = lines.next().?;
        const line = trim(raw);
        if (std.mem.eql(u8, line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (std.mem.startsWith(u8, line, "title:")) title = std.mem.trim(u8, trim(line[6..]), "\"'") else if (line.len > 0) return error.UnsupportedSyntax;
        } else if (line.len > 0 and !std.mem.startsWith(u8, line, "%%")) return .{ .body = trim(text[start..]), .title = title };
    }
    return error.UnsupportedSyntax;
}

pub fn begin(o: *std.Io.Writer, kind: Str, accTitle: Str, accDescr: Str, width: f64, height: f64, style: svg.Style) !void {
    if (accTitle.len == 0 and accDescr.len == 0) return svg.begin(o, kind, width, height, style);
    var buffer: [2048]u8 = undefined;
    var header = std.Io.Writer.fixed(&buffer);
    try svg.begin(&header, kind, width, height, style);
    try o.writeAll(header.buffered()[0 .. header.end - 1]);
    if (accTitle.len > 0) try o.writeAll(" aria-labelledby=\"pele-title\"");
    if (accDescr.len > 0) try o.writeAll(" aria-describedby=\"pele-desc\"");
    try o.writeByte('>');
    if (accTitle.len > 0) {
        try o.writeAll("<title id=\"pele-title\">");
        try svg.escape(o, accTitle);
        try o.writeAll("</title>");
    }
    if (accDescr.len > 0) {
        try o.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(o, accDescr);
        try o.writeAll("</desc>");
    }
}
