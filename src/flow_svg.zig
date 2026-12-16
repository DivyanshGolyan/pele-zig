const std = @import("std");
const Writer = std.Io.Writer;
const flow = @import("flowchart.zig");
const svg = @import("svg.zig");
const coords = svg.coords;
const metrics = @import("metrics.zig");
const Point = flow.Point;
const surface = " fill=\"var(--_s)\" stroke=\"var(--_b)\"";
const outline = " fill=\"none\" stroke=\"var(--_b)\"/>";

fn usesRadius(shape: flow.Shape) bool {
    return shape == .rect or shape == .square or shape == .subroutine;
}

fn shapeName(shape: flow.Shape) []const u8 {
    return switch (shape) {
        .square, .rect => "rect",
        .rounded => "rounded",
        .stadium => "stadium",
        .circle => "circle",
        .double_circle => "dbl-circ",
        .diamond => "diam",
        .hexagon => "hex",
        .subroutine => "fr-rect",
        .cylinder => "cyl",
    };
}

fn shapeSvg(out: *Writer, shape: flow.Shape, box: flow.Box) !void {
    const x = box.width / 2;
    const y = box.height / 2;
    switch (shape) {
        .circle, .double_circle => {
            try coords(out, "<circle r=\"#\"" ++ surface ++ "/>", .{x});
            if (shape == .double_circle) try coords(out, "<circle r=\"#\"" ++ outline, .{x - 5});
        },
        .diamond => try coords(out, "<polygon points=\"0,# #,0 0,# #,0\"" ++ surface ++ "/>", .{ -y, x, y, -x }),
        .hexagon => try coords(out, "<polygon points=\"#,# #,# #,0 #,# #,# #,0\"" ++ surface ++ "/>", .{ 12 - x, -y, x - 12, -y, x, x - 12, y, 12 - x, y, -x }),
        .cylinder => {
            const r = @import("layout.zig").cap(box.width);
            const h = y - r;
            try coords(out, "<path d=\"M#,#A#,# 0 0 1 #,#V#A#,# 0 0 1 #,#Z\"" ++ surface ++ "/>", .{ -x, -h, x, r, x, -h, h, x, r, -x, h });
            try coords(out, "<path d=\"M#,#A#,# 0 0 0 #,#\"" ++ outline, .{ -x, -h, x, r, x, -h });
        },
        .rect, .square, .subroutine, .rounded, .stadium => {
            try coords(out, "<rect x=\"#\" y=\"#\" width=\"#\" height=\"#\"", .{ -x, -y, box.width, box.height });
            if (!usesRadius(shape)) try coords(out, " rx=\"#\"", .{if (shape == .rounded) y / 2 else y});
            try out.writeAll(surface);
            if (usesRadius(shape)) try out.writeAll(" style=\"rx:var(--_r)\"");
            try out.writeAll("/>");
            if (shape == .subroutine) try coords(out, "<path d=\"M#,#V#M#,#V#\"" ++ outline, .{ 8 - x, -y, y, x - 8, -y, y });
        },
    }
}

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

fn markerSvg(out: *Writer, marker: flow.Marker, tip: Point, dx: f64, dy: f64) !void {
    if (marker == .none) return;
    const x = tip.x - 4 * dx;
    const y = tip.y - 4 * dy;
    switch (marker) {
        .none => unreachable,
        .point => {
            const bx = tip.x - 8 * dx;
            const by = tip.y - 8 * dy;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ tip.x, tip.y, bx - dy * 3.36, by + dx * 3.36, bx + dy * 3.36, by - dx * 3.36 });
        },
        .circle => try coords(out, "<circle class=\"pele-marker\" cx=\"#\" cy=\"#\" r=\"3.5\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ x, y }),
        .cross => {
            const a = (dx - dy) * 3.5;
            const b = (dx + dy) * 3.5;
            try coords(out, "<path class=\"pele-marker\" d=\"M#,#L#,#M#,#L#,#\"/>", .{ x - a, y - b, x + a, y + b, x - b, y + a, x + b, y - a });
        },
    }
}

fn path(out: *Writer, route: []const Point, edge: flow.Edge, down: bool) !void {
    if (route.len < 2) return error.UnsupportedSyntax;
    const end = route[route.len - 1];
    const prev = route[route.len - 2];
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
    try out.writeByte('"');
    switch (edge.stroke) {
        .dotted => try out.writeAll(" stroke-dasharray=\"3 4\""),
        .thick => try out.writeAll(" stroke-width=\"2.5\""),
        .normal => {},
        .invisible => unreachable,
    }
    try out.writeAll("/>");
    try markerSvg(out, edge.start, start, -dx, -dy);
    try markerSvg(out, edge.end, end, dx, dy);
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
        try out.writeAll("\">");
        try path(out, route, edge, down);
        try out.writeAll("</g>");
    }
    if (opened) try out.writeAll("</g>");
    var labels = false;
    for (graph.edges, layout.routes, 0..) |edge, route, i| {
        if (edge.label.len == 0) continue;
        if (route.len != 4) return error.UnsupportedSyntax;
        if (!labels) try out.writeAll("<g class=\"pele-edge-labels\" font-size=\"14\">");
        labels = true;
        const x = (route[1].x + route[2].x) / 2;
        const y = (route[1].y + route[2].y) / 2;
        const width = metrics.width(edge.label, 14, 0) + 8;
        try out.writeAll("<g class=\"pele-edge-label\" data-id=\"");
        try edgeId(out, graph, i);
        try coords(out, "\"><rect x=\"#\" y=\"#\" width=\"#\" height=\"21\" rx=\"3\" fill=\"var(--_bg)\"/><text x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x - width / 2, y - 10.5, width, x, y + 4.9 });
        try svg.escape(out, edge.label);
        try out.writeAll("</text></g>");
    }
    if (labels) try out.writeAll("</g>");
}

pub fn write(out: *Writer, layout: flow.Layout) !void {
    const nodes = layout.graph.nodes;
    const radius = for (nodes) |node| {
        if (usesRadius(node.shape)) break true;
    } else false;
    try svg.begin(out, "flowchart", layout.width, layout.height, .{ .radius = radius });
    try edges(out, layout);
    if (nodes.len != 0) try out.writeAll("<g class=\"pele-nodes\">");
    for (nodes, layout.boxes) |node, box| {
        try out.print("<g class=\"pele-node pele-shape-{s}\" data-id=\"", .{shapeName(node.shape)});
        try svg.escape(out, node.id);
        try coords(out, "\" transform=\"translate(#,#)\">", .{ box.x, box.y });
        try shapeSvg(out, node.shape, box);
        if (node.label.len != 0) {
            const y: f64 = if (node.shape == .cylinder) 5.6 + @import("layout.zig").cap(box.width) / 2 else 5.6;
            try coords(out, "<text class=\"pele-label\" x=\"0\" y=\"#\" text-anchor=\"middle\">", .{y});
            try svg.escape(out, node.label);
            try out.writeAll("</text>");
        }
        try out.writeAll("</g>");
    }
    if (nodes.len != 0) try out.writeAll("</g>");
    try out.writeAll("</svg>");
}
