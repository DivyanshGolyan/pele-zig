const std = @import("std");
const pele = @import("pele");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    var args = std.process.Args.Iterator.init(init.minimal.args);
    _ = args.skip();
    const mode = args.next() orelse "--json";
    if (args.next() != null) return error.InvalidArguments;
    var input_buffer: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &input_buffer);
    const source = try input.interface.allocRemaining(allocator, .limited(200000));
    defer allocator.free(source);
    var output_buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    const writer = &output.interface;
    if (std.mem.eql(u8, mode, "--svg")) {
        var meta = try pele.render(allocator, source, writer);
        defer meta.deinit();
    } else if (std.mem.eql(u8, mode, "--png") or std.mem.eql(u8, mode, "--png-dark")) {
        const png = try pele.renderPng(allocator, allocator, source, .{ .theme = if (std.mem.endsWith(u8, mode, "-dark")) .dark else .light });
        defer allocator.free(png);
        try writer.writeAll(png);
    } else if (std.mem.eql(u8, mode, "--json")) {
        var svg = std.Io.Writer.Allocating.init(allocator);
        defer svg.deinit();
        var meta = try pele.render(allocator, source, &svg.writer);
        defer meta.deinit();
        try std.json.Stringify.value(.{ .type = meta.type, .mermaidType = meta.mermaidType, .width = meta.width, .height = meta.height, .links = meta.links, .svg = svg.written() }, .{}, writer);
        try writer.writeByte('\n');
    } else return error.InvalidArguments;
    try writer.flush();
}
