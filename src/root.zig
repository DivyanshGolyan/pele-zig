const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
const detection = @import("detect.zig");
pub const Detected = detection.Detected;
pub const detectDiagram = detection.detectDiagram;
pub const detectSource = detection.detectSource;
pub const detectType = detection.detectType;
pub const supports = detection.supports;
pub const registered = detection.registered;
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
    return error.UnsupportedDiagram;
}

/// Writes UTF-8 SVG. On failure discard any partial output. The caller can
/// impose independent budgets with a bounded scratch allocator and writer.
pub fn render(scratch: std.mem.Allocator, source: []const u8, out: *std.Io.Writer) !Metadata {
    return renderWithOptions(scratch, source, out, .{});
}

const OutputLimit = @import("output_limit.zig");
pub const TextMeasurer = metrics.TextMeasurer;
const diag = @import("diagnostic.zig");
pub const Diagnostic = diag.Diagnostic;
const markup = @import("flow_markup.zig");
pub const IconResolver = markup.IconResolver;
pub const MathResolver = markup.MathResolver;
pub const MathMarkup = markup.MathMarkup;
pub const Options = struct {
    icons: ?IconResolver = null,
    math: ?MathResolver = null,
    diagnostic: ?*Diagnostic = null,
    measurer: ?TextMeasurer = null,
    responsive: ?bool = null,
    font_family: ?[]const u8 = null,
    font_family_mono: ?[]const u8 = null,
    limit: usize = 50000,
    output_limit: usize = 4000000,
    max_edges: usize = 5000,
    now_ms: ?i64 = null,
};

pub fn renderWithOptions(scratch: std.mem.Allocator, source: []const u8, out: *std.Io.Writer, options: Options) !Metadata {
    const diagnostics = diag.begin(options.diagnostic, source);
    defer diagnostics.restore();
    if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidDiagram;
    if (source.len > options.limit and OutputLimit.units(source) > options.limit) return diag.limit(.source, options.limit);
    const measurement = metrics.useMeasurer(options.measurer);
    defer measurement.restore();
    const previous = svg.presentation;
    svg.presentation = .{ .responsive = options.responsive, .family = options.font_family, .mono = options.font_family_mono };
    defer svg.presentation = previous;
    var buffer: [2048]u8 = undefined;
    var bounded = OutputLimit.init(out, &buffer, options.output_limit);
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    var result = renderInArena(arena.allocator(), source, &bounded.writer, options) catch |err| {
        if (bounded.exceeded) return diag.limit(.output, options.output_limit);
        if (err == error.UnsupportedDiagram) diag.unknown();
        return err;
    };
    bounded.writer.flush() catch |err| {
        if (bounded.exceeded) return diag.limit(.output, options.output_limit);
        return err;
    };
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
    if (std.mem.eql(u8, kind, "agentflow-beta")) return @import("agentflow.zig").renderWithLimit(temp, body, out, options.max_edges);
    if (std.mem.eql(u8, kind, "architecture-beta")) return @import("architecture.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "swimlane-beta")) return @import("swimlane.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "block") or std.mem.eql(u8, kind, "block-beta")) return @import("block.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "C4Context") or std.mem.eql(u8, kind, "C4Container") or std.mem.eql(u8, kind, "C4Component") or std.mem.eql(u8, kind, "C4Dynamic") or std.mem.eql(u8, kind, "C4Deployment")) return @import("c4.zig").render(temp, body, out);
    if (std.ascii.eqlIgnoreCase(kind, "requirementDiagram")) return @import("requirement.zig").render(temp, body, out);
    if (std.mem.eql(u8, kind, "info")) {
        var lines = std.mem.splitScalar(u8, body, '\n');
        var expected = std.mem.tokenizeScalar(u8, "info showInfo", ' ');
        while (lines.next()) |line| {
            var words = std.mem.tokenizeAny(u8, line, " \r\t");
            while (words.next()) |word| {
                if (std.mem.startsWith(u8, word, "%%")) break;
                if (!std.mem.eql(u8, word, expected.next() orelse "")) {
                    diag.syntax(word, null);
                    return error.UnsupportedSyntax;
                }
            }
        }
        const label = "Pele v" ++ reference_version;
        const width = @ceil(16 + metrics.width(label, 16, 0));
        try svg.begin(out, "info", width, 40, .{});
        try svg.coords(out, "<text class=\"pele-version\" fill=\"var(--_m)\" x=\"#\" y=\"25.6\" text-anchor=\"middle\">" ++ label ++ "</text></svg>", .{width / 2});
        return .{ .type = "info", .mermaidType = "info", .width = width, .height = 40 };
    }
    if (!std.mem.eql(u8, kind, "flowchart") and !std.mem.eql(u8, kind, "graph")) return error.UnsupportedDiagram;
    var host = markup.Host{ .allocator = temp, .icons = options.icons, .math = options.math };
    const graph = try @import("parser.zig").parseWithLimit(temp, body, options.max_edges, options.measurer != null, if (options.icons != null or options.math != null) &host else null);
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

fn labelWidth(options: raster.Options) ?u16 {
    if (!options.readable_labels) return null;
    const available = @as(f64, @floatFromInt(options.max_width)) / (options.max_scale orelse 1);
    return @intFromFloat(std.math.clamp(available / 3, 144, 240));
}

fn normalWidth(_: ?*anyopaque, text: []const u8, size: f64, style: u8) f64 {
    return metrics.defaultWidth(text, size, style);
}

fn monoWidth(_: ?*anyopaque, text: []const u8, size: f64, style: u8) f64 {
    return metrics.defaultWidth(text, size, style | 4);
}

/// The PNG belongs to the output allocator. Source and scratch can be
/// released immediately after return.
pub fn renderPng(scratch: std.mem.Allocator, output: std.mem.Allocator, source: []const u8, options: raster.Options) ![]u8 {
    try options.validate();
    var drawing = std.Io.Writer.Allocating.init(output);
    defer drawing.deinit();
    const measurer: ?TextMeasurer = if (options.monospace or options.readable_labels) .{
        .width = if (options.monospace) monoWidth else normalWidth,
        .flowchart_wrap = if (options.monospace) 240 else 200,
        .label_wrap = labelWidth(options),
    } else null;
    const scope = metrics.useMeasurer(measurer);
    defer scope.restore();
    var meta = renderWithOptions(scratch, source, &drawing.writer, .{ .now_ms = options.now_ms, .measurer = measurer }) catch |err| switch (err) {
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

test "Pele source and output limits count UTF-16 units and distinguish writer failures" {
    const a = std.testing.allocator;
    const source = "flowchart LR\nA[🚀]";
    var storage: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&storage);
    const limit = source.len - 2;
    try std.testing.expectError(error.LimitExceeded, renderWithOptions(a, source, &out, .{ .limit = limit - 1 }));
    var metadata = try renderWithOptions(a, source, &out, .{ .limit = limit });
    defer metadata.deinit();
    const output_limit = out.end - 2;
    out.end = 0;
    try std.testing.expectError(error.LimitExceeded, renderWithOptions(a, source, &out, .{ .output_limit = output_limit - 1 }));
    out.end = 0;
    var exact = try renderWithOptions(a, source, &out, .{ .output_limit = output_limit });
    defer exact.deinit();
    out.end = 0;
    try std.testing.expectError(error.LimitExceeded, renderWithOptions(a, "graph TD\nA & B --> C & D", &out, .{ .max_edges = 3 }));
}

test "host measurement and font preferences apply to one render" {
    const Probe = struct {
        fn width(context: ?*anyopaque, sample: []const u8, size: f64, style: u8) f64 {
            const count: *usize = @ptrCast(@alignCast(context.?));
            if (std.mem.eql(u8, sample, "Pele v1.13.0") and size == 16 and style == 0) count.* += 1;
            return 123;
        }
    };
    var count: usize = 0;
    var buffer: [2048]u8 = undefined;
    var w = std.Io.Writer.fixed(&buffer);
    var result = try renderWithOptions(std.testing.allocator, "info", &w, .{ .measurer = .{ .context = &count, .width = Probe.width }, .responsive = false, .font_family = "New Font, Arial", .font_family_mono = "bad;css" });
    defer result.deinit();
    try std.testing.expectEqual(139, result.width);
    try std.testing.expectEqual(1, count);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "max-width:") == null);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "var(--pele-font,New Font, Arial)") != null);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "bad;css") == null);
    w.end = 0;
    var normal = try render(std.testing.allocator, "info", &w);
    defer normal.deinit();
    try std.testing.expect(normal.width != 139);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "max-width:") != null);
    try std.testing.expectError(error.LimitExceeded, renderWithOptions(std.testing.allocator, "agentflow-beta TB\nstart --> process --> finish", &w, .{ .max_edges = 1 }));
}

test "detection checks a family without parsing the graph" {
    const source = "---\ntitle: Example\n---\n%% comment\nflowchart LR\nA-->";
    try std.testing.expect(supports(source));
    try std.testing.expectEqualStrings("flowchart", detectType(source).?);
    try std.testing.expectEqualStrings("flowchart-v2", detectSource(source).?.mermaidType);
    try std.testing.expect(!supports("unknown syntax"));
}

test "a diagnostic borrows caller storage, resets between calls and never masks writer failure" {
    const a = std.testing.allocator;
    var bytes: [256]u8 = undefined;
    var d = Diagnostic{ .buffer = &bytes };
    const options = Options{ .diagnostic = &d };
    var tiny = std.Io.Writer.fixed(&.{});
    try std.testing.expectError(error.InvalidDiagram, renderWithOptions(a, "graph TD\nA[🍎] -->", &tiny, options));
    try std.testing.expectEqual(@as(usize, 2), d.detail.?.line);
    try std.testing.expectEqual(@as(usize, 10), d.detail.?.column);
    try std.testing.expectEqualStrings("A[🍎] -->\n---------^", d.detail.?.snippet);
    try std.testing.expectError(error.WriteFailed, renderWithOptions(a, "info", &tiny, options));
    try std.testing.expect(d.detail == null);
    d.buffer = bytes[0..1];
    try std.testing.expectError(error.UnsupportedDiagram, renderWithOptions(a, "", &tiny, options));
    try std.testing.expect(d.insufficient_buffer and d.detail == null);
    try std.testing.expectError(error.WriteFailed, renderWithOptions(a, "info", &tiny, options));
    try std.testing.expect(!d.insufficient_buffer and d.detail == null);
}

test "math results are cached only within a render and count against the output limit" {
    const Host = struct {
        fn resolve(ctx: ?*anyopaque, tex: []const u8, size: f64) ?MathMarkup {
            const calls: *usize = @ptrCast(@alignCast(ctx.?));
            calls.* += 1;
            if (!std.mem.eql(u8, tex, "x") or size != 16) return null;
            return .{ .width = 32, .height = 28, .content = .{ .svg = "<g/>" } };
        }
    };
    var calls: usize = 0;
    var options = Options{ .math = .{ .context = &calls, .resolve = Host.resolve } };
    const source = "graph TD\nA[\"$$x$$ + $$x$$\"]";
    var bytes: [4096]u8 = undefined;
    var out = std.Io.Writer.fixed(&bytes);
    var meta = try renderWithOptions(std.testing.allocator, source, &out, options);
    defer meta.deinit();
    try std.testing.expectEqual(@as(usize, 1), calls);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, out.buffered(), "<g/>"));
    options.output_limit = out.end - 1;
    out.end = 0;
    try std.testing.expectError(error.LimitExceeded, renderWithOptions(std.testing.allocator, source, &out, options));
    try std.testing.expectEqual(@as(usize, 2), calls);
}

test "styled flowchart nodes and edges draw the same wrapped lines they reserve" {
    const t = std.testing;
    for ([_][]const u8{
        "graph TD\nA[Security agent verifies health]\nstyle A color:#e9b741",
        "graph TD\nA[Security agent<br/>verifies health]\nstyle A font-weight:bold",
        "graph TD\nA -->|Security agent verifies health| B\nlinkStyle 0 color:#e9b741,font-size:16px",
        "graph TD\nsubgraph s [Security agent verifies health]\nA --> B\nend",
    }) |source| {
        var output = std.Io.Writer.Allocating.init(t.allocator);
        defer output.deinit();
        var meta = try renderWithOptions(t.allocator, source, &output.writer, .{ .measurer = .{ .width = monoWidth, .label_wrap = 160 } });
        defer meta.deinit();
        try t.expect(std.mem.find(u8, output.written(), ">Security agent</tspan>") != null);
        try t.expect(std.mem.find(u8, output.written(), ">verifies health</tspan>") != null);
    }
}
