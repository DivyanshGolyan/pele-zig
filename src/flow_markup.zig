const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const Text = []const u8;
const Writer = std.Io.Writer;

/// Returned markup is trusted and must remain valid until rendering finishes.
pub const IconResolver = struct {
    context: ?*anyopaque = null,
    resolve: *const fn (?*anyopaque, Text) ?Text,
};

pub const MathMarkup = struct {
    width: f64,
    height: f64,
    content: union(enum) { svg: Text, html: Text },
};

pub const MathResolver = struct {
    context: ?*anyopaque = null,
    resolve: *const fn (?*anyopaque, Text, f64) ?MathMarkup,
};

pub const Host = struct {
    allocator: std.mem.Allocator,
    icons: ?IconResolver,
    math: ?MathResolver,
    names: std.StringHashMapUnmanaged(bool) = .empty,
    equations: std.StringHashMapUnmanaged(?MathMarkup) = .empty,

    fn available(host: *Host, name: Text) !bool {
        const resolver = host.icons orelse return false;
        const entry = try host.names.getOrPut(host.allocator, name);
        if (!entry.found_existing) entry.value_ptr.* = (resolver.resolve(resolver.context, name) orelse @as(Text, "")).len != 0;
        return entry.value_ptr.*;
    }

    fn typeset(host: *Host, tex: Text, size: f64) !?MathMarkup {
        const resolver = host.math orelse return null;
        const key = try std.fmt.allocPrint(host.allocator, "{d}\n{s}", .{ size, tex });
        const entry = try host.equations.getOrPut(host.allocator, key);
        if (!entry.found_existing) {
            entry.value_ptr.* = null;
            if (resolver.resolve(resolver.context, tex, size)) |box| {
                if (std.math.isFinite(box.width) and std.math.isFinite(box.height) and box.width > 0 and box.height > 0) entry.value_ptr.* = box;
            }
        }
        return entry.value_ptr.*;
    }
};

pub fn iconEnd(text: Text) ?usize {
    if (!std.mem.startsWith(u8, text, "fa")) return null;
    var i: usize = 2;
    if (i < text.len and std.mem.findScalar(u8, "bklrs", text[i]) != null) i += 1;
    if (!std.mem.startsWith(u8, text[i..], ":fa-")) return null;
    i += 4;
    const start = i;
    while (i < text.len and (std.ascii.isAlphanumeric(text[i]) or text[i] == '-' or text[i] == '_')) i += 1;
    return if (i == start) null else i;
}

const Part = struct {
    width: f64,
    value: union(enum) { plain: Text, icon: Text, math: MathMarkup },
};

pub const Label = struct {
    parts: []const Part,
    icons: ?IconResolver,
    width: f64,
    height: f64,

    pub fn draw(self: Label, out: *Writer, size: f64, cx: f64, cy: f64, attributes: Text) !void {
        try out.writeAll("<text");
        try out.writeAll(attributes);
        try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        var x = cx - self.width / 2;
        for (self.parts) |part| {
            if (part.value == .plain) {
                try svg.coords(out, "<tspan x=\"#\" y=\"#\" text-anchor=\"start\">", .{ x, cy + size * 0.35 });
                try svg.escape(out, part.value.plain);
                try out.writeAll("</tspan>");
            }
            x += part.width;
        }
        try out.writeAll("</text>");
        x = cx - self.width / 2;
        for (self.parts) |part| {
            switch (part.value) {
                .plain => {},
                .icon => |name| try drawIcon(out, self.icons, name, x, cy - size * 1.1 / 2, size * 1.1),
                .math => |box| {
                    try out.writeAll(if (box.content == .svg) "<svg" else "<foreignObject");
                    try svg.coords(out, " class=\"pele-math\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" overflow=\"visible\">", .{ x, cy - box.height / 2, box.width, box.height });
                    switch (box.content) {
                        .svg => |raw| {
                            try out.writeAll(raw);
                            try out.writeAll("</svg>");
                        },
                        .html => |raw| {
                            try svg.coords(out, "<div xmlns=\"http://www.w3.org/1999/xhtml\" style=\"display:flex;align-items:center;justify-content:center;width:100%;height:100%;font-size:#px;line-height:normal;white-space:nowrap\">", .{size});
                            try out.writeAll(raw);
                            try out.writeAll("</div></foreignObject>");
                        },
                    }
                },
            }
            x += part.width;
        }
    }
};

pub fn drawIcon(out: *Writer, icons: ?IconResolver, name: Text, x: f64, y: f64, side: f64) !void {
    try out.writeAll("<svg class=\"pele-icon\" data-icon=\"");
    try svg.escape(out, name);
    try svg.coords(out, "\" x=\"#\" y=\"#\" width=\"#\" height=\"#\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">", .{ x, y, side, side });
    if (icons) |host| try out.writeAll(host.resolve(host.context, name) orelse @as(Text, ""));
    try out.writeAll("</svg>");
}

pub fn prepare(host: *Host, raw: Text, size: f64) !?Label {
    if (std.mem.findScalar(u8, raw, '\n') != null or std.mem.startsWith(u8, raw, "`")) return null;
    if (std.mem.find(u8, raw, ":fa-") == null and std.mem.find(u8, raw, "$$") == null) return null;
    var parts: std.ArrayList(Part) = .empty;
    var text: std.ArrayList(u8) = .empty;
    const a = host.allocator;
    var i: usize = 0;
    var height = @round(size * 1.5);
    while (i < raw.len) {
        const rest = raw[i..];
        if (iconEnd(rest)) |end| {
            const name = rest[0..end];
            i += end;
            if (try host.available(name)) {
                try flush(a, &parts, &text);
                try parts.append(a, .{ .width = size * 1.25, .value = .{ .icon = name } });
            } else if (i < raw.len and raw[i] == ' ') i += 1 else if (i == raw.len) {
                text.items.len = std.mem.trimEnd(u8, text.items, " \t").len;
            }
            continue;
        }
        if (host.math != null and rest.len >= 5 and std.mem.startsWith(u8, rest, "$$")) {
            if (std.mem.findPos(u8, rest, 3, "$$")) |end| {
                if (try host.typeset(rest[2..end], size)) |box| {
                    try flush(a, &parts, &text);
                    try parts.append(a, .{ .width = box.width, .value = .{ .math = box } });
                    height = @max(height, @ceil(box.height + size / 4));
                } else try text.appendSlice(a, rest[0 .. end + 2]);
                i += end + 2;
                continue;
            }
        }
        try text.append(a, raw[i]);
        i += 1;
    }
    if (parts.items.len == 0) return null;
    try flush(a, &parts, &text);
    var width: f64 = 0;
    for (parts.items) |*part| {
        if (part.value == .plain) part.width = metrics.width(part.value.plain, size, 0);
        width += part.width;
    }
    return .{ .parts = parts.items, .icons = host.icons, .width = width, .height = height };
}

fn flush(a: std.mem.Allocator, parts: *std.ArrayList(Part), text: *std.ArrayList(u8)) !void {
    if (text.items.len > 0) try parts.append(a, .{ .width = 0, .value = .{ .plain = try text.toOwnedSlice(a) } });
}
