const std = @import("std");
const svg = @import("svg.zig");
const measure = @import("metrics.zig").width;
const time = @import("gantt_time.zig");
const f = time.f;
const coords = svg.coords;
const Writer = std.Io.Writer;
const S = []const u8;
const A = std.mem.Allocator;
const Metadata = @import("root.zig").Metadata;
const bad = error.UnsupportedSyntax;
fn trim(s: S) S {
    return std.mem.trim(u8, s, " \r\t\n");
}

fn eq(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn prefix(s: S, p: S) bool {
    return std.mem.startsWith(u8, s, p);
}

fn before(s: S, p: S) S {
    return s[0 .. std.mem.find(u8, s, p) orelse s.len];
}

const Config = struct {
    fontSize: ?f64 = null,
    sectionFontSize: ?f64 = null,
    barHeight: ?f64 = null,
    barGap: ?f64 = null,
    numberSectionStyles: ?f64 = null,
    leftPadding: ?f64 = null,
    rightPadding: ?f64 = null,
    useWidth: ?f64 = null,
    topPadding: ?f64 = null,
    gridLineStartPadding: ?f64 = null,
    fn set(self: *Config, key: S, text: S) !void {
        const settings = .{
            .{ "fontSize", 4, 72 },              .{ "sectionFontSize", 4, 72 },
            .{ "barHeight", 4, 400 },            .{ "barGap", 0, 400 },
            .{ "numberSectionStyles", 1, 1000 }, .{ "useWidth", 100, 20000 },
            .{ "leftPadding", 0, 2000 },         .{ "rightPadding", 0, 2000 },
            .{ "topPadding", 0, 2000 },          .{ "gridLineStartPadding", 0, 2000 },
        };
        inline for (settings) |setting| {
            if (eq(key, setting[0])) {
                const value = std.fmt.parseFloat(f64, text) catch return bad;
                if (!std.math.isFinite(value)) return bad;
                @field(self, setting[0]) = std.math.clamp(value, setting[1], setting[2]);
                return;
            }
        }
    }
};

const Task = struct {
    name: S,
    id: S = "",
    section: S,
    category: usize = 0,
    row: usize = 0,
    active: bool = false,
    done: bool = false,
    crit: bool = false,
    milestone: bool = false,
    vert: bool = false,
    clickable: bool = false,
    from: ?S = null,
    to: S = "",
    start: ?i64 = null,
    end: ?i64 = null,
    visible: ?i64 = null,
    x0: f64 = 0,
    x1: f64 = 0,
    label_x: f64 = 0,
    inside: bool = false,
    fn earlier(_: void, l: *Task, r: *Task) bool {
        return (l.start orelse std.math.maxInt(i64)) < (r.start orelse std.math.maxInt(i64));
    }
};

const Model = struct {
    title: S = "",
    acc_title: S = "",
    acc_desc: S = "",
    config: Config = .{},
    compact: bool = false,
    top: bool = false,
    inclusive: bool = false,
    format: S = "",
    axis: S = "",
    interval: S = "",
    weekday: S = "sunday",
    marker: S = "",
    weekend: usize = 6,
    tasks: std.ArrayList(Task) = .empty,
    ids: std.StringHashMapUnmanaged(usize) = .empty,
    generated: usize = 0,
    exclude: std.AutoHashMapUnmanaged(i64, void) = .empty,
    include: std.AutoHashMapUnmanaged(i64, void) = .empty,
    days: [7]bool = @splat(false),
    has_excludes: bool = false,
    budget: usize = 1000000,
    fn add(self: *Model, a: A, section: S, name: S, raw: S) !void {
        if (name.len == 0 or raw.len == 0 or std.mem.findAny(u8, raw, ";#") != null) return bad;
        if (self.tasks.items.len >= 4096 or name.len > 4096 or section.len > 1024 or raw.len > 8192) return bad;
        var t = Task{ .name = try breaks(a, name, ' '), .section = section };
        var fields: [3]S = undefined;
        var n: usize = 0;
        var parts = std.mem.splitScalar(u8, raw, ',');
        outer: while (parts.next()) |p| {
            const v = trim(p);
            if (n == 0) {
                inline for (.{ "active", "done", "crit", "milestone", "vert" }) |key| {
                    if (eq(v, key)) {
                        @field(t, key) = true;
                        continue :outer;
                    }
                }
            }
            if (n >= 3) return bad;
            fields[n] = v;
            n += 1;
        }
        if (n == 0) return bad;
        if (n == 3) t.id = fields[0] else {
            self.generated += 1;
            t.id = try std.fmt.allocPrint(a, "task{d}", .{self.generated});
        }
        if (n >= 2) t.from = fields[n - 2];
        t.to = fields[n - 1];
        try self.ids.put(a, t.id, self.tasks.items.len);
        try self.tasks.append(a, t);
    }

    fn parse(self: *Model, a: A, source: S, now: i64) !void {
        if (source.len > 200000 or @abs(now) > time.limit) return bad;
        var lines = std.mem.splitScalar(u8, source, '\n');
        var section: S = "";
        var header = false;
        var front = false;
        var weekends = false;
        var config_top = false;
        var config_axis: S = "";
        var dates: std.ArrayList(struct { exclude: bool, text: S }) = .empty;
        while (lines.next()) |raw| {
            const line = trim(raw);
            if (prefix(line, "%%{")) return bad;
            if (prefix(line, "%")) continue;
            if (line.len == 0 or line[0] == '#') continue;
            if (!header) {
                if (eq(line, "---")) {
                    front = !front;
                    continue;
                }
                if (front) {
                    const colon = std.mem.findScalar(u8, line, ':') orelse continue;
                    const key = trim(line[0..colon]);
                    const val = std.mem.trim(u8, trim(before(line[colon + 1 ..], " #")), "\"'");
                    if (eq(key, "title")) self.title = val;
                    if (eq(key, "displayMode")) self.compact = eq(val, "compact");
                    if (eq(key, "topAxis")) config_top = eq(val, "true");
                    if (eq(key, "axisFormat")) config_axis = val;
                    if (eq(key, "weekday")) self.weekday = val;
                    if (eq(key, "tickInterval")) self.interval = val;
                    try self.config.set(key, val);
                    continue;
                }
                if (!std.ascii.eqlIgnoreCase(line, "gantt")) return bad;
                header = true;
                continue;
            }
            const sep = std.mem.findAny(u8, line, " \t") orelse line.len;
            const key = line[0..sep];
            const val = trim(line[sep..]);
            const is = std.ascii.eqlIgnoreCase;
            if (is(key, "title")) {
                self.title = val;
                continue;
            }
            if (is(key, "section")) {
                section = val;
                continue;
            }
            if (is(key, "dateFormat")) {
                self.format = val;
                continue;
            }
            if (is(key, "axisFormat")) {
                self.axis = val;
                continue;
            }
            if (is(key, "tickInterval")) {
                self.interval = val;
                continue;
            }
            if (is(key, "weekday")) {
                self.weekday = val;
                continue;
            }
            if (is(key, "todayMarker")) {
                self.marker = val;
                continue;
            }
            if (is(line, "topAxis")) {
                self.top = true;
                continue;
            }
            if (is(line, "inclusiveEndDates")) {
                self.inclusive = true;
                continue;
            }
            if (is(key, "weekend")) {
                self.weekend = if (is(val, "friday")) 5 else 6;
                continue;
            }
            if (std.ascii.startsWithIgnoreCase(line, "accTitle:")) {
                self.acc_title = trim(line[9..]);
                continue;
            }
            if (std.ascii.startsWithIgnoreCase(line, "accDescr:")) {
                self.acc_desc = trim(line[9..]);
                continue;
            }
            if (is(key, "accDescr") and prefix(val, "{")) {
                var desc: std.ArrayList(u8) = .empty;
                var chunk = trim(val[1..]);
                while (true) {
                    const text = before(chunk, "}");
                    if (text.len > 0) {
                        if (desc.items.len > 0) try desc.append(a, '\n');
                        try desc.appendSlice(a, text);
                    }
                    if (text.len < chunk.len) break;
                    chunk = trim(lines.next() orelse return bad);
                }
                self.acc_desc = trim(desc.items);
                continue;
            }
            if (is(key, "excludes") or is(key, "includes")) {
                const exclude = is(key, "excludes");
                if (exclude) self.has_excludes = true;
                var words = std.mem.tokenizeAny(u8, val, " ,\t");
                while (words.next()) |word| {
                    if (exclude and std.ascii.eqlIgnoreCase(word, "weekends")) weekends = true else if (time.weekIndex(word)) |idx| {
                        if (exclude) self.days[idx] = true;
                    } else try dates.append(a, .{ .exclude = exclude, .text = word });
                }
            } else if (is(key, "click")) {
                const split = std.mem.findAny(u8, val, " \t") orelse return bad;
                if (!prefix(trim(val[split..]), "call ")) return bad;
                var ids = std.mem.tokenizeScalar(u8, val[0..split], ',');
                while (ids.next()) |id| if (self.ids.get(id)) |i| {
                    self.tasks.items[i].clickable = true;
                };
            } else {
                const pos = std.mem.findScalar(u8, line, ':') orelse return bad;
                try self.add(a, section, trim(line[0..pos]), trim(line[pos + 1 ..]));
            }
        }
        if (!header or self.format.len > 128 or self.title.len > 4096) return bad;
        if (weekends) {
            self.days[self.weekend] = true;
            self.days[(self.weekend + 1) % 7] = true;
        }
        for (dates.items) |d| {
            const t = time.parse(d.text, "YYYY-MM-DD", now) orelse time.parse(d.text, self.format, now) orelse continue;
            const set = if (d.exclude) &self.exclude else &self.include;
            try set.put(a, time.midnight(t), {});
        }
        self.top = self.top or config_top;
        if (self.axis.len == 0) self.axis = if (eq(self.format, "D")) "%d" else if (config_axis.len > 0) config_axis else "%Y-%m-%d";
        try self.schedule(now);
    }

    fn invalid(self: *Model, t: i64) bool {
        const d = time.midnight(t);
        return !self.include.contains(d) and (self.days[time.weekday(t)] or self.exclude.contains(d));
    }

    fn reference(self: *Model, list: S, after: bool, today: i64) ?i64 {
        var result: ?i64 = null;
        var found = false;
        var ids = std.mem.tokenizeAny(u8, list, " \t");
        while (ids.next()) |id| {
            const i = self.ids.get(id) orelse continue;
            const t = &self.tasks.items[i];
            const v = if (after) t.end else t.start;
            if (!found or (v != null and result != null and (if (after) v.? > result.? else v.? < result.?))) result = v;
            found = true;
        }
        return if (found) result else today;
    }

    fn schedule(self: *Model, now: i64) !void {
        const today = time.midnight(now);
        // Pele retries unresolved forward references ten times after the first pass.
        for (0..11) |_| {
            var complete = true;
            for (self.tasks.items, 0..) |*t, i| {
                if (t.from) |s| {
                    if (prefix(s, "after ")) {
                        if (self.reference(s[6..], true, today)) |v| t.start = v;
                    } else {
                        const fmt = if (eq(self.format, "X")) "x" else self.format;
                        t.start = time.parse(s, fmt, now) orelse time.isoStart(s, now) orelse return bad;
                    }
                } else t.start = if (i == 0) today else self.tasks.items[self.ids.get(self.tasks.items[i - 1].id).?].end;
                const start = t.start orelse {
                    complete = false;
                    continue;
                };
                const s = t.to;
                if (prefix(s, "until ")) {
                    t.end = self.reference(s[6..], false, today);
                } else if (time.parse(s, self.format, now)) |v| {
                    t.end = v + @as(i64, if (self.inclusive) time.day else 0);
                } else t.end = try time.duration(start, s);
                var end = t.end orelse {
                    complete = false;
                    continue;
                };
                if (@abs(end) > time.limit) return bad;
                if (self.has_excludes and time.parse(s, "YYYY-MM-DD", now) == null) {
                    var cursor = start + time.day;
                    var prev_invalid = false;
                    t.visible = null;
                    while (cursor <= end) : (cursor += time.day) {
                        if (self.budget == 0) return bad;
                        self.budget -= 1;
                        // A weekend can delay the next task without extending the visible bar.
                        if (!prev_invalid) t.visible = end;
                        prev_invalid = self.invalid(cursor);
                        if (prev_invalid) {
                            end += time.day;
                            if (end - t.end.? > 10000 * time.day or end > time.limit) return bad;
                        }
                    }
                    t.end = end;
                }
            }
            if (complete) break;
        }
    }
};

fn breaks(a: A, s: S, replacement: u8) !S {
    if (std.mem.findScalar(u8, s, '<') == null) return s;
    var result: std.ArrayList(u8) = .empty;
    var pos: usize = 0;
    while (pos < s.len) {
        if (std.ascii.startsWithIgnoreCase(s[pos..], "<br")) {
            var j = pos + 3;
            while (j < s.len and std.ascii.isWhitespace(s[j])) j += 1;
            if (j < s.len and s[j] == '/') j += 1;
            if (j < s.len and s[j] == '>') {
                try result.append(a, replacement);
                pos = j + 1;
                continue;
            }
        }
        try result.append(a, s[pos]);
        pos += 1;
    }
    return result.items;
}

const Label = struct {
    lines: []const S,
    width: f64,
    height: f64,
    line_height: f64,
    fn layout(a: A, raw: S, size: f64, bold: bool) !Label {
        const max: f64 = if (bold) 4000 else 180;
        const style: u8 = @intFromBool(bold);
        var lines: std.ArrayList(S) = .empty;
        var width: f64 = 0;
        var parts = std.mem.splitScalar(u8, try breaks(a, raw, '\n'), '\n');
        while (parts.next()) |part| {
            var rest = trim(part);
            while (rest.len != 0) {
                var pos: usize = 0;
                var last: usize = 0;
                while (pos < rest.len) {
                    const end = std.mem.findScalarPos(u8, rest, pos, ' ') orelse rest.len;
                    if (last > 0 and measure(rest[0..end], size, style) > max) break;
                    last = end;
                    pos = end + 1;
                }
                const text = rest[0..last];
                try lines.append(a, text);
                width = @max(width, measure(text, size, style));
                rest = trim(rest[last..]);
            }
        }
        const lh = @round(size * @as(f64, if (lines.items.len > 1) 1.3 else 1.5));
        return .{ .lines = lines.items, .width = width, .height = lh * f(lines.items.len), .line_height = lh };
    }

    fn write(self: Label, w: *Writer, x: f64, y: f64, size: f64, id: ?S) !void {
        if (self.lines.len == 0) return;
        if (id) |section| {
            try w.writeAll("<text class=\"pele-section-label\"");
            try dataId(w, section);
            if (self.lines.len == 1) return plain(w, self.lines[0], x, y, size);
        } else try w.writeAll("<text class=\"pele-title\" font-weight=\"var(--_tw)\"");
        try w.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        for (self.lines, 0..) |line, i| {
            try coords(w, "<tspan x=\"#\" y=\"#\">", .{ x, y - self.height / 2 + (f(i) + 0.5) * self.line_height + size * 0.35 });
            try svg.escape(w, line);
            try w.writeAll("</tspan>");
        }
        try w.writeAll("</text>");
    }
};

fn plain(w: *Writer, text: S, x: f64, y: f64, size: f64) !void {
    try coords(w, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + size * 0.35 });
    try svg.escape(w, text);
    try w.writeAll("</text>");
}

fn dataId(w: *Writer, id: S) !void {
    try w.writeAll(" data-id=\"");
    try svg.escape(w, id);
    try w.writeByte('"');
}

const Section = struct { name: S, label: Label, tasks: std.ArrayList(*Task) = .empty };
const Tick = struct { x: f64, text: S = "" };
const Plot = struct {
    start: i64 = std.math.maxInt(i64),
    stop: i64 = std.math.minInt(i64),
    left: f64 = 0,
    right: f64 = 0,
    scale: f64 = 0,
    top: f64 = 0,
    grid: f64 = 0,
    bottom: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    size: f64,
    section_size: f64,
    bar: f64,
    row_height: f64,
    vert_height: f64,
    title: Label,
    radius: bool = false,
    sections: std.ArrayList(Section) = .empty,
    rows: std.ArrayList(usize) = .empty,
    verts: std.ArrayList(*Task) = .empty,
    ticks: std.ArrayList(Tick) = .empty,
    fn x(self: *const Plot, t: i64) f64 {
        return if (self.scale == 0) (self.left + self.right) / 2 else self.left + f(t - self.start) * self.scale;
    }

    fn layout(a: A, m: *Model) !Plot {
        const cfg = m.config;
        const size = cfg.fontSize orelse 13;
        const bar = cfg.barHeight orelse @round(size * 1.85);
        const title = try Label.layout(a, m.title, 16, true);
        var p = Plot{
            .size = size,
            .section_size = cfg.sectionFontSize orelse size,
            .bar = bar,
            .row_height = bar + (cfg.barGap orelse @round(bar / 4)),
            .vert_height = @round(size * 1.5),
            .title = title,
        };
        var categories: std.StringHashMapUnmanaged(usize) = .empty;
        var section_width: f64 = 0;
        for (m.tasks.items) |*t| {
            if (t.start != null and t.end != null) {
                p.start = @min(p.start, t.start.?);
                p.stop = @max(p.stop, t.end.?);
                if (t.vert) try p.verts.append(a, t) else if (!t.milestone) {
                    p.radius = true;
                }
            }
            if (t.vert) continue;
            const entry = try categories.getOrPut(a, t.section);
            if (!entry.found_existing) {
                entry.value_ptr.* = p.sections.items.len;
                const label = try Label.layout(a, t.section, p.section_size, false);
                section_width = @max(section_width, label.width);
                try p.sections.append(a, .{ .name = t.section, .label = label });
            }
            t.category = entry.value_ptr.*;
            if (m.compact) try p.sections.items[t.category].tasks.append(a, t) else {
                t.row = p.rows.items.len;
                try p.rows.append(a, t.category);
            }
        }
        if (p.start > p.stop) {
            p.width = @ceil(@max(title.width, 1) + 16);
            p.height = @ceil(@max(title.height, 1) + 16);
            p.radius = false;
            return p;
        }
        if (m.compact) {
            const free = try a.alloc(i64, m.tasks.items.len);
            for (p.sections.items, 0..) |section, idx| {
                const offset = p.rows.items.len;
                std.mem.sort(*Task, section.tasks.items, {}, Task.earlier);
                for (section.tasks.items) |t| {
                    if (t.end == null or t.start == null) continue;
                    var row = offset;
                    while (row < p.rows.items.len and t.start.? < free[row]) row += 1;
                    if (row == p.rows.items.len) try p.rows.append(a, idx);
                    free[row] = t.end.?;
                    t.row = row;
                }
                for (section.tasks.items) |t| {
                    if (t.end != null and t.start != null) continue;
                    t.row = p.rows.items.len;
                    try p.rows.append(a, idx);
                }
            }
        }
        const sample = @max(measure(try time.format(a, p.start, m.axis), 12, 0), measure(try time.format(a, p.stop, m.axis), 12, 0));
        p.left = 8 + (cfg.leftPadding orelse @max(if (section_width > 0) section_width + 24 else 0, sample / 2));
        const padding = cfg.rightPadding orelse @max(16, sample / 2);
        const width = @max(240, (cfg.useWidth orelse 800) - p.left - padding - 8);
        p.right = p.left + width;
        if (p.stop > p.start) p.scale = width / f(p.stop - p.start);
        const head = 8 + @as(f64, if (title.height > 0) title.height + 16 else 0) + @as(f64, if (m.top) 21 else 0);
        p.top = @max(head, cfg.topPadding orelse 0);
        p.grid = if (cfg.gridLineStartPadding) |lead| std.math.clamp(lead, head, p.top) else p.top;
        p.bottom = p.top + f(@max(p.rows.items.len, 1)) * p.row_height;
        var extent = p.right + padding;
        for (m.tasks.items) |*t| {
            if (t.vert) continue;
            const label = measure(t.name, size, 0);
            if (t.start == null or t.end == null) {
                t.label_x = p.left + 8 + label / 2;
            } else {
                t.x0 = p.x(t.start.?);
                t.x1 = @max(p.x(t.visible orelse t.end.?), t.x0 + 2);
                if (t.milestone) {
                    const mid = t.x0 + (p.x(t.end.?) - t.x0) / 2;
                    t.x0 = mid - bar / 2;
                    t.x1 = mid + bar / 2;
                }
                t.inside = !t.milestone and label + 16 <= t.x1 - t.x0;
                const fits_right = t.x1 + 8 + label <= p.right + padding;
                const fits_left = t.x0 - 8 - label >= p.left;
                t.label_x = if (t.inside)
                    (t.x0 + t.x1) / 2
                else if (fits_right or !fits_left)
                    t.x1 + 8 + label / 2
                else
                    t.x0 - 8 - label / 2;
            }
            if (!t.inside) extent = @max(extent, t.label_x + label / 2);
        }
        const count = std.math.clamp(@floor(width / (sample + 24)), 2, 10);
        const ticks = try time.ticks(a, p.start, p.stop, m.interval, m.weekday, count, @intFromFloat(@ceil(width / 3)));
        var last_right: f64 = -std.math.inf(f64);
        var last_label: S = "";
        for (ticks) |stamp| {
            const tx = p.x(stamp);
            const text = try time.format(a, stamp, m.axis);
            const half = measure(text, 12, 0) / 2;
            const show = tx - half >= last_right + 8 and !eq(text, last_label);
            try p.ticks.append(a, .{ .x = tx, .text = if (show) text else "" });
            if (show) {
                last_right = tx + half;
                last_label = text;
                extent = @max(extent, last_right);
            }
        }
        std.mem.sort(*Task, p.verts.items, {}, Task.earlier);
        const ends = try a.alloc(f64, p.verts.items.len);
        var lines: usize = 0;
        for (p.verts.items) |t| {
            const half = measure(t.name, size, 0) / 2;
            t.x0 = p.x(t.start.?);
            t.label_x = @max(8 + half, t.x0);
            while (t.row < lines and t.label_x - half < ends[t.row] + 8) t.row += 1;
            lines = @max(lines, t.row + 1);
            ends[t.row] = t.label_x + half;
            extent = @max(extent, ends[t.row]);
        }
        p.width = @ceil(@max(extent, 8 + title.width) + 8);
        p.height = @ceil(p.bottom + 29 + @as(f64, if (lines == 0) 0 else 4 + f(lines) * p.vert_height));
        return p;
    }

    fn bands(p: *const Plot, w: *Writer, m: *Model, labels: bool) !void {
        const styles: usize = @intFromFloat(@round(m.config.numberSectionStyles orelse 4));
        var row: usize = 0;
        var opened = false;
        while (row < p.rows.items.len) {
            const category = p.rows.items[row];
            const section = p.sections.items[category];
            var end = row + 1;
            while (end < p.rows.items.len and p.rows.items[end] == category) end += 1;
            const y = p.top + f(row) * p.row_height;
            const h = f(end - row) * p.row_height;
            row = end;
            if (labels) {
                try section.label.write(w, 16 + section.label.width / 2, y + h / 2, p.section_size, section.name);
            } else if (p.sections.items.len > 1 or section.name.len != 0) {
                if (!opened) try w.writeAll("<g class=\"pele-sections\">");
                opened = true;
                const idx = category % styles;
                try w.print("<rect class=\"pele-section pele-section-{d}\" x=\"0\"", .{idx});
                try coords(w, " y=\"#\" width=\"#\" height=\"#\"", .{ y, p.width, h });
                try w.print(" fill=\"{s}\"/>", .{if (idx % 2 == 0) "var(--_s)" else "none"});
            }
        }
        if (opened) try w.writeAll("</g>");
    }

    fn excluded(p: *const Plot, w: *Writer, m: *Model) !void {
        if (!m.has_excludes or time.addMonths(p.start, 72) <= p.stop) return;
        var opened = false;
        var t = p.start;
        while (t <= p.stop) {
            if (!m.invalid(t)) {
                t += time.day;
                continue;
            }
            const x0 = @max(p.left, p.x(time.midnight(t)));
            while (t <= p.stop and m.invalid(t)) t += time.day;
            const x1 = @min(p.right, p.x(time.midnight(t) - 1));
            if (x1 <= x0) continue;
            if (!opened) try w.writeAll("<g class=\"pele-excluded\" fill=\"var(--_a)\">");
            opened = true;
            try coords(w, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"/>", .{ x0, p.top, x1 - x0, p.bottom - p.top });
        }
        if (opened) try w.writeAll("</g>");
    }

    fn task(p: *const Plot, w: *Writer, t: Task) !void {
        const cy = p.top + f(t.row) * p.row_height + p.row_height / 2;
        const done = t.done and !t.active;
        const scheduled = t.start != null and t.end != null;
        try w.writeAll("<g class=\"pele-task");
        if (t.active) try w.writeAll(" pele-active") else if (done) try w.writeAll(" pele-done");
        if (t.crit) try w.writeAll(" pele-crit");
        if (t.milestone) try w.writeAll(" pele-milestone");
        if (t.clickable) try w.writeAll(" pele-clickable");
        if (!scheduled) try w.writeAll(" pele-unscheduled");
        try w.writeByte('"');
        try dataId(w, t.id);
        try w.writeByte('>');
        if (scheduled) {
            const r = p.bar / 2;
            const color: S = if (t.crit) "var(--pele-critical,#e45756)" else "var(--_c)";
            if (t.milestone) {
                const cx = (t.x0 + t.x1) / 2;
                try coords(w, "<path d=\"M#,#L#,#L#,#L#,#Z\"", .{ cx, cy - r, cx + r, cy, cx, cy + r, cx - r, cy });
            } else try coords(w, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ t.x0, cy - r, t.x1 - t.x0, p.bar });
            try w.print(" fill=\"{s}\"", .{if (done) "var(--_a)" else color});
            if (t.active) try w.writeAll(" fill-opacity=\"0.25\"");
            try w.print(" stroke=\"{s}\"", .{if (done and !t.crit) "var(--_b)" else color});
            try w.writeAll(if (t.milestone) " stroke-linejoin=\"round\"/>" else " style=\"rx:var(--_r)\"/>");
        }
        if (t.name.len > 0) {
            try w.writeAll("<text class=\"pele-label\"");
            if (!scheduled or (!t.inside and done)) try w.writeAll(" fill=\"var(--_m)\"") else if (t.inside and !done and !t.active) try w.writeAll(" fill=\"var(--_bg)\"");
            try plain(w, t.name, t.label_x, cy, p.size);
        }
        try w.writeAll("</g>");
    }

    fn today(p: *const Plot, w: *Writer, marker: S, now: i64) !void {
        if (eq(marker, "off") or now < p.start or now > p.stop or p.stop == p.start) return;
        const x0 = p.x(now);
        try coords(w, "<g class=\"pele-today\"><path d=\"M#,#V#\" fill=\"none\" stroke=\"var(--_c)\" stroke-width=\"2\"", .{ x0, p.grid, p.bottom });
        var styled = false;
        var fields = std.mem.tokenizeScalar(u8, marker, ',');
        while (fields.next()) |field| {
            const colon = std.mem.findScalar(u8, field, ':') orelse continue;
            const key = trim(field[0..colon]);
            const val = trim(field[colon + 1 ..]);
            if (!eq(key, "stroke") and !eq(key, "stroke-width") and !eq(key, "stroke-dasharray") and !eq(key, "opacity") and !eq(key, "stroke-opacity")) continue;
            for (val) |ch| if (!std.ascii.isAlphanumeric(ch) and std.mem.findScalar(u8, " .#-%", ch) == null) return bad;
            if (!styled) try w.writeAll(" style=\"");
            styled = true;
            try w.print("{s}:{s};", .{ key, val });
        }
        if (styled) try w.writeAll("\"/>") else try coords(w, "/><path d=\"M#,#H#L#,#Z\" fill=\"var(--_c)\"/>", .{ x0 - 4, p.grid - 5, x0 + 4, x0, p.grid + 1 });
        try w.writeAll("</g>");
    }

    fn write(p: *const Plot, w: *Writer, m: *Model, now: i64) !void {
        const style = svg.Style{ .title = p.title.height > 0, .radius = p.radius };
        if (m.acc_title.len == 0 and m.acc_desc.len == 0) try svg.begin(w, "gantt", p.width, p.height, style) else {
            var buf: [2048]u8 = undefined;
            var tmp = Writer.fixed(&buf);
            try svg.begin(&tmp, "gantt", p.width, p.height, style);
            const root = tmp.buffered();
            try w.writeAll(root[0 .. root.len - 1]);
            if (m.acc_title.len > 0) try w.writeAll(" aria-labelledby=\"pele-title\"");
            if (m.acc_desc.len > 0) try w.writeAll(" aria-describedby=\"pele-desc\"");
            try w.writeByte('>');
            if (m.acc_title.len > 0) {
                try w.writeAll("<title id=\"pele-title\">");
                try svg.escape(w, m.acc_title);
                try w.writeAll("</title>");
            }
            if (m.acc_desc.len > 0) {
                try w.writeAll("<desc id=\"pele-desc\">");
                try svg.escape(w, m.acc_desc);
                try w.writeAll("</desc>");
            }
        }
        try p.title.write(w, p.width / 2, 8 + p.title.height / 2, 16, null);
        if (p.start > p.stop) return w.writeAll("</svg>");
        try p.bands(w, m, false);
        try p.excluded(w, m);
        try w.writeAll("<g class=\"pele-grid\" fill=\"none\"><path d=\"");
        for (p.ticks.items) |tick| try coords(w, "M#,#V#", .{ tick.x, p.grid, p.bottom });
        try coords(w, "\" stroke=\"var(--_b)\" stroke-dasharray=\"1 3\"/><path d=\"M#,#H#", .{ p.left, p.bottom, p.right });
        if (m.top) try coords(w, "M#,#H#", .{ p.left, p.grid, p.right });
        try w.writeAll("\" stroke=\"var(--_b)\"/></g>");
        if (p.verts.items.len > 0) {
            try w.writeAll("<g class=\"pele-verts\" fill=\"none\" stroke=\"var(--_l)\" stroke-width=\"1.5\" stroke-dasharray=\"4 3\">");
            for (p.verts.items) |t| {
                try w.writeAll("<path class=\"pele-vert\"");
                try dataId(w, t.id);
                try coords(w, " d=\"M#,#V#\"/>", .{ t.x0, p.grid, p.bottom });
            }
            try w.writeAll("</g>");
        }
        try p.today(w, m.marker, now);
        try coords(w, "<g class=\"pele-tasks\" font-size=\"#\">", .{p.size});
        for (m.tasks.items) |t| if (!t.vert) try p.task(w, t);
        try coords(w, "</g><g class=\"pele-section-labels\" font-size=\"#\">", .{p.section_size});
        try p.bands(w, m, true);
        try w.writeAll("</g><g class=\"pele-axis\" font-size=\"12\" fill=\"var(--_m)\">");
        for ([_]f64{ p.bottom + 12.5, p.grid - 12.5 }, 0..) |y, i| {
            if (i == 1 and !m.top) break;
            for (p.ticks.items) |tick| {
                if (tick.text.len == 0) continue;
                try w.writeAll("<text");
                try plain(w, tick.text, tick.x, y, 12);
            }
        }
        try w.writeAll("</g>");
        if (p.verts.items.len > 0) {
            try coords(w, "<g class=\"pele-vert-labels\" font-size=\"#\">", .{p.size});
            for (p.verts.items) |t| {
                if (t.name.len == 0) continue;
                try w.writeAll("<text class=\"pele-vert-label\"");
                try dataId(w, t.id);
                try plain(w, t.name, t.label_x, p.bottom + 25 + (f(t.row) + 0.5) * p.vert_height, p.size);
            }
            try w.writeAll("</g>");
        }
        try w.writeAll("</svg>");
    }
};
/// The caller supplies UTC Unix milliseconds for today and partial dates.
pub fn render(temp: A, source: S, out: *Writer, now_ms: i64) !Metadata {
    var model = Model{};
    try model.parse(temp, source, now_ms);
    const plot = try Plot.layout(temp, &model);
    try plot.write(out, &model, now_ms);
    return .{ .type = "gantt", .mermaidType = "gantt", .width = plot.width, .height = plot.height };
}

test "clock changes the marker, leaving explicit dates fixed" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source = "gantt\nA & B: 1970-01-01, 2d";
    var buffer: [4096]u8 = undefined;
    var w = Writer.fixed(&buffer);
    const meta = try render(arena.allocator(), source, &w, time.day);
    try std.testing.expectEqual(@as(f64, 67), meta.height);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "class=\"pele-today\"><path d=\"M400,8V38\"") != null);
    try std.testing.expect(std.mem.find(u8, w.buffered(), ">A &amp; B</text>") != null);
    w = Writer.fixed(&buffer);
    _ = try render(arena.allocator(), source, &w, 3 * time.day);
    try std.testing.expect(std.mem.find(u8, w.buffered(), "pele-today") == null);
}

test "compact rows preserve task order through forward references and weekends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const source =
        \\---
        \\displayMode: compact
        \\---
        \\gantt
        \\excludes weekends
        \\axisFormat %a
        \\tickInterval 1day
        \\Review: r, after draft, 1d
        \\Write: draft, 2024-03-01, 1d
    ;
    var buffer: [8192]u8 = undefined;
    var w = Writer.fixed(&buffer);
    const meta = try render(arena.allocator(), source, &w, 0);
    try std.testing.expectEqual(@as(f64, 67), meta.height);
    const text = w.buffered();
    try std.testing.expect(std.mem.find(u8, text, ">Review</text>").? < std.mem.find(u8, text, ">Write</text>").?);
    try std.testing.expect(std.mem.find(u8, text, "pele-excluded") != null);
    try std.testing.expect(std.mem.find(u8, text, ">Tue</text>") != null);
}

test "impossible calendars, excessive durations and malformed tasks fail cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var buffer: [512]u8 = undefined;
    var w = Writer.fixed(&buffer);
    for ([_]S{
        "gantt\nexcludes monday tuesday wednesday thursday friday weekends\nA: 1d",
        "gantt\nA: 9999999999999999999999999y",
        "gantt\nA: a, b, c, d",
        "gantt\nA: active, done",
        "gantt\naccDescr { never closes",
    }) |source| try std.testing.expectError(error.UnsupportedSyntax, render(arena.allocator(), source, &w, 0));
}
