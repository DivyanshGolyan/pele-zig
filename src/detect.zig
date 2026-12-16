const std = @import("std");
const Str = []const u8;

pub const Detected = struct { type: Str, mermaidType: Str };

const Rule = struct {
    prefix: Str,
    type: Str,
    mermaidType: ?Str = null,
    insensitive: bool = false,
    end: enum { any, word, space, space_or_colon } = .any,
};

// Most upstream detectors intentionally accept prefixes without a token boundary.
const rules = [_]Rule{
    .{ .prefix = "flowchart-elk", .type = "flowchart", .mermaidType = "flowchart-elk" },
    .{ .prefix = "mindmap", .type = "mindmap" },
    .{ .prefix = "architecture", .type = "architecture" },
    .{ .prefix = "agentflow-beta", .type = "agentflow", .end = .word },
    .{ .prefix = "C4Context", .type = "c4" },
    .{ .prefix = "C4Container", .type = "c4" },
    .{ .prefix = "C4Component", .type = "c4" },
    .{ .prefix = "C4Dynamic", .type = "c4" },
    .{ .prefix = "C4Deployment", .type = "c4" },
    .{ .prefix = "kanban", .type = "kanban" },
    .{ .prefix = "classDiagram", .type = "class", .mermaidType = "classDiagram" },
    .{ .prefix = "erDiagram", .type = "er" },
    .{ .prefix = "gantt", .type = "gantt" },
    .{ .prefix = "info", .type = "info" },
    .{ .prefix = "pie", .type = "pie" },
    .{ .prefix = "requirement", .type = "requirement" },
    .{ .prefix = "sequenceDiagram", .type = "sequence" },
    .{ .prefix = "swimlane-beta", .type = "swimlane", .end = .word },
    .{ .prefix = "graph", .type = "flowchart", .mermaidType = "flowchart-v2" },
    .{ .prefix = "flowchart", .type = "flowchart", .mermaidType = "flowchart-v2" },
    .{ .prefix = "timeline", .type = "timeline" },
    .{ .prefix = "gitGraph", .type = "gitGraph" },
    .{ .prefix = "stateDiagram", .type = "state", .mermaidType = "stateDiagram" },
    .{ .prefix = "journey", .type = "journey" },
    .{ .prefix = "quadrantChart", .type = "quadrantChart" },
    .{ .prefix = "sankey", .type = "sankey" },
    .{ .prefix = "packet", .type = "packet" },
    .{ .prefix = "xychart", .type = "xychart" },
    .{ .prefix = "block", .type = "block" },
    .{ .prefix = "eventmodeling", .type = "eventmodeling" },
    .{ .prefix = "treeView-beta", .type = "treeView" },
    .{ .prefix = "radar-beta", .type = "radar" },
    .{ .prefix = "ishikawa", .type = "ishikawa", .insensitive = true, .end = .word },
    .{ .prefix = "treemap", .type = "treemap" },
    .{ .prefix = "railroad-beta", .type = "railroad", .insensitive = true },
    .{ .prefix = "railroad-ebnf-beta", .type = "railroad", .mermaidType = "railroadEbnf", .insensitive = true },
    .{ .prefix = "railroad-abnf-beta", .type = "railroad", .mermaidType = "railroadAbnf", .insensitive = true },
    .{ .prefix = "railroad-peg-beta", .type = "railroad", .mermaidType = "railroadPeg", .insensitive = true },
    .{ .prefix = "venn-beta", .type = "venn" },
    .{ .prefix = "wardley-beta", .type = "wardley", .insensitive = true },
    .{ .prefix = "cynefin-beta", .type = "cynefin", .end = .space_or_colon },
    .{ .prefix = "usecase-beta", .type = "usecase", .end = .space },
};

pub fn registered(name: Str) bool {
    for (rules) |rule| if (std.mem.eql(u8, name, rule.type)) return true;
    return false;
}

pub fn supports(source: Str) bool {
    return detectSource(source) != null;
}

pub fn detectType(source: Str) ?Str {
    return (detectSource(source) orelse return null).type;
}

pub fn detectDiagram(cleaned: Str) ?Detected {
    if (!std.unicode.utf8ValidateSlice(cleaned)) return null;
    return match(trimStart(cleaned));
}

fn match(text: Str) ?Detected {
    for (rules) |rule| {
        if (rule.insensitive) {
            if (!std.ascii.startsWithIgnoreCase(text, rule.prefix)) continue;
        } else if (!std.mem.startsWith(u8, text, rule.prefix)) continue;
        const rest = text[rule.prefix.len..];
        if (rest.len != 0) switch (rule.end) {
            .any => {},
            .word => if (word(rest[0])) continue,
            .space => if (spaceLen(rest) == 0) continue,
            .space_or_colon => if (rest[0] != ':' and spaceLen(rest) == 0) continue,
        };
        return .{ .type = rule.type, .mermaidType = rule.mermaidType orelse rule.type };
    }
    return null;
}

fn word(c: u8) bool {
    return c == '_' or std.ascii.isAlphanumeric(c);
}

// ECMAScript \s includes the BOM and Unicode space separators.
fn spaceLen(s: Str) usize {
    if (s.len == 0) return 0;
    if (s[0] < 128) return @intFromBool(std.ascii.isWhitespace(s[0]));
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return 0;
    if (n > s.len) return 0;
    return switch (std.unicode.utf8Decode(s[0..n]) catch return 0) {
        0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff => n,
        else => 0,
    };
}

fn trimStart(s: Str) Str {
    var rest = s;
    while (true) {
        const n = spaceLen(rest);
        if (n == 0) break;
        rest = rest[n..];
    }
    return rest;
}

fn nextLine(s: *Str) ?Str {
    const i = std.mem.indexOfAny(u8, s.*, "\r\n") orelse return null;
    const line = s.*[0..i];
    s.* = s.*[i + @as(usize, if (std.mem.startsWith(u8, s.*[i..], "\r\n")) 2 else 1) ..];
    return line;
}

fn fence(line: Str) bool {
    return std.mem.startsWith(u8, line, "---") and trimStart(line[3..]).len == 0;
}

fn skipFrontMatter(source: Str) ?Str {
    var rest = source;
    const first = nextLine(&rest) orelse return source;
    const opening = trimStart(first);
    if (!fence(opening)) return source;
    const indent = first[0 .. first.len - opening.len];
    const body = rest;
    _ = nextLine(&rest) orelse return source;
    while (rest.len != 0) {
        const before = rest;
        const line = nextLine(&rest) orelse break;
        if (std.mem.startsWith(u8, line, indent) and fence(line[indent.len..])) {
            if (!validHeader(body[0 .. body.len - before.len], indent)) return null;
            return rest;
        }
    }
    return source;
}

// Check scalar delimiters and flow collections without building a YAML model.
fn validHeader(body: Str, indent: Str) bool {
    var stack: [65]u8 = undefined;
    var depth: usize = 0;
    var quote: u8 = 0;
    var rest = body;
    while (nextLine(&rest)) |line| {
        const raw = if (std.mem.startsWith(u8, line, indent)) line[indent.len..] else line;
        var value = std.mem.trimStart(u8, raw, " ");
        if (value.len == 0 or value[0] == '#') continue;
        if (value[0] == '\t') return false;
        if (depth == 0 and quote == 0) {
            if (std.mem.indexOfScalar(u8, value, ':')) |i| {
                if (value[0] != '{' and value[0] != '[') value = trimStart(value[i + 1 ..]);
            }
            if (value.len == 0 or std.mem.indexOfScalar(u8, "[{\"'", value[0]) == null) continue;
        }
        var i: usize = 0;
        while (i < value.len) : (i += 1) {
            const c = value[i];
            if (quote != 0) {
                if (c == quote) quote = 0 else if (quote == '"' and c == '\\') i += 1;
            } else switch (c) {
                '#' => if (i == 0 or std.ascii.isWhitespace(value[i - 1])) break,
                '\'', '"' => quote = c,
                '[', '{' => {
                    if (depth == stack.len) return false;
                    stack[depth] = if (c == '[') ']' else '}';
                    depth += 1;
                },
                ']', '}' => {
                    if (depth == 0 or stack[depth - 1] != c) return false;
                    depth -= 1;
                },
                else => {},
            }
        }
    }
    return depth == 0 and quote == 0;
}

fn afterDirective(text: Str) ?Str {
    if (!std.mem.startsWith(u8, text, "%%{")) return null;
    var s = trimStart(text[3..]);
    if (s.len == 0 or !word(s[0])) return null;
    while (s.len != 0 and word(s[0])) s = s[1..];
    s = trimStart(s);
    if (s.len != 0 and s[0] == ':') s = trimStart(s[1..]);
    if (s.len != 0 and word(s[0])) {
        while (s.len != 0 and word(s[0])) s = s[1..];
        s = trimStart(s);
        return if (std.mem.startsWith(u8, s, "}%%")) s[3..] else s;
    }
    const end = std.mem.indexOf(u8, s, "}%%") orelse return "";
    return s[end + 3 ..];
}

/// Detect raw source without allocating a cleaned copy. Only the longest
/// prefix and its following Unicode boundary can affect the result.
pub fn detectSource(source: Str) ?Detected {
    if (!std.unicode.utf8ValidateSlice(source)) return null;
    var s = skipFrontMatter(source) orelse return null;
    const longest = comptime blk: {
        var n: usize = 0;
        for (rules) |rule| n = @max(n, rule.prefix.len);
        break :blk n;
    };
    var prefix: [longest + 4]u8 = undefined;
    var used: usize = 0;
    while (s.len != 0 and used < prefix.len) {
        if (used == 0) s = trimStart(s);
        if (s.len == 0) break;
        if (afterDirective(s)) |tail| {
            s = tail;
            continue;
        }
        if (used == 0 and std.mem.startsWith(u8, s, "%%")) {
            if (s.len == 2 or s[2] == '{' or s[2] == '\r' or s[2] == '\n') return null;
            while (s.len != 0 and s[0] != '\n' and s[0] != '\r') {
                s = afterDirective(s) orelse s[1..];
            }
            continue;
        }
        prefix[used] = s[0];
        used += 1;
        s = s[1..];
    }
    return match(prefix[0..used]);
}

test "raw detection and cleaned diagram detection have separate contracts" {
    const raw = "  ---\r\n  title: Test\r\n  ---\r\n %% note\r%%{init: {\n}}%%flowchart-elk LR";
    try std.testing.expect(detectDiagram(raw) == null);
    const found = detectSource(raw).?;
    try std.testing.expectEqualStrings("flowchart", found.type);
    try std.testing.expectEqualStrings("flowchart-elk", found.mermaidType);
    try std.testing.expectEqualStrings("flowchart-v2", detectDiagram("graph TD").?.mermaidType);
    try std.testing.expectEqualStrings("railroadPeg", detectDiagram("\u{feff}RailROAD-Peg-BETA").?.mermaidType);
    try std.testing.expectEqualStrings("wardley", detectType("WARDLEY-beta").?);
    try std.testing.expectEqualStrings("ishikawa", detectType("ISHIKAWA-beta").?);
    try std.testing.expect(registered("sequence") and !registered("sequenceDiagram"));
}

test "specific boundaries and rejected sources" {
    for ([_]Str{ "cynefin-beta:", "agentflow-beta!", "usecase-beta\u{2003}", "piechart", "seq%%{wrap}%%uenceDiagram" }) |s| try std.testing.expect(supports(s));
    for ([_]Str{ "", "%%\npie", "%% comment", "PIE", "usecase-beta:", "agentflow-beta_", "swimlane-beta2", "cynefin-beta-", "ishikawas", "pie\xff", "---\nx: [\n---\npie", "---\n---\npie", "%%{init: {}\npie" }) |s| try std.testing.expect(!supports(s));
}
