const std = @import("std");
const pele = @import("pele");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;

const Bytes = struct {
    graph: usize = 0,
    image: usize = 0,
    fn total(b: Bytes) usize {
        return b.graph + b.image;
    }
};

const Meter = struct {
    live: Bytes = .{},
    peak: Bytes = .{},
};

const Channel = struct {
    base: Allocator,
    meter: *Meter,
    image: bool,

    fn allocator(c: *Channel) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn update(c: *Channel, old: usize, new: usize, _: [*]u8) void {
        const m = c.meter;
        const live = if (c.image) &m.live.image else &m.live.graph;
        live.* = live.* - old + new;
        if (m.live.total() > m.peak.total()) {
            m.peak = m.live;
        }
    }
    fn alloc(ctx: *anyopaque, len: usize, a: Alignment, ra: usize) ?[*]u8 {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        const ptr = c.base.rawAlloc(len, a, ra) orelse return null;
        c.update(0, len, ptr);
        return ptr;
    }
    fn resize(ctx: *anyopaque, buf: []u8, a: Alignment, len: usize, ra: usize) bool {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        if (!c.base.rawResize(buf, a, len, ra)) return false;
        c.update(buf.len, len, buf.ptr);
        return true;
    }
    fn remap(ctx: *anyopaque, buf: []u8, a: Alignment, len: usize, ra: usize) ?[*]u8 {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        const ptr = c.base.rawRemap(buf, a, len, ra) orelse return null;
        c.update(buf.len, len, ptr);
        return ptr;
    }
    fn free(ctx: *anyopaque, buf: []u8, a: Alignment, ra: usize) void {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        c.base.rawFree(buf, a, ra);
        c.update(buf.len, 0, buf.ptr);
    }
};

pub fn main(init: std.process.Init) !void {
    const a = init.gpa;
    var input_buf: [4096]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(init.io, &input_buf);
    const bytes = try input.interface.allocRemaining(a, .limited(16 * 1024 * 1024));
    defer a.free(bytes);
    var output_buf: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writerStreaming(init.io, &output_buf);
    const w = &output.interface;
    const expanded = init.environ_map.get("PELE_EXPANDED") != null;
    const options: pele.raster.Options = .{
        .theme = if (init.environ_map.get("PELE_DARK") != null) .dark else .light,
        .max_width = if (expanded) 1600 else 800,
        .max_height = if (expanded) 800 else 400,
        .now_ms = 1767225600000,
    };
    var cases = std.mem.tokenizeScalar(u8, bytes, 0);
    while (cases.next()) |record| {
        const source = record[1..];
        var m: Meter = .{};
        var graph: Channel = .{ .base = a, .meter = &m, .image = false };
        var image: Channel = .{ .base = a, .meter = &m, .image = true };
        if (record[0] == 'S') {
            var buffer: [4096]u8 = undefined;
            var sink = std.Io.Writer.Discarding.init(&buffer);
            var meta = try pele.renderWithOptions(graph.allocator(), source, &sink.writer, .{ .now_ms = 1767225600000 });
            meta.deinit();
            if (m.live.total() != 0) return error.Leak;
            try w.print("{d} {d}\n", .{ m.peak.graph, sink.fullCount() });
            continue;
        }
        const png = pele.renderPng(graph.allocator(), image.allocator(), source, options) catch |err| {
            if (m.live.total() != 0) return error.Leak;
            try w.print("{s} {d} {d} 0\n", .{ @errorName(err), m.peak.graph, m.peak.image });
            continue;
        };
        // Report the final PNG size separately from peak image bytes less that size.
        if (m.live.graph != 0 or m.live.image != png.len or m.peak.image < png.len) return error.UnexpectedAllocationOrder;
        try w.print("ok {d} {d} {d}", .{ m.peak.graph, m.peak.image - png.len, png.len });
        if (record[0] == 'T') {
            for (0..36) |i| {
                const start = std.Io.Timestamp.now(init.io, .awake);
                const actual = try pele.renderPng(a, a, source, options);
                const end = std.Io.Timestamp.now(init.io, .awake);
                defer a.free(actual);
                if (!std.mem.eql(u8, png, actual)) return error.OutputMismatch;
                if (i >= 5) try w.print(" {d}", .{start.durationTo(end).toNanoseconds()});
            }
        }
        try w.writeByte('\n');
        try w.writeAll(png);
        image.allocator().free(png);
        if (m.live.total() != 0) return error.Leak;
    }
    try w.flush();
}
