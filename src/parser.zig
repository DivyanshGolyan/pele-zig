const std = @import("std");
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

const ShapeSyntax = struct { open: Text, close: Text, shape: flow.Shape, names: []const Text };
const shapes = [_]ShapeSyntax{
    .{ .open = "(((", .close = ")))", .shape = .double_circle, .names = &.{ "dbl-circ", "double-circle", "doublecircle" } },
    .{ .open = "((", .close = "))", .shape = .circle, .names = &.{ "circle", "circ" } },
    .{ .open = "([", .close = "])", .shape = .stadium, .names = &.{ "stadium", "terminal", "pill" } },
    .{ .open = "[[", .close = "]]", .shape = .subroutine, .names = &.{ "fr-rect", "subprocess", "subproc", "framed-rectangle", "subroutine" } },
    .{ .open = "[(", .close = ")]", .shape = .cylinder, .names = &.{ "cyl", "db", "database", "cylinder" } },
    .{ .open = "{{", .close = "}}", .shape = .hexagon, .names = &.{ "hex", "hexagon", "prepare" } },
    .{ .open = "[", .close = "]", .shape = .rect, .names = &.{ "rect", "proc", "process", "rectangle" } },
    .{ .open = "(", .close = ")", .shape = .rounded, .names = &.{ "rounded", "event" } },
    .{ .open = "{", .close = "}", .shape = .diamond, .names = &.{ "diam", "decision", "diamond", "question" } },
};

/// The arena owns the graph arrays. IDs and labels borrow the source.
pub fn parse(allocator: mem.Allocator, source: Text) !flow.Graph {
    var p: Parser = .{ .allocator = allocator, .rest = source };
    p.skipLines();
    const direction = try p.header();
    while (true) {
        p.skipLines();
        if (p.rest.len == 0) break;
        if (!p.eat(";")) try p.statement();
    }
    return .{ .nodes = p.nodes.items, .edges = p.edges.items, .direction = direction };
}

const Parser = struct {
    allocator: mem.Allocator,
    rest: Text,
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    nodes: std.ArrayList(flow.Node) = .empty,
    edges: std.ArrayList(flow.Edge) = .empty,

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
        p.skip(horizontal);
        if (p.rest.len == 0 or p.eat("\n")) return .top_down;
        const dir = p.until(whitespace ++ ";");
        p.skip(horizontal);
        if (p.rest.len != 0 and !p.eat("\n") and !p.eat(";")) return error.InvalidDiagram;
        if (matches(dir, &.{ "TD", "TB", "v" })) return .top_down;
        if (matches(dir, &.{ "BT", "^" })) return .bottom_up;
        if (matches(dir, &.{ "LR", ">" })) return .left_right;
        if (matches(dir, &.{ "RL", "<" })) return .right_left;
        if (mem.eql(u8, dir, "BR")) return error.UnsupportedSyntax;
        return error.InvalidDiagram;
    }

    fn statement(p: *Parser) !void {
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
            if (from.len > (max_edges - p.edges.items.len) / to.len) return error.LimitExceeded;
            try p.edges.ensureUnusedCapacity(p.allocator, from.len * to.len);
            for (from) |a| {
                for (to) |b| p.edges.appendAssumeCapacity(.{ .from = a, .to = b, .label = link.label, .id = link.id, .stroke = link.stroke, .start = link.start, .end = link.end });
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
        if (id.len == 0) return error.InvalidDiagram;
        const index = p.ids.get(id) orelse blk: {
            const i = p.nodes.items.len;
            if (i == max_nodes) return error.LimitExceeded;
            try p.ids.put(p.allocator, id, i);
            try p.nodes.append(p.allocator, .{ .id = id, .label = id });
            break :blk i;
        };
        const node = &p.nodes.items[index];
        if (p.starts("(-") or p.starts("[/") or p.starts("[\\") or p.starts("[|") or p.starts(">")) return error.UnsupportedSyntax;
        for (shapes) |syntax| {
            if (p.eat(syntax.open)) {
                node.shape = syntax.shape;
                node.label = try p.label(syntax.close);
                break;
            }
        }
        if (p.eat("@{")) try p.properties(node);
        return index;
    }

    fn properties(p: *Parser, node: *flow.Node) !void {
        while (true) {
            p.skip(whitespace);
            const key = mem.trimEnd(u8, p.until(":,}"), whitespace);
            if (!p.eat(":")) return error.InvalidDiagram;
            p.skip(horizontal);
            const value = if (p.starts("\"")) try p.quoted() else mem.trimEnd(u8, p.until(",}\n"), horizontal);
            if (value.len == 0 or mem.findAny(u8, value, "<'\\\n{}[]#") != null) return error.UnsupportedSyntax;
            if (mem.eql(u8, key, "shape")) {
                for (shapes) |syntax| {
                    if (matches(value, syntax.names)) {
                        node.shape = syntax.shape;
                        break;
                    }
                } else return error.UnsupportedSyntax;
            } else if (mem.eql(u8, key, "label")) {
                node.label = value;
            } else return error.UnsupportedSyntax;
            p.skip(whitespace);
            if (p.eat("}")) return;
            if (!p.eat(",")) return error.InvalidDiagram;
        }
    }

    fn quoted(p: *Parser) !Text {
        if (!p.eat("\"")) return error.InvalidDiagram;
        if (p.starts("`")) return error.UnsupportedSyntax;
        const text = p.until("\"");
        if (!p.eat("\"") or text.len == 0) return error.InvalidDiagram;
        return text;
    }

    fn label(p: *Parser, close: Text) !Text {
        const text = if (p.starts("\"")) try p.quoted() else p.until("[](){}|\"");
        if (text.len == 0 or !p.eat(close)) return error.InvalidDiagram;
        return plain(text);
    }

    fn plain(text: Text) !Text {
        if (mem.find(u8, text, ":fa-") != null) return error.UnsupportedSyntax;
        if (mem.findAny(u8, text, "<\n") != null or (mem.findScalar(u8, text, '#') != null and mem.findScalar(u8, text, ';') != null)) return error.UnsupportedSyntax;
        return mem.trim(u8, text, whitespace);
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
                link.label = try plain(try p.quoted());
                p.skip(whitespace);
            } else {
                const end = mem.find(u8, p.rest, closer) orelse return error.InvalidDiagram;
                if (end == 0) return error.InvalidDiagram;
                if (mem.findScalar(u8, "xo<", p.rest[end - 1]) != null) return error.UnsupportedSyntax;
                if (mem.findScalar(u8, p.rest[0..end], '"') != null) return error.UnsupportedSyntax;
                link.label = try plain(p.rest[0..end]);
                p.rest = p.rest[end..];
            }
            if (!p.eat(closer)) return error.InvalidDiagram;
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
    inline for (.{ "subgraph one\nA\nend", "A ----> B", "A--hello-->B", "A@{ shape: cloud }", "A:::red", "A[\"`bold`\"]", "A(-ellipse-)", "A[/lean/]", "A\nstyle A fill:red" }) |body| {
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
