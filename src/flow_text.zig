const std = @import("std");
const svg = @import("svg.zig");
const markup = @import("flow_markup.zig");
const metrics = @import("metrics.zig");
const Text = []const u8;
const Writer = std.Io.Writer;
const Span = struct { text: Text, style: u8 };

pub fn markdown(s: Text) bool {
    return s.len >= 2 and s[0] == '`' and s[s.len - 1] == '`';
}

pub fn hasBold(s: Text) bool {
    if (!markdown(s)) return false;
    var lines = std.mem.splitScalar(u8, s[1 .. s.len - 1], '\n');
    while (lines.next()) |line| {
        var spans = Spans{ .rest = std.mem.trim(u8, line, " \t\r"), .rich = true };
        while (spans.next()) |span| if (span.style & 1 != 0) return true;
    }
    return false;
}

fn word(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

const Spans = struct {
    rest: Text,
    rich: bool,
    style: u8 = 0,
    // Keep the explicit line visible for delimiter lookahead across soft wraps.
    stop: usize = 0,
    literal_prefix: usize = 0,

    fn next(self: *Spans) ?Span {
        const s = self.rest;
        var start: usize = 0;
        var i = self.literal_prefix;
        self.literal_prefix = 0;
        while (self.rich and i < s.len - self.stop) : (i += 1) {
            const ch = s[i];
            if (ch != '*' and ch != '_') continue;
            const n: usize = if (i + 1 < s.len and s[i + 1] == ch) 2 else 1;
            const flag: u8 = if (n == 2) 1 else 2;
            const prev: u8 = if (i == 0) ' ' else s[i - 1];
            const after: u8 = if (i + n == s.len) ' ' else s[i + n];
            if (ch == '_' and word(prev) and word(after)) continue;
            if (self.style & flag == 0) {
                if (std.ascii.isWhitespace(after) or std.mem.find(u8, s[i + n ..], s[i .. i + n]) == null) continue;
            } else if (std.ascii.isWhitespace(prev)) continue;
            const style = self.style;
            self.style ^= flag;
            self.rest = s[i + n ..];
            if (i > start) return .{ .text = s[start..i], .style = style };
            start = i + n;
            i = start - 1;
        }
        const end = s.len - self.stop;
        self.rest = s[end..];
        return if (start < end) .{ .text = s[start..end], .style = self.style } else null;
    }
};

const Lines = struct {
    rest: ?Text,
    rich: bool,
    size: f64,
    font: u8 = 0,
    pending: ?Spans = null,
    wrap: bool = true,

    fn init(raw: Text, size: f64) Lines {
        const rich = markdown(raw);
        return .{ .rest = if (rich) raw[1 .. raw.len - 1] else raw, .rich = rich, .size = size };
    }

    // Minimize line count, then identifier splits, then squared unused width.
    // Bound lookahead even for generated paths with thousands of separators.
    fn balanced(self: *Lines, text: Text, limit: f64) Spans {
        const Break = struct {
            end: usize,
            next: usize,
            lines: usize = 0,
            splits: usize = 0,
            cost: f64 = 0,
            first: usize = 0,
        };
        var breaks: [33]Break = undefined;
        breaks[0] = .{ .end = 0, .next = 0 };
        var n: usize = 0;
        var at: usize = 0;
        while (at < text.len and n + 1 < breaks.len) {
            while (at < text.len and !std.ascii.isWhitespace(text[at])) {
                at += 1;
                if (std.mem.findScalar(u8, "_./-", text[at - 1]) != null) break;
            }
            const end = at;
            while (at < text.len and std.ascii.isWhitespace(text[at])) at += 1;
            n += 1;
            const split = at == end and at < text.len;
            var best = Break{ .end = end, .next = at, .lines = std.math.maxInt(usize) };
            var i = n;
            while (i > 0) {
                i -= 1;
                const prev = breaks[i];
                const width = metrics.width(text[prev.next..end], self.size, self.font);
                if (width > limit and i + 1 < n) break;
                const count = prev.lines + 1;
                const splits = prev.splits + @as(usize, @intFromBool(split));
                const cost = prev.cost + (limit - width) * (limit - width);
                if (count > best.lines or (count == best.lines and
                    (splits > best.splits or (splits == best.splits and cost >= best.cost)))) continue;
                best.lines = count;
                best.splits = splits;
                best.cost = cost;
                best.first = if (i == 0) n else prev.first;
            }
            breaks[n] = best;
        }
        const first = breaks[breaks[n].first];
        if (first.next < text.len) self.pending = .{ .rest = text[first.next..], .rich = false };
        return .{ .rest = text[0..first.end], .rich = false };
    }

    fn next(self: *Lines) ?Spans {
        var line = self.pending orelse blk: {
            const rest = self.rest orelse return null;
            const end = std.mem.findScalar(u8, rest, '\n') orelse rest.len;
            self.rest = if (end < rest.len) rest[end + 1 ..] else null;
            break :blk Spans{ .rest = std.mem.trim(u8, rest[0..end], " \t\r"), .rich = self.rich };
        };
        if (!self.wrap) return line;
        const continued = self.pending != null;
        self.pending = null;
        const adaptive = metrics.labelWrap();
        if (!self.rich) {
            if (adaptive) |limit| {
                if (!continued and metrics.width(line.rest, self.size, self.font) <= limit) return line;
                return self.balanced(line.rest, limit);
            }
        }
        const limit = adaptive orelse metrics.flowchartWrap();
        var spans = line;
        var width: f64 = 0;
        var last: usize = 0;
        while (spans.next()) |span| {
            const style = span.style | self.font;
            const offset = @intFromPtr(span.text.ptr) - @intFromPtr(line.rest.ptr);
            var start: usize = 0;
            while (start < span.text.len) {
                var at = start;
                while (at < span.text.len and std.ascii.isWhitespace(span.text[at])) at += 1;
                var end = at;
                while (end < span.text.len and !std.ascii.isWhitespace(span.text[end])) end += 1;
                if (end > at and width > 0 and width + metrics.width(span.text[start..end], self.size, style) > limit) {
                    self.pending = .{
                        .rest = line.rest[offset + at ..],
                        .rich = self.rich,
                        .style = span.style,
                        .literal_prefix = span.text.len - at,
                    };
                    line.stop = line.rest.len - last;
                    return line;
                }
                if (end > at) last = offset + end;
                var next_start = end;
                while (next_start < span.text.len and std.ascii.isWhitespace(span.text[next_start])) next_start += 1;
                width += metrics.width(span.text[start..next_start], self.size, style);
                start = next_start;
            }
        }
        return line;
    }
};

pub const Size = struct { placed: ?*const markup.Label = null, w: f64 = 0, h: f64 = 0, lh: f64 = 0, count: usize = 0, shared: u8 = 0, styled: bool = false };

pub fn prepareMarkup(host: *markup.Host, raw: Text, size: f64) !?*const Size {
    const result = try markup.prepare(host, raw, size) orelse return null;
    const label = try host.allocator.create(markup.Label);
    label.* = result;
    const measured = try host.allocator.create(Size);
    measured.* = .{ .placed = label, .w = label.width, .h = label.height, .count = 1, .lh = label.height };
    return measured;
}

pub fn measure(raw: Text, size: f64) Size {
    return measureStyled(raw, size, 0);
}
pub fn measureStyled(raw: Text, size: f64, font: u8) Size {
    return measureLines(raw, size, font, true);
}

// Pele measures complete spans before considering word breaks. Reuse that result
// through routing and SVG output when the host's measurements fit.
pub fn prepare(a: std.mem.Allocator, raw: Text, size: f64, font: u8) !?*const Size {
    if (raw.len == 0) return null;
    const result = measureLines(raw, size, font, false);
    if (result.w > (metrics.labelWrap() orelse metrics.flowchartWrap())) return null;
    const saved = try a.create(Size);
    saved.* = result;
    return saved;
}

fn measureLines(raw: Text, size: f64, font: u8, wrap: bool) Size {
    if (raw.len == 0) return .{};
    var lines = Lines.init(raw, size);
    lines.wrap = wrap;
    lines.font = font;
    var m = Size{ .shared = 3 };
    while (lines.next()) |line| {
        var spans = line;
        var w: f64 = 0;
        while (spans.next()) |span| {
            m.shared &= span.style;
            m.styled = m.styled or span.style != 0;
            w += metrics.width(span.text, size, span.style | font);
        }
        if (line.rest.len == 0) m.shared = 0;
        m.w = @max(m.w, w);
        m.count += 1;
    }
    m.lh = @round(size * @as(f64, if (m.count == 1) 1.5 else 1.3));
    m.h = m.lh * @as(f64, @floatFromInt(m.count));
    return m;
}

fn attrs(out: *Writer, style: u8) !void {
    if (style & 1 != 0) try out.writeAll(" font-weight=\"var(--_w)\"");
    if (style & 2 != 0) try out.writeAll(" font-style=\"italic\"");
}

pub fn draw(out: *Writer, raw: Text, size: f64, x: f64, y: f64, attributes: Text) !void {
    return drawMeasured(out, raw, size, x, y, attributes, null);
}

pub fn drawMeasured(out: *Writer, raw: Text, size: f64, x: f64, y: f64, attributes: Text, saved: ?*const Size) !void {
    if (raw.len == 0) return;
    if (saved) |value| if (value.placed) |placed| return placed.draw(out, size, x, y, attributes);
    try out.writeAll("<text");
    try out.writeAll(attributes);
    try finishLabel(out, raw, size, x, y, 0, saved);
}

pub fn finishLabel(out: *Writer, raw: Text, size: f64, x: f64, y: f64, font: u8, saved: ?*const Size) !void {
    const m = if (saved) |value| value.* else measureStyled(raw, size, font);
    var lines = Lines.init(raw, size);
    lines.font = font;
    lines.wrap = saved == null;
    var baseline = y - m.h / 2 + m.lh / 2 + size * 0.35;
    const plain = m.count == 1 and font == 0 and !m.styled and std.mem.trim(u8, raw, " \t").len != 0;
    if (plain) {
        try svg.coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, baseline });
        var spans = lines.next().?;
        while (spans.next()) |span| try svg.escape(out, span.text);
    } else {
        try attrs(out, m.shared | font);
        try out.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        while (lines.next()) |line| {
            var spans = line;
            if (spans.rest.len == 0) spans.rest = " ";
            var first = true;
            while (spans.next()) |span| {
                try out.writeAll("<tspan");
                if (first) try svg.coords(out, " x=\"#\" y=\"#\"", .{ x, baseline });
                first = false;
                try attrs(out, span.style & ~(m.shared | font));
                try out.writeByte('>');
                try svg.escape(out, span.text);
                try out.writeAll("</tspan>");
            }
            baseline += m.lh;
        }
    }
    try out.writeAll("</text>");
}

pub fn withoutIcons(a: std.mem.Allocator, text: Text) !Text {
    if (std.mem.find(u8, text, ":fa-") == null) return text;
    var bytes: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (markup.iconEnd(text[i..])) |end| {
            i += end;
            if (i < text.len and text[i] == ' ') i += 1;
            continue;
        }
        try bytes.append(a, text[i]);
        i += 1;
    }
    const result = std.mem.trim(u8, bytes.items, " \t");
    return if (result.len == 0) " " else result;
}

test "adaptive plain labels balance words and preserve identifier separators and hard breaks" {
    const scope = metrics.useMeasurer(.{ .label_wrap = 23, .width = struct {
        fn width(_: ?*anyopaque, text: Text, _: f64, font: u8) f64 {
            const len: f64 = @floatFromInt(text.len);
            return switch (font) {
                1 => len * 2,
                2 => len / 2,
                else => len,
            };
        }
    }.width });
    defer scope.restore();
    const raw = "Security agent verifies health\n\nalpha_beta.gamma/delta-epsilon";
    try std.testing.expect(try prepare(std.testing.allocator, raw, 16, 0) == null);
    var lines = Lines.init(raw, 16);
    for ([_]Text{ "Security agent", "verifies health", "", "alpha_beta.gamma/", "delta-epsilon" }) |expected| {
        try std.testing.expectEqualStrings(expected, lines.next().?.rest);
    }
    try std.testing.expect(lines.next() == null);
    const styled = measureStyled("alpha_beta.gamma/delta-epsilon", 16, 1);
    try std.testing.expect(styled.w <= 23);
    try std.testing.expectEqual(4, styled.count);
    try std.testing.expectEqual(1, measureStyled("----------------------------------------", 16, 2).count);
    var spaced = Lines.init("\nSecurity  agent verifies  health\n", 16);
    for ([_]Text{ "", "Security  agent", "verifies  health", "" }) |expected| {
        try std.testing.expectEqualStrings(expected, spaced.next().?.rest);
    }
    try std.testing.expect(spaced.next() == null);
    try std.testing.expectEqual(1, measureStyled("short_name", 16, 1).count);
    const rich = measure("`**short_name**`", 16);
    try std.testing.expectEqual(1, rich.count);
    try std.testing.expectEqual(1, rich.shared);
    var buffer: [1024]u8 = undefined;
    var out = Writer.fixed(&buffer);
    try draw(&out, raw, 16, 0, 0, "");
    try std.testing.expect(std.mem.find(u8, out.buffered(), ">Security agent</tspan>") != null);
    try std.testing.expect(std.mem.find(u8, out.buffered(), ">verifies health</tspan>") != null);
}
