const std = @import("std");
const svg = @import("svg.zig");
const f = @import("flowchart.zig");
const Writer = std.Io.Writer;
const text = @import("flow_text.zig");
const coords = svg.coords;

fn gap(l: f.Layout, b: f.Box, x: f64, half: f64) f64 {
    var distance = std.math.inf(f64);
    for (l.routes) |route| for (route) |pt| {
        if (@round(pt.y) == @round(b.y - b.height / 2) and @abs(pt.x - b.x) < b.width / 2) distance = @min(distance, @abs(pt.x - x) - half);
    };
    return distance;
}
fn title(out: *Writer, label: []const u8, x: f64, y: f64, outline: bool) !void {
    try text.draw(out, label, 16, x, y - 5.6, if (outline) " fill=\"none\" stroke=\"color-mix(in srgb,var(--_a) 50%,var(--_bg))\" stroke-width=\"5\" stroke-linejoin=\"round\"" else " class=\"pele-cluster-label\" fill=\"var(--_m)\"");
}
fn paint(out: *Writer, l: f.Layout, i: usize, overlay: bool, opened: *bool) anyerror!void {
    const n = l.graph.nodes[i];
    const b = l.boxes[i];
    if (!n.cluster or n.collapsed or b.width == 0) return;
    const left = b.x - b.width / 2;
    const top = b.y - b.height / 2;
    const label = text.measure(n.label, 16);
    const half = label.w / 2;
    const baseline = top + 8 + label.h / 2 + 5.6;
    var x = left + 14 + half;
    var best: f64 = -1;
    for ([_]f64{ x, b.x, left + b.width - 14 - half }) |candidate| {
        const distance = gap(l, b, candidate, half);
        if (distance >= 6 or distance > best + 0.5) {
            x = candidate;
            best = distance;
        }
        if (distance >= 6) break;
    }
    const struck = half > 0 and gap(l, b, x, half) < 4;
    if (!overlay or struck) {
        if (!opened.*) try out.writeAll(if (overlay) "<g class=\"pele-cluster-titles\">" else "<g class=\"pele-clusters\">");
        opened.* = true;
        try out.writeAll(if (overlay) "<g class=\"pele-cluster-title\" data-id=\"" else "<g class=\"pele-cluster\" data-id=\"");
        try svg.escape(out, n.id);
        try out.writeAll("\">");
        if (!overlay) try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_a)\" fill-opacity=\"0.5\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>", .{ left, top, b.width, b.height });
        if (overlay) try title(out, n.label, x, baseline, true);
        if (overlay == struck and half > 0) try title(out, n.label, x, baseline, false);
        try out.writeAll("</g>");
    }
    var j = l.graph.nodes.len;
    while (j > 0) {
        j -= 1;
        if (l.graph.nodes[j].parent == i) try paint(out, l, j, overlay, opened);
    }
}
pub fn clusters(out: *Writer, l: f.Layout, overlay: bool) !void {
    var opened = false;
    var j = l.graph.nodes.len;
    while (j > 0) {
        j -= 1;
        if (l.graph.nodes[j].parent == null) try paint(out, l, j, overlay, &opened);
    }
    if (opened) try out.writeAll("</g>");
}
pub fn collapsed(out: *Writer, l: f.Layout) !void {
    for (l.graph.nodes, l.boxes) |n, b| {
        if (!n.collapsed or b.width == 0) continue;
        try out.writeAll("<g class=\"pele-node pele-shape-collapsedGroup\" data-id=\"");
        try svg.escape(out, n.id);
        try coords(out, "\" transform=\"translate(#,#)\">", .{ b.x, b.y });
        const rect = "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" fill=\"var(--_s)\" stroke=\"var(--_b)\" style=\"rx:var(--_r)\"/>";
        try coords(out, rect, .{ 6 - b.width / 2, 8 - b.height / 2, b.width - 12, b.height - 8 });
        try coords(out, rect, .{ -b.width / 2, -b.height / 2, b.width, b.height - 4 });
        try text.draw(out, n.label, 16, 0, -2, " class=\"pele-label\"");
        try out.writeAll("</g>");
    }
}
