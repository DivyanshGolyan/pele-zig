const std = @import("std");
const coords = @import("svg.zig").coords;
const inf = std.math.inf(f64);
pub const V = @Vector(2, f64);
pub fn scale(p: V, s: f64) V {
    return p * @as(V, @splat(s));
}

fn sign(x: f64) f64 {
    return if (x < 0) -1 else if (x > 0) 1 else 0;
}

fn unit(p: V) V {
    const l = @sqrt(p[0] * p[0] + p[1] * p[1]);
    return if (l == 0) p else p / @as(V, @splat(l));
}

fn normal(p: V) V {
    return .{ -p[1], p[0] };
}

fn direction(p: V) V {
    return .{ sign(p[0]), sign(p[1]) };
}

fn interpolate(a: V, b: V, t: f64) V {
    return a + scale(b - a, @min(1, t));
}

pub const Form = enum { rect, person, cyl, queue };
pub const Box = struct {
    x: f64 = 0,
    y: f64 = 0,
    w: f64 = 0,
    h: f64 = 0,
    form: Form = .rect,
    fn pos(b: Box) V {
        return .{ b.x, b.y };
    }

    fn size(b: Box) V {
        return .{ b.w, b.h };
    }

    fn center(b: Box) V {
        return b.pos() + scale(b.size(), 0.5);
    }

    pub fn rect(b: Box) Rect {
        return .{ .lo = b.pos(), .hi = b.pos() + b.size() };
    }

    fn contains(b: Box, c: Box) bool {
        return @reduce(.And, b.pos() <= c.pos()) and @reduce(.And, b.rect().hi >= c.rect().hi);
    }

    fn hit(b: Box, p: V, q: V) f64 {
        var r = b.rect();
        const mid = b.center();
        switch (b.form) {
            .rect => return r.hit(p, q),
            .person => {
                r.lo[1] += 26;
                return @min(r.hit(p, q), ellipse(.{ mid[0], b.y + 14 }, .{ 13, 13 }, p, q));
            },
            .cyl, .queue => {
                const axis: usize = if (b.form == .cyl) 1 else 0;
                set(&r.lo, axis, component(r.lo, axis) + 12);
                set(&r.hi, axis, component(r.hi, axis) - 12);
                var radii = scale(b.size(), 0.5);
                set(&radii, axis, 12);
                var a = mid;
                var c = mid;
                set(&a, axis, component(r.lo, axis));
                set(&c, axis, component(r.hi, axis));
                return @min(r.hit(p, q), ellipse(a, radii, p, q), ellipse(c, radii, p, q));
            },
        }
    }
};
fn ellipse(center: V, radii: V, p: V, q: V) f64 {
    const u = (q - p) / radii;
    const v = (p - center) / radii;
    const a = @reduce(.Add, u * u);
    const b = 2 * @reduce(.Add, u * v);
    const c = @reduce(.Add, v * v) - 1;
    const disc = b * b - 4 * a * c;
    if (a == 0 or disc < 0) return inf;
    const t = (-b - @sqrt(disc)) / (2 * a);
    return if (t >= 0 and t <= 1) t else if (c <= 0) 0 else inf;
}

pub const Rect = struct {
    lo: V,
    hi: V,
    fn hit(r: Rect, p: V, q: V) f64 {
        var enter: f64 = 0;
        var leave: f64 = 1;
        inline for (0..2) |i| {
            const d = component(q, i) - component(p, i);
            if (d == 0) {
                if (component(p, i) < component(r.lo, i) or component(p, i) > component(r.hi, i)) return inf;
            } else {
                const a = (component(r.lo, i) - component(p, i)) / d;
                const b = (component(r.hi, i) - component(p, i)) / d;
                enter = @max(enter, @min(a, b));
                leave = @min(leave, @max(a, b));
            }
        }
        return if (enter <= leave) enter else inf;
    }

    pub fn crosses(r: Rect, pts: []const V) bool {
        if (pts.len == 0) return false;
        for (pts[0 .. pts.len - 1], pts[1..]) |p, q| if (r.hit(p, q) <= 1) return true;
        return false;
    }
};
fn connect(a: *Box, b: *Box, reverse: bool) [2]V {
    const down = a.contains(b.*);
    if (down or b.contains(a.*)) {
        const outer = if (down) a else b;
        const inner = if (down) b else a;
        const low = inner.pos() - outer.pos();
        const high = outer.rect().hi - inner.rect().hi;
        const least = @min(low[0], low[1], high[0], high[1]);
        var o = inner.center();
        if (least == low[0]) o[0] = outer.x else if (least == high[0]) o[0] = outer.x + outer.w else if (least == high[1]) o[1] = outer.y + outer.h else o[1] = outer.y;
        const m = interpolate(o, inner.center(), inner.hit(o, inner.center()));
        return if (down) .{ o, m } else .{ m, o };
    }
    var p = a.center();
    var q = b.center();
    const lo = @max(a.pos(), b.pos());
    const hi = @min(a.rect().hi, b.rect().hi);
    if (lo[0] < hi[0]) {
        p[0] = (lo[0] + hi[0]) / 2;
        q[0] = p[0];
    } else if (lo[1] < hi[1]) {
        p[1] = (lo[1] + hi[1]) / 2;
        q[1] = p[1];
    }
    if (reverse) {
        const delta = scale(normal(unit(q - p)), 7);
        p += delta;
        q += delta;
    }
    if (a.hit(q, p) > 1 or b.hit(p, q) > 1) {
        p = a.center();
        q = b.center();
    }
    return .{ interpolate(q, p, a.hit(q, p)), interpolate(p, q, b.hit(p, q)) };
}

pub const Route = struct {
    s: V,
    e: V,
    sd: V,
    ed: V,
    from: V,
    to: V,
    n: V = .{ 0, 0 },
    room: f64 = 160,
    lean: bool = false,
    kind: enum { loop, line, bend },
    pub fn crosses(r: Route, rect: Rect) bool {
        return switch (r.kind) {
            .loop => false,
            .line => rect.crosses(&.{ r.s, r.e }),
            .bend => rect.crosses(&.{ r.s, r.from, r.to, r.e }),
        };
    }

    pub fn path(r: Route, o: *std.Io.Writer, start: bool, end: bool) !void {
        const s = r.s - scale(r.sd, if (start) 7 else 0);
        const e = r.e - scale(r.ed, if (end) 7 else 0);
        try coords(o, "M#,#", .{ s[0], s[1] });
        switch (r.kind) {
            .line => try coords(o, "L#,#", .{ e[0], e[1] }),
            .loop => try coords(o, "C#,# #,# #,#", .{ r.s[0] + 28, r.s[1] - 10, r.e[0] + 28, r.e[1] + 10, e[0], e[1] }),
            .bend => {
                const pts = [_]V{ r.s, r.from, r.to, r.e };
                for (1..3) |i| {
                    const p = pts[i];
                    const before = p - pts[i - 1];
                    const after = pts[i + 1] - p;
                    const radius = @min(8, @abs(before[0] + before[1]) / 2, @abs(after[0] + after[1]) / 2);
                    const x = p - scale(direction(before), radius);
                    const y = p + scale(direction(after), radius);
                    if (before[0] != 0) try coords(o, "H#", .{x[0]}) else try coords(o, "V#", .{x[1]});
                    try coords(o, "Q#,# #,#", .{ p[0], p[1], y[0], y[1] });
                }
                if (r.ed[0] != 0) try coords(o, "H#", .{e[0]}) else try coords(o, "V#", .{e[1]});
            },
        }
    }
};
// Axis 0 fixes x for a vertical segment. Axis 1 fixes y for a horizontal segment.
const Lane = struct {
    axis: usize,
    at: f64,
    lo: f64,
    hi: f64,
    frame: bool = false,
    fn segment(p: V, q: V) Lane {
        const axis: usize = if (p[0] == q[0]) 0 else 1;
        const j = 1 - axis;
        return .{ .axis = axis, .at = component(q, axis), .lo = @min(component(p, j), component(q, j)), .hi = @max(component(p, j), component(q, j)) };
    }
};
const Port = struct { box: *Box, axis: usize, forward: bool, at: f64 };
const offsets = [_]f64{ 0, 1, -1, 2, -2, 3, -3, 4, -4 };
const Ports = struct { items: [4]f64 = undefined, len: usize = 0 };
const Bend = struct {
    points: [4]V,
    axis: usize,
    forward: bool,
    elbow: bool,
    cost: f64 = 0,
    outside: bool = false,
    fn init(a: *Box, b: *Box, i: usize, forward: bool, elbow: bool, lane: f64, u: f64, v: f64) Bend {
        const j = 1 - i;
        var p = a.center();
        var q = b.center();
        set(&p, j, u);
        set(&q, j, v);
        var x = p;
        var y = q;
        set(&x, i, lane);
        set(&y, i, lane);
        return .{ .points = .{ interpolate(x, p, a.hit(x, p)), x, y, interpolate(y, q, b.hit(y, q)) }, .axis = i, .forward = forward, .elbow = elbow };
    }
};
pub const Router = struct {
    a: std.mem.Allocator,
    nodes: []*Box,
    lanes: std.ArrayList(Lane) = .empty,
    used: std.ArrayList(Port) = .empty,
    pub fn frame(self: *Router, b: Box) !void {
        for (0..2) |i| for ([_]f64{ component(b.pos(), i), component(b.rect().hi, i) }) |at| try self.lanes.append(self.a, .{ .axis = i, .at = at, .lo = component(b.pos(), 1 - i), .hi = component(b.rect().hi, 1 - i), .frame = true });
    }

    fn free(self: *Router, l: Lane) bool {
        for (self.lanes.items) |s| if (s.axis == l.axis and @abs(s.at - l.at) < @as(f64, if (s.frame) 3 else 6) and s.lo < l.hi and s.hi > l.lo) return false;
        return true;
    }

    fn crossings(self: *Router, pts: [4]V) f64 {
        var n: f64 = 0;
        for (0..3) |i| {
            const l = Lane.segment(pts[i], pts[i + 1]);
            for (self.lanes.items) |s| {
                if (!s.frame and s.axis != l.axis and s.at > l.lo and s.at < l.hi and s.lo < l.at and s.hi > l.at) n += 1;
            }
        }
        return n;
    }

    fn clear(self: *Router, a: *Box, b: *Box, pts: []const V) bool {
        for (self.nodes) |c| if (c != a and c != b and c.rect().crosses(pts)) return false;
        return true;
    }

    fn ports(self: *Router, b: *Box, i: usize, forward: bool, towards: f64) Ports {
        const j = 1 - i;
        const want = component(b.center(), j) + towards * component(b.size(), j) / 4;
        var out = Ports{};
        next: for (offsets) |k| {
            const at = want + k * 12;
            if (at < component(b.pos(), j) + 8 or at > component(b.rect().hi, j) - 8) continue;
            for (self.used.items) |p| if (p.box == b and p.axis == i and p.forward == forward and @abs(p.at - at) < 12) continue :next;
            out.items[out.len] = at;
            out.len += 1;
            if (out.len == 4) break;
        }
        if (out.len == 0) {
            out.items[0] = want;
            out.len = 1;
        }
        return out;
    }

    fn elbow(self: *Router, a: *Box, b: *Box) ?Bend {
        var best: ?Bend = null;
        for (0..2) |i| {
            const j = 1 - i;
            const forward = component(b.center(), i) > component(a.center(), i);
            const lo = if (forward) component(a.rect().hi, i) else component(b.rect().hi, i);
            const hi = if (forward) component(b.pos(), i) else component(a.pos(), i);
            if (hi - lo < 12) continue;
            const towards = sign(component(b.center(), j) - component(a.center(), j));
            const u = self.ports(a, i, forward, towards);
            const v = self.ports(b, i, !forward, -towards);
            search: for (u.items[0..u.len]) |x| {
                for (v.items[0..v.len]) |y| {
                    next: for (offsets) |k| {
                        const lane = (lo + hi) / 2 + k * @max(7, (hi - lo) / 4);
                        if (lane < lo + 6 or lane > hi - 6) continue;
                        var way = Bend.init(a, b, i, forward, true, lane, x, y);
                        const pts = way.points;
                        if (!self.clear(a, b, &pts)) continue;
                        way.cost = self.crossings(pts) * 1e6;
                        for (0..3) |idx| {
                            const l = Lane.segment(pts[idx], pts[idx + 1]);
                            if (!self.free(l)) continue :next;
                            way.cost += l.hi - l.lo;
                        }
                        if (best == null or way.cost < best.?.cost) {
                            best = way;
                            break :search;
                        }
                    }
                }
            }
        }
        return best;
    }

    fn around(self: *Router, a: *Box, b: *Box, line: [2]V, i: usize, forward: bool) Bend {
        const j = 1 - i;
        const lo = @min(component(a.pos(), j), component(b.pos(), j));
        const hi = @max(component(a.rect().hi, j), component(b.rect().hi, j));
        var lane = if (forward) @max(component(a.rect().hi, i), component(b.rect().hi, i)) else @min(component(a.pos(), i), component(b.pos(), i));
        for (self.nodes) |c| {
            if (c != a and c != b and c.rect().crosses(&line)) lane = if (forward) @max(lane, component(c.rect().hi, i)) else @min(lane, component(c.pos(), i));
        }
        var outside = true;
        for (self.nodes) |c| {
            if (c == a or c == b or component(c.pos(), j) >= hi or component(c.rect().hi, j) <= lo) continue;
            if (if (forward) component(c.rect().hi, i) > lane else component(c.pos(), i) < lane) outside = false;
        }
        const towards = sign(component(b.center(), j) - component(a.center(), j));
        const x = self.ports(a, i, forward, towards).items[0];
        const y = self.ports(b, i, forward, -towards).items[0];
        const delta: f64 = if (forward) 1 else -1;
        var way: Bend = undefined;
        var step: f64 = 5;
        for (0..5) |k| {
            const f: f64 = @floatFromInt(k);
            const at = lane + delta * (20 + 7 * f);
            const trial = Bend.init(a, b, i, forward, false, at, x, y);
            if (k == 0) way = trial;
            if (!self.clear(a, b, &trial.points)) continue;
            way = trial;
            if (self.free(.{ .axis = i, .at = at, .lo = @min(x, y), .hi = @max(x, y) })) {
                step = f;
                break;
            }
        }
        way.cost = self.crossings(way.points) * 8 + step;
        way.outside = outside;
        return way;
    }

    fn take(self: *Router, a: *Box, b: *Box, way: Bend) !Route {
        const p = way.points;
        for (0..3) |k| try self.lanes.append(self.a, Lane.segment(p[k], p[k + 1]));
        const i = way.axis;
        try self.used.append(self.a, .{ .box = a, .axis = i, .forward = way.forward, .at = component(p[0], 1 - i) });
        try self.used.append(self.a, .{ .box = b, .axis = i, .forward = way.forward != way.elbow, .at = component(p[3], 1 - i) });
        const lean = i == 0 and !way.elbow;
        return .{ .kind = .bend, .s = p[0], .e = p[3], .sd = direction(p[0] - p[1]), .ed = direction(p[3] - p[2]), .from = p[1], .to = p[2], .room = if (i == 0) 88 else 160, .lean = lean, .n = .{ if (!lean) 0 else if (way.forward) 1 else -1, 0 } };
    }

    pub fn route(self: *Router, a: *Box, b: *Box, reverse: bool) !Route {
        if (a == b) {
            const x = a.x + a.w;
            const y = a.center()[1];
            return .{ .kind = .loop, .s = .{ x, y - 10 }, .e = .{ x, y + 10 }, .sd = unit(.{ -28, 10 }), .ed = unit(.{ -28, -10 }), .from = .{ x + 32, y }, .to = .{ x + 32, y }, .n = .{ 1, 0 }, .room = 64 };
        }
        const line = connect(a, b, reverse);
        const s = line[0];
        const e = line[1];
        const straight = s[0] == e[0] or s[1] == e[1];
        if (!a.contains(b.*) and !b.contains(a.*) and !self.clear(a, b, &line)) {
            if (straight) {
                const i: usize = if (s[0] == e[0]) 0 else 1;
                const forward = if (i == 0) e[1] > s[1] else e[0] < s[0];
                const first = self.around(a, b, line, i, forward);
                const other = self.around(a, b, line, i, !forward);
                const use = if (first.outside != other.outside) other.outside else other.cost < first.cost;
                return self.take(a, b, if (use) other else first);
            }
            if (self.elbow(a, b)) |way| return self.take(a, b, way);
        }
        if (straight) try self.lanes.append(self.a, Lane.segment(s, e));
        const d = unit(e - s);
        return .{ .kind = .line, .s = s, .e = e, .sd = -d, .ed = d, .from = s, .to = e, .n = if (reverse) normal(d) else .{ 0, 0 }, .room = if (@abs(d[0]) > @abs(d[1])) 88 else 160 };
    }
};

fn component(v: V, i: usize) f64 {
    return if (i == 0) v[0] else v[1];
}

fn set(v: *V, i: usize, x: f64) void {
    if (i == 0) v[0] = x else v[1] = x;
}
