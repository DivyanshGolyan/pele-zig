const std = @import("std");
const Shape = @import("flowchart.zig").Shape;
const Text = []const u8;

// Only lowercase names without underscores are valid in @{shape: ...}.
const names = [_]struct { shape: Shape, canonical: Text, aliases: []const Text = &.{} }{
    .{ .shape = .rect, .canonical = "rect", .aliases = &.{ "proc", "process", "rectangle" } },
    .{ .shape = .rounded, .canonical = "rounded", .aliases = &.{"event"} },
    .{ .shape = .stadium, .canonical = "stadium", .aliases = &.{ "terminal", "pill" } },
    .{ .shape = .subroutine, .canonical = "fr-rect", .aliases = &.{ "subprocess", "subproc", "framed-rectangle", "subroutine" } },
    .{ .shape = .cylinder, .canonical = "cyl", .aliases = &.{ "db", "database", "cylinder" } },
    .{ .shape = .datastore, .canonical = "datastore", .aliases = &.{"data-store"} },
    .{ .shape = .folder, .canonical = "folder", .aliases = &.{"directory"} },
    .{ .shape = .bucket, .canonical = "bucket" },
    .{ .shape = .console, .canonical = "console" },
    .{ .shape = .browser, .canonical = "browser" },
    .{ .shape = .person, .canonical = "person" },
    .{ .shape = .circle, .canonical = "circle", .aliases = &.{"circ"} },
    .{ .shape = .bang, .canonical = "bang" },
    .{ .shape = .cloud, .canonical = "cloud" },
    .{ .shape = .diamond, .canonical = "diam", .aliases = &.{ "decision", "diamond", "question" } },
    .{ .shape = .hexagon, .canonical = "hex", .aliases = &.{ "hexagon", "prepare" } },
    .{ .shape = .lean_r, .canonical = "lean-r", .aliases = &.{ "lean-right", "in-out" } },
    .{ .shape = .lean_l, .canonical = "lean-l", .aliases = &.{ "lean-left", "out-in" } },
    .{ .shape = .trap_b, .canonical = "trap-b", .aliases = &.{ "priority", "trapezoid-bottom", "trapezoid" } },
    .{ .shape = .trap_t, .canonical = "trap-t", .aliases = &.{ "manual", "trapezoid-top", "inv-trapezoid" } },
    .{ .shape = .double_circle, .canonical = "dbl-circ", .aliases = &.{ "double-circle", "doublecircle" } },
    .{ .shape = .text, .canonical = "text" },
    .{ .shape = .notch_rect, .canonical = "notch-rect", .aliases = &.{ "card", "notched-rectangle" } },
    .{ .shape = .lin_rect, .canonical = "lin-rect", .aliases = &.{ "lined-rectangle", "lined-process", "lin-proc", "shaded-process" } },
    .{ .shape = .sm_circ, .canonical = "sm-circ", .aliases = &.{ "start", "small-circle" } },
    .{ .shape = .fr_circ, .canonical = "fr-circ", .aliases = &.{ "stop", "framed-circle" } },
    .{ .shape = .fork, .canonical = "fork", .aliases = &.{"join"} },
    .{ .shape = .hourglass, .canonical = "hourglass", .aliases = &.{"collate"} },
    .{ .shape = .brace, .canonical = "brace", .aliases = &.{ "comment", "brace-l" } },
    .{ .shape = .brace_r, .canonical = "brace-r" },
    .{ .shape = .braces, .canonical = "braces" },
    .{ .shape = .bolt, .canonical = "bolt", .aliases = &.{ "com-link", "lightning-bolt" } },
    .{ .shape = .doc, .canonical = "doc", .aliases = &.{"document"} },
    .{ .shape = .delay, .canonical = "delay", .aliases = &.{"half-rounded-rectangle"} },
    .{ .shape = .h_cyl, .canonical = "h-cyl", .aliases = &.{ "das", "horizontal-cylinder" } },
    .{ .shape = .lin_cyl, .canonical = "lin-cyl", .aliases = &.{ "disk", "lined-cylinder" } },
    .{ .shape = .curv_trap, .canonical = "curv-trap", .aliases = &.{ "curved-trapezoid", "display" } },
    .{ .shape = .div_rect, .canonical = "div-rect", .aliases = &.{ "div-proc", "divided-rectangle", "divided-process" } },
    .{ .shape = .tri, .canonical = "tri", .aliases = &.{ "extract", "triangle" } },
    .{ .shape = .win_pane, .canonical = "win-pane", .aliases = &.{ "internal-storage", "window-pane" } },
    .{ .shape = .f_circ, .canonical = "f-circ", .aliases = &.{ "junction", "filled-circle" } },
    .{ .shape = .notch_pent, .canonical = "notch-pent", .aliases = &.{ "loop-limit", "notched-pentagon" } },
    .{ .shape = .flip_tri, .canonical = "flip-tri", .aliases = &.{ "manual-file", "flipped-triangle" } },
    .{ .shape = .sl_rect, .canonical = "sl-rect", .aliases = &.{ "manual-input", "sloped-rectangle" } },
    .{ .shape = .docs, .canonical = "docs", .aliases = &.{ "documents", "st-doc", "stacked-document" } },
    .{ .shape = .st_rect, .canonical = "st-rect", .aliases = &.{ "procs", "processes", "stacked-rectangle" } },
    .{ .shape = .bow_rect, .canonical = "bow-rect", .aliases = &.{ "stored-data", "bow-tie-rectangle" } },
    .{ .shape = .cross_circ, .canonical = "cross-circ", .aliases = &.{ "summary", "crossed-circle" } },
    .{ .shape = .tag_doc, .canonical = "tag-doc", .aliases = &.{"tagged-document"} },
    .{ .shape = .tag_rect, .canonical = "tag-rect", .aliases = &.{ "tagged-rectangle", "tag-proc", "tagged-process" } },
    .{ .shape = .flag, .canonical = "flag", .aliases = &.{"paper-tape"} },
    .{ .shape = .odd, .canonical = "odd" },
    .{ .shape = .lin_doc, .canonical = "lin-doc", .aliases = &.{"lined-document"} },
    .{ .shape = .state, .canonical = "state" },
    .{ .shape = .choice, .canonical = "choice" },
    .{ .shape = .note, .canonical = "note" },
    .{ .shape = .composite, .canonical = "composite" },
    .{ .shape = .icon, .canonical = "icon" },
    .{ .shape = .anchor, .canonical = "anchor" },
};

pub fn lookup(value: Text) ?Shape {
    for (names) |entry| {
        if (std.mem.eql(u8, entry.canonical, value)) return entry.shape;
        for (entry.aliases) |alias| if (std.mem.eql(u8, alias, value)) return entry.shape;
    }
    return null;
}

pub fn name(shape: Shape) Text {
    switch (shape) {
        .square => return "rect",
        .ellipse => return "ellipse",
        else => inline for (names) |entry| {
            if (shape == entry.shape) return entry.canonical;
        },
    }
    unreachable;
}

pub const Size = struct { w: f64, h: f64, dy: f64 = 0 };

pub fn cap(w: f64) f64 {
    return @min(12, @max(6, w / 14));
}

pub fn hasLabel(shape: Shape) bool {
    return switch (shape) {
        .sm_circ, .f_circ, .fr_circ, .fork, .hourglass, .cross_circ, .bolt => false,
        else => true,
    };
}

pub fn size(shape: Shape, tw: f64, th: f64) Size {
    const w = tw + 36;
    const h = th + 24;
    return switch (shape) {
        .stadium => .{ .w = tw + h / 2 + 28, .h = h },
        .subroutine => .{ .w = w + 16, .h = h },
        .hexagon, .lean_l, .lean_r, .trap_b, .trap_t => .{ .w = w + h / 2, .h = h },
        .odd, .delay => .{ .w = w + h / 4, .h = h },
        .cylinder, .lin_cyl => blk: {
            const width = @max(w, 56);
            const ry = cap(width);
            const extra: f64 = if (shape == .lin_cyl) 8 else 0;
            break :blk .{ .w = width, .h = h + 2 * ry + extra, .dy = (ry + extra) / 2 };
        },
        .diamond => .{ .w = tw + 16 + 1.6 * (th + 8), .h = (tw + 16) / 1.6 + (th + 8) },
        .circle, .double_circle => blk: {
            const extra: f64 = if (shape == .circle) 16 else 26;
            const d = @max(28, @sqrt(tw * tw + th * th)) + extra;
            break :blk .{ .w = d, .h = d };
        },
        .ellipse => .{ .w = tw * 1.3 + 36, .h = th * 1.2 + 24 },
        .text => .{ .w = tw + 8, .h = th + 8 },
        .sm_circ, .f_circ => .{ .w = 14, .h = 14 },
        .fr_circ => .{ .w = 18, .h = 18 },
        .fork => .{ .w = 72, .h = 8 },
        .hourglass => .{ .w = 32, .h = 40 },
        .cross_circ => .{ .w = 44, .h = 44 },
        .bolt => .{ .w = 36, .h = 56 },
        .lin_rect => .{ .w = w + 8, .h = h },
        .div_rect => .{ .w = w, .h = h + 8, .dy = 4 },
        .win_pane, .st_rect => .{ .w = w + 8, .h = h + 8, .dy = 4 },
        .tri, .flip_tri => blk: {
            const width = @max(1.6 * tw + 40, 80);
            const height = (th + 10) / (1 - (tw + 8) / width);
            const dy = height / 2 - 10 - th / 2;
            break :blk .{ .w = width, .h = height, .dy = if (shape == .tri) dy else -dy };
        },
        .sl_rect => .{ .w = w, .h = h + 10, .dy = 5 },
        .notch_pent => .{ .w = w, .h = h },
        .h_cyl => .{ .w = w + 2 * @min(12, h / 4), .h = h },
        .doc, .tag_doc => .{ .w = w, .h = h + 10, .dy = -5 },
        .lin_doc => .{ .w = w + 8, .h = h + 10, .dy = -5 },
        .docs => .{ .w = w + 8, .h = h + 18, .dy = -1 },
        .flag => .{ .w = w, .h = h + 16 },
        .folder => .{ .w = @max(w, 64), .h = h + 8, .dy = 4 },
        .bucket => .{ .w = w + 20, .h = h + 10, .dy = 3 },
        .console, .browser => .{ .w = @max(w, 72), .h = h + 12, .dy = 6 },
        .person => .{ .w = @max(w, 56), .h = h + 26, .dy = 13 },
        .bang => .{ .w = w + 28, .h = h + 24 },
        .cloud => .{ .w = w + 32, .h = h + 24 },
        .brace, .brace_r => .{ .w = w + 12, .h = h },
        .braces => .{ .w = w + 24, .h = h },
        .curv_trap => .{ .w = w + h * 0.6, .h = h },
        .bow_rect => .{ .w = w + h * 0.4, .h = h },
        else => .{ .w = @max(48, w), .h = h },
    };
}

pub fn span(shape: Shape, w: f64, h: f64, sideways: bool) f64 {
    const cross = if (sideways) h else w;
    return @max(0, switch (shape) {
        .circle, .double_circle, .diamond, .ellipse, .sm_circ, .f_circ, .fr_circ, .cross_circ => cross * 0.6,
        .stadium => if (sideways) h * 0.6 else w - h,
        .cylinder => if (sideways) h - 36 else w * 0.6,
        .lin_cyl => if (sideways) h - 44 else w * 0.6,
        .hexagon => if (sideways) h * 0.5 else w - h / 2 - 12,
        .odd => if (sideways) 0 else w - 24,
        .lean_l, .lean_r, .trap_b, .trap_t => if (sideways) 0 else w - h / 2 - 24,
        .fork => cross - 8,
        .st_rect => cross - 32,
        .rect, .square, .rounded, .subroutine, .text, .notch_rect, .lin_rect, .div_rect, .win_pane, .notch_pent, .datastore, .console, .browser, .tag_rect => cross - 24,
        else => 0,
    });
}

pub const Side = enum { top, right, bottom, left };

fn bulge(t: f64, half: f64, depth: f64) f64 {
    const k = @min(1, @abs(t) / half);
    return depth * (1 - @sqrt(1 - k * k));
}

pub fn inset(shape: Shape, w: f64, h: f64, side: Side, t: f64) f64 {
    const horizontal = side == .right or side == .left;
    return switch (shape) {
        .circle, .double_circle, .ellipse, .sm_circ, .f_circ, .fr_circ, .cross_circ => if (horizontal) bulge(t, h / 2, w / 2) else bulge(t, w / 2, h / 2),
        .diamond => if (horizontal) @abs(t) * w / h else @abs(t) * h / w,
        .hexagon => if (horizontal) @abs(t) / 2 else 0,
        .stadium => if (horizontal) bulge(t, h / 2, h / 2) else 0,
        .cylinder, .lin_cyl => if (horizontal) 0 else bulge(t, w / 2, cap(w)),
        .odd => if (side == .left) h / 4 else 0,
        .lean_l, .lean_r, .trap_b, .trap_t => if (horizontal) h / 8 else 0,
        .tri, .flip_tri, .bolt => if (horizontal) w / 4 else 0,
        .sl_rect => if (side == .top) 5 else 0,
        .hourglass => if (horizontal) w / 2 else 0,
        .doc, .docs, .tag_doc, .lin_doc => if (side == .bottom) 10 else 0,
        .flag => if (horizontal) 0 else 8,
        .bucket => if (horizontal) h / 12 else 0,
        .bang => 3,
        .cloud => if (horizontal) 2 else 1,
        .bow_rect => if (side == .right) h * 0.2 else 0,
        else => 0,
    };
}

test "all documented aliases preserve their canonical shape name" {
    for (names) |entry| {
        try std.testing.expectEqualStrings(entry.canonical, name(entry.shape));
        try std.testing.expectEqual(entry.shape, lookup(entry.canonical).?);
        for (entry.aliases) |alias| try std.testing.expectEqual(entry.shape, lookup(alias).?);
    }
}

test "triangle labels shift toward the base and document edges meet the wave" {
    const up = size(.tri, 32, 24);
    const down = size(.flip_tri, 32, 24);
    try std.testing.expectEqual(up.h, down.h);
    try std.testing.expectEqual(up.dy, -down.dy);
    try std.testing.expectEqual(up.h / 2 - 10, up.dy + 12);
    try std.testing.expectEqual(10, inset(.doc, 68, 58, .bottom, 0));
    try std.testing.expectEqual(0, inset(.doc, 68, 58, .top, 0));
    try std.testing.expectEqual(0, span(.lean_l, 92, 48, true));
    try std.testing.expectEqual(44, span(.lean_l, 92, 48, false));
}
