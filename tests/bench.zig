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
    highs: Bytes = .{},
    probe: ?*Probe = null,
};

const Probe = struct {
    io: std.Io,
    start: std.Io.Timestamp,
    last: std.Io.Timestamp,
    gap: i96 = 0,
    deadline: ?i96,

    fn cancelled(ctx: ?*anyopaque) bool {
        const self: *Probe = @ptrCast(@alignCast(ctx.?));
        return self.poll() >= (self.deadline orelse std.math.maxInt(i96));
    }

    fn poll(self: *Probe) i96 {
        const now = std.Io.Timestamp.now(self.io, .awake);
        self.gap = @max(self.gap, self.last.durationTo(now).toNanoseconds());
        self.last = now;
        return self.start.durationTo(now).toNanoseconds();
    }
};

const Channel = struct {
    base: Allocator,
    meter: *Meter,
    image: bool,

    fn allocator(c: *Channel) Allocator {
        return .{ .ptr = c, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }
    fn fits(c: *Channel, old: usize, len: usize) bool {
        const probe = c.meter.probe orelse return true;
        const live = if (c.image) c.meter.live.image else c.meter.live.graph;
        const limit: usize = if (c.image) 4 * 1024 * 1024 else 512 * 1024;
        if (len > limit - (live - old)) return false;
        const elapsed = probe.poll();
        return elapsed < (probe.deadline orelse std.math.maxInt(i96));
    }
    fn update(c: *Channel, old: usize, new: usize, _: [*]u8) void {
        const m = c.meter;
        const live = if (c.image) &m.live.image else &m.live.graph;
        live.* = live.* - old + new;
        m.highs.graph = @max(m.highs.graph, m.live.graph);
        m.highs.image = @max(m.highs.image, m.live.image);
        if (m.live.total() > m.peak.total()) {
            m.peak = m.live;
        }
    }
    fn alloc(ctx: *anyopaque, len: usize, a: Alignment, ra: usize) ?[*]u8 {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        if (!c.fits(0, len)) return null;
        const ptr = c.base.rawAlloc(len, a, ra) orelse return null;
        c.update(0, len, ptr);
        return ptr;
    }
    fn resize(ctx: *anyopaque, buf: []u8, a: Alignment, len: usize, ra: usize) bool {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        if (!c.fits(buf.len, len) or !c.base.rawResize(buf, a, len, ra)) return false;
        c.update(buf.len, len, buf.ptr);
        return true;
    }
    fn remap(ctx: *anyopaque, buf: []u8, a: Alignment, len: usize, ra: usize) ?[*]u8 {
        const c: *Channel = @ptrCast(@alignCast(ctx));
        if (!c.fits(buf.len, len)) return null;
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

// Direct-color Request.png roles from Rui 2bda2f4.
const rui_light: pele.raster.Colors = .{
    .background = .{ 0xf3, 0xee, 0xe2 },
    .foreground = .{ 0x2f, 0x2b, 0x25 },
    .muted = .{ 0x6a, 0x62, 0x53 },
    .line = .{ 0x6a, 0x62, 0x53 },
    .surface = .{ 0xea, 0xe2, 0xcf },
    .alternate = .{ 0xe2, 0xd7, 0xbd },
    .border = .{ 0xc4, 0xb8, 0x9c },
    .accent = .{ 0x1f, 0x2d, 0x6b },
    .series = .{
        .{ 0x49, 0x56, 0x82 },
        .{ 0x93, 0x54, 0x1f },
        .{ 0x50, 0x68, 0x40 },
        .{ 0x9e, 0x41, 0x41 },
        .{ 0x31, 0x68, 0x69 },
        .{ 0x72, 0x51, 0x84 },
        .{ 0x79, 0x59, 0x47 },
        .{ 0x63, 0x5d, 0x48 },
    },
};
const rui_dark: pele.raster.Colors = .{
    .background = .{ 0x1b, 0x21, 0x36 },
    .foreground = .{ 0xdd, 0xd5, 0xc3 },
    .muted = .{ 0xa8, 0x9f, 0x8c },
    .line = .{ 0xa8, 0x9f, 0x8c },
    .surface = .{ 0x24, 0x2b, 0x45 },
    .alternate = .{ 0x30, 0x37, 0x4f },
    .border = .{ 0x4b, 0x53, 0x75 },
    .accent = .{ 0xb7, 0xc2, 0xe8 },
    .series = .{
        .{ 0xa3, 0xb2, 0xe6 },
        .{ 0xe1, 0xaa, 0x60 },
        .{ 0xa2, 0xbf, 0x87 },
        .{ 0xe8, 0x8f, 0x79 },
        .{ 0x7b, 0xbf, 0xbb },
        .{ 0xc8, 0xa2, 0xd9 },
        .{ 0xd4, 0xae, 0x97 },
        .{ 0xb7, 0xad, 0x8d },
    },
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
    const dark = init.environ_map.get("PELE_DARK") != null;
    const rui = init.environ_map.get("PELE_RUI") != null;
    const options: pele.raster.Options = .{
        .theme = if (!rui and dark) .dark else .light,
        .monospace = rui,
        .colors = if (!rui) null else if (dark) rui_dark else rui_light,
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
        if (record[0] == 'Q' or record[0] == 'C') {
            graph.base = std.heap.page_allocator;
            image.base = std.heap.page_allocator;
            const start = std.Io.Timestamp.now(init.io, .awake);
            var probe: Probe = .{ .io = init.io, .start = start, .last = start, .deadline = if (record[0] == 'C') 1_000_000 else null };
            m.probe = &probe;
            var bounded = options;
            bounded.cancelled = Probe.cancelled;
            bounded.cancel_context = &probe;
            const result = pele.renderPng(graph.allocator(), image.allocator(), source, bounded);
            const elapsed = probe.poll();
            const status = if (result) |_| "ok" else |err| @errorName(err);
            const png = result catch &.{};
            try w.print("{s} {d} {d} {d} {d} {d} {d}\n", .{ status, m.peak.total(), m.highs.graph, m.highs.image, png.len, elapsed, probe.gap });
            try w.writeAll(png);
            if (result) |data| image.allocator().free(data) else |_| {}
            if (m.live.total() != 0) return error.Leak;
            continue;
        }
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
