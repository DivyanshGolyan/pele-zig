const std = @import("std");
const pele = @import("pele");

const Input = struct {
    source: []const u8,
    responsive: ?bool = null,
    fontFamily: ?[]const u8 = null,
    fontFamilyMono: ?[]const u8 = null,
    limit: usize = (pele.Options{}).limit,
    outputLimit: usize = (pele.Options{}).output_limit,
    maxEdges: usize = (pele.Options{}).max_edges,
    measure: bool = false,
    resolve: bool = false,
};

const Trace = struct {
    const Call = struct { kind: []const u8, text: []const u8, size: f64, style: u8 };
    allocator: std.mem.Allocator,
    calls: std.ArrayList(Call) = .empty,
};

fn record(ctx: ?*anyopaque, kind: []const u8, text: []const u8, size: f64, style: u8) void {
    const trace: *Trace = @ptrCast(@alignCast(ctx.?));
    const copy = trace.allocator.dupe(u8, text) catch @panic("test allocation");
    trace.calls.append(trace.allocator, .{ .kind = kind, .text = copy, .size = size, .style = style }) catch @panic("test allocation");
}

fn icon(ctx: ?*anyopaque, name: []const u8) ?[]const u8 {
    record(ctx, "icon", name, 0, 0);
    return if (std.mem.endsWith(u8, name, "miss")) null else "<path/>";
}

fn math(ctx: ?*anyopaque, tex: []const u8, size: f64) ?pele.MathMarkup {
    record(ctx, "math", tex, size, 0);
    if (std.mem.eql(u8, tex, "missing")) return null;
    return .{
        .width = if (std.mem.eql(u8, tex, "invalid")) std.math.nan(f64) else 32,
        .height = 28,
        .content = if (std.mem.eql(u8, tex, "html")) .{ .html = "<b>x</b>" } else .{ .svg = "<g/>" },
    };
}

fn width(ctx: ?*anyopaque, text: []const u8, size: f64, style: u8) f64 {
    record(ctx, "width", text, size, style);
    return @as(f64, @floatFromInt(text.len)) * size / 2 + @as(f64, @floatFromInt(style));
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    var buffer: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(init.io, &buffer);
    const request = try reader.interface.allocRemaining(a, .limited(500000));
    const input = try std.json.parseFromSliceLeaky(Input, a, request, .{});
    var output = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &output.interface;
    var svg = std.Io.Writer.Allocating.init(a);
    var trace = Trace{ .allocator = a };
    var storage: [4096]u8 = undefined;
    var diagnostic = pele.Diagnostic{ .buffer = &storage };
    const meta = pele.renderWithOptions(a, input.source, &svg.writer, .{
        .diagnostic = &diagnostic,
        .icons = if (input.resolve) .{ .context = &trace, .resolve = icon } else null,
        .math = if (input.resolve) .{ .context = &trace, .resolve = math } else null,
        .responsive = input.responsive,
        .font_family = input.fontFamily,
        .font_family_mono = input.fontFamilyMono,
        .max_edges = input.maxEdges,
        .limit = input.limit,
        .output_limit = input.outputLimit,
        .measurer = if (input.measure) .{ .width = width, .context = &trace } else null,
        .now_ms = 1767225600000,
    }) catch |err| {
        try std.json.Stringify.value(.{ .failure = @errorName(err), .detail = diagnostic.detail }, .{}, out);
        return out.flush();
    };
    try std.json.Stringify.value(.{ .calls = trace.calls.items, .type = meta.type, .mermaidType = meta.mermaidType, .width = meta.width, .height = meta.height, .links = meta.links, .svg = svg.written() }, .{}, out);
    try out.flush();
}
