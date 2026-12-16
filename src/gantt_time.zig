const std = @import("std");
const S = []const u8;
const A = std.mem.Allocator;
const bad = error.UnsupportedSyntax;
const names = [_]S{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" };
const months = [_]S{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
pub const day = 86400000;
pub const limit = 8640000000000000;
pub fn f(n: anytype) f64 {
    return @floatFromInt(n);
}

pub fn weekday(t: i64) usize {
    return @intCast(@mod(@divFloor(t, day) + 4, 7));
}

pub fn weekIndex(s: S) ?usize {
    for (names, 0..) |name, i| if (std.ascii.eqlIgnoreCase(s, name)) return i;
    return null;
}

pub fn midnight(t: i64) i64 {
    return t - @mod(t, day);
}

fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}
// March-based years keep leap days at the end of each Gregorian cycle.
fn stamp(year: i64, m: i64, d: i64) i64 {
    const y = year - @as(i64, @intFromBool(m <= 2));
    return (365 * y + @divFloor(y, 4) - @divFloor(y, 100) + @divFloor(y, 400) + @divFloor(153 * @mod(m - 3, 12) + 2, 5) + d - 719469) * day;
}

const Date = struct { y: i64, m: i64, d: i64 };
fn civil(t: i64) Date {
    const n = @divFloor(t, day) + 719468;
    const z = @mod(n, 146097);
    const y = @divFloor(z - @divFloor(z, 1460) + @divFloor(z, 36524) - @divFloor(z, 146096), 365);
    const doy = z - 365 * y - @divFloor(y, 4) + @divFloor(y, 100);
    const m = @divFloor(5 * doy + 2, 153);
    return .{ .y = @divFloor(n, 146097) * 400 + y + @as(i64, @intFromBool(m >= 10)), .m = @mod(m + 2, 12) + 1, .d = doy - @divFloor(153 * m + 2, 5) + 1 };
}

pub fn addMonths(t: i64, n: i64) i64 {
    const c = civil(t);
    const index = c.m - 1 + n;
    const y = c.y + @divFloor(index, 12);
    const m = @mod(index, 12) + 1;
    return @min(stamp(y, m, c.d), stamp(y, m + 1, 1) - day) + @mod(t, day);
}

fn digits(s: S) usize {
    for (s, 0..) |ch, i| if (!std.ascii.isDigit(ch)) return i;
    return s.len;
}

pub fn parse(input: S, fmt: S, now: i64) ?i64 {
    if (input.len == 0 or fmt.len == 0) return null;
    if (eq(fmt, "X") or eq(fmt, "x")) {
        const n = std.fmt.parseInt(i64, input, 10) catch return null;
        const val = std.math.mul(i64, n, if (fmt[0] == 'X') @as(i64, 1000) else 1) catch return null;
        return if (@abs(val) <= limit) val else null;
    }
    var s = input;
    var i: usize = 0;
    var year: ?i64 = null;
    var month: ?i64 = null;
    var date: ?i64 = null;
    var h: i64 = 0;
    var m: i64 = 0;
    var sec: i64 = 0;
    var ms: i64 = 0;
    var pm: ?bool = null;
    while (i < fmt.len) {
        const ch = fmt[i];
        var len: usize = 1;
        while (i + len < fmt.len and fmt[i + len] == ch) len += 1;
        i += len;
        if (ch == '[') {
            const end = std.mem.findScalarPos(u8, fmt, i, ']') orelse return null;
            const lit = fmt[i..end];
            if (!std.mem.startsWith(u8, s, lit)) return null;
            s = s[lit.len..];
            i = end + 1;
            continue;
        }
        if (ch == 'Z') {
            const zone: S = if (len == 1) "+00:00" else "+0000";
            if (!std.mem.startsWith(u8, s, zone)) return null;
            s = s[zone.len..];
            continue;
        }
        if (ch == 'A' or ch == 'a') {
            if (s.len < 2 or (!std.ascii.eqlIgnoreCase(s[0..2], "am") and !std.ascii.eqlIgnoreCase(s[0..2], "pm"))) return null;
            pm = std.ascii.toLower(s[0]) == 'p';
            s = s[2..];
            continue;
        }
        if (ch == 'M' and len >= 3) {
            for (months, 1..) |name, j| {
                const text = if (len == 3) name[0..3] else name;
                if (std.mem.startsWith(u8, s, text)) {
                    month = @intCast(j);
                    s = s[text.len..];
                    break;
                }
            } else return null;
            continue;
        }
        if (std.mem.findScalar(u8, "YMDHhmsS", ch) == null) {
            if (!std.mem.startsWith(u8, s, fmt[i - len .. i])) return null;
            s = s[len..];
            continue;
        }
        const count = if (len == 1) @min(2, digits(s)) else len;
        if (count == 0 or count > 4 or s.len < count or digits(s[0..count]) != count) return null;
        const val = std.fmt.parseInt(i64, s[0..count], 10) catch return null;
        s = s[count..];
        switch (ch) {
            'Y' => year = if (len == 2) val + @as(i64, if (val > 68) 1900 else 2000) else val,
            'M' => month = val,
            'D' => date = val,
            'H', 'h' => h = val,
            'm' => m = val,
            's' => sec = val,
            'S' => ms = val,
            else => unreachable,
        }
    }
    if (pm) |p| h = @mod(h, 12) + @as(i64, if (p) 12 else 0);
    const today = civil(now);
    const y = year orelse today.y;
    const mo = month orelse if (year != null) @as(i64, 1) else today.m;
    const d = date orelse if (year != null or month != null) @as(i64, 1) else today.d;
    if (s.len != 0 or mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or m > 59 or sec > 59 or ms > 999) return null;
    const t = stamp(y, mo, d);
    if (civil(t).m != mo) return null;
    return t + ((h * 60 + m) * 60 + sec) * 1000 + ms;
}

pub fn isoStart(input: S, now: i64) ?i64 {
    const s = if (std.mem.endsWith(u8, input, "Z")) input[0 .. input.len - 1] else input;
    for ([_]S{
        "YYYY-MM-DD",
        "YYYY-MM-DD HH:mm",
        "YYYY-MM-DDTHH:mm",
        "YYYY-MM-DDTHH:mm:ss",
        "YYYY-MM-DD HH:mm:ss",
        "YYYY-MM-DDTHH:mm:ss.SSS",
        "YYYY-MM-DDTHH:mm:ssZ",
        "YYYY-MM",
        "YYYY",
    }) |fmt| {
        if (parse(s, fmt, now)) |value| return value;
    }
    return null;
}

pub fn duration(t: i64, s: S) !i64 {
    var i: usize = 0;
    while (i < s.len and (std.ascii.isDigit(s[i]) or s[i] == '.')) i += 1;
    if (i == 0 or i == s.len) return t;
    const amount = std.fmt.parseFloat(f64, s[0..i]) catch return bad;
    if (!std.math.isFinite(amount) or amount > limit) return bad;
    const unit = s[i..];
    if (eq(unit, "M") or eq(unit, "y")) {
        const n: i64 = @intFromFloat(amount);
        if (n > 3000000 or (unit[0] == 'y' and n > 250000)) return bad;
        return addMonths(t, if (unit[0] == 'M') n else n * 12);
    }
    const delta = if (eq(unit, "w")) @round(amount * 7) * day else if (eq(unit, "d")) @round(amount) * day else blk: {
        const factor: f64 = if (eq(unit, "h")) 3600000 else if (eq(unit, "m")) 60000 else if (eq(unit, "s")) 1000 else if (eq(unit, "ms")) 1 else return t;
        break :blk amount * factor;
    };
    if (delta > limit) return bad;
    return t + @as(i64, @intFromFloat(delta));
}

const Unit = enum { millisecond, second, minute, hour, day, week, month, year };
const sizes = [_]i64{ 1, 1000, 60000, 3600000, day, 7 * day, 30 * day, 365 * day };
const Interval = struct {
    unit: Unit,
    step: i64,
    week_start: i64 = 0,
    fn size(self: Interval) i64 {
        return sizes[@backingInt(self.unit)];
    }

    fn ceil(self: Interval, t: i64) i64 {
        const n = self.step;
        const c = civil(t);
        switch (self.unit) {
            .year => {
                const floor = stamp(c.y - @mod(c.y, n), 1, 1);
                return if (floor < t) addMonths(floor, n * 12) else floor;
            },
            .week => {
                const offset = @mod(4 - self.week_start, 7) * day;
                return t + @mod(-t - offset, n * 7 * day);
            },
            .millisecond => return t + @mod(-t, n),
            .month => {
                var v = stamp(c.y, c.m, 1);
                while (v < t or @mod(civil(v).m - 1, n) != 0) v = addMonths(v, 1);
                return v;
            },
            else => {
                const step_size = self.size();
                var v = t + @mod(-t, step_size);
                while (true) : (v += step_size) {
                    const field = if (self.unit == .day) civil(v).d - 1 else @mod(@divFloor(v, step_size), if (self.unit == .hour) @as(i64, 24) else 60);
                    if (@mod(field, n) == 0) return v;
                }
            },
        }
    }
};

fn nice(target: f64) i64 {
    if (target <= 1) return 1;
    const p = std.math.pow(f64, 10, @floor(@log10(target)));
    const r = target / p;
    return @intFromFloat(p * @as(f64, if (r >= @sqrt(50.0)) 10 else if (r >= @sqrt(10.0)) 5 else if (r >= @sqrt(2.0)) 2 else 1));
}

fn auto(target: f64) Interval {
    if (target < 1000) return .{ .unit = .millisecond, .step = nice(target) };
    var last = Interval{ .unit = .second, .step = 1 };
    const units = [_]Unit{ .second, .minute, .hour, .day, .week, .month, .year };
    const steps_by_unit = [_][]const i64{
        &.{ 1, 5, 15, 30 }, &.{ 1, 5, 15, 30 }, &.{ 1, 3, 6, 12 },
        &.{ 1, 2 },         &.{1},              &.{ 1, 3 },
        &.{1},
    };
    for (units, steps_by_unit) |u, steps| {
        for (steps) |n| {
            const cur = Interval{ .unit = u, .step = n };
            const span = f(n * cur.size());
            if (span > target) return if (target / f(last.size() * last.step) < span / target) last else cur;
            last = cur;
        }
    }
    return .{ .unit = .year, .step = nice(target / f(sizes[7])) };
}

fn range(a: A, start: i64, stop: i64, int: Interval, max: usize) !?[]const i64 {
    var list: std.ArrayList(i64) = .empty;
    var t = int.ceil(start);
    while (t <= stop) : (t = int.ceil(t + 1)) {
        if (list.items.len >= max) return null;
        try list.append(a, t);
    }
    return list.items;
}

pub fn ticks(a: A, start: i64, stop: i64, spec: S, week: S, count: f64, max: usize) ![]const i64 {
    const i = digits(spec);
    if (i != 0 and spec[0] != '0') {
        if (std.meta.stringToEnum(Unit, spec[i..])) |unit| {
            const n = std.fmt.parseInt(i64, spec[0..i], 10) catch return bad;
            if (unit != .year and n <= 10000000) {
                const int = Interval{ .unit = unit, .step = n, .week_start = @intCast(weekIndex(week) orelse 0) };
                if (f(stop - start) / f(int.size() * n) <= f(max)) if (try range(a, start, stop, int, max)) |r| return r;
            }
        }
    }
    return try range(a, start, stop, auto(f(stop - start) / count), @intFromFloat(count * 4 + 8)) orelse &.{};
}

pub fn format(a: A, t: i64, spec: S) !S {
    if (spec.len > 256) return bad;
    var buf: [4096]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    try writeDate(&w, t, spec);
    return a.dupe(u8, w.buffered());
}

fn writeDate(w: *std.Io.Writer, t: i64, spec: S) std.Io.Writer.Error!void {
    const c = civil(t);
    const wd: i64 = @intCast(weekday(t));
    const h = @divFloor(@mod(t, day), 3600000);
    const doy = @divFloor(midnight(t) - stamp(c.y, 1, 1), day);
    const thurs = midnight(t) + (3 - @mod(wd + 6, 7)) * day;
    const iso = civil(thurs).y;
    var i: usize = 0;
    while (i < spec.len) : (i += 1) {
        if (spec[i] != '%') {
            try w.writeByte(spec[i]);
            continue;
        }
        i += 1;
        if (i >= spec.len) break;
        var pad: u8 = if (spec[i] == 'e') ' ' else '0';
        if (std.mem.findScalar(u8, "-_0", spec[i]) != null) {
            pad = if (spec[i] == '-') 0 else if (spec[i] == '_') ' ' else '0';
            i += 1;
            if (i >= spec.len) break;
        }
        const ch = spec[i];
        const month = months[@intCast(c.m - 1)];
        const name = names[@intCast(wd)];
        switch (ch) {
            'a', 'A' => try w.writeAll(if (ch == 'a') name[0..3] else name),
            'b', 'B' => try w.writeAll(if (ch == 'b') month[0..3] else month),
            'p' => try w.writeAll(if (h >= 12) "PM" else "AM"),
            'Z' => try w.writeAll("+0000"),
            'c' => try writeDate(w, t, "%x, %X"),
            'x' => try writeDate(w, t, "%-m/%-d/%Y"),
            'X' => try writeDate(w, t, "%-I:%M:%S %p"),
            else => {
                const v: i64 = switch (ch) {
                    'd', 'e' => c.d,
                    'f', 'L' => @mod(t, 1000),
                    'g' => @mod(iso, 100),
                    'G' => @mod(iso, 10000),
                    'H' => h,
                    'I' => @mod(h + 11, 12) + 1,
                    'j' => doy + 1,
                    'm' => c.m,
                    'M' => @mod(@divFloor(t, 60000), 60),
                    'q' => @divFloor(c.m + 2, 3),
                    'Q' => t,
                    's' => @divFloor(t, 1000),
                    'S' => @mod(@divFloor(t, 1000), 60),
                    'u' => @mod(wd + 6, 7) + 1,
                    'w' => wd,
                    'U' => @divFloor(doy + 7 - wd, 7),
                    'W' => @divFloor(doy + 7 - @mod(wd + 6, 7), 7),
                    'V' => 1 + @divFloor(thurs - stamp(iso, 1, 1), 7 * day),
                    'y' => @mod(c.y, 100),
                    'Y' => @mod(c.y, 10000),
                    else => {
                        try w.writeByte(ch);
                        continue;
                    },
                };
                const width: usize = switch (ch) {
                    'Y', 'G' => 4,
                    'j', 'L', 'f' => 3,
                    'q', 'Q', 's', 'u', 'w' => 1,
                    else => 2,
                };
                var b: [32]u8 = undefined;
                const text = std.fmt.bufPrint(&b, "{d}", .{v}) catch unreachable;
                if (pad != 0 and text.len < width) try w.splatByteAll(pad, width - text.len);
                try w.writeAll(text);
                if (ch == 'f') try w.writeAll("000");
            },
        }
    }
}

test "month arithmetic clamps leap days and ticks align to Monday" {
    const a = std.testing.allocator;
    const t = parse("2024-01-31", "YYYY-MM-DD", 0).?;
    const text = try format(a, addMonths(t, 1), "%Y-%m-%d %a");
    defer a.free(text);
    try std.testing.expectEqualStrings("2024-02-29 Thu", text);
    const monday = Interval{ .unit = .week, .step = 1, .week_start = 1 };
    try std.testing.expectEqual(t + 5 * day, monday.ceil(t));
}
