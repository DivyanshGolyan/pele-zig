const std = @import("std");
const svg = @import("svg.zig");
const S = []const u8;
const W = std.Io.Writer;
const Allocator = std.mem.Allocator;
const whitespace = " \t\r\n";

pub fn decode(a: Allocator, raw: S, html: bool) !S {
    if (std.mem.findAny(u8, raw, if (html) "&#" else "#") == null) return raw;
    var out = W.Allocating.init(a);
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        const c = raw[i];
        if (c == '#' or (html and c == '&')) {
            const rest = raw[i + 1 ..];
            if (std.mem.findScalar(u8, rest[0..@min(14, rest.len)], ';')) |end| {
                var key = rest[0..end];
                const numeric = c == '#' or std.mem.startsWith(u8, key, "#");
                if (c == '&' and numeric) key = key[1..];
                const named = .{ .{ "amp", '&' }, .{ "lt", '<' }, .{ "gt", '>' }, .{ "quot", '"' }, .{ "apos", '\'' }, .{ "nbsp", 160 }, .{ "colon", ':' } };
                var code: ?u21 = null;
                inline for (named) |entry| if (std.mem.eql(u8, key, entry[0])) {
                    code = entry[1];
                };
                if (code == null and numeric and key.len > 0 and std.ascii.isDigit(key[0])) code = std.fmt.parseInt(u21, key, 10) catch null;
                if (code) |cp| {
                    var bytes: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &bytes) catch return error.UnsupportedSyntax;
                    try out.writer.writeAll(bytes[0..n]);
                    i += end + 1;
                    continue;
                }
            }
        }
        try out.writer.writeByte(c);
    }
    return out.written();
}
pub const Accessible = struct {
    title: S = "",
    desc: S = "",
    pub fn parse(self: *Accessible, a: Allocator, input: *S) !bool {
        const s = input.*;
        const title = std.mem.startsWith(u8, s, "accTitle");
        if (!title and !std.mem.startsWith(u8, s, "accDescr")) return false;
        const rest = std.mem.trimStart(u8, s[8..], " \t");
        if (rest.len == 0) return false;
        const block = rest[0] == '{' and !title;
        if (!block and rest[0] != ':') return false;
        const end = if (block) std.mem.findScalar(u8, rest, '}') orelse return error.UnsupportedSyntax else std.mem.findScalar(u8, rest, '\n') orelse rest.len;
        input.* = rest[if (end < rest.len) end + 1 else end..];
        var lines = std.mem.tokenizeAny(u8, rest[1..end], "\r\n");
        var result = W.Allocating.init(a);
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, whitespace);
            if (line.len == 0) continue;
            if (result.written().len > 0) try result.writer.writeByte('\n');
            var words = std.mem.tokenizeAny(u8, line, " \t");
            var first = true;
            while (words.next()) |word| {
                if (!first) try result.writer.writeByte(' ');
                try result.writer.writeAll(word);
                first = false;
            }
        }
        const value = try decode(a, result.written(), true);
        if (title) self.title = value else self.desc = value;
        return true;
    }
    pub fn finish(self: Accessible, out: *W, header: S) !void {
        try out.writeAll(header[0 .. header.len - 1]);
        if (self.title.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
        if (self.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
        try out.writeByte('>');
        if (self.title.len > 0) {
            try out.writeAll("<title id=\"pele-title\">");
            try svg.escape(out, self.title);
            try out.writeAll("</title>");
        }
        if (self.desc.len > 0) {
            try out.writeAll("<desc id=\"pele-desc\">");
            try svg.escape(out, self.desc);
            try out.writeAll("</desc>");
        }
    }
};

test "accessible descriptions retain line breaks and escape markup" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var acc = Accessible{};
    var input: S = "accTitle: A & B\naccDescr {\n   <foo>\n   #35;1\n}\nnext";
    try std.testing.expect(try acc.parse(a, &input));
    try std.testing.expect(try acc.parse(a, &input));
    try std.testing.expectEqualStrings("\nnext", input);
    var w = W.Allocating.init(a);
    try acc.finish(&w.writer, "<svg>");
    try std.testing.expectEqualStrings("<svg aria-labelledby=\"pele-title\" aria-describedby=\"pele-desc\"><title id=\"pele-title\">A &amp; B</title><desc id=\"pele-desc\">&lt;foo&gt;\n#1</desc>", w.written());
    input = "accDescr { unfinished";
    try std.testing.expectError(error.UnsupportedSyntax, acc.parse(a, &input));
}
