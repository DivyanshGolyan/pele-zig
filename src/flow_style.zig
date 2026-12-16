const std = @import("std");
const flow = @import("flowchart.zig");
const links = @import("flow_links.zig");
const svg = @import("svg.zig");
const mem = std.mem;
const A = mem.Allocator;
const Text = []const u8;
const Writer = std.Io.Writer;
const space = " \r\t";
const List = std.ArrayList(Text);

fn eq(x: Text, y: Text) bool {
    return mem.eql(u8, x, y);
}
fn word(rest: *Text, separators: Text) Text {
    const i = mem.findAny(u8, rest.*, separators) orelse rest.len;
    const value = rest.*[0..i];
    rest.* = mem.trimStart(u8, rest.*[i..], space);
    return value;
}

pub const Style = struct {
    classes: List = .empty,
    inline_css: List = .empty,
    internal: bool = false,
    shape: Text = "",
    line: Text = "",
    text: Text = "",
    stroke: Text = "var(--_l)",
    ink: Text = "",
    size: f64 = 16,
    font: u8 = 0,

    pub fn addClass(self: *Style, a: A, name: Text) !void {
        if (name.len == 0 or name.len > 256) return error.UnsupportedSyntax;
        if (self.classes.items.len >= 64) return error.LimitExceeded;
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return error.UnsupportedSyntax;
        if (eq(name, "internal-link")) self.internal = true;
        try self.classes.append(a, name);
    }
};

pub fn edit(a: A, slot: *?*Style) !*Style {
    if (slot.*) |style| return style;
    const style = try a.create(Style);
    style.* = .{};
    slot.* = style;
    return style;
}

pub const Sheet = struct {
    definitions: std.StringHashMapUnmanaged(List) = .empty,
    defaults: Text = "",
    active: bool = false,
    budget: usize = 2 * 1024 * 1024,

    fn charge(self: *Sheet, n: usize) !void {
        if (self.budget < n) return error.LimitExceeded;
        self.budget -= n;
    }

    pub fn directive(self: *Sheet, p: anytype) !bool {
        var rest = p.rest;
        const key = word(&rest, space ++ "\n;@");
        if (mem.startsWith(u8, rest, "@{")) {
            for (p.edges.items) |*edge| if (edge.id != null and eq(edge.id.?, key)) {
                const end = mem.findScalar(u8, rest, '}') orelse return error.InvalidDiagram;
                var pairs = mem.tokenizeAny(u8, rest[2..end], ",\n");
                while (pairs.next()) |pair| {
                    const i = mem.findScalar(u8, pair, ':') orelse return error.UnsupportedSyntax;
                    const prop = mem.trim(u8, pair[0..i], space);
                    const value = mem.trim(u8, pair[i + 1 ..], space ++ "\"'");
                    if (eq(prop, "curve")) {
                        if (mem.startsWith(u8, value, "step")) return error.UnsupportedSyntax;
                        edge.linear = eq(value, "linear");
                    } else if (!eq(prop, "animate") and !eq(prop, "animation")) return error.UnsupportedSyntax;
                }
                p.rest = mem.trimStart(u8, rest[end + 1 ..], space);
                self.active = true;
                return true;
            };
        }
        const Kind = enum { style, classDef, class, click, linkStyle };
        const kind = std.meta.stringToEnum(Kind, key) orelse return false;
        self.active = true;
        const ids = word(&rest, space ++ "\n;");
        var quoted = false;
        const end = for (rest, 0..) |c, i| {
            if (c == '"') quoted = !quoted;
            if (c == '\n' or (c == ';' and !quoted)) break i;
        } else rest.len;
        const args = mem.trimEnd(u8, rest[0..end], space);
        p.rest = rest[end..];
        if (quoted or args.len == 0 or ids.len == 0) return error.InvalidDiagram;
        const a = p.allocator;
        var targets = mem.tokenizeScalar(u8, ids, ',');
        while (targets.next()) |id| {
            try self.charge(64 + args.len);
            switch (kind) {
                .classDef => {
                    const entry = try self.definitions.getOrPut(a, id);
                    if (!entry.found_existing) entry.value_ptr.* = .empty;
                    try entry.value_ptr.append(a, args);
                },
                .linkStyle => {
                    if (eq(id, "default")) {
                        self.defaults = args;
                        continue;
                    }
                    const i = std.fmt.parseInt(usize, id, 10) catch return error.UnsupportedSyntax;
                    if (i >= p.edges.items.len) return error.InvalidDiagram;
                    const styles = &(try edit(a, &p.edges.items[i].custom)).inline_css;
                    styles.clearRetainingCapacity();
                    try styles.append(a, args);
                },
                .style, .click, .class => {
                    if (p.ids.get(id)) |i| {
                        const node = &p.nodes.items[i];
                        if (kind == .click) {
                            node.click = try links.parse(a, args);
                            try (try edit(a, &node.custom)).addClass(a, "clickable");
                        } else if (kind == .style) try (try edit(a, &node.custom)).inline_css.append(a, args) else try (try edit(a, &node.custom)).addClass(a, args);
                    }
                    if (kind == .class) for (p.edges.items) |*edge| {
                        if (edge.id != null and eq(edge.id.?, id)) try (try edit(a, &edge.custom)).addClass(a, args);
                    };
                },
            }
        }
        return true;
    }

    pub fn resolve(self: *Sheet, a: A, slot: *?*Style, node: bool) !void {
        if (slot.* == null and (if (node) !self.definitions.contains("default") and !self.definitions.contains("node") else self.defaults.len == 0)) return;
        const style = try edit(a, slot);
        if (style.classes.items.len != 0) self.active = true;
        if (!self.active) return;
        var declarations: Declarations = .{};
        if (node) {
            try self.apply(a, &declarations, "default");
            try self.apply(a, &declarations, "node");
        }
        for (style.classes.items) |class| try self.apply(a, &declarations, class);
        if (!node) {
            try self.charge(self.defaults.len);
            try declarations.read(a, self.defaults);
        }
        for (style.inline_css.items) |css| try declarations.read(a, css);
        try declarations.finish(a, style);
    }
    fn apply(self: *Sheet, a: A, d: *Declarations, name: Text) !void {
        const def = self.definitions.get(name) orelse return;
        for (def.items) |css| {
            try self.charge(css.len + 16);
            try d.read(a, css);
        }
    }
};

const fills = [_]Text{ "fill", "fill-opacity" };
const lines = [_]Text{ "stroke", "stroke-width", "stroke-dasharray", "stroke-dashoffset", "stroke-linecap", "stroke-linejoin", "stroke-opacity", "rx", "ry", "opacity" };
const props = fills ++ lines ++ [_]Text{ "color", "font-size", "font-family", "font-weight", "font-style", "text-decoration", "letter-spacing", "word-spacing" };
const Declarations = struct {
    values: [props.len]Text = @splat(""),
    order: [props.len]usize = undefined,
    len: usize = 0,

    fn read(d: *Declarations, a: A, css: Text) !void {
        var start: usize = 0;
        for (0..css.len + 1) |i| {
            if (i < css.len and (css[i] != ',' or (i > 0 and css[i - 1] == '\\'))) continue;
            const decl = css[start..i];
            start = i + 1;
            const j = mem.findScalar(u8, decl, ':') orelse continue;
            const prop = mem.trim(u8, decl[0..j], space);
            const k = for (props, 0..) |known, n| {
                if (std.ascii.eqlIgnoreCase(prop, known)) break n;
            } else continue;
            var value = mem.trim(u8, decl[j + 1 ..], space);
            if (std.ascii.endsWithIgnoreCase(value, "!important")) value = mem.trimEnd(u8, value[0 .. value.len - 10], space);
            if (mem.find(u8, value, "\\,") != null) value = try mem.replaceOwned(u8, a, value, "\\,", ",");
            if (value.len == 0 or mem.findAny(u8, value, "<>{};\\@") != null) continue;
            for (value) |c| if (c < 32 or c == 127) return error.UnsupportedSyntax;
            const lower = try std.ascii.allocLowerString(a, value);
            if (mem.find(u8, lower, "url") != null or mem.find(u8, lower, "expression") != null or mem.find(u8, lower, "javascript:") != null or mem.find(u8, lower, "image-set") != null or mem.find(u8, lower, "/*") != null) continue;
            if (d.values[k].len == 0) {
                d.order[d.len] = k;
                d.len += 1;
            }
            d.values[k] = value;
        }
    }
    fn get(d: *const Declarations, comptime name: Text) Text {
        inline for (props, 0..) |prop, i| if (comptime eq(prop, name)) return d.values[i];
        unreachable;
    }
    fn finish(d: *const Declarations, a: A, s: *Style) !void {
        if (d.len == 0) return;
        var shape: std.ArrayList(u8) = .empty;
        var line: std.ArrayList(u8) = .empty;
        var text: std.ArrayList(u8) = .empty;
        for (d.order[0..d.len]) |i| {
            const prop = props[i];
            const v = d.values[i];
            if (i < fills.len + lines.len) {
                try shape.print(a, "{s}:{s};", .{ prop, v });
                if (i >= fills.len) try line.print(a, "{s}:{s};", .{ prop, v });
            }
            if (i >= fills.len + lines.len or eq(prop, "opacity")) try text.print(a, "{s}:{s};", .{ if (eq(prop, "color")) "fill" else prop, v });
        }
        s.shape = shape.items;
        s.line = line.items;
        s.text = text.items;
        if (d.get("stroke").len != 0) s.stroke = d.get("stroke");
        const size = d.get("font-size");
        const px = std.fmt.parseFloat(f64, mem.cutSuffix(u8, size, "px") orelse size) catch 0;
        if (px > 0 and px <= 200) s.size = px;
        const weight = d.get("font-weight");
        if (eq(weight, "bold") or eq(weight, "bolder") or (std.fmt.parseFloat(f64, weight) catch 0) >= 600) s.font |= 1;
        if (eq(d.get("font-style"), "italic")) s.font |= 2;
        if (d.get("color").len == 0) s.ink = ink(d.get("fill"), amount(d.get("opacity")) * amount(d.get("fill-opacity")));
    }
};
const dark_colors = " black blue blueviolet brown crimson darkblue darkcyan darkgreen darkmagenta darkolivegreen darkorchid darkred darkslateblue darkslategray darkviolet dimgray firebrick forestgreen green indigo maroon mediumblue mediumslateblue mediumvioletred midnightblue navy olive purple rebeccapurple royalblue saddlebrown seagreen sienna slateblue steelblue teal ";
const light_colors = " aliceblue antiquewhite aqua aquamarine azure beige bisque blanchedalmond burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk cyan darkgoldenrod darkgray darkkhaki darkorange darksalmon darkseagreen darkturquoise deeppink deepskyblue dodgerblue floralwhite fuchsia gainsboro ghostwhite gold goldenrod gray greenyellow honeydew hotpink indianred ivory khaki lavender lavenderblush lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightpink lightsalmon lightseagreen lightskyblue lightslategray lightsteelblue lightyellow lime limegreen linen magenta mediumaquamarine mediumorchid mediumpurple mediumseagreen mediumspringgreen mediumturquoise mintcream mistyrose moccasin navajowhite oldlace olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum powderblue red rosybrown salmon sandybrown seashell silver skyblue slategray snow springgreen tan thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen ";
fn amount(v: Text) f64 {
    if (v.len == 0) return 1;
    const raw = mem.cutSuffix(u8, v, "%");
    const x = std.fmt.parseFloat(f64, raw orelse v) catch return 0;
    return std.math.clamp(if (raw != null) x / 100 else x, 0, 1);
}
fn linear(c: f64) f64 {
    return if (c <= 0.04045) c / 12.92 else std.math.pow(f64, (c + 0.055) / 1.055, 2.4);
}
fn ink(fill: Text, opacity: f64) Text {
    const light = "var(--pele-fg-on-light,#1f1f1f)";
    const dark = "var(--pele-fg-on-dark,#fff)";
    if (fill.len == 0 or opacity < 0.5) return "";
    if (fill[0] != '#') {
        var buf: [32]u8 = undefined;
        if (fill.len > buf.len - 2) return "";
        buf[0] = ' ';
        buf[fill.len + 1] = ' ';
        _ = std.ascii.lowerString(buf[1..], fill);
        const name = buf[0 .. fill.len + 2];
        if (mem.find(u8, name, "grey")) |i| name[i + 2] = 'a';
        if (mem.find(u8, dark_colors, name) != null) return dark;
        if (mem.find(u8, light_colors, name) != null) return light;
        return "";
    }
    const step: usize = switch (fill.len) {
        4, 5 => 1,
        7, 9 => 2,
        else => return "",
    };
    var rgba: [4]f64 = @splat(1);
    for (0..(fill.len - 1) / step) |i| {
        const n = std.fmt.parseInt(u8, fill[1 + i * step ..][0..step], 16) catch return "";
        rgba[i] = @as(f64, @floatFromInt(n)) / if (step == 1) @as(f64, 15) else @as(f64, 255);
    }
    if (rgba[3] * opacity < 0.5) return "";
    const luminance = 0.2126 * linear(rgba[0]) + 0.7152 * linear(rgba[1]) + 0.0722 * linear(rgba[2]);
    return if (luminance > @sqrt(1.05 * (linear(31.0 / 255.0) + 0.05)) - 0.05) light else dark;
}

pub fn attribute(out: *Writer, css: Text) !void {
    if (css.len == 0) return;
    try out.writeAll(" style=\"");
    try svg.escape(out, css);
    try out.writeByte('"');
}

pub fn draw(out: *Writer, node: flow.Node, box: flow.Box) !void {
    const drawing = @import("flow_shape_svg.zig");
    const style = node.style();
    if (style.shape.len == 0) return drawing.draw(out, node.shape, box);
    // Shape output consists of bounded geometry only. Apply styles to each surface and outline.
    var buf: [4096]u8 = undefined;
    var writer = Writer.fixed(&buf);
    drawing.draw(&writer, node.shape, box) catch return error.UnsupportedSyntax;
    var parts = mem.splitSequence(u8, writer.buffered(), "/>");
    while (parts.next()) |part| {
        if (part.len == 0) continue;
        const css = if (mem.find(u8, part, "fill=\"var(--_s)\"") != null) style.shape else style.line;
        if (mem.cutSuffix(u8, part, " style=\"rx:var(--_r)\"")) |base| {
            try out.writeAll(base);
            try out.writeAll(" style=\"rx:var(--_r);");
            try svg.escape(out, css);
            try out.writeByte('"');
        } else {
            try out.writeAll(part);
            try attribute(out, css);
        }
        try out.writeAll("/>");
    }
}

pub fn label(out: *Writer, node: flow.Node, dy: f64) !void {
    const style = node.style();
    if (style.internal) try links.beginInternal(out, node.label);
    try out.writeAll("<text class=\"pele-label\"");
    if (style.ink.len != 0) switch (node.shape) {
        .text, .brace, .brace_r, .braces => {},
        else => try out.print(" fill=\"{s}\"", .{style.ink}),
    };
    try attribute(out, style.text);
    const y = style.size * 0.35 + dy;
    if (style.font == 0) {
        try svg.coords(out, " x=\"0\" y=\"#\" text-anchor=\"middle\">", .{y});
    } else {
        if (style.font & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
        if (style.font & 2 != 0) try out.writeAll(" font-style=\"italic\"");
        try svg.coords(out, " text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"0\" y=\"#\">", .{y});
    }
    try svg.escape(out, node.label);
    if (style.font != 0) try out.writeAll("</tspan>");
    try out.writeAll("</text>");
    if (style.internal) try out.writeAll("</a>");
}

test "classes resolve in declaration order before inline overrides and style both edge and label" {
    const root = @import("root.zig");
    var buf: [4096]u8 = undefined;
    var out = Writer.fixed(&buf);
    var meta = try root.render(std.testing.allocator,
        \\graph TD
        \\Load:::work -->|ready| End
        \\classDef work fill:#ffe,stroke:red
        \\style Load fill:#111,stroke-width:3px
        \\linkStyle 0 stroke:green,color:navy
    , &out);
    defer meta.deinit();
    for ([_]Text{
        "pele-shape-rect work\"",               "rx:var(--_r);fill:#111;stroke:red;stroke-width:3px;",
        "fill=\"var(--pele-fg-on-dark,#fff)\"", "<text style=\"fill:navy;\"",
        "fill=\"green\" stroke=\"none\"",
    }) |part| try std.testing.expect(mem.find(u8, out.buffered(), part) != null);
}

test "click links retain normalized targets in node order and callbacks only add tooltips" {
    const root = @import("root.zig");
    var buf: [8192]u8 = undefined;
    var out = Writer.fixed(&buf);
    var meta = try root.render(std.testing.allocator,
        \\flowchart LR
        \\A[Note]:::internal-link --> B --> C --> D
        \\click C call select() "A & B"
        \\click D "javascript:invalid"
        \\click B href "https://EXAMPLE.org" "Visit" _blank
    , &out);
    defer meta.deinit();
    try std.testing.expectEqual(2, meta.links.len);
    try std.testing.expect(meta.links[0].internal);
    try std.testing.expectEqualStrings("Note", meta.links[0].href);
    try std.testing.expectEqualStrings("B", meta.links[1].id);
    try std.testing.expectEqualStrings("https://example.org/", meta.links[1].href);
    try std.testing.expect(!meta.links[1].internal);
    try std.testing.expect(mem.find(u8, out.buffered(), "target=\"_blank\" rel=\"noopener\"><title>Visit</title>") != null);
    try std.testing.expect(mem.find(u8, out.buffered(), "<title>A &amp; B</title>") != null);
    try std.testing.expect(mem.find(u8, out.buffered(), "javascript:") == null);
    try std.testing.expect(mem.find(u8, out.buffered(), "select()") == null);
}

test "styled PNG preserves yellow and unsupported step routing fails explicitly" {
    const root = @import("root.zig");
    const a = std.testing.allocator;
    const png = try root.renderPng(a, a, "graph TD\nA:::mark\nclassDef mark fill:yellow", .{});
    defer a.free(png);
    const palette = mem.find(u8, png, "PLTE") orelse return error.MissingPalette;
    const len = mem.readInt(u32, png[palette - 4 ..][0..4], .big);
    try std.testing.expect(mem.find(u8, png[palette + 4 ..][0..len], "\xff\xff\x00") != null);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try std.testing.expectError(error.UnsupportedSyntax, root.parseFlowchart(arena.allocator(), "graph TD\nA name@--> B\nname@{ curve: stepBefore }"));
}
