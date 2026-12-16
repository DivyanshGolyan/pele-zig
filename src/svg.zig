const std = @import("std");
const Writer = std.Io.Writer;
const number = @import("number.zig");

pub const Style = struct {
    radius: bool = false,
    title: bool = false,
    heading: bool = false,
    bold: bool = false,
};

pub fn begin(out: *Writer, kind: []const u8, width: f64, height: f64, style: Style) !void {
    try out.print("<svg xmlns=\"http://www.w3.org/2000/svg\" class=\"pele pele-{s}\"", .{kind});
    try coords(out, " viewBox=\"0 0 # #\" width=\"#\" height=\"#\"", .{ width, height, width, height });
    try out.writeAll(" style=\"max-width:100%;height:auto;" ++
        "--_bg:var(--pele-bg,#fff);--_fg:var(--pele-fg,#1f1f1f);--_m:var(--pele-muted,#6e6e6e);" ++
        "--_l:var(--pele-line,#1f1f1f);--_s:var(--pele-surface,#f3f3f3);--_a:var(--pele-surface-alt,#e6e6e6);" ++
        "--_b:var(--pele-border,#8a8a8a);--_c:var(--pele-accent,#5b7bd5);color:var(--_fg)");
    if (style.radius) try out.writeAll(";--_r:var(--pele-radius,4px)");
    if (style.title) try out.writeAll(";--_tw:var(--pele-title-weight,bold)");
    if (style.heading) try out.writeAll(";--_hw:var(--pele-heading-weight,bold)");
    if (style.bold) try out.writeAll(";--_w:var(--pele-bold-weight,bold)");
    try out.writeAll(";--_fm:var(--pele-font-mono,monospace);font:16px sans-serif;letter-spacing:normal;word-spacing:normal;text-transform:none;direction:ltr;font-family:var(--pele-font,sans-serif)\" fill=\"var(--_fg)\" role=\"graphics-document document\" aria-roledescription=\"");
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
