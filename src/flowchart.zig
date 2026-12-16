pub const Direction = enum { top_down, bottom_up, left_right, right_left };
pub const Shape = enum { rect, rounded, stadium, circle, diamond, hexagon, double_circle, subroutine, cylinder, square };
pub const Node = struct {
    id: []const u8,
    label: []const u8,
    shape: Shape = .rect,
};
pub const Marker = enum { none, point, circle, cross };
pub const Stroke = enum { normal, dotted, thick, invisible };
pub const Edge = struct {
    from: usize,
    to: usize,
    label: []const u8 = "",
    id: ?[]const u8 = null,
    start: Marker = .none,
    end: Marker = .point,
    stroke: Stroke = .normal,
};
pub const Graph = struct {
    direction: Direction,
    nodes: []const Node,
    edges: []const Edge,
};
pub const Box = struct {
    x: f64,
    y: f64,
    width: f64,
    height: f64,
};
pub const Point = struct { x: f64, y: f64 };
pub const Layout = struct {
    graph: Graph,
    width: f64,
    height: f64,
    boxes: []const Box,
    routes: []const []const Point,
};
