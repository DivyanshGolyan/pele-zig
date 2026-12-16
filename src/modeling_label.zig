const std = @import("std");
const svg = @import("svg.zig");
const measure = @import("metrics.zig").width;
const Str = []const u8;
const Label = @This();
lines: []const Str = &.{},
w: f64 = 0,
h: f64 = 0,
size: f64 = 0,
style: u8 = 0,

pub fn f(n: usize) f64 {
    return @floatFromInt(n);
}
pub fn trim(s: Str) Str {
    return std.mem.trim(u8, s, " \t\r\n");
}

pub fn init(a: std.mem.Allocator, text: Str, size: f64, max: f64, style: u8) !Label {
    if (text.len == 0) return .{};
    var lines: std.ArrayList(Str) = .empty;
    var width: f64 = 0;
    var rest = text;
    while (true) {
        var end: usize = 0;
        var skip: usize = 0;
        while (end < rest.len) : (end += 1) {
            if (rest[end] == '\n') {
                skip = 1;
                break;
            }
            if (rest[end] == '\\' or rest[end] == '<') {
                for ([_]Str{ "\\n", "<br>", "<br/>", "<br />" }) |sep| if (std.ascii.startsWithIgnoreCase(rest[end..], sep)) {
                    skip = sep.len;
                    break;
                };
                if (skip != 0) break;
            }
        }
        const segment = try decode(a, rest[0..end]);
        var words = std.mem.tokenizeAny(u8, segment, " \t");
        var start: usize = 0;
        var prev: usize = 0;
        var w: f64 = 0;
        while (words.next()) |word| {
            const pos = words.index - word.len;
            const next = w + measure(segment[prev..words.index], size, style);
            if (w > 0 and next > max) {
                try lines.append(a, segment[start..prev]);
                width = @max(width, measure(segment[start..prev], size, style));
                start = pos;
                w = measure(word, size, style);
            } else w = next;
            prev = words.index;
        }
        try lines.append(a, segment[start..]);
        width = @max(width, measure(segment[start..], size, style));
        if (skip == 0) break;
        rest = rest[end + skip ..];
    }
    return .{ .lines = lines.items, .size = size, .style = style, .w = width, .h = f(lines.items.len) * @round(size * @as(f64, if (lines.items.len > 1) 1.3 else 1.5)) };
}
pub fn draw(l: Label, o: *std.Io.Writer, x: f64, y: f64, attrs: Str) !void {
    if (l.lines.len == 0) return;
    try o.writeAll("<text");
    try o.writeAll(attrs);
    const step = l.h / f(l.lines.len);
    var top = y - l.h / 2;
    if (l.lines.len == 1 and l.style == 0) {
        try svg.coords(o, " x=\"#\" y=\"#\" text-anchor=\"middle\">", .{ x, top + step / 2 + l.size * 0.35 });
        try svg.escape(o, l.lines[0]);
    } else {
        try o.writeAll(" text-anchor=\"middle\" xml:space=\"preserve\">");
        for (l.lines) |line| {
            if (line.len > 0) {
                try svg.coords(o, "<tspan x=\"#\" y=\"#\">", .{ x, top + step / 2 + l.size * 0.35 });
                try svg.escape(o, line);
                try o.writeAll("</tspan>");
            }
            top += step;
        }
    }
    try o.writeAll("</text>");
}
pub fn marker(o: *std.Io.Writer, x: f64, y: f64, dx: f64, dy: f64) !void {
    const bx = x - dx * 8;
    const by = y - dy * 8;
    try svg.coords(o, "<path class=\"pele-marker\" d=\"M#,#L#,#L#,#Z\" fill=\"var(--_l)\" stroke=\"none\"/>", .{ x, y, bx - dy * 3.36, by + dx * 3.36, bx + dy * 3.36, by - dx * 3.36 });
}

pub const Input = struct { body: Str, title: Str = "" };
pub fn input(source: Str) !Input {
    if (source.len > 2 * 1024 * 1024) return error.UnsupportedSyntax;
    const text = trim(source);
    var lines = std.mem.splitScalar(u8, text, '\n');
    var title: Str = "";
    var front = false;
    while (lines.index) |start| {
        const raw = lines.next().?;
        const line = trim(raw);
        if (std.mem.eql(u8, line, "---")) {
            front = !front;
            continue;
        }
        if (front) {
            if (std.mem.startsWith(u8, line, "title:")) title = std.mem.trim(u8, trim(line[6..]), "\"'") else if (line.len > 0) return error.UnsupportedSyntax;
        } else if (line.len > 0 and !std.mem.startsWith(u8, line, "%%")) return .{ .body = trim(text[start..]), .title = title };
    }
    return error.UnsupportedSyntax;
}

pub fn begin(o: *std.Io.Writer, kind: Str, accTitle: Str, accDescr: Str, width: f64, height: f64, style: svg.Style) !void {
    if (accTitle.len == 0 and accDescr.len == 0) return svg.begin(o, kind, width, height, style);
    var buffer: [2048]u8 = undefined;
    var header = std.Io.Writer.fixed(&buffer);
    try svg.begin(&header, kind, width, height, style);
    try o.writeAll(header.buffered()[0 .. header.end - 1]);
    if (accTitle.len > 0) try o.writeAll(" aria-labelledby=\"pele-title\"");
    if (accDescr.len > 0) try o.writeAll(" aria-describedby=\"pele-desc\"");
    try o.writeByte('>');
    if (accTitle.len > 0) {
        try o.writeAll("<title id=\"pele-title\">");
        try svg.escape(o, accTitle);
        try o.writeAll("</title>");
    }
    if (accDescr.len > 0) {
        try o.writeAll("<desc id=\"pele-desc\">");
        try svg.escape(o, accDescr);
        try o.writeAll("</desc>");
    }
}

// Named characters from Pele's text/entities.ts. Resolve before measuring,
// then let the SVG writer escape the resulting text exactly once.
const named = std.StaticStringMap(u21).initComptime(.{
    .{ "amp", 38 },
    .{ "lt", 60 },
    .{ "gt", 62 },
    .{ "quot", 34 },
    .{ "apos", 39 },
    .{ "nbsp", 160 },
    .{ "shy", 173 },
    .{ "iexcl", 161 },
    .{ "cent", 162 },
    .{ "pound", 163 },
    .{ "curren", 164 },
    .{ "yen", 165 },
    .{ "sect", 167 },
    .{ "copy", 169 },
    .{ "laquo", 171 },
    .{ "not", 172 },
    .{ "reg", 174 },
    .{ "deg", 176 },
    .{ "plusmn", 177 },
    .{ "sup2", 178 },
    .{ "sup3", 179 },
    .{ "micro", 181 },
    .{ "para", 182 },
    .{ "middot", 183 },
    .{ "sup1", 185 },
    .{ "raquo", 187 },
    .{ "frac14", 188 },
    .{ "frac12", 189 },
    .{ "frac34", 190 },
    .{ "iquest", 191 },
    .{ "times", 215 },
    .{ "divide", 247 },
    .{ "ndash", 8211 },
    .{ "mdash", 8212 },
    .{ "lsquo", 8216 },
    .{ "rsquo", 8217 },
    .{ "sbquo", 8218 },
    .{ "ldquo", 8220 },
    .{ "rdquo", 8221 },
    .{ "bdquo", 8222 },
    .{ "dagger", 8224 },
    .{ "Dagger", 8225 },
    .{ "bull", 8226 },
    .{ "hellip", 8230 },
    .{ "permil", 8240 },
    .{ "prime", 8242 },
    .{ "Prime", 8243 },
    .{ "lsaquo", 8249 },
    .{ "rsaquo", 8250 },
    .{ "euro", 8364 },
    .{ "trade", 8482 },
    .{ "larr", 8592 },
    .{ "uarr", 8593 },
    .{ "rarr", 8594 },
    .{ "darr", 8595 },
    .{ "harr", 8596 },
    .{ "lArr", 8656 },
    .{ "uArr", 8657 },
    .{ "rArr", 8658 },
    .{ "dArr", 8659 },
    .{ "hArr", 8660 },
    .{ "forall", 8704 },
    .{ "part", 8706 },
    .{ "exist", 8707 },
    .{ "empty", 8709 },
    .{ "nabla", 8711 },
    .{ "isin", 8712 },
    .{ "notin", 8713 },
    .{ "ni", 8715 },
    .{ "prod", 8719 },
    .{ "sum", 8721 },
    .{ "minus", 8722 },
    .{ "radic", 8730 },
    .{ "infin", 8734 },
    .{ "and", 8743 },
    .{ "or", 8744 },
    .{ "cap", 8745 },
    .{ "cup", 8746 },
    .{ "int", 8747 },
    .{ "there4", 8756 },
    .{ "sim", 8764 },
    .{ "cong", 8773 },
    .{ "asymp", 8776 },
    .{ "ne", 8800 },
    .{ "equiv", 8801 },
    .{ "le", 8804 },
    .{ "ge", 8805 },
    .{ "sub", 8834 },
    .{ "sup", 8835 },
    .{ "sube", 8838 },
    .{ "supe", 8839 },
    .{ "oplus", 8853 },
    .{ "otimes", 8855 },
    .{ "perp", 8869 },
    .{ "sdot", 8901 },
    .{ "loz", 9674 },
    .{ "spades", 9824 },
    .{ "clubs", 9827 },
    .{ "hearts", 9829 },
    .{ "diams", 9830 },
    .{ "check", 10003 },
    .{ "cross", 10007 },
    .{ "AMP", 38 },
    .{ "LT", 60 },
    .{ "GT", 62 },
    .{ "QUOT", 34 },
    .{ "lsqb", 91 },
    .{ "rsqb", 93 },
    .{ "lcub", 123 },
    .{ "rcub", 125 },
    .{ "verbar", 124 },
    .{ "VerticalLine", 124 },
    .{ "midast", 42 },
    .{ "DiacriticalGrave", 96 },
    .{ "Hat", 94 },
    .{ "UnderBar", 95 },
    .{ "equals", 61 },
    .{ "colon", 58 },
    .{ "semi", 59 },
    .{ "num", 35 },
    .{ "percnt", 37 },
    .{ "lpar", 40 },
    .{ "rpar", 41 },
    .{ "lbrack", 91 },
    .{ "rbrack", 93 },
    .{ "lbrace", 123 },
    .{ "rbrace", 125 },
    .{ "vert", 124 },
    .{ "sol", 47 },
    .{ "bsol", 92 },
    .{ "quest", 63 },
    .{ "excl", 33 },
    .{ "ast", 42 },
    .{ "plus", 43 },
    .{ "comma", 44 },
    .{ "period", 46 },
    .{ "dollar", 36 },
    .{ "commat", 64 },
    .{ "grave", 96 },
    .{ "hat", 94 },
    .{ "lowbar", 95 },
    .{ "tilde", 126 },
    .{ "Alpha", 913 },
    .{ "Beta", 914 },
    .{ "Gamma", 915 },
    .{ "Delta", 916 },
    .{ "Epsilon", 917 },
    .{ "Zeta", 918 },
    .{ "Eta", 919 },
    .{ "Theta", 920 },
    .{ "Iota", 921 },
    .{ "Kappa", 922 },
    .{ "Lambda", 923 },
    .{ "Mu", 924 },
    .{ "Nu", 925 },
    .{ "Xi", 926 },
    .{ "Omicron", 927 },
    .{ "Pi", 928 },
    .{ "Rho", 929 },
    .{ "Sigma", 931 },
    .{ "Tau", 932 },
    .{ "Upsilon", 933 },
    .{ "Phi", 934 },
    .{ "Chi", 935 },
    .{ "Psi", 936 },
    .{ "Omega", 937 },
    .{ "alpha", 945 },
    .{ "beta", 946 },
    .{ "gamma", 947 },
    .{ "delta", 948 },
    .{ "epsilon", 949 },
    .{ "zeta", 950 },
    .{ "eta", 951 },
    .{ "theta", 952 },
    .{ "iota", 953 },
    .{ "kappa", 954 },
    .{ "lambda", 955 },
    .{ "mu", 956 },
    .{ "nu", 957 },
    .{ "xi", 958 },
    .{ "omicron", 959 },
    .{ "pi", 960 },
    .{ "rho", 961 },
    .{ "sigmaf", 962 },
    .{ "sigma", 963 },
    .{ "tau", 964 },
    .{ "upsilon", 965 },
    .{ "phi", 966 },
    .{ "chi", 967 },
    .{ "psi", 968 },
    .{ "omega", 969 },
});
// Mermaid expands #name; before decoding HTML references. A preceding
// ampersand remains literal, including in the sequence &#65;.
pub fn decode(a: std.mem.Allocator, raw: Str) !Str {
    var start: usize = 0;
    var pos: usize = 0;
    var result: std.ArrayList(u8) = .empty;
    while (pos < raw.len) {
        const mark = pos;
        pos += 1;
        if (raw[mark] != '&' and raw[mark] != '#') continue;
        var end = pos;
        var digits = true;
        while (end < raw.len and (std.ascii.isAlphanumeric(raw[end]) or raw[end] == '_')) : (end += 1) digits = digits and std.ascii.isDigit(raw[end]);
        if (end == pos or end == raw.len or raw[end] != ';') continue;
        const key = raw[pos..end];
        const numeric = raw[mark] == '#' and digits;
        const cp = if (numeric) std.fmt.parseInt(u21, key, 10) catch 0 else named.get(key) orelse 0;
        var encoded: [4]u8 = undefined;
        const len = if (cp > 0 and cp <= 0x10ffff) std.unicode.utf8Encode(cp, &encoded) catch 0 else 0;
        try result.appendSlice(a, raw[start..mark]);
        if (len > 0) try result.appendSlice(a, encoded[0..len]) else {
            try result.append(a, '&');
            if (numeric) try result.append(a, '#');
            try result.appendSlice(a, raw[pos .. end + 1]);
        }
        pos = end + 1;
        start = pos;
    }
    if (start == 0) return raw;
    try result.appendSlice(a, raw[start..]);
    return result.items;
}

test "decode Mermaid shorthand before escaping HTML references" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("&lt; ✓ &A &#55296;", try decode(arena.allocator(), "&amp;lt; #10003; &#65; #55296;"));
}
