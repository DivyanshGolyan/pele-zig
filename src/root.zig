const std = @import("std");
const svg = @import("svg.zig");
const metrics = @import("metrics.zig");
pub const reference_version = "1.13.0";
pub const flowchart = @import("flowchart.zig");
pub const parseFlowchart = @import("parser.zig").parse;
pub const layoutFlowchart = @import("layout.zig").layout;
pub const writeFlowchart = @import("flow_svg.zig").write;

pub const Metadata = struct {
    type: []const u8,
    mermaidType: []const u8,
    width: f64,
    height: f64,
};

/// Writes UTF-8 SVG. On failure discard any partial output. The caller can
/// impose independent budgets with a bounded scratch allocator and writer.
pub fn render(scratch: std.mem.Allocator, source: []const u8, out: *std.Io.Writer) !Metadata {
    if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidDiagram;
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    const temp = arena.allocator();
    const body = std.mem.trim(u8, source, " \n\r\t");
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
    if (!std.mem.eql(u8, name, "flowchart") and !std.mem.eql(u8, name, "graph") and !std.mem.startsWith(u8, body, "%%")) return error.UnsupportedDiagram;
    const graph = try parseFlowchart(temp, body);
    const layout = try layoutFlowchart(temp, graph);
    try writeFlowchart(out, layout);
    return .{ .type = "flowchart", .mermaidType = "flowchart-v2", .width = layout.width, .height = layout.height };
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
    if (!std.unicode.utf8ValidateSlice(source)) return error.InvalidDiagram;
    var arena = std.heap.ArenaAllocator.init(scratch);
    defer arena.deinit();
    const temp = arena.allocator();
    const graph = try parseFlowchart(temp, source);
    const layout = try layoutFlowchart(temp, graph);
    return raster.render(output, layout, options);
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
