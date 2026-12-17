const std = @import("std");
const detection = @import("detect.zig");
const units = @import("output_limit.zig").units;
const Text = []const u8;

pub const Diagnostic = struct {
    buffer: []u8,
    detail: ?struct {
        code: Text,
        message: Text,
        type: ?Text = null,
        mermaidType: ?Text = null,
        line: usize = 0,
        column: usize = 0,
        snippet: Text = "",
    } = null,
    insufficient_buffer: bool = false,
};

pub const Scope = struct {
    output: ?*Diagnostic = null,
    source: Text = "",

    pub fn restore(previous: Scope) void {
        active = previous;
    }
};
threadlocal var active: Scope = .{};

pub fn begin(output: ?*Diagnostic, source: Text) Scope {
    const previous = active;
    if (output) |d| d.* = .{ .buffer = d.buffer };
    active = .{ .output = output, .source = source };
    return previous;
}

fn save(d: *Diagnostic, code: Text, message: Text, typed: bool) void {
    d.detail = .{ .code = code, .message = message };
    if (typed) {
        if (detection.detectSource(active.source)) |kind| {
            d.detail.?.type = kind.type;
            d.detail.?.mermaidType = kind.mermaidType;
        }
    }
}

fn report(code: Text, typed: bool, comptime fmt: Text, args: anytype) void {
    const d = active.output orelse return;
    const message = std.fmt.bufPrint(d.buffer, fmt, args) catch {
        d.insufficient_buffer = true;
        return;
    };
    save(d, code, message, typed);
}

pub fn unknown() void {
    report("unsupported-diagram", false, "No diagram type detected for the given text.", .{});
}

pub fn limit(kind: enum { source, output, edges }, n: usize) error{LimitExceeded} {
    switch (kind) {
        .source => report("limit", false, "Diagram source is longer than the limit of {d} characters.", .{n}),
        .output => report("limit", true, "Diagram output is longer than the limit of {d} characters.", .{n}),
        .edges => report("limit", true, "Edge limit exceeded. The limit is {d}.", .{n}),
    }
    return error.LimitExceeded;
}

pub fn semantic(comptime fmt: Text, args: anytype) error{SemanticError} {
    report("semantic", true, fmt, args);
    return error.SemanticError;
}

// Use an original source slice for the offending token, or null for EOF.
pub fn syntax(token: ?Text, detail: ?Text) void {
    const d = active.output orelse return;
    const src = active.source;
    const at = if (token) |t| @intFromPtr(t.ptr) -% @intFromPtr(src.ptr) else std.mem.trimEnd(u8, src, &std.ascii.whitespace).len;
    if (at > src.len) return;
    const start = if (std.mem.findScalarLast(u8, src[0..at], '\n')) |i| i + 1 else 0;
    const end = std.mem.findScalarPos(u8, src, at, '\n') orelse src.len;
    const line = std.mem.countScalar(u8, src[0..start], '\n') + 1;
    const column = units(src[start..at]) + 1;
    var w = std.Io.Writer.fixed(d.buffer);
    d.insufficient_buffer = true;
    if (detail != null) {
        w.print("Parse error on line {d}:\n", .{line}) catch return;
    } else w.print("Lexical error on line {d}. Unrecognized text.\n", .{line}) catch return;
    const first = w.end;
    w.writeAll(src[start..end]) catch return;
    w.writeByte('\n') catch return;
    w.splatByteAll('-', column - 1) catch return;
    w.writeByte('^') catch return;
    const snippet = w.buffered()[first..];
    if (detail) |expected| w.print("\n{s}", .{expected}) catch return;
    d.insufficient_buffer = false;
    save(d, "syntax", w.buffered(), true);
    d.detail.?.line = line;
    d.detail.?.column = column;
    d.detail.?.snippet = snippet;
}
