const std = @import("std");
const uucode = @import("uucode");

/// Finds URLs and file paths in terminal text.
///
/// The matcher is liberal in what it accepts after a scheme, with exceptions
/// for text that commonly surrounds a URL (such as a Markdown link or the end
/// of a sentence):
///
/// 1. A match does not end with `.` or `,`.
/// 2. A match ends with `)` or `]` only if it contains the opening bracket.
///
/// This handles the following two cases:
///
///   "https://en.wikipedia.org/wiki/Rust_(video_game)" (include parens)
///   "(https://example.com)" (do not include the parens)
///
/// Each match is searched for as if the text began where the last one ended.
pub const Iterator = struct {
    text: []const u8,
    offset: usize = 0,

    pub fn next(self: *Iterator) ?Match {
        const match = find(self.text[self.offset..]) orelse {
            self.offset = self.text.len;
            return null;
        };
        defer self.offset += match.end;
        return .{
            .start = self.offset + match.start,
            .end = self.offset + match.end,
        };
    }
};

/// A non-empty range of bytes.
pub const Match = struct { start: usize, end: usize };

const schemes = [_][]const u8{
    "http://", "https://", "mailto:", "ftp://",    "file:",     "ssh:",  "git://",
    "tel:",    "magnet:",  "ipfs://", "ipns://", "gemini://", "gopher://", "news:",
};

fn find(text: []const u8) ?Match {
    var start: usize = 0;
    while (start < text.len) : (start += std.unicode.utf8ByteSequenceLength(text[start]) catch 1) {
        const end = schemeUrl(text, start) orelse
            rootedPath(text, start) orelse
            barePath(text, start) orelse
            continue;
        return .{ .start = start, .end = end };
    }
    return null;
}

/// The end of a URL with an explicit scheme (http, mailto, ftp, etc.).
fn schemeUrl(text: []const u8, start: usize) ?usize {
    var pos = for (schemes) |scheme| {
        if (std.mem.startsWith(u8, text[start..], scheme)) break start + scheme.len;
    } else return null;

    var end: ?usize = null;
    while (pos < text.len) {
        if (ipv6End(text, pos)) |ipv6_end| {
            pos = ipv6_end;
            end = pos;
            continue;
        }

        const run_end = schemeRunEnd(text, pos);
        if (run_end == pos) break;
        const trimmed = std.mem.trimEnd(u8, text[pos..run_end], ",.");
        if (trimmed.len > 0) end = pos + trimmed.len;
        pos = run_end;

        if (bracketedWordEnd(text, pos)) |word_end| {
            pos = word_end;
            end = pos;
        }
    }
    return end;
}

/// The end of a path that begins with `/`, `./`, `../`, `~/`, a hidden
/// directory or a `$VARIABLE`, which may have directories before it.
fn rootedPath(text: []const u8, start: usize) ?usize {
    const rest = text[start..];
    const prefix_end = switch (rest[0]) {
        '.' => if (std.mem.startsWith(u8, rest, "../"))
            start + 3
        else if (std.mem.startsWith(u8, rest, "./"))
            start + 2
        else
            directoryEnd(text, start + 1) orelse return null,

        '~' => if (std.mem.startsWith(u8, rest, "~/") and !wordBefore(text, start))
            start + 2
        else
            return null,

        '/' => prefix: {
            if (std.mem.startsWith(u8, rest, "//")) return null;
            if (start > 0 and (text[start - 1] == '~' or text[start - 1] == '/')) return null;
            if (wordBefore(text, start)) return null;
            break :prefix start + 1;
        },

        else => variable: {
            if (wordBefore(text, start)) return null;
            var pos = start;
            while (directoryEnd(text, pos)) |end| pos = end;
            break :variable variableEnd(text, pos) orelse return null;
        },
    };

    // A path with a dot in it is treated as file-like: what follows a space
    // only belongs to it up to a slash or a dot. Without a dot, directory-like
    // paths with spaces are captured whole.
    const run_end = pathRunEnd(text, prefix_end);
    if (run_end == prefix_end) return null;
    const dotted = std.mem.findScalar(u8, text[prefix_end..run_end], '.') != null;

    var end = lastPathEnd(text, prefix_end, run_end, false);
    var pos = run_end;
    while (spacedSegment(text, pos)) |segment| {
        const segment_end = pathRunEnd(text, segment);
        if (segment_end == segment) break;
        if (lastPathEnd(text, segment, segment_end, dotted)) |segment_path_end| end = segment_path_end;
        if (dotted and !isDotOrSlash(text[segment_end - 1])) break;
        pos = segment_end;
    }
    return end;
}

/// The end of a bare relative path such as src/config/url.zig. It must have a
/// dot, and one at the end of the path doesn't count.
fn barePath(text: []const u8, start: usize) ?usize {
    if (wordBefore(text, start)) return null;
    if (start > 0 and text[start - 1] == '$') return null;
    const directory_end = directoryEnd(text, start) orelse return null;
    const run_end = pathRunEnd(text, start);
    const dot = std.mem.findScalar(u8, text[start..run_end], '.') orelse return null;
    if (start + dot + 1 == run_end) return null;
    return lastPathEnd(text, directory_end, run_end, false);
}

/// The end of a name with a slash after it.
fn directoryEnd(text: []const u8, start: usize) ?usize {
    var pos = start + wordLen(text, start);
    if (pos == start) return null;
    while (pos < text.len) switch (text[pos]) {
        '/' => return pos + 1,
        '-', '.' => pos += 1,
        else => {
            const len = wordLen(text, pos);
            if (len == 0) return null;
            pos += len;
        },
    };
    return null;
}

/// The end of a `$VARIABLE/`.
fn variableEnd(text: []const u8, start: usize) ?usize {
    if (start + 1 >= text.len or text[start] != '$') return null;
    switch (text[start + 1]) {
        'A'...'Z', 'a'...'z', '_' => {},
        else => return null,
    }
    const end = wordRunEnd(text, start + 1);
    return if (end < text.len and text[end] == '/') end + 1 else null;
}

/// The end of `[address]` or `[address]:port`.
fn ipv6End(text: []const u8, start: usize) ?usize {
    if (text[start] != '[') return null;
    var pos = start + 1;
    while (pos < text.len and (text[pos] == ':' or std.ascii.isHex(text[pos]))) pos += 1;
    if (pos == start + 1 or pos == text.len or text[pos] != ']') return null;
    pos += 1;

    if (pos == text.len or text[pos] != ':') return pos;
    var port_end = pos + 1;
    while (port_end < text.len and std.ascii.isDigit(text[port_end])) port_end += 1;
    return if (port_end == pos + 1) pos else port_end;
}

/// The end of `(word)` or `[word]`, where the word may be empty.
fn bracketedWordEnd(text: []const u8, start: usize) ?usize {
    if (start == text.len or (text[start] != '(' and text[start] != '[')) return null;
    const end = wordRunEnd(text, start + 1);
    if (end == text.len or (text[end] != ')' and text[end] != ']')) return null;
    return end + 1;
}

/// The start of a path segment that continues the path ending at `pos` after
/// a space, or null if there is no space or another link starts after it.
fn spacedSegment(text: []const u8, pos: usize) ?usize {
    if (pos == text.len or text[pos] != ' ') return null;
    switch (text[pos - 1]) {
        ':', ';', '!', '?' => return null,
        else => {},
    }

    const start = pos + 1;
    for ([_][]const u8{ "/", "./", "../", "~/" }) |prefix| {
        if (std.mem.startsWith(u8, text[start..], prefix)) return null;
    }
    const word_end = wordRunEnd(text, start);
    if (word_end > start and std.mem.startsWith(u8, text[word_end..], "://")) return null;
    return start;
}

/// The last place in `text[start..end]` where a path can end, after at least
/// one byte. A path can't end in sentence punctuation, except for the dots of
/// a `.` or `..` path segment.
fn lastPathEnd(text: []const u8, start: usize, end: usize, after_dot_or_slash: bool) ?usize {
    var pos = end;
    while (pos > start) : (pos -= 1) {
        const ends = switch (text[pos - 1]) {
            ':', ';', '!', '?' => false,
            '.' => (pos == text.len or text[pos] != '.') and
                (std.mem.endsWith(u8, text[0..pos], "/.") or
                    std.mem.endsWith(u8, text[0..pos], "/..")),
            '/' => true,
            else => !after_dot_or_slash,
        };
        if (ends) return pos;
    }
    return null;
}

fn isDotOrSlash(byte: u8) bool {
    return byte == '.' or byte == '/';
}

fn schemeRunEnd(text: []const u8, start: usize) usize {
    var pos = start;
    while (true) {
        pos = pathRunEnd(text, pos);
        if (pos == text.len or text[pos] != ',') return pos;
        pos += 1;
    }
}

fn pathRunEnd(text: []const u8, start: usize) usize {
    var pos = start;
    while (pos < text.len) switch (text[pos]) {
        // zig fmt: off
        '-', '.', '~', ':', '/', '?', '#', '@', '!', '$', '&', '*', '+', ';', '=', '%' => pos += 1,
        // zig fmt: on
        else => {
            const len = wordLen(text, pos);
            if (len == 0) break;
            pos += len;
        },
    };
    return pos;
}

fn wordRunEnd(text: []const u8, start: usize) usize {
    var pos = start;
    while (true) {
        const len = wordLen(text, pos);
        if (len == 0) return pos;
        pos += len;
    }
}

/// The length of the word character at `pos`, or zero if there is none.
fn wordLen(text: []const u8, pos: usize) usize {
    if (pos == text.len) return 0;
    if (std.ascii.isAscii(text[pos])) {
        return @intFromBool(std.ascii.isAlphanumeric(text[pos]) or text[pos] == '_');
    }
    const len = std.unicode.utf8ByteSequenceLength(text[pos]) catch return 0;
    if (text.len - pos < len) return 0;
    const cp = std.unicode.utf8Decode(text[pos..][0..len]) catch return 0;
    return if (uucode.get(.is_word, cp)) len else 0;
}

fn wordBefore(text: []const u8, pos: usize) bool {
    if (pos == 0) return false;
    var start = pos - 1;
    while (start > 0 and text[start] & 0xC0 == 0x80) start -= 1;
    return start + wordLen(text, start) == pos;
}

test "url match" {
    const testing = std.testing;

    // The URL cases to test what we match. Feel free to add to this
    // as we find bugs or just want more coverage.
    const cases = [_]struct {
        input: []const u8,
        expect: []const u8,
    }{
        .{
            .input = "hello https://example.com world",
            .expect = "https://example.com",
        },
        .{
            .input = "https://example.com/foo(bar) more",
            .expect = "https://example.com/foo(bar)",
        },
        .{
            .input = "https://example.com/foo(bar)baz more",
            .expect = "https://example.com/foo(bar)baz",
        },
        .{
            .input = "Link inside (https://example.com) parens",
            .expect = "https://example.com",
        },
        .{
            .input = "Link period https://example.com. More text.",
            .expect = "https://example.com",
        },
        .{
            .input = "Link trailing comma https://example.com, more text.",
            .expect = "https://example.com",
        },
        .{
            .input = "Link in double quotes \"https://example.com\" and more",
            .expect = "https://example.com",
        },
        .{
            .input = "Link in single quotes 'https://example.com' and more",
            .expect = "https://example.com",
        },
        .{
            .input = "some file with https://google.com https://duckduckgo.com links.",
            .expect = "https://google.com",
        },
        .{
            .input = "and links in it. links https://yahoo.com mailto:test@example.com ssh://1.2.3.4",
            .expect = "https://yahoo.com",
        },
        .{
            .input = "also match http://example.com non-secure links",
            .expect = "http://example.com",
        },
        .{
            .input = "match tel://+12123456789 phone numbers",
            .expect = "tel://+12123456789",
        },
        .{
            .input = "match with query url https://example.com?query=1&other=2 and more text.",
            .expect = "https://example.com?query=1&other=2",
        },
        .{
            .input = "url with dashes [mode 2027](https://github.com/contour-terminal/terminal-unicode-core) for better unicode support",
            .expect = "https://github.com/contour-terminal/terminal-unicode-core",
        },
        .{
            .input = "dot.http://example.com",
            .expect = "http://example.com",
        },
        // weird characters in URL
        .{
            .input = "weird characters https://example.com/~user/?query=1&other=2#hash and more",
            .expect = "https://example.com/~user/?query=1&other=2#hash",
        },
        // square brackets in URL
        .{
            .input = "square brackets https://example.com/[foo] and more",
            .expect = "https://example.com/[foo]",
        },
        // square bracket following url
        .{
            .input = "[13]:TooManyStatements: TempFile#assign_temp_file_to_entity has approx 7 statements [https://example.com/docs/Too-Many-Statements.md]",
            .expect = "https://example.com/docs/Too-Many-Statements.md",
        },
        // remaining URL schemes tests
        .{
            .input = "match ftp://example.com ftp links",
            .expect = "ftp://example.com",
        },
        .{
            .input = "match file://example.com file links",
            .expect = "file://example.com",
        },
        .{
            .input = "match ssh://example.com ssh links",
            .expect = "ssh://example.com",
        },
        .{
            .input = "match git://example.com git links",
            .expect = "git://example.com",
        },
        .{
            .input = "/tmp/test.txt http://www.google.com",
            .expect = "/tmp/test.txt",
        },
        .{
            .input = "match tel:+18005551234 tel links",
            .expect = "tel:+18005551234",
        },
        .{
            .input = "match magnet:?xt=urn:btih:1234567890 magnet links",
            .expect = "magnet:?xt=urn:btih:1234567890",
        },
        .{
            .input = "match ipfs://QmSomeHashValue ipfs links",
            .expect = "ipfs://QmSomeHashValue",
        },
        .{
            .input = "match ipns://QmSomeHashValue ipns links",
            .expect = "ipns://QmSomeHashValue",
        },
        .{
            .input = "match gemini://example.com gemini links",
            .expect = "gemini://example.com",
        },
        .{
            .input = "match gopher://example.com gopher links",
            .expect = "gopher://example.com",
        },
        .{
            .input = "match news:comp.infosystems.www.servers.unix news links",
            .expect = "news:comp.infosystems.www.servers.unix",
        },
        .{
            .input = "/Users/ghostty.user/code/example.py",
            .expect = "/Users/ghostty.user/code/example.py",
        },
        .{
            .input = "/Users/ghostty.user/code/../example.py",
            .expect = "/Users/ghostty.user/code/../example.py",
        },
        .{
            .input = "/Users/ghostty.user/code/../example.py hello world",
            .expect = "/Users/ghostty.user/code/../example.py",
        },
        .{
            .input = "../example.py",
            .expect = "../example.py",
        },
        .{
            .input = "../example.py ",
            .expect = "../example.py",
        },
        .{
            .input = "first time ../example.py contributor ",
            .expect = "../example.py",
        },
        .{
            .input = "[link](/home/user/ghostty.user/example)",
            .expect = "/home/user/ghostty.user/example",
        },
        // IPv6 URL tests - Basic tests
        .{
            .input = "Serving HTTP on :: port 8000 (http://[::]:8000/)",
            .expect = "http://[::]:8000/",
        },
        .{
            .input = "IPv6 address https://[2001:db8::1]:8080/path",
            .expect = "https://[2001:db8::1]:8080/path",
        },
        .{
            .input = "IPv6 localhost http://[::1]:3000",
            .expect = "http://[::1]:3000",
        },
        .{
            .input = "Complex IPv6 https://[2001:db8:85a3:8d3:1319:8a2e:370:7348]:443/",
            .expect = "https://[2001:db8:85a3:8d3:1319:8a2e:370:7348]:443/",
        },
        // IPv6 URL tests - URLs with paths and query parameters
        .{
            .input = "IPv6 with path https://[2001:db8::1]/path/to/resource",
            .expect = "https://[2001:db8::1]/path/to/resource",
        },
        .{
            .input = "IPv6 with query https://[2001:db8::1]:8080/api?param=value&other=123",
            .expect = "https://[2001:db8::1]:8080/api?param=value&other=123",
        },
        // IPv6 URL tests - Compressed forms
        .{
            .input = "IPv6 compressed http://[2001:db8::]:80/",
            .expect = "http://[2001:db8::]:80/",
        },
        .{
            .input = "IPv6 multiple zeros http://[2001:0:0:0:0:0:0:1]",
            .expect = "http://[2001:0:0:0:0:0:0:1]",
        },
        // IPv6 URL tests - Special cases
        .{
            .input = "IPv6 link-local https://[fe80::1234:5678:9abc]",
            .expect = "https://[fe80::1234:5678:9abc]",
        },
        .{
            .input = "IPv6 multicast http://[ff02::1]/stream",
            .expect = "http://[ff02::1]/stream",
        },
        // IPv6 URL tests - Mixed scenarios
        .{
            .input = "IPv6 in markdown [link](http://[2001:db8::1]/docs)",
            .expect = "http://[2001:db8::1]/docs",
        },
        // Trailing whitespace isn't part of a detected file path.
        .{
            .input = "./spaces-end.   ",
            .expect = "./spaces-end",
        },
        // File paths with internal spaces
        .{
            .input = "./space middle",
            .expect = "./space middle",
        },
        .{
            .input = "../test folder/file.txt",
            .expect = "../test folder/file.txt",
        },
        .{
            .input = "/tmp/test folder/file.txt",
            .expect = "/tmp/test folder/file.txt",
        },
        .{
            .input = "/tmp/test  folder/file.txt",
            .expect = "/tmp/test",
        },
        // unified diff lines
        .{
            .input = "diff --git a/src/font/shaper/harfbuzz.zig b/src/font/shaper/harfbuzz.zig",
            .expect = "a/src/font/shaper/harfbuzz.zig",
        },
        // Two space-separated absolute paths should match only the first
        .{
            .input = "/tmp/foo /tmp/bar",
            .expect = "/tmp/foo",
        },
        .{
            .input = "/tmp/foo.txt /tmp/bar.txt",
            .expect = "/tmp/foo.txt",
        },
        // Bare relative file paths (no ./ or ../ prefix)
        .{
            .input = "src/config/url.zig",
            .expect = "src/config/url.zig",
        },
        .{
            .input = "app/folder/file.rb:1",
            .expect = "app/folder/file.rb:1",
        },
        .{
            .input = "modified:   src/config/url.zig",
            .expect = "src/config/url.zig",
        },
        .{
            .input = "lib/ghostty/terminal.zig:42:10",
            .expect = "lib/ghostty/terminal.zig:42:10",
        },
        .{
            .input = "some-pkg/src/file.txt more text",
            .expect = "some-pkg/src/file.txt",
        },
        // comma should match substrings
        .{
            .input = "src/foo.c,baz.txt",
            .expect = "src/foo.c",
        },
        .{
            .input = "~/foo/bar.txt",
            .expect = "~/foo/bar.txt",
        },
        .{
            .input = "open ~/Documents/notes.md please",
            .expect = "~/Documents/notes.md",
        },
        .{
            .input = "~/.config/ghostty/config",
            .expect = "~/.config/ghostty/config",
        },
        .{
            .input = "directory: ~/src/ghostty-org/ghostty",
            .expect = "~/src/ghostty-org/ghostty",
        },
        .{
            .input = "$HOME/src/config/url.zig",
            .expect = "$HOME/src/config/url.zig",
        },
        .{
            .input = "project dir: $PWD/src/ghostty/main.zig",
            .expect = "$PWD/src/ghostty/main.zig",
        },
        // $VAR mid-path should match fully, not partially from the $
        .{
            .input = "foo/$BAR/baz",
            .expect = "foo/$BAR/baz",
        },
        .{
            .input = ".foo/bar/$VAR",
            .expect = ".foo/bar/$VAR",
        },
        .{
            .input = ".config/ghostty/config",
            .expect = ".config/ghostty/config",
        },
        .{
            .input = "loaded from .local/share/ghostty/state.db now",
            .expect = ".local/share/ghostty/state.db",
        },
        .{
            .input = "../some/where",
            .expect = "../some/where",
        },
        // comma-separated file paths
        .{
            .input = "  - shared/src/foo/SomeItem.m:12, shared/src/",
            .expect = "shared/src/foo/SomeItem.m:12",
        },
        // mid-string dot should not partially match but fully
        .{
            .input = "foo.local/share",
            .expect = "foo.local/share",
        },
        // numeric directory should match fully
        .{
            .input = "2024/report.txt",
            .expect = "2024/report.txt",
        },
        // comma should stop matching in spaced path segments
        .{
            .input = "./foo bar,baz",
            .expect = "./foo bar",
        },
        .{
            .input = "/tmp/foo bar,baz",
            .expect = "/tmp/foo bar",
        },
        // trailing colon should not be part of the path
        .{
            .input = "./.config/ghostty: Needs upstream (main)",
            .expect = "./.config/ghostty",
        },
        .{
            .input = "./Downloads: Operation not permitted",
            .expect = "./Downloads",
        },
        // trailing period should not be part of the path
        .{
            .input = "See /etc/hosts.",
            .expect = "/etc/hosts",
        },
        .{
            .input = "Wrote ./out/report.pdf.",
            .expect = "./out/report.pdf",
        },
        .{
            .input = "Edit src/config/url.zig.",
            .expect = "src/config/url.zig",
        },
        .{
            .input = "Loading /usr/share/foo...",
            .expect = "/usr/share/foo",
        },
        .{
            .input = "Shift+Cmd+click ~/.config/ghostty/config again.",
            .expect = "~/.config/ghostty/config",
        },
        // other trailing sentence punctuation should not be part of the path
        .{
            .input = "Is it in /etc/hosts?",
            .expect = "/etc/hosts",
        },
        .{
            .input = "Did you edit src/main.zig?",
            .expect = "src/main.zig",
        },
        .{
            .input = "Edit ./config.toml!",
            .expect = "./config.toml",
        },
        .{
            .input = "see /etc/hosts; then reload",
            .expect = "/etc/hosts",
        },
        .{
            .input = "./foo bar! wow",
            .expect = "./foo bar",
        },
        // . and .. segments keep their dots
        .{
            .input = "cd ../..",
            .expect = "../..",
        },
        .{
            .input = "cd ../../..",
            .expect = "../../..",
        },
        .{
            .input = "ls /tmp/..",
            .expect = "/tmp/..",
        },
        .{
            .input = "ls ~/.",
            .expect = "~/.",
        },
    };

    for (cases) |case| {
        const match = find(case.input) orelse return error.TestExpectedMatch;
        try testing.expectEqualStrings(case.expect, case.input[match.start..match.end]);
    }

    const no_match_cases = [_][]const u8{
        // bare relative paths without any dot should not match as file paths
        "input/output",
        "foo/bar",
        // $-numeric character should not match
        "$10/bar",
        "$10/$20",
        "$10/bar.txt",
        // comma should not let dot detection look past it
        "foo/bar,baz.txt",
        // $VAR should not match mid-word
        "foo$BAR/baz.txt",
        // ~ should not match mid-word
        "foo~/bar.txt",
        // double-slash comments are not paths
        "// foo bar",
        "//foo",
        // a trailing period does not make a bare path dotted
        "see foo/bar.",
        // unclosed IPv6 bracket is not a URL
        "http://[aaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    };
    for (no_match_cases) |input| {
        try testing.expectEqual(null, find(input));
    }
}

test "url match word characters" {
    const testing = std.testing;
    for ([_]struct { []const u8, []const u8 }{
        .{ "見て https://example.com/日本語。", "https://example.com/日本語" },
        .{ "(https://example.com/ünï_½)", "https://example.com/ünï_½" },
        .{ "é/a.b", "é/a.b" },
        .{ "\xFF/etc/hosts\xFF", "/etc/hosts" },
    }) |case| {
        const input, const expected = case;
        const match = find(input) orelse return error.TestExpectedMatch;
        try testing.expectEqualStrings(expected, input[match.start..match.end]);
    }
}

test "url iterator" {
    const testing = std.testing;
    const text = "https://a.b, mailto:c@d.e and ./f";
    var it: Iterator = .{ .text = text };
    for ([_][]const u8{ "https://a.b", "mailto:c@d.e", "./f" }) |expected| {
        const match = it.next().?;
        try testing.expectEqualStrings(expected, text[match.start..match.end]);
    }
    try testing.expectEqual(null, it.next());
}
