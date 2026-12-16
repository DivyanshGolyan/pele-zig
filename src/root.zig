const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
pub const reference_version = "1.13.0";
pub const flowchart = @import("flowchart.zig");
pub const parseFlowchart = @import("parser.zig").parse;
pub const layoutFlowchart = @import("layout.zig").layout;
pub const writeFlowchart = @import("flow_svg.zig").write;

pub const Link = struct { id: []const u8, href: []const u8, internal: bool };

pub const Metadata = struct {
    type: []const u8,
    mermaidType: []const u8,
    width: f64,
    height: f64,
    links: []const Link = &.{},
    storage: ?std.heap.ArenaAllocator = null,

    pub fn deinit(self: *Metadata) void {
        if (self.storage) |arena| arena.deinit();
        self.* = undefined;
    }
};

fn header(body: []const u8) ![]const u8 {
    var lines = std.mem.splitScalar(u8, body, '\n');
    var front = false;
    var first = true;
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.eql(u8, line, "---") and (first or front)) {
            first = false;
            front = !front;
            continue;
        }
        first = false;
        if (front or line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        return line;
    }
    return error.InvalidDiagram;
}

/// Writes UTF-8 SVG. On failure discard any partial output. The caller can
/// impose independent budgets with a bounded scratch allocator and writer.
pub fn render(scratch: std.mem.Allocator, source: []const u8, out: *std.Io.Writer) !Metadata {
    return renderWithOptions(scratch, source, out, .{});
}

pub const Options = struct {
    now_ms: ?i64 = null,
};

pub fn renderWithOptions(scratch: std.mem.Allocator, source: []const u8, out: *std.Io.Writer, options: Options) !Metadata {
    if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidDiagram;
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    var result = try renderInArena(arena.allocator(), source, out, options);
    if (result.links.len > 0) {
        var retained = std.heap.ArenaAllocator.init(scratch);
        errdefer retained.deinit();
        const a = retained.allocator();
        const links = try a.alloc(Link, result.links.len);
        for (links, result.links) |*dst, link| dst.* = .{ .id = try a.dupe(u8, link.id), .href = try a.dupe(u8, link.href), .internal = link.internal };
        result.links = links;
        result.storage = retained;
    }
    return result;
}

fn renderInArena(temp: std.mem.Allocator, source: []const u8, out: *std.Io.Writer, options: Options) !Metadata {
    const body = std.mem.trim(u8, source, " \n\r\t");
    const first = try header(body);
    var tokens = std.mem.tokenizeAny(u8, first, " \t;:");
    const kind = tokens.next() orelse return error.InvalidDiagram;
    if (std.mem.eql(u8, kind, "usecase-beta")) return @import("usecase.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "treeView-beta")) return @import("treeview.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "pie")) return @import("pie.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "timeline")) return @import("timeline.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "packet")) return @import("packet.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "packet-beta")) return @import("packet.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "journey")) return @import("journey.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "mindmap")) return @import("mindmap.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "radar-beta")) return @import("radar.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "ishikawa")) return @import("ishikawa.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "ishikawa-beta")) return @import("ishikawa.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "treemap")) return @import("treemap.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "treemap-beta")) return @import("treemap.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "quadrantChart")) return @import("quadrant.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "sankey")) return @import("sankey.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "sankey-beta")) return @import("sankey.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "kanban")) return @import("kanban.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "gitGraph")) return @import("git.zig").render(temp, body, out);
    if (std.ascii.eqlIgnoreCase(kind, "gantt")) return @import("gantt.zig").render(temp, body, out, options.now_ms orelse return error.ClockRequired);
    if (std.mem.eql(u8, kind, "cynefin-beta")) return @import("cynefin.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "venn-beta")) return @import("venn.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "xychart") or std.mem.eql(u8, kind, "xychart-beta")) return @import("xychart.zig").render(temp, body, out);
    for ([_][]const u8{ "railroad-beta", "railroad-abnf-beta", "railroad-ebnf-beta", "railroad-peg-beta" }) |key| {
        if (std.ascii.eqlIgnoreCase(kind, key)) return @import("railroad.zig").render(temp, body, out);
    }
    if (std.mem.eql(u8, kind, "sequenceDiagram")) return @import("sequence.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "stateDiagram") or std.mem.eql(u8, kind, "stateDiagram-v2")) return @import("state.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "erDiagram")) return @import("er.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "classDiagram") or std.mem.eql(u8, kind, "classDiagram-v2")) return @import("class.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "eventmodeling")) return @import("eventmodeling.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "wardley-beta")) return @import("wardley.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "agentflow-beta")) return @import("agentflow.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "architecture-beta")) return @import("architecture.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "swimlane-beta")) return @import("swimlane.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "block") or std.mem.eql(u8, kind, "block-beta")) return @import("block.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "C4Context") or std.mem.eql(u8, kind, "C4Container") or std.mem.eql(u8, kind, "C4Component") or std.mem.eql(u8, kind, "C4Dynamic") or std.mem.eql(u8, kind, "C4Deployment")) return @import("c4.zig").render(temp, body, out);
    if (std.ascii.eqlIgnoreCase(kind, "requirementDiagram")) return @import("requirement.zig").render(temp, body, out);
    var words = std.mem.tokenizeAny(u8, body, " \n\r\t;");
    const name = words.next() orelse return error.InvalidDiagram;
    if (std.mem.eql(u8, name, "info")) {
        if (words.next()) |arg| {
            if (!std.mem.eql(u8, arg, "showInfo") or words.next() != null) return error.UnsupportedSyntax;
        }
        const label = "Pele v" ++ reference_version;
        const width = @ceil(16 + metrics.width(label, 16, 0));
        try svg.begin(out, "info", width, 40, .{});
        try svg.coords(out, "<text class=\"pele-version\" fill=\"var(--_m)\" x=\"#\" y=\"25.6\" text-anchor=\"middle\">" ++ label ++ "</text></svg>", .{width / 2});
        return .{ .type = "info", .mermaidType = "info", .width = width, .height = 40 };
    }
    if (!std.mem.eql(u8, kind, "flowchart") and !std.mem.eql(u8, kind, "graph")) return error.UnsupportedDiagram;
    const graph = try parseFlowchart(temp, body);
    const layout = try layoutFlowchart(temp, graph);
    try writeFlowchart(out, layout);
    return .{ .type = "flowchart", .mermaidType = "flowchart-v2", .links = try @import("flow_links.zig").collect(temp, graph.nodes), .width = layout.width, .height = layout.height };
}

test "an exhausted output writer or scratch allocator never returns a completed diagram" {
    var buf: [1024]u8 = undefined;
    var tiny = std.Io.Writer.fixed(buf[0..2]);
    const source = "flowchart TD\nA-->B";
    try std.testing.expectError(error.WriteFailed, render(std.testing.allocator, source, &tiny));
    var empty = std.heap.FixedBufferAllocator.init(buf[0..0]);
    var out = std.Io.Writer.fixed(&buf);
    try std.testing.expectError(error.OutOfMemory, render(empty.allocator(), source, &out));
}

test "rendering a plain directed edge preserves its SVG and metadata" {
    var buf: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    const result = try render(std.testing.allocator, "flowchart TD\nA-->B", &out);
    try std.testing.expectEqualStrings("flowchart-v2", result.mermaidType);
    try std.testing.expectEqual(64, result.width);
    try std.testing.expectEqual(160, result.height);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "M32,104L28.64,96L35.36,96Z") != null);
}

pub const raster = @import("raster.zig");

/// The PNG belongs to the output allocator. Source and scratch can be
/// released immediately after return.
pub fn renderPng(scratch: std.mem.Allocator, output: std.mem.Allocator, source: []const u8, options: raster.Options) ![]u8 {
    if (options.max_width == 0 or options.max_height == 0 or options.max_width > 1600 or options.max_height > 800) return error.InvalidDimensions;
    var drawing = std.Io.Writer.Allocating.init(output);
    defer drawing.deinit();
    var meta = renderWithOptions(scratch, source, &drawing.writer, .{ .now_ms = options.now_ms }) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        else => return err,
    };
    meta.deinit();
    return @import("paint.zig").render(output, drawing.written(), options);
}

test "render a PNG through the public API" {
    const a = std.testing.allocator;
    const bytes = try renderPng(a, a, "flowchart LR\nLoad --> Save", .{});
    defer a.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n"));
}

test "only visible edges draw and the SVG preserves both markers and explicit IDs" {
    var buf: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    _ = try render(std.testing.allocator, "flowchart LR\nA o--o B\nB first@==> C\nC ~~~ D", &out);
    const bytes = out.buffered();
    try std.testing.expectEqual(2, std.mem.count(u8, bytes, "<circle class=\"pele-marker\""));
    try std.testing.expect(std.mem.find(u8, bytes, "data-id=\"first\"") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "stroke-width=\"2.5\"") != null);
    try std.testing.expect(std.mem.find(u8, bytes, "L_C_D_0") == null);
}

test "source title and escaped content are independent of terminal preview support" {
    const source = "---\ntitle: Plan & review\n---\nflowchart LR\nA[\"Read #quot;this#quot;\"]";
    var buf: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&buf);
    var result = try render(std.testing.allocator, source, &out);
    defer result.deinit();
    try std.testing.expect(std.mem.find(u8, out.buffered(), "Plan &amp; review") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), "Read &quot;this&quot;") != null);
    const png = try renderPng(std.testing.allocator, std.testing.allocator, source, .{});
    defer std.testing.allocator.free(png);
    try std.testing.expectEqualStrings("\x89PNG", png[0..4]);
}
