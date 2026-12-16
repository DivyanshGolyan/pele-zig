const std = @import("std");
const bad = error.UnsupportedShape;
pub const Point = struct { x: f64, y: f64, move: bool = false };
fn xy(x: f64, y: f64) Point {
    return .{ .x = x, .y = y };
}

const Reader = struct {
    data: []const u8,
    fn skip(self: *Reader) void {
        self.data = std.mem.trimStart(u8, self.data, " \t\r\n,");
    }
    fn flag(self: *Reader) !bool {
        self.skip();
        if (self.data.len == 0) return bad;
        const c = self.data[0];
        self.data = self.data[1..];
        return switch (c) {
            '0' => false,
            '1' => true,
            else => bad,
        };
    }
    fn number(self: *Reader) !f64 {
        self.skip();
        const s = self.data;
        var i: usize = 0;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        if (i < s.len and s[i] == '.') {
            i += 1;
            while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        }
        if (i < s.len and (s[i] == 'E' or s[i] == 'e')) {
            i += 1;
            if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
            while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        }
        const n = std.fmt.parseFloat(f64, s[0..i]) catch return bad;
        if (!std.math.isFinite(n)) return bad;
        self.data = s[i..];
        return n;
    }
    fn pair(self: *Reader, base: Point) !Point {
        const x = try self.number();
        return xy(base.x + x, base.y + try self.number());
    }
};

const Output = struct {
    points: []Point,
    len: usize = 0,
    fn push(self: *Output, p: Point) !void {
        if (self.len == self.points.len or !std.math.isFinite(p.x) or !std.math.isFinite(p.y)) return bad;
        self.points[self.len] = p;
        self.len += 1;
    }
    // Linear interpolation error is bounded by max |p''| / (8 * segments²).
    fn segments(self: Output, acceleration: f64) !usize {
        const count = @ceil(@sqrt(acceleration / (8 * 0.1)));
        if (!std.math.isFinite(count) or count > @as(f64, @floatFromInt(self.points.len - self.len))) return bad;
        return @max(1, @as(usize, @intFromFloat(count)));
    }
    fn bend(a: Point, b: Point, c: Point) f64 {
        const x = a.x - 2 * b.x + c.x;
        const y = a.y - 2 * b.y + c.y;
        return @sqrt(x * x + y * y);
    }
    fn cubic(self: *Output, a: Point, b: Point, c: Point, d: Point) !void {
        const n = try self.segments(6 * @max(bend(a, b, c), bend(b, c, d)));
        for (1..n) |i| {
            const t = @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
            const u = 1 - t;
            try self.push(xy(u * u * u * a.x + 3 * u * u * t * b.x + 3 * u * t * t * c.x + t * t * t * d.x, u * u * u * a.y + 3 * u * u * t * b.y + 3 * u * t * t * c.y + t * t * t * d.y));
        }
        try self.push(d);
    }
    fn arc(self: *Output, a: Point, b: Point, r: Point, angle: f64, large: bool, sweep: bool) !void {
        if (a.x == b.x and a.y == b.y) return;
        var rx = @abs(r.x);
        var ry = @abs(r.y);
        if (rx == 0 or ry == 0) return self.push(b);
        const phi = @mod(angle, 360.0) * (std.math.pi / 180.0);
        const co = @cos(phi);
        const si = @sin(phi);
        const dx = (a.x - b.x) / 2;
        const dy = (a.y - b.y) / 2;
        // Transform the endpoints to opposite offsets about their midpoint on a unit circle.
        var x = (co * dx + si * dy) / rx;
        var y = (co * dy - si * dx) / ry;
        var square = x * x + y * y;
        if (square > 1) {
            const scale = @sqrt(square);
            rx *= scale;
            ry *= scale;
            x /= scale;
            y /= scale;
            square = 1;
        }
        const k = if (large == sweep) -@sqrt((1 - square) / square) else @sqrt((1 - square) / square);
        const cx = k * y;
        const cy = -k * x;
        const start = std.math.atan2(y - cy, x - cx);
        var delta = std.math.atan2(-y - cy, -x - cx) - start;
        if (sweep and delta < 0) delta += 2 * std.math.pi;
        if (!sweep and delta > 0) delta -= 2 * std.math.pi;
        const n = try self.segments(@max(rx, ry) * delta * delta);
        for (1..n) |i| {
            const t = start + delta * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n));
            const px = rx * (cx + @cos(t));
            const py = ry * (cy + @sin(t));
            try self.push(xy((a.x + b.x) / 2 + co * px - si * py, (a.y + b.y) / 2 + si * px + co * py));
        }
        try self.push(b);
    }
};

pub fn parse(d: []const u8, buffer: []Point) ![]Point {
    var input = Reader{ .data = d };
    var out = Output{ .points = buffer };
    const zero = xy(0, 0);
    var current = zero;
    var start = zero;
    var control = zero;
    var cmd: u8 = 0;
    var previous: u8 = 0;
    while (true) {
        input.skip();
        if (input.data.len == 0) break;
        if (std.ascii.isAlphabetic(input.data[0])) {
            cmd = input.data[0];
            input.data = input.data[1..];
        }
        const op = std.ascii.toUpper(cmd);
        const base = if (std.ascii.isLower(cmd)) current else zero;
        if (out.len == 0 and op != 'M') return bad;
        const reflected = xy(2 * current.x - control.x, 2 * current.y - control.y);
        switch (op) {
            'M' => {
                start = try input.pair(base);
                try out.push(.{ .x = start.x, .y = start.y, .move = true });
                cmd = if (cmd == 'm') 'l' else 'L';
            },
            'L' => try out.push(try input.pair(base)),
            'H' => try out.push(xy(base.x + try input.number(), current.y)),
            'V' => try out.push(xy(current.x, base.y + try input.number())),
            'Z' => {
                try out.push(start);
                cmd = 0;
            },
            'C', 'S' => {
                const first = if (op == 'C') try input.pair(base) else if (previous == 'C' or previous == 'S') reflected else current;
                control = try input.pair(base);
                try out.cubic(current, first, control, try input.pair(base));
            },
            'Q', 'T' => {
                control = if (op == 'Q') try input.pair(base) else if (previous == 'Q' or previous == 'T') reflected else current;
                const end = try input.pair(base);
                const first = xy((current.x + 2 * control.x) / 3, (current.y + 2 * control.y) / 3);
                const last = xy((end.x + 2 * control.x) / 3, (end.y + 2 * control.y) / 3);
                try out.cubic(current, first, last, end);
            },
            'A' => {
                const r = try input.pair(zero);
                const angle = try input.number();
                const large = try input.flag();
                const sweep = try input.flag();
                try out.arc(current, try input.pair(base), r, angle, large, sweep);
            },
            else => return bad,
        }
        current = buffer[out.len - 1];
        previous = op;
    }
    return buffer[0..out.len];
}

test "relative segments, implicit lines and closure" {
    var buf: [8]Point = undefined;
    const p = try parse("m1e1-2 3.5.5h-2v3zm2 1", &buf);
    try std.testing.expectEqualSlices(Point, &.{ .{ .x = 10, .y = -2, .move = true }, xy(13.5, -1.5), xy(11.5, -1.5), xy(11.5, 1.5), xy(10, -2), .{ .x = 12, .y = -1, .move = true } }, p);
    try std.testing.expectError(bad, parse("M0 0Z", buf[0..1]));
    try std.testing.expectError(bad, parse("M0 0X", &buf));
    try std.testing.expectError(bad, parse("M0 0Q1", &buf));
}

test "compact arc flags and corrected radii" {
    var buf: [100]Point = undefined;
    const p = try parse("M0 0a1 1 0 0120 0", &buf);
    try std.testing.expectEqual(xy(20, 0), p[p.len - 1]);
    try std.testing.expectApproxEqAbs(@as(f64, -10), p[p.len / 2].y, 0.1);
}

test "smooth curves reflect the previous control" {
    var a: [256]Point = undefined;
    var b: [256]Point = undefined;
    const smooth = try parse("M0 0q5 10 10 0t10 0c1 2 3 4 5 6s8 9 10 11", &a);
    const explicit = try parse("M0 0Q5 10 10 0 15 -10 20 0C21 2 23 4 25 6 27 8 33 15 35 17", &b);
    try std.testing.expectEqualSlices(Point, explicit, smooth);
    try std.testing.expectEqual(xy(35, 17), smooth[smooth.len - 1]);
}
