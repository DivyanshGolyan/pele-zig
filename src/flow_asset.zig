const std = @import("std");
const svg = @import("svg.zig");
const coords = svg.coords;
const Text = []const u8;
const Asset = @This();
const mem = std.mem;

kind: enum { unset, image, icon } = .unset,
name: Text = "",
form: enum { none, square, rounded, circle } = .none,
width: ?f64 = null,
height: ?f64 = null,
top: bool = false,
constrain: bool = false,

pub fn set(self: *Asset, key: Text, value: Text) !void {
    if (mem.eql(u8, key, "img") or mem.eql(u8, key, "icon")) {
        if (self.kind != .unset) return error.UnsupportedSyntax;
        self.kind = if (mem.eql(u8, key, "img")) .image else .icon;
        if (self.kind == .image and !mem.startsWith(u8, value, "https://") and !mem.startsWith(u8, value, "http://")) return error.UnsupportedSyntax;
        self.name = value;
    } else if (mem.eql(u8, key, "form")) {
        self.form = std.meta.stringToEnum(@TypeOf(self.form), value) orelse return error.UnsupportedSyntax;
    } else if (mem.eql(u8, key, "w") or mem.eql(u8, key, "h")) {
        const n = std.fmt.parseFloat(f64, value) catch return error.InvalidDiagram;
        if (!(n > 0 and n <= 4000)) return error.UnsupportedSyntax;
        if (key[0] == 'w') self.width = n else self.height = n;
    } else if (mem.eql(u8, key, "pos")) {
        self.top = mem.eql(u8, value, "t");
    } else if (mem.eql(u8, key, "constraint")) {
        self.constrain = mem.eql(u8, value, "on");
    } else return error.UnsupportedSyntax;
}

pub fn class(self: Asset) Text {
    if (self.kind == .image) return "imageSquare";
    return switch (self.form) {
        .none => "icon",
        .circle => "iconCircle",
        .rounded => "iconRounded",
        .square => "iconSquare",
    };
}

pub fn h(self: Asset) f64 {
    return self.height orelse if (self.kind == .icon) @as(f64, 48) else 80;
}

pub fn w(self: Asset) f64 {
    return if (self.kind == .icon) self.h() else self.width orelse 80;
}

pub fn draw(self: Asset, out: *std.Io.Writer, height_px: f64) !void {
    const aw = self.w();
    const ah = self.h();
    const y = if (self.top) height_px / 2 - ah else -height_px / 2;
    if (self.kind == .image) {
        try out.writeAll("<image href=\"");
        try svg.escape(out, self.name);
        try coords(out, "\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" preserveAspectRatio=\"", .{ -aw / 2, y, aw, ah });
        try out.writeAll(if (self.constrain) "xMidYMid meet\"/>" else "none\"/>");
        return;
    }
    const attrs = " fill=\"var(--_s)\" stroke=\"var(--_b)\"/>";
    switch (self.form) {
        .none => {},
        .circle => try coords(out, "<circle cy=\"#\" r=\"#\"" ++ attrs, .{ y + ah / 2, ah / 2 }),
        .square, .rounded => try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"#\"" ++ attrs, .{ -aw / 2, y, aw, ah, if (self.form == .rounded) @as(f64, 8) else 0 }),
    }
    const glyph = ah * 0.6;
    try out.writeAll("<svg class=\"pele-icon\" data-icon=\"");
    try svg.escape(out, self.name);
    try coords(out, "\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"></svg>", .{ -glyph / 2, y + (ah - glyph) / 2, glyph, glyph });
}
