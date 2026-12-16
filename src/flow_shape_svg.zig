const std = @import("std");
const Writer = std.Io.Writer;
const flow = @import("flowchart.zig");
const coords = @import("svg.zig").coords;
const surface = " fill=\"var(--_s)\" stroke=\"var(--_b)\"/>";
const rounded = " fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>";
const outline = " fill=\"none\" stroke=\"var(--_b)\"/>";
const solid = " fill=\"var(--_l)\" stroke=\"var(--_b)\"/>";
const rect = "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"";

pub fn usesRadius(shape: flow.Shape) bool {
    return switch (shape) {
        .rect, .square, .subroutine, .lin_rect, .div_rect, .win_pane, .st_rect, .console, .browser, .tag_rect, .state, .choice, .note, .composite, .icon, .anchor => true,
        else => false,
    };
}

fn polygon(out: *Writer, points: []const f64) !void {
    try out.writeAll("<polygon points=\"");
    var i: usize = 0;
    while (i < points.len) : (i += 2) {
        if (i != 0) try out.writeByte(' ');
        try coords(out, "#,#", .{ points[i], points[i + 1] });
    }
    try out.writeAll("\"" ++ surface);
}

fn brace(out: *Writer, x: f64, y: f64, k: f64) !void {
    try coords(out, "<path d=\"M#,#q#,0 #,6V-6q0,6 #,6q#,0 #,6V#q0,6 #,6\"" ++ outline, .{ x, -y, k, k, k, -k, -k, y - 6, -k });
}

fn wave(out: *Writer, x: f64, y: f64) !void {
    try coords(out, "<path d=\"M#,#H#V#q#,-12 #,0t#,0Z\"" ++ surface, .{ -x, -y, x, y - 10, -x / 2, -x, -x });
}

pub fn draw(out: *Writer, shape: flow.Shape, box: flow.Box) !void {
    const w = box.width;
    const h = box.height;
    const x = w / 2;
    const y = h / 2;
    const cut = h / 4;
    switch (shape) {
        .diamond => try polygon(out, &.{ 0, -y, x, 0, 0, y, -x, 0 }),
        .hexagon => try polygon(out, &.{ -x + cut, -y, x - cut, -y, x, 0, x - cut, y, -x + cut, y, -x, 0 }),
        .odd => try polygon(out, &.{ -x, -y, x, -y, x, y, -x, y, -x + cut, 0 }),
        .lean_r => try polygon(out, &.{ -x + cut, -y, x, -y, x - cut, y, -x, y }),
        .lean_l => try polygon(out, &.{ -x, -y, x - cut, -y, x, y, -x + cut, y }),
        .trap_b => try polygon(out, &.{ -x + cut, -y, x - cut, -y, x, y, -x, y }),
        .trap_t => try polygon(out, &.{ -x, -y, x, -y, x - cut, y, -x + cut, y }),
        .notch_rect => try polygon(out, &.{ -x + 10, -y, x, -y, x, y, -x, y, -x, -y + 10 }),
        .tri => try polygon(out, &.{ 0, -y, x, y, -x, y }),
        .flip_tri => try polygon(out, &.{ -x, -y, x, -y, 0, y }),
        .sl_rect => try polygon(out, &.{ -x, -y + 10, x, -y, x, y, -x, y }),
        .notch_pent => try polygon(out, &.{ -x + 10, -y, x - 10, -y, x, -y + 10, x, y, -x, y, -x, -y + 10 }),
        .hourglass => try polygon(out, &.{ -x, -y, x, -y, -x, y, x, y }),
        .bolt => try polygon(out, &.{ w * 0.15, -y, -x, h * 0.08, -w * 0.05, h * 0.08, -w * 0.15, y, x, -h * 0.08, w * 0.05, -h * 0.08 }),
        .bang => {
            var pts: [56]f64 = undefined;
            for (0..28) |i| {
                const angle = std.math.pi * @as(f64, @floatFromInt(i)) / 14 - std.math.pi / 2.0;
                const k: f64 = if (i % 2 == 0) 1 else 0.82;
                pts[2 * i] = @cos(angle) * x * k;
                pts[2 * i + 1] = @sin(angle) * y * k;
            }
            try polygon(out, &pts);
        },
        .cloud => {
            const r = y * 0.55;
            try coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#A#,# 0 0 1 #,#Z\"" ++ surface, .{ -x + r, y, r, r, -x + r * 0.6, -y * 0.1, x * 0.42, y * 0.7, -x * 0.1, -y * 0.72, x * 0.4, y * 0.62, x * 0.62, -y * 0.42, r * 1.05, r * 1.05, x - r, y });
        },
        .circle, .double_circle, .sm_circ, .fr_circ, .cross_circ => {
            try coords(out, "<circle r=\"#\"" ++ surface, .{x});
            switch (shape) {
                .double_circle => try coords(out, "<circle r=\"#\"" ++ outline, .{x - 5}),
                .fr_circ => try coords(out, "<circle r=\"#\"" ++ solid, .{x - 4}),
                .cross_circ => {
                    const k = x * @sqrt(0.5);
                    try coords(out, "<path d=\"M#,#L#,#M#,#L#,#\"" ++ outline, .{ -k, -k, k, k, k, -k, -k, k });
                },
                else => {},
            }
        },
        .f_circ => try coords(out, "<circle r=\"#\"" ++ solid, .{x}),
        .ellipse => try coords(out, "<ellipse rx=\"#\" ry=\"#\"" ++ surface, .{ x, y }),
        .fork => try coords(out, rect ++ " rx=\"2\"" ++ solid, .{ -x, -y, w, h }),
        .rounded, .stadium => try coords(out, rect ++ " rx=\"#\"" ++ surface, .{ -x, -y, w, h, if (shape == .rounded) @min(12, y) else y }),
        .text, .brace, .brace_r, .braces => {
            try coords(out, rect ++ " fill=\"none\" stroke=\"none\"/>", .{ -x, -y, w, h });
            if (shape == .brace or shape == .braces) try brace(out, 12 - x, y, -6);
            if (shape == .brace_r or shape == .braces) try brace(out, x - 12, y, 6);
        },
        .datastore => {
            try coords(out, rect ++ " fill=\"var(--_s)\" stroke=\"none\"/>", .{ -x, -y, w, h });
            try coords(out, "<path d=\"M#,#H#M#,#H#\"" ++ outline, .{ -x, -y, x, -x, y, x });
        },
        .st_rect => {
            for ([_]f64{ 0, 4, 8 }) |d| try coords(out, rect ++ rounded, .{ -x + 8 - d, -y + d, w - 8, h - 8 });
        },
        .doc, .lin_doc, .tag_doc => {
            try wave(out, x, y);
            if (shape == .lin_doc) try coords(out, "<path d=\"M#,#V#\"" ++ outline, .{ 8 - x, -y, y - 6 });
            if (shape == .tag_doc) try coords(out, "<path d=\"M#,#L#,#\"" ++ outline, .{ x - 12, y - 14, x, y - 26 });
        },
        .docs => {
            for ([_]f64{ -4, 0, 4 }) |d| {
                try coords(out, "<g transform=\"translate(#,#)\">", .{ -d, d });
                try wave(out, x - 4, y - 4);
                try out.writeAll("</g>");
            }
        },
        .flag => try coords(out, "<path d=\"M#,#q#,-10 #,0t#,0V#q#,10 #,0t#,0Z\"" ++ surface, .{ -x, 8 - y, x / 2, x, x, y - 8, -x / 2, -x, -x }),
        .folder => {
            const tab = @min(w * 0.4, 48);
            try coords(out, "<path d=\"M#,#H#L#,#H#V#H#Z\"" ++ surface, .{ -x, -y, tab - x, tab - x + 8, 8 - y, x, y, -x });
        },
        .person => {
            try coords(out, rect ++ " rx=\"12\"" ++ surface, .{ -x, 26 - y, w, h - 26 });
            try coords(out, "<circle cy=\"#\" r=\"13\"" ++ surface, .{14 - y});
        },
        .cylinder, .lin_cyl => {
            const ry = @import("flow_shapes.zig").cap(w);
            const b = y - ry;
            try coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#V#A#,# 0 0 1 #,#Z\"" ++ surface, .{ -x, -b, x, ry, x, -b, b, x, ry, -x, b });
            try coords(out, "<path d=\"M#,#A#,# 0 0 0 #,#", .{ -x, -b, x, ry, x, -b });
            if (shape == .lin_cyl) try coords(out, "M#,#A#,# 0 0 0 #,#", .{ -x, 8 - b, x, ry, x, 8 - b });
            try out.writeAll("\"" ++ outline);
        },
        .bucket => {
            const b = y - 5;
            const r = x - h / 6;
            try coords(out, "<path d=\"M#,#A#,5 0 0 1 #,#L#,#A#,5 0 0 1 #,#Z\"" ++ surface, .{ -x, -b, x, x, -b, r, b, r, -r, b });
            try coords(out, "<path d=\"M#,#A#,5 0 0 0 #,#\"" ++ outline, .{ -x, -b, x, x, -b });
        },
        .h_cyl => {
            const rx = @min(12, cut);
            const r = x - rx;
            try coords(out, "<path d=\"M#,#H#A#,# 0 0 1 #,#H#A#,# 0 0 1 #,#Z\"" ++ surface, .{ -r, -y, r, rx, y, r, y, -r, rx, y, -r, -y });
            try coords(out, "<path d=\"M#,#A#,# 0 0 0 #,#\"" ++ outline, .{ r, -y, rx, y, r, y });
        },
        .delay => try coords(out, "<path d=\"M#,#H#A#,# 0 0 1 #,#H#Z\"" ++ surface, .{ -x, -y, x - y, y, y, x - y, y, -x }),
        .curv_trap => {
            const k = h * 0.3;
            try coords(out, "<path d=\"M#,#H#A#,# 0 0 1 #,#H#L#,0Z\"" ++ surface, .{ k - x, -y, x - k, k, y, x - k, y, k - x, -x });
        },
        .bow_rect => {
            const k = h * 0.2;
            try coords(out, "<path d=\"M#,#H#A#,# 0 0 0 #,#H#A#,# 0 0 1 #,#Z\"" ++ surface, .{ k - x, -y, x, k, y, x, y, k - x, k, y, k - x, -y });
        },
        .rect, .square, .subroutine, .lin_rect, .div_rect, .win_pane, .tag_rect, .console, .browser, .state, .choice, .note, .composite, .icon, .anchor => {
            try coords(out, rect ++ rounded, .{ -x, -y, w, h });
            switch (shape) {
                .subroutine => try coords(out, "<path d=\"M#,#V#M#,#V#\"" ++ outline, .{ 8 - x, -y, y, x - 8, -y, y }),
                .lin_rect => try coords(out, "<path d=\"M#,#V#\"" ++ outline, .{ 8 - x, -y, y }),
                .div_rect => try coords(out, "<path d=\"M#,#H#\"" ++ outline, .{ -x, 8 - y, x }),
                .win_pane => try coords(out, "<path d=\"M#,#V#M#,#H#\"" ++ outline, .{ 8 - x, -y, y, -x, 8 - y, x }),
                .tag_rect => try coords(out, "<path d=\"M#,#L#,#\"" ++ outline, .{ x - 12, y, x, y - 12 }),
                .console => try coords(out, "<path d=\"M#,#H#M#,#l3,2.5l-3,2.5M#,#h4\"" ++ outline, .{ -x, 12 - y, x, 7 - x, 4 - y, 13 - x, 9 - y }),
                .browser => {
                    try coords(out, "<path d=\"M#,#H#\"" ++ outline, .{ -x, 12 - y, x });
                    for ([_]f64{ 8, 15, 22 }) |d| try coords(out, "<circle cx=\"#\" cy=\"#\" r=\"1.5\"" ++ outline, .{ d - x, 6 - y });
                },
                else => {},
            }
        },
    }
}

test "stacked documents draw three sheets and symbols hide their labels" {
    var buffer: [4096]u8 = undefined;
    var out = Writer.fixed(&buffer);
    _ = try @import("root.zig").render(std.testing.allocator, "flowchart TD\nA@{shape: docs, label: Bill} --> B@{shape: start, label: Hidden}", &out);
    const svg = out.buffered();
    try std.testing.expectEqual(3, std.mem.count(u8, svg, "<g transform=\"translate("));
    try std.testing.expect(std.mem.find(u8, svg, "y=\"4.6\" text-anchor=\"middle\">Bill</text>") != null);
    try std.testing.expect(std.mem.find(u8, svg, "<circle r=\"7\"") != null);
    try std.testing.expect(std.mem.find(u8, svg, "Hidden") == null);
}
