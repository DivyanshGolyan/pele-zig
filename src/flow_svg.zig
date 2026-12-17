const std = @import("std");
const Writer = std.Io.Writer;
const flow = @import("flowchart.zig");
const compound = @import("flow_compound_svg.zig");
const svg = @import("svg.zig");
const coords = svg.coords;
const text = @import("flow_text.zig");
const Point = flow.Point;
const shapes = @import("flow_shapes.zig");
const drawing = @import("flow_shape_svg.zig");
const usesRadius = drawing.usesRadius;
const shapeName = shapes.name;
const styles = @import("flow_style.zig");

fn edgeId(out: *Writer, graph: flow.Graph, index: usize) !void {
    const edge = graph.edges[index];
    if (edge.id) |id| return svg.escape(out, id);
    var ordinal: usize = 0;
    for (graph.edges[0..index]) |prior| {
        if (prior.from == edge.from and prior.to == edge.to) ordinal += 1;
    }
    try out.writeAll("L_");
    try svg.escape(out, graph.nodes[edge.from].id);
    try out.writeByte('_');
    try svg.escape(out, graph.nodes[edge.to].id);
    try out.print("_{d}", .{ordinal});
}

fn aligned(a: Point, b: Point) bool {
    return @abs(a.x - b.x) < 0.01 or @abs(a.y - b.y) < 0.01;
}

fn segment(out: *Writer, a: Point, b: Point, down: bool) !void {
    if (aligned(a, b)) {
        if (@abs(a.x - b.x) >= 0.01 or @abs(a.y - b.y) >= 0.01) try coords(out, "L#,#", .{ b.x, b.y });
        return;
    }
    const along = if (down) b.y - a.y else b.x - a.x;
    const across = if (down) b.x - a.x else b.y - a.y;
    const bend = along * std.math.clamp(4 * @abs(along) / @abs(across), 0.25, 0.5);
    const ux = if (down) 0 else bend;
    const uy = if (down) bend else 0;
    try coords(out, "C#,# #,# #,#", .{ a.x + ux, a.y + uy, b.x - ux, b.y - uy, b.x, b.y });
}

fn trim(marker: flow.Marker) f64 {
    return switch (marker) {
        .none => 0,
        .point => 7,
        .circle => 8,
        .cross => 4,
    };
}

fn markerSvg(out: *Writer, marker: flow.Marker, tip: Point, dx: f64, dy: f64, color: []const u8) !void {
    if (marker == .none) return;
    const x = tip.x - 4 * dx;
    const y = tip.y - 4 * dy;
    switch (marker) {
        .none => unreachable,
        .point => {
            const bx = tip.x - 8 * dx;
            const by = tip.y - 8 * dy;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"", .{ tip.x, tip.y, bx - dy * 3.36, by + dx * 3.36, bx + dy * 3.36, by - dx * 3.36 });
        },
        .circle => try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\" fill=\"", .{ x, y }),
        .cross => {
            const a = (dx - dy) * 3.5;
            const b = (dx + dy) * 3.5;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ x - a, y - b, x + a, y + b, x - b, y + a, x + b, y - a });
        },
    }
    if (marker != .cross) {
        try svg.escape(out, color);
        try out.writeAll("\" stroke=\"none\"/>");
    }
}

fn path(out: *Writer, route: []const Point, edge: flow.Edge, down: bool) !void {
    if (route.len < 2) return error.UnsupportedSyntax;
    const end = route[route.len - 1];
    const prev = route[route.len - 2];
    if (edge.linear and route.len == 2) {
        const start = route[0];
        const len = @sqrt((end.x - start.x) * (end.x - start.x) + (end.y - start.y) * (end.y - start.y));
        if (len == 0) return error.UnsupportedSyntax;
        const x = (end.x - start.x) / len;
        const y = (end.y - start.y) / len;
        try coords(out, "<path d=\"M#,#L#,#", .{ start.x + x * trim(edge.start), start.y + y * trim(edge.start), end.x - x * trim(edge.end), end.y - y * trim(edge.end) });
        return finishPath(out, edge, start, end, x, y);
    }
    const vertical = if (aligned(prev, end)) @abs(end.x - prev.x) < 0.01 else down;
    const dx: f64 = if (vertical) 0 else if (end.x < prev.x) -1 else 1;
    const dy: f64 = if (!vertical) 0 else if (end.y < prev.y) -1 else 1;
    const tip: Point = .{ .x = end.x - trim(edge.end) * dx, .y = end.y - trim(edge.end) * dy };
    const start = route[0];
    var at: Point = .{ .x = start.x + trim(edge.start) * dx, .y = start.y + trim(edge.start) * dy };
    try coords(out, "<path d=\"M#,#", .{ at.x, at.y });
    for (1..route.len - 1) |i| {
        const p = route[i];
        const next = route[i + 1];
        if (aligned(at, p) and aligned(p, next)) {
            if ((p.x - at.x) * (next.x - p.x) + (p.y - at.y) * (next.y - p.y) > 0) continue;
            return error.UnsupportedSyntax;
        }
        try segment(out, at, p, down);
        at = p;
    }
    if (edge.end != .none and !aligned(at, tip)) {
        const lead = @min(6, @abs((tip.x - at.x) * dx + (tip.y - at.y) * dy) / 4);
        if (lead >= 1) {
            const before: Point = .{ .x = tip.x - dx * lead, .y = tip.y - dy * lead };
            try segment(out, at, before, down);
            at = before;
        }
    }
    try segment(out, at, tip, down);
    try finishPath(out, edge, start, end, dx, dy);
}

fn finishPath(out: *Writer, edge: flow.Edge, start: Point, end: Point, dx: f64, dy: f64) !void {
    try out.writeByte('"');
    switch (edge.stroke) {
        .dotted => try out.writeAll(" stroke-dasharray=\"3 4\""),
        .thick => try out.writeAll(" stroke-width=\"2.5\""),
        .normal => {},
        .invisible => unreachable,
    }
    try out.writeAll("/>");
    try markerSvg(out, edge.start, start, -dx, -dy, edge.style().stroke);
    try markerSvg(out, edge.end, end, dx, dy, edge.style().stroke);
}

fn edges(out: *Writer, layout: flow.Layout) !void {
    const graph = layout.graph;
    if (graph.edges.len == 0) return;
    const down = graph.direction == .top_down or graph.direction == .bottom_up;
    var opened = false;
    for (graph.edges, layout.routes, 0..) |edge, route, i| {
        if (edge.stroke == .invisible) continue;
        if (!opened) try out.writeAll("<g class=\"pele-edges\" fill=\"none\" stroke=\"var(--_l)\" stroke-linecap=\"round\">");
        opened = true;
        try out.writeAll("<g class=\"pele-edge\" data-id=\"");
        try edgeId(out, graph, i);
        try out.writeByte('"');
        try styles.attribute(out, edge.style().line);
        try out.writeByte('>');
        try path(out, route, edge, if (layout.vertical.len > 0) layout.vertical[i] else down);
        try out.writeAll("</g>");
    }
    if (opened) try out.writeAll("</g>");
    var labels = false;
    for (graph.edges, layout.routes, 0..) |edge, route, i| {
        if (edge.label.len == 0) continue;
        if (layout.labels.len == 0 and route.len != 4) return error.UnsupportedSyntax;
        if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        labels = true;
        const x = if (layout.labels.len > 0) layout.labels[i].x else (route[1].x + route[2].x) / 2;
        const y = if (layout.labels.len > 0) layout.labels[i].y else (route[1].y + route[2].y) / 2;
        const label = if (edge.measured) |m| m.* else text.measure(edge.label, 14);
        const width = label.w + 8;
        try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try edgeId(out, graph, i);
        if (edge.style().text.len != 0) {
            try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text", .{ x - width / 2, y - 10.5, width });
            try styles.attribute(out, edge.style().text);
            try coords(out, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, y + 4.9 });
            try svg.escape(out, edge.label);
            try out.writeAll("</text></g>");
        } else {
            try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"#\" rx=\"3\" fill=\"var(--_bg)\"/>", .{ x - width / 2, y - label.h / 2, width, label.h });
            try text.drawMeasured(out, edge.label, 14, x, y, "", edge.measured);
            try out.writeAll("</g>");
        }
    }
    if (labels) try out.writeAll("</g>");
}

pub fn write(out: *Writer, layout: flow.Layout) !void {
    const nodes = layout.graph.nodes;
    const radius = for (nodes) |node| {
        if (node.asset == null and usesRadius(node.shape)) break true;
    } else false;
    var bold = false;
    for (nodes) |node| bold = bold or node.style().font & 1 != 0 or text.hasBold(node.label);
    for (layout.graph.edges) |edge| bold = bold or text.hasBold(edge.label);
    const title = layout.graph.title;
    try svg.begin(out, "flowchart", layout.width, layout.height, .{ .use_max_width = layout.graph.use_max_width, .radius = radius, .title = title.len > 0, .bold = bold });
    if (title.len > 0) {
        try coords(out, "<text class=\"pele-title\" font-weight=\"var(--_tw)\" text-anchor=\"middle\" xml:space=\"preserve\"><tspan x=\"#\" y=\"25.6\">", .{layout.width / 2});
        try svg.escape(out, title);
        try out.writeAll("</tspan></text>");
    }
    try compound.clusters(out, layout, false);
    try edges(out, layout);
    try compound.clusters(out, layout, true);
    if (nodes.len != 0) try out.writeAll("<g class=\"pele-nodes\">");
    try compound.collapsed(out, layout);
    for (nodes, layout.boxes) |node, box| {
        if (node.cluster or (node.parent != null and box.width == 0 and box.height == 0)) continue;
        try out.print("<g class=\"pele-node pele-shape-{s}", .{if (node.asset) |asset| asset.class() else shapeName(node.shape)});
        for (node.style().classes.items) |name| {
            try out.writeByte(' ');
            try svg.escape(out, name);
        }
        try out.writeAll("\" data-id=\"");
        try svg.escape(out, node.id);
        try coords(out, "\" transform=\"translate(#,#)\">", .{ box.x, box.y });
        try node.click.begin(out);
        if (node.asset) |asset| try asset.draw(out, box.height) else try styles.draw(out, node, box);
        if (node.label.len != 0 and shapes.hasLabel(node.shape)) if (node.style().ink.len == 0 and !node.style().internal and node.style().text.len == 0 and node.style().font == 0 and node.style().size == 16 and node.click.href.len == 0) {
            try text.drawMeasured(out, node.label, 16, 0, @import("layout.zig").nodeSize(node).dy, " class=\"pele-label\"", node.measured);
        } else try styles.label(out, node, @import("layout.zig").nodeSize(node).dy);
        if (node.click.href.len != 0) try out.writeAll("</a>");
        try out.writeAll("</g>");
    }
    if (nodes.len != 0) try out.writeAll("</g>");
    try out.writeAll("</svg>");
}
