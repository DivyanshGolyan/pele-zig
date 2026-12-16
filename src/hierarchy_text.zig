const std = @import("std");
const svg = @import("svg.zig");
const S = []const u8;
// Named character references from Pele text/entities.ts.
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
pub fn decode(a: std.mem.Allocator, s: S) !S {
    if (std.mem.findAny(u8, s, "&#") == null) return s;
    var out = std.Io.Writer.Allocating.init(a);
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        i += 1;
        if (ch == '#' or ch == '&') {
            var end = i;
            while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '_')) end += 1;
            if (end > i and end < s.len and s[end] == ';') {
                const key = s[i..end];
                const cp: ?u21 = if (ch == '#' and std.ascii.isDigit(key[0])) std.fmt.parseInt(u21, key, 10) catch null else named.get(key);
                if (cp) |point| {
                    var bytes: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(point, &bytes) catch 0;
                    if (point > 0 and len != 0) {
                        try out.writer.writeAll(bytes[0..len]);
                        i = end + 1;
                        continue;
                    }
                }
                if (ch == '#') {
                    try out.writer.writeByte('&');
                    continue;
                }
            }
        }
        try out.writer.writeByte(ch);
    }
    return out.written();
}
pub const Accessibility = struct {
    title: S = "",
    desc: S = "",
    pub fn consume(self: *Accessibility, a: std.mem.Allocator, s: S) !bool {
        const title = std.mem.startsWith(u8, s, "accTitle");
        if (!title and !std.mem.startsWith(u8, s, "accDescr")) return false;
        const rest = std.mem.trimStart(u8, s[8..], " \t");
        if (rest.len == 0 or rest[0] != ':') return false;
        const value = try decode(a, std.mem.trim(u8, rest[1..], " \t"));
        if (title) self.title = value else self.desc = value;
        return true;
    }
    pub fn begin(self: Accessibility, out: *std.Io.Writer, kind: S, width: f64, height: f64, style: svg.Style) !void {
        if (self.title.len == 0 and self.desc.len == 0) return svg.begin(out, kind, width, height, style);
        var buf: [2048]u8 = undefined;
        var head = std.Io.Writer.fixed(&buf);
        try svg.begin(&head, kind, width, height, style);
        const open = head.buffered();
        try out.writeAll(open[0 .. open.len - 1]);
        if (self.title.len > 0) try out.writeAll(" aria-labelledby=\"pele-title\"");
        if (self.desc.len > 0) try out.writeAll(" aria-describedby=\"pele-desc\"");
        try out.writeByte('>');
        if (self.title.len > 0) {
            try out.writeAll("<title id=\"pele-title\">");
            try svg.escape(out, self.title);
            try out.writeAll("</title>");
        }
        if (self.desc.len > 0) {
            try out.writeAll("<desc id=\"pele-desc\">");
            try svg.escape(out, self.desc);
            try out.writeAll("</desc>");
        }
    }
};
test "decode named and decimal references exactly once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("A &lt; # π", try decode(arena.allocator(), "A &amp;lt; #35; &pi;"));
}
