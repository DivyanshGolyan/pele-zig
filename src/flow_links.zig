const std = @import("std");
const mem = std.mem;
const Text = []const u8;
const svg = @import("svg.zig");
const Writer = std.Io.Writer;
const Link = @import("root.zig").Link;

pub const Click = struct {
    href: Text = "",
    target: Text = "",
    tooltip: Text = "",

    pub fn begin(self: Click, out: *Writer) !void {
        if (self.href.len != 0) {
            try out.writeAll("<a href=\"");
            try svg.escape(out, self.href);
            if (self.target.len != 0) {
                try out.writeAll("\" target=\"");
                try svg.escape(out, self.target);
            }
            try out.writeAll("\" rel=\"noopener\">");
        }
        if (self.tooltip.len != 0) {
            try out.writeAll("<title>");
            try svg.escape(out, self.tooltip);
            try out.writeAll("</title>");
        }
    }
};

pub fn beginInternal(out: *Writer, label: Text) !void {
    try out.writeAll("<a class=\"internal-link\"");
    if (allowed(label)) {
        try out.writeAll(" href=\"");
        try svg.escape(out, label);
        try out.writeAll("\" rel=\"noopener\"");
    }
    try out.writeAll(" data-href=\"");
    try svg.escape(out, label);
    try out.writeAll("\">");
}

pub fn collect(a: mem.Allocator, nodes: []const @import("flowchart.zig").Node) ![]const Link {
    var links: std.ArrayList(Link) = .empty;
    for (nodes) |node| {
        if (node.style().internal) try links.append(a, .{ .id = node.id, .href = node.label, .internal = true });
        if (node.click.href.len != 0) try links.append(a, .{ .id = node.id, .href = node.click.href, .internal = false });
    }
    return links.items;
}

// Restrict ambiguous relative prefixes too. A host may decode them before opening.
fn allowed(raw: Text) bool {
    const url = mem.trim(u8, raw, " ");
    if (url.len == 0 or mem.startsWith(u8, url, "//") or mem.findScalar(u8, url, '\\') != null) return false;
    for (url) |c| if (c < 32 or c == 127) return false;
    const end = mem.findAny(u8, url, "/?#") orelse url.len;
    const prefix = url[0..end];
    if (mem.find(u8, url, "\xef\xbf\xbe") != null or mem.find(u8, url, "\xef\xbf\xbf") != null) return false;
    if (mem.findScalar(u8, prefix, ':')) |i| {
        for ([_]Text{ "https", "http", "tel", "mailto" }) |scheme| if (std.ascii.eqlIgnoreCase(prefix[0..i], scheme)) return true;
        return false;
    }
    return mem.findAny(u8, prefix, "%&") == null;
}

fn normalize(a: mem.Allocator, raw: Text) !Text {
    const url = mem.trim(u8, raw, " \t");
    if (!allowed(url)) return "";
    if (!std.ascii.startsWithIgnoreCase(url, "https://") and !std.ascii.startsWithIgnoreCase(url, "http://")) return url;
    const start = (mem.find(u8, url, "//") orelse unreachable) + 2;
    const end = start + (mem.findAny(u8, url[start..], "/?#") orelse url.len - start);
    if (end == start or mem.findAny(u8, url[start..end], " @%") != null) return error.UnsupportedSyntax;
    const host = try std.ascii.allocLowerString(a, url[0..end]);
    const port: Text = if (start == 8) ":443" else ":80";
    const origin = mem.cutSuffix(u8, host, port) orelse host;
    const slash: Text = if (end == url.len or url[end] != '/') "/" else "";
    return mem.concat(a, u8, &.{ origin, slash, url[end..] });
}

fn quoted(rest: *Text) !Text {
    const body = mem.cutPrefix(u8, rest.*, "\"") orelse return error.UnsupportedSyntax;
    const end = mem.findScalar(u8, body, '"') orelse return error.InvalidDiagram;
    rest.* = mem.trimStart(u8, body[end + 1 ..], " \t");
    return body[0..end];
}

pub fn parse(a: mem.Allocator, args: Text) !Click {
    var rest = args;
    var click: Click = .{};
    if (mem.cutPrefix(u8, rest, "href ")) |body| rest = mem.trimStart(u8, body, " \t");
    if (mem.startsWith(u8, rest, "\"")) {
        click.href = try normalize(a, try quoted(&rest));
    } else {
        // Callbacks only add the clickable class. Never embed executable code.
        if (mem.cutPrefix(u8, rest, "call ")) |body| {
            const end = mem.findScalarLast(u8, body, ')') orelse return error.UnsupportedSyntax;
            rest = body[end + 1 ..];
        } else rest = rest[mem.findAny(u8, rest, " \t") orelse rest.len ..];
        rest = mem.trimStart(u8, rest, " \t");
    }
    if (mem.startsWith(u8, rest, "\"")) click.tooltip = try quoted(&rest);
    if (rest.len != 0) {
        for ([_]Text{ "_blank", "_self", "_parent", "_top" }) |name| {
            if (mem.eql(u8, name, rest)) click.target = name;
        }
        if (click.target.len == 0) return error.UnsupportedSyntax;
    }
    return click;
}
