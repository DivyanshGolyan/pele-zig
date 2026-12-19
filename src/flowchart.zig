pub const Direction = enum { top_down, bottom_up, left_right, right_left };
pub const Shape = enum {
    rect,
    rounded,
    stadium,
    subroutine,
    cylinder,
    datastore,
    folder,
    bucket,
    console,
    browser,
    person,
    circle,
    bang,
    cloud,
    diamond,
    hexagon,
    lean_r,
    lean_l,
    trap_b,
    trap_t,
    double_circle,
    text,
    notch_rect,
    lin_rect,
    sm_circ,
    fr_circ,
    fork,
    hourglass,
    brace,
    brace_r,
    braces,
    bolt,
    doc,
    delay,
    h_cyl,
    lin_cyl,
    curv_trap,
    div_rect,
    tri,
    win_pane,
    f_circ,
    notch_pent,
    flip_tri,
    sl_rect,
    docs,
    st_rect,
    bow_rect,
    cross_circ,
    tag_doc,
    tag_rect,
    flag,
    odd,
    lin_doc,
    state,
    choice,
    note,
    composite,
    icon,
    anchor,
    ellipse,
    square,
};
const Style = @import("flow_style.zig").Style;
pub const Node = struct {
    pub fn style(self: *const @This()) *const Style {
        return self.custom orelse &.{};
    }
    custom: ?*Style = null,
    measured: ?*const @import("flow_text.zig").Size = null,

    click: @import("flow_links.zig").Click = .{},
    id: []const u8,
    label: []const u8,
    shape: Shape = .rect,
    asset: ?*const @import("flow_asset.zig") = null,
    parent: ?usize = null,
    cluster: bool = false,
    collapsed: bool = false,
    direction: ?Direction = null,
};
pub const Marker = enum { none, point, circle, cross };
pub const Stroke = enum { normal, dotted, thick, invisible };
pub const Edge = struct {
    pub fn style(self: *const @This()) *const Style {
        return self.custom orelse &.{ .size = 14 };
    }
    pub fn labelSize(self: *const @This()) @import("flow_text.zig").Size {
        return if (self.measured) |m| m.* else @import("flow_text.zig").measureStyled(self.label, self.style().size, self.style().font);
    }
    custom: ?*Style = null,
    measured: ?*const @import("flow_text.zig").Size = null,

    linear: bool = false,
    minlen: usize = 1,
    from: usize,
    to: usize,
    label: []const u8 = "",
    id: ?[]const u8 = null,
    start: Marker = .none,
    end: Marker = .point,
    stroke: Stroke = .normal,
};
pub const Graph = struct {
    use_max_width: bool = true,
    styled: bool = false,
    direction: Direction,
    title: []const u8 = "",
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
    labels: []const Point = &.{},
    vertical: []const bool = &.{},
};
