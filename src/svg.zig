const std = @import("std");
const Writer = std.Io.Writer;
const number = @import("number.zig");

pub threadlocal var presentation: struct {
    responsive: ?bool = null,
    family: ?[]const u8 = null,
    mono: ?[]const u8 = null,
} = .{};

fn family(raw: ?[]const u8, fallback: []const u8) []const u8 {
    const list = raw orelse return fallback;
    if (!std.unicode.utf8ValidateSlice(list)) return fallback;
    var parts = std.mem.splitScalar(u8, list, ',');
    while (parts.next()) |item| {
        const name = std.mem.trim(u8, item, &std.ascii.whitespace);
        if (name.len == 0) return fallback;
        if (name[0] == '\'' or name[0] == '"') {
            if (name.len < 2 or name[name.len - 1] != name[0] or std.mem.findAny(u8, name[1 .. name.len - 1], "\"'\\\n\r<>{}();:@") != null) return fallback;
        } else {
            if (name[0] == '.') return fallback;
            for (name) |c| if (c < 128 and !std.ascii.isAlphanumeric(c) and c != '_' and c != '-' and c != '.' and c != ' ') return fallback;
        }
    }
    return list;
}

pub const Style = struct {
    use_max_width: bool = true,
    radius: bool = false,
    title: bool = false,
    heading: bool = false,
    bold: bool = false,
};

pub fn begin(out: *Writer, kind: []const u8, width: f64, height: f64, style: Style) !void {
    try out.print("<svg xmlns=\"http://www.w3.org/2000/svg\" class=\"pele pele-{s}\"", .{kind});
    try coords(out, " viewBox=\"0 0 # #\" width=\"#\" height=\"#\"", .{ width, height, width, height });
    try out.writeAll(" style=\"");
    if (presentation.responsive orelse style.use_max_width) try out.writeAll("max-width:100%;height:auto;");
    try out.writeAll("--_bg:var(--pele-bg,#fff);--_fg:var(--pele-fg,#1f1f1f);--_m:var(--pele-muted,#6e6e6e);" ++
        "--_l:var(--pele-line,#1f1f1f);--_s:var(--pele-surface,#f3f3f3);--_a:var(--pele-surface-alt,#e6e6e6);" ++
        "--_b:var(--pele-border,#8a8a8a);--_c:var(--pele-accent,#5b7bd5);color:var(--_fg)");
    if (style.radius) try out.writeAll(";--_r:var(--pele-radius,4px)");
    if (style.title) try out.writeAll(";--_tw:var(--pele-title-weight,bold)");
    if (style.heading) try out.writeAll(";--_hw:var(--pele-heading-weight,bold)");
    if (style.bold) try out.writeAll(";--_w:var(--pele-bold-weight,bold)");
    try out.writeAll(";--_fm:var(--pele-font-mono,");
    try escape(out, family(presentation.mono, "monospace"));
    try out.writeAll(");font:16px sans-serif;letter-spacing:normal;word-spacing:normal;text-transform:none;direction:ltr;font-family:var(--pele-font,");
    try escape(out, family(presentation.family, "sans-serif"));
    try out.writeAll(")\" fill=\"var(--_fg)\" role=\"graphics-document document\" aria-roledescription=\"");
    try out.writeAll(kind);
    try out.writeAll("\">");
}

/// Each # is a coordinate rounded using the reference renderer's rules.
pub fn coords(out: *Writer, comptime pattern: []const u8, values: anytype) !void {
    comptime var start = 0;
    inline for (values) |value| {
        const end = comptime std.mem.findScalarPos(u8, pattern, start, '#') orelse @compileError("missing coordinate placeholder");
        if (end > start) try out.writeAll(pattern[start..end]);
        try number.write(out, value);
        start = end + 1;
    }
    if (comptime std.mem.findScalar(u8, pattern[start..], '#') != null) @compileError("missing coordinate");
    if (start < pattern.len) try out.writeAll(pattern[start..]);
}

pub fn escape(out: *Writer, text: []const u8) !void {
    var start: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const replacement: []const u8 = switch (text[i]) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => "&quot;",
            0...8, 11, 12, 14...31, 127 => "",
            0xef => if (std.mem.startsWith(u8, text[i..], "\xef\xbf\xbe") or std.mem.startsWith(u8, text[i..], "\xef\xbf\xbf")) "" else continue,
            else => continue,
        };
        try out.writeAll(text[start..i]);
        try out.writeAll(replacement);
        if (text[i] == 0xef) i += 2;
        start = i + 1;
    }
    try out.writeAll(text[start..]);
}

test "escape label content and remove non-XML characters" {
    var buffer: [64]u8 = undefined;
    var out = Writer.fixed(&buffer);
    try escape(&out, "\x01\"<&>\x7f\u{ffff}é👍");
    try std.testing.expectEqualStrings("&quot;&lt;&amp;&gt;é👍", out.buffered());
}
