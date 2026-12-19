const diag = @import("diagnostic.zig");
const std = @import("std");
const markup = @import("flow_markup.zig");
const flow = @import("flowchart.zig");
const mem = std.mem;
const Text = []const u8;
const max_nodes = 512;
const max_edges = 512;
const horizontal = " \t\r";
const whitespace = horizontal ++ "\n";

fn matches(text: Text, choices: []const Text) bool {
    for (choices) |choice| if (mem.eql(u8, text, choice)) return true;
    return false;
}

const ShapeSyntax = struct { open: Text, close: Text, shape: flow.Shape };
const shapes = [_]ShapeSyntax{
    .{ .open = "(((", .close = ")))", .shape = .double_circle },
    .{ .open = "((", .close = "))", .shape = .circle },
    .{ .open = "([", .close = "])", .shape = .stadium },
    .{ .open = "[[", .close = "]]", .shape = .subroutine },
    .{ .open = "[(", .close = ")]", .shape = .cylinder },
    .{ .open = "{{", .close = "}}", .shape = .hexagon },
    .{ .open = ">", .close = "]", .shape = .odd },
    .{ .open = "[", .close = "]", .shape = .rect },
    .{ .open = "(", .close = ")", .shape = .rounded },
    .{ .open = "{", .close = "}", .shape = .diamond },
};

/// The arena owns the graph arrays. IDs and unescaped labels borrow the source.
pub fn parse(allocator: mem.Allocator, source: Text) !flow.Graph {
    return parseWithLimit(allocator, source, max_edges, false, null);
}

pub fn parseWithLimit(allocator: mem.Allocator, source: Text, edge_limit: usize, measure_labels: bool, host: ?*markup.Host) !flow.Graph {
    var p: Parser = .{ .allocator = allocator, .rest = source, .host_limit = edge_limit, .icons = if (host) |h| h.icons else null };
    p.skipLines();
    var title: Text = "";
    var use_max_width = true;
    if (p.eat("---")) {
        if (!p.eat("\n") and !p.eat("\r\n")) return error.InvalidDiagram;
        var config = false;
        var section_indent: ?usize = null;
        var flow_section = false;
        while (true) {
            const raw = p.until("\n");
            const line = mem.trim(u8, raw, horizontal);
            if (!p.eat("\n")) return error.InvalidDiagram;
            if (mem.eql(u8, line, "---")) break;
            if (line.len == 0 or line[0] == '#') continue;
            const indent = raw.len - mem.trimStart(u8, raw, horizontal).len;
            if (indent == 0) {
                config = mem.eql(u8, line, "config:");
                section_indent = null;
            } else if (config) {
                if (section_indent == null or indent <= section_indent.?) {
                    section_indent = indent;
                    flow_section = mem.eql(u8, line, "flowchart:");
                    if (mem.endsWith(u8, line, ":")) continue;
                } else if (mem.cutPrefix(u8, line, "useMaxWidth:")) |value| {
                    if (flow_section) use_max_width = !mem.eql(u8, mem.trim(u8, value, horizontal), "false");
                    continue;
                }
            }
            if (mem.cutPrefix(u8, line, "title:")) |val| {
                title = mem.trim(u8, val, " \t\"'");
            } else if (!matches(line, &.{ "config:", "htmlLabels: false", "theme: default", "look: classic", "layout: dagre" })) return error.UnsupportedSyntax;
        }
        p.skipLines();
    }
    const direction = try p.header();
    while (true) {
        p.skipLines();
        if (p.rest.len == 0) break;
        if (try p.clusterStatement()) continue;
        if (!p.eat(";")) try p.statement();
    }
    if (p.parent != null) {
        diag.syntax(null, "Expecting 'end', got '$end'");
        return error.InvalidDiagram;
    }
    for (p.nodes.items) |*node| try p.sheet.resolve(allocator, &node.custom, true);
    for (p.edges.items) |*edge| try p.sheet.resolve(allocator, &edge.custom, false);
    const decode = @import("hierarchy_text.zig").decode;
    const text = @import("flow_text.zig");
    for (p.nodes.items) |*node| {
        node.label = try decode(allocator, node.label);
        const style = node.style();
        if (host) |h| {
            if (style.ink.len == 0 and !style.internal and style.text.len == 0 and style.font == 0 and style.size == 16 and node.click.href.len == 0 and !node.cluster) node.measured = try text.prepareMarkup(h, node.label, 16);
        }
        if (node.measured == null) {
            node.label = try text.withoutIcons(allocator, node.label);
            if (measure_labels) node.measured = try text.prepare(allocator, node.label, style.size, style.font);
        }
    }
    for (p.edges.items) |*edge| {
        edge.label = try decode(allocator, edge.label);
        if (host) |h| {
            if (edge.style().text.len == 0) edge.measured = try text.prepareMarkup(h, edge.label, 14);
        }
        if (edge.measured == null and measure_labels) edge.measured = try text.prepare(allocator, edge.label, edge.style().size, edge.style().font);
    }
    return .{ .use_max_width = use_max_width, .styled = p.sheet.active, .title = try decode(allocator, title), .nodes = p.nodes.items, .edges = p.edges.items, .direction = direction };
}

const Parser = struct {
    allocator: mem.Allocator,
    rest: Text,
    icons: ?markup.IconResolver = null,
    host_limit: usize = max_edges,
    sheet: @import("flow_style.zig").Sheet = .{},
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    nodes: std.ArrayList(flow.Node) = .empty,
    edges: std.ArrayList(flow.Edge) = .empty,

    parent: ?usize = null,

    fn clusterStatement(p: *Parser) !bool {
        const word = p.rest[0 .. mem.findAny(u8, p.rest, whitespace ++ ";") orelse p.rest.len];
        if (mem.eql(u8, word, "end")) {
            const id = p.parent orelse return error.UnsupportedSyntax;
            p.parent = p.nodes.items[id].parent;
            p.rest = p.rest[word.len..];
            return true;
        }
        if (p.parent != null and mem.eql(u8, word, "direction")) {
            p.rest = p.rest[word.len..];
            p.skip(horizontal);
            p.nodes.items[p.parent.?].direction = try directionOf(p.until(whitespace ++ ";"));
            return true;
        }
        if (!mem.eql(u8, word, "subgraph")) return false;
        p.rest = p.rest[word.len..];
        const header_text = mem.trim(u8, p.until(";\n"), horizontal);
        var id = header_text;
        var title = header_text;
        if (mem.findScalar(u8, header_text, '[')) |open| {
            if (header_text[header_text.len - 1] != ']') return error.InvalidDiagram;
            id = mem.trimEnd(u8, header_text[0..open], horizontal);
            title = mem.trim(u8, header_text[open + 1 .. header_text.len - 1], horizontal);
        }
        id = mem.trim(u8, id, "\"`");
        title = mem.trim(u8, title, "\"");
        if (id.len == 0) return error.InvalidDiagram;
        const index = try p.intern(id);
        const node = &p.nodes.items[index];
        if (node.cluster) return error.InvalidDiagram;
        node.cluster = true;
        node.label = title;
        node.parent = p.parent;
        p.parent = index;
        return true;
    }

    fn starts(p: *Parser, prefix: Text) bool {
        return mem.startsWith(u8, p.rest, prefix);
    }

    fn eat(p: *Parser, prefix: Text) bool {
        p.rest = mem.cutPrefix(u8, p.rest, prefix) orelse return false;
        return true;
    }

    fn skip(p: *Parser, chars: Text) void {
        p.rest = mem.trimStart(u8, p.rest, chars);
    }

    fn skipLines(p: *Parser) void {
        p.skip(whitespace);
        while (p.starts("%%")) {
            if (p.starts("%%{")) break;
            p.rest = p.rest[mem.findScalar(u8, p.rest, '\n') orelse p.rest.len ..];
            p.skip(whitespace);
        }
    }

    fn until(p: *Parser, delimiters: Text) Text {
        const n = mem.findAny(u8, p.rest, delimiters) orelse p.rest.len;
        const text = p.rest[0..n];
        p.rest = p.rest[n..];
        return text;
    }

    fn header(p: *Parser) !flow.Direction {
        const kind = p.until(whitespace ++ ";");
        if (kind.len == 0) return error.InvalidDiagram;
        if (!matches(kind, &.{ "flowchart", "graph" })) return error.UnsupportedSyntax;
        const direction_token = p.rest;
        p.skip(horizontal);
        if (p.rest.len == 0 or p.eat("\n")) return .top_down;
        const dir = p.until(whitespace ++ ";");
        p.skip(horizontal);
        if (p.rest.len != 0 and !p.eat("\n") and !p.eat(";")) return error.InvalidDiagram;
        return directionOf(dir) catch |err| {
            if (err == error.InvalidDiagram) diag.syntax(direction_token, null);
            return err;
        };
    }

    fn directionOf(dir: Text) !flow.Direction {
        if (matches(dir, &.{ "TD", "TB", "v" })) return .top_down;
        if (matches(dir, &.{ "BT", "^" })) return .bottom_up;
        if (matches(dir, &.{ "LR", ">" })) return .left_right;
        if (matches(dir, &.{ "RL", "<" })) return .right_left;
        if (mem.eql(u8, dir, "BR")) return error.UnsupportedSyntax;
        return error.InvalidDiagram;
    }

    fn statement(p: *Parser) !void {
        if (try p.sheet.directive(p)) return;
        var buffers: [2][max_nodes]usize = undefined;
        var slot: usize = 0;
        var from = try p.group(&buffers[slot]);
        while (p.rest.len != 0 and !p.eat(";")) {
            if (p.eat("\n")) {
                p.skipLines();
                if (!p.starts("--")) return;
            }
            const link = try p.edge();
            slot ^= 1;
            const to = try p.group(&buffers[slot]);
            if (from.len > (p.host_limit - p.edges.items.len) / to.len) return diag.limit(.edges, p.host_limit);
            if (from.len > (max_edges - p.edges.items.len) / to.len) return error.LimitExceeded;
            try p.edges.ensureUnusedCapacity(p.allocator, from.len * to.len);
            for (from) |a| {
                for (to) |b| p.edges.appendAssumeCapacity(.{ .from = a, .to = b, .minlen = link.minlen, .label = link.label, .id = link.id, .stroke = link.stroke, .start = link.start, .end = link.end });
            }
            from = to;
        }
    }

    fn group(p: *Parser, buffer: []usize) ![]const usize {
        var n: usize = 0;
        while (true) {
            if (n == buffer.len) return error.LimitExceeded;
            buffer[n] = try p.vertex();
            n += 1;
            const before = p.rest.len;
            p.skip(horizontal);
            if (p.rest.len == before or !p.eat("&")) return buffer[0..n];
            if (p.rest.len == 0 or mem.findScalar(u8, horizontal, p.rest[0]) == null) return error.InvalidDiagram;
            p.skip(horizontal);
        }
    }

    fn intern(p: *Parser, id: Text) !usize {
        const index = p.ids.get(id) orelse blk: {
            const i = p.nodes.items.len;
            if (i == max_nodes) return error.LimitExceeded;
            try p.ids.put(p.allocator, id, i);
            try p.nodes.append(p.allocator, .{ .id = id, .label = id });
            break :blk i;
        };
        return index;
    }

    fn vertex(p: *Parser) !usize {
        const input = p.rest;
        while (p.rest.len > 0) {
            if (p.starts("--") or p.starts("-.") or p.starts("->") or p.starts(":::")) break;
            const c = p.rest[0];
            if (c < 128 and !std.ascii.isAlphanumeric(c) and mem.findScalar(u8, "_-.!#$%&'*+?\\/,:", c) == null) break;
            p.rest = p.rest[1..];
        }
        const id = input[0 .. input.len - p.rest.len];
        const reserved = [_]Text{
            "subgraph",  "direction", "style", "classDef",  "class", "click", "linkStyle",
            "accTitle:", "accDescr:", "graph", "flowchart", "end",
        };
        if (matches(id, &reserved) or mem.startsWith(u8, id, "%%")) return error.UnsupportedSyntax;
        if (id.len == 0) {
            if (input.len == 0) diag.syntax(null, "Expecting 'NODE_STRING', got 'EOF'");
            return error.InvalidDiagram;
        }
        const index = try p.intern(id);
        if (p.parent != null and !p.nodes.items[index].cluster) p.nodes.items[index].parent = p.parent;
        const node = &p.nodes.items[index];
        if (p.eat("(-")) {
            node.shape = .ellipse;
            node.label = (try p.shapedLabel(')', "-/)")).text;
        } else if (p.starts("[/") or p.starts("[\\")) {
            const right = p.rest[1] == '/';
            p.rest = p.rest[2..];
            const label_data = try p.shapedLabel(']', "/\\()]?=");
            node.label = label_data.text;
            const slash = label_data.prefix == '/';
            node.shape = if (right) (if (slash) .lean_r else .trap_b) else (if (slash) .trap_t else .lean_l);
        } else if (p.eat("[|")) {
            const key = p.until(":|]");
            if (key.len == 0 or !p.eat(":")) return error.InvalidDiagram;
            const value = p.until("|]");
            if (value.len == 0 or !p.eat("|")) return error.InvalidDiagram;
            node.shape = .rect;
            node.label = try p.label("]");
        } else for (shapes) |syntax| {
            if (p.eat(syntax.open)) {
                node.shape = syntax.shape;
                node.label = try p.label(syntax.close);
                break;
            }
        }
        if (p.eat("@{")) try p.properties(node);
        while (p.eat(":::")) {
            const start = p.rest;
            while (p.rest.len != 0 and !p.starts("--") and !p.starts("-.") and (std.ascii.isAlphanumeric(p.rest[0]) or p.rest[0] == '_' or p.rest[0] == '-')) p.rest = p.rest[1..];
            try (try @import("flow_style.zig").edit(p.allocator, &node.custom)).addClass(p.allocator, start[0 .. start.len - p.rest.len]);
        }
        return index;
    }

    fn shapedLabel(p: *Parser, end: u8, prefixes: Text) !struct { text: Text, prefix: u8 } {
        const quoted_label = p.starts("\"");
        const text = if (quoted_label) try p.quoted() else blk: {
            var index = mem.findScalar(u8, p.rest, end) orelse return error.InvalidDiagram;
            if (index + 1 < p.rest.len and p.rest[index + 1] == end) index += 1;
            if (index < 2) return error.InvalidDiagram;
            const label_text = p.rest[0 .. index - 1];
            p.rest = p.rest[index - 1 ..];
            break :blk label_text;
        };
        if (p.rest.len < 2 or p.rest[1] != end or mem.findScalar(u8, prefixes, p.rest[0]) == null) return error.InvalidDiagram;
        const prefix = p.rest[0];
        p.rest = p.rest[2..];
        return .{ .text = try p.plain(text), .prefix = prefix };
    }

    fn properties(p: *Parser, node: *flow.Node) !void {
        var asset: @import("flow_asset.zig") = .{};
        var labelled = false;
        try p.readProperties(node, &asset, &labelled);
        if (asset.kind != .unset) {
            const data = try p.allocator.create(@TypeOf(asset));
            data.* = asset;
            data.icons = p.icons;
            node.asset = data;
            if (!labelled) node.label = "";
        }
    }

    fn readProperties(p: *Parser, node: *flow.Node, asset: *@import("flow_asset.zig"), labelled: *bool) !void {
        while (true) {
            p.skip(whitespace);
            if (p.eat("}")) return;
            const key = mem.trimEnd(u8, p.until(":,}"), whitespace);
            if (!p.eat(":") or p.rest.len == 0) return error.InvalidDiagram;
            // Without a space after the colon, YAML reads the entire field as a key.
            const has_value = mem.findScalar(u8, horizontal, p.rest[0]) != null;
            p.skip(horizontal);
            const value = if (p.starts("\"") or p.starts("'")) try p.propertyString() else mem.trimEnd(u8, p.until(",}\n"), horizontal);
            if (has_value and value.len != 0) {
                if (mem.eql(u8, key, "shape")) {
                    node.shape = @import("flow_shapes.zig").lookup(value) orelse return error.UnsupportedSyntax;
                } else if (node.cluster and mem.eql(u8, key, "view") and mem.eql(u8, value, "collapsed")) {
                    node.collapsed = true;
                } else if (mem.eql(u8, key, "label")) {
                    if (mem.findAny(u8, value, "\n") != null or mem.find(u8, value, "<br") != null) return error.UnsupportedSyntax;
                    labelled.* = true;
                    node.label = mem.trim(u8, value, whitespace);
                } else try asset.set(key, value);
            }
            p.skip(horizontal);
            if (p.eat("}")) return;
            if (!p.eat(",") and !p.eat("\n")) return error.InvalidDiagram;
        }
    }

    fn propertyString(p: *Parser) !Text {
        const quote = p.rest[0];
        p.rest = p.rest[1..];
        var decoded: std.ArrayList(u8) = .empty;
        var start: usize = 0;
        var i: usize = 0;
        while (i < p.rest.len) : (i += 1) {
            const c = p.rest[i];
            if (c == quote and !(quote == '\'' and i + 1 < p.rest.len and p.rest[i + 1] == quote)) {
                const tail = p.rest[start..i];
                p.rest = p.rest[i + 1 ..];
                if (start == 0) return tail;
                try decoded.appendSlice(p.allocator, tail);
                return decoded.items;
            }
            if (c == quote or (quote == '"' and c == '\\')) {
                if (i + 1 == p.rest.len) return error.InvalidDiagram;
                try decoded.appendSlice(p.allocator, p.rest[start..i]);
                i += 1;
                try decoded.append(p.allocator, switch (p.rest[i]) {
                    '"', '\\', '/', '\'' => p.rest[i],
                    't' => '\t',
                    else => return error.UnsupportedSyntax,
                });
                start = i + 1;
            }
        }
        return error.InvalidDiagram;
    }

    fn quoted(p: *Parser) !Text {
        if (!p.eat("\"")) return error.InvalidDiagram;
        const text = p.until("\"");
        if (!p.eat("\"") or text.len == 0) return error.InvalidDiagram;
        return text;
    }

    fn label(p: *Parser, close: Text) !Text {
        const text = if (p.starts("\"")) try p.quoted() else p.until("[](){}|\"");
        if (text.len == 0 or !p.eat(close)) {
            if (p.rest.len == 0 and mem.eql(u8, close, "]")) diag.syntax(null, "Expecting 'SQE', 'UNICODE_TEXT', 'TEXT', 'TAGSTART', got '$end'");
            return error.InvalidDiagram;
        }
        return p.plain(text);
    }

    fn plain(p: *Parser, text: Text) !Text {
        if (@import("flow_text.zig").markdown(text)) return text;
        var rest = mem.trim(u8, text, whitespace);
        if (mem.findScalar(u8, rest, '<') == null) return rest;
        var lines: std.ArrayList(u8) = .empty;
        while (mem.findScalar(u8, rest, '<')) |i| {
            try lines.appendSlice(p.allocator, rest[0..i]);
            rest = rest[i..];
            for ([_]Text{ "<br>", "<br/>", "<br />" }) |tag| {
                if (std.ascii.startsWithIgnoreCase(rest, tag)) {
                    try lines.append(p.allocator, '\n');
                    rest = rest[tag.len..];
                    break;
                }
            } else return error.UnsupportedSyntax;
        }
        try lines.appendSlice(p.allocator, rest);
        return lines.items;
    }

    fn edge(p: *Parser) !flow.Edge {
        var link: flow.Edge = .{ .from = 0, .to = 0 };
        if (mem.findAny(u8, p.rest, "@ \n\t-<=~")) |i| {
            if (i != 0 and p.rest[i] == '@') {
                link.id = p.rest[0..i];
                p.rest = p.rest[i + 1 ..];
            }
        }
        if (p.eat("~~~")) {
            link.stroke = .invisible;
            link.end = .none;
            p.skip(whitespace);
            return link;
        }
        link.start = if (p.eat("<")) .point else if (p.eat("o")) .circle else if (p.eat("x")) .cross else .none;
        const closer: Text = if (p.eat("--")) "--" else if (p.eat("==")) blk: {
            link.stroke = .thick;
            break :blk "==";
        } else if (p.eat("-.")) blk: {
            link.stroke = .dotted;
            break :blk ".-";
        } else return error.UnsupportedSyntax;
        var inline_text = false;
        if (link.stroke == .dotted and p.eat("-")) {
            if (!p.starts(">")) return error.UnsupportedSyntax;
        } else if (!p.starts(">") and !p.starts("-") and !p.starts("=") and !p.starts("x") and !p.starts("o")) {
            inline_text = true;
            p.skip(whitespace);
            if (p.starts("\"")) {
                link.label = try p.plain(try p.quoted());
                p.skip(whitespace);
            } else {
                const end = mem.find(u8, p.rest, closer) orelse return error.InvalidDiagram;
                if (end == 0) return error.InvalidDiagram;
                if (mem.findScalar(u8, "xo<", p.rest[end - 1]) != null) return error.UnsupportedSyntax;
                if (mem.findScalar(u8, p.rest[0..end], '"') != null) return error.UnsupportedSyntax;
                link.label = try p.plain(p.rest[0..end]);
                p.rest = p.rest[end..];
            }
            if (!p.eat(closer)) return error.InvalidDiagram;
        }
        while (p.starts("--") or p.starts("->")) {
            p.rest = p.rest[1..];
            link.minlen += 1;
            if (link.minlen > max_nodes) return error.LimitExceeded;
        }
        link.end = if (p.eat(">")) .point else if (p.eat("x")) .cross else if (p.eat("o")) .circle else blk: {
            if (!p.eat(if (link.stroke == .thick) "=" else "-")) return error.InvalidDiagram;
            if (p.starts("-") or p.starts(">") or p.starts("x") or p.starts("o")) return error.UnsupportedSyntax;
            break :blk .none;
        };
        if (link.start != .none and link.start != link.end) return error.UnsupportedSyntax;
        p.skip(whitespace);
        if (!inline_text and p.eat("|")) {
            link.label = try p.label("|");
            p.skip(horizontal);
        }
        return link;
    }
};

test "ordered groups, chains and repeated declarations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parse(arena.allocator(), "%% comment\r\ngraph LR; A & B -->|ok| C & D -- next --- A; B{Ready?}\nB-->A");
    try std.testing.expectEqual(flow.Direction.left_right, g.direction);
    try std.testing.expectEqual(4, g.nodes.len);
    try std.testing.expectEqual(flow.Shape.diamond, g.nodes[1].shape);
    try std.testing.expectEqualStrings("Ready?", g.nodes[1].label);
    try std.testing.expectEqual(7, g.edges.len);
    for (g.edges, [_]usize{ 0, 0, 1, 1, 2, 3, 1 }, [_]usize{ 2, 3, 2, 3, 0, 0, 0 }, 0..) |e, a, b, i| {
        try std.testing.expectEqual(a, e.from);
        try std.testing.expectEqual(b, e.to);
        try std.testing.expectEqual(i < 4 or i == 6, e.end == .point);
        try std.testing.expectEqualStrings(if (i < 4) "ok" else if (i < 6) "next" else "", e.label);
    }
}

test "directions, defaults and symbolic aliases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_]Text{ "flowchart\nA", "graph TD;A", "graph TB\nA", "graph v\nA", "graph BT\nA", "graph ^\nA", "graph LR\nA", "graph >\nA", "graph RL\nA", "graph <\nA" }, [_]flow.Direction{ .top_down, .top_down, .top_down, .top_down, .bottom_up, .bottom_up, .left_right, .left_right, .right_left, .right_left }) |src, expected| {
        const g = try parse(arena.allocator(), src);
        try std.testing.expectEqual(expected, g.direction);
        try std.testing.expectEqualStrings("A", g.nodes[0].label);
    }
}

test "delimiters in quoted labels, Unicode and shape aliases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const g = try parse(arena.allocator(),
        \\flowchart RL
        \\  start-id["This ❤ (a); ]"] -- "go" --> B([ok]) ---|"a|b"| C((c))
        \\  %% heading
        \\  D(((d))); E[[e]]; F[(f)]; G{{g}}; H(h); I{question}
        \\  J@{shape: db, label: "Local, cache"} --> K@{shape: decision}
    );
    try std.testing.expectEqualStrings("This ❤ (a); ]", g.nodes[0].label);
    try std.testing.expectEqualStrings("Local, cache", g.nodes[9].label);
    try std.testing.expectEqualStrings("go", g.edges[0].label);
    try std.testing.expectEqualStrings("a|b", g.edges[1].label);
    const expected = [_]flow.Shape{ .rect, .stadium, .circle, .double_circle, .subroutine, .cylinder, .hexagon, .rounded, .diamond, .cylinder, .diamond };
    try std.testing.expectEqual(expected.len, g.nodes.len);
    for (g.nodes, expected) |node, shape| try std.testing.expectEqual(shape, node.shape);
}

test "malformed diagrams and unrepresentable syntax have distinct errors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    inline for (.{ "A[unclosed", "A[]", "A -->", "A-->|oops", "A[\"bad]", "A -- --> B", "A((x)", "A & " }) |body| {
        try std.testing.expectError(error.InvalidDiagram, parse(arena.allocator(), "graph TD\n" ++ body));
    }
    inline for (.{ "A--hello-->B", "A@{ shape: unknown }", "A:::" }) |body| {
        try std.testing.expectError(error.UnsupportedSyntax, parse(arena.allocator(), "graph TD\n" ++ body));
    }
}

test "edge budget counts duplicates, grouped products and prior statements" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var src: std.ArrayList(u8) = .empty;
    const alloc = arena.allocator();
    try src.appendSlice(alloc, "graph LR;A");
    for (0..15) |_| try src.appendSlice(alloc, " & A");
    try src.appendSlice(alloc, "-->B");
    for (0..31) |_| try src.appendSlice(alloc, " & B");
    const full = src.items.len;
    const g = try parse(alloc, src.items);
    try std.testing.expectEqual(512, g.edges.len);
    try src.appendSlice(alloc, " & B");
    try std.testing.expectError(error.LimitExceeded, parse(alloc, src.items));
    src.shrinkRetainingCapacity(full);
    try src.appendSlice(alloc, "; A-->B");
    try std.testing.expectError(error.LimitExceeded, parse(alloc, src.items));
}

test "node budget and allocation failure" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var src: std.ArrayList(u8) = .empty;
    try src.appendSlice(arena.allocator(), "graph TD;");
    for (0..513) |i| try src.print(arena.allocator(), "N{d};", .{i});
    try std.testing.expectError(error.LimitExceeded, parse(arena.allocator(), src.items));
    var empty = std.heap.FixedBufferAllocator.init(&.{});
    try std.testing.expectError(error.OutOfMemory, parse(empty.allocator(), "graph TD;A"));
}

test "shape delimiters, YAML aliases and escaped labels" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const graph = try parse(arena.allocator(),
        \\flowchart LR
        \\A(-oval-) --> B>odd] --> C[/lean/] --> D[\lean\]
        \\E[/trap\] --> F[\trap/] --> G[|id:foo|value]
        \\H@{shape: 'directory', label: "Joe's \"files\""}
        \\I@{
        \\  label: 'Tag, bracket [a]'
        \\  shape: tagged-process
        \\}
        \\J@{shape:cloud}
    );
    const expected = [_]flow.Shape{ .ellipse, .odd, .lean_r, .lean_l, .trap_b, .trap_t, .rect, .folder, .tag_rect, .rect };
    try std.testing.expectEqual(expected.len, graph.nodes.len);
    for (graph.nodes, expected) |node, shape| try std.testing.expectEqual(shape, node.shape);
    try std.testing.expectEqualStrings("Joe's \"files\"", graph.nodes[7].label);
    try std.testing.expectEqualStrings("Tag, bracket [a]", graph.nodes[8].label);
}

test "malformed shape delimiters and invalid aliases" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    inline for (.{ "A(-", "A[/x]", "A[\\", "A[/\"open\"", "A@{label: 'open}" }) |body| {
        try std.testing.expectError(error.InvalidDiagram, parse(arena.allocator(), "graph TD\n" ++ body));
    }
    inline for (.{ "ellipse", "lean_right", "stateStart", "constructor" }) |alias| {
        try std.testing.expectError(error.UnsupportedSyntax, parse(arena.allocator(), "graph TD\nA@{shape: " ++ alias ++ "}"));
    }
}
