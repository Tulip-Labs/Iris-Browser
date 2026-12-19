# Odin's fmt reads { and } in a format string as a placeholder ({{ and }}
# are literal braces). Iris builds page scripts with fmt.tprintf, so an
# unescaped brace turns a script into "%!(MISSING CLOSE BRACE)" and the
# page throws a SyntaxError. This fails when any format string has one.
#
#   mojo run check-fmt-braces.mojo [DIR...]     (default: linux/src)
#
# The format is the first string argument of fmt.[tacse]printf[ln]( and the
# second of fmt.[sb|b|f|w]printf[ln]( (a builder, buffer or file comes first).
from std.os import listdir
from std.sys import exit
from std.os.path import isdir, join
from std.sys import argv
from std.pathlib import Path


def B(c: String) -> UInt8:
    return c.as_bytes()[0]



def odin_files(dir: String, mut out: List[String]) raises:
    var names = listdir(dir)
    # insertion sort, so the report order is the same everywhere
    for a in range(1, len(names)):
        var k = a
        while k > 0 and names[k] < names[k - 1]:
            var t = names[k]
            names[k] = names[k - 1]
            names[k - 1] = t
            k -= 1
    for n in names:
        var p = join(dir, n)
        if isdir(p):
            odin_files(p, out)
        elif n.endswith(".odin"):
            out.append(p)


# s[i] is a quote; returns the literal's text (escapes kept) and the index after it
def read_str(s: List[UInt8], i: Int) -> Tuple[String, Int]:
    var q = s[i]
    var j = i + 1
    var out = List[UInt8]()
    if q == B("`"):
        while j < len(s) and s[j] != B("`"):
            out.append(s[j])
            j += 1
        return (String(unsafe_from_utf8=out), j + 1)
    while j < len(s) and s[j] != B('"'):
        if s[j] == B("\\"):
            out.append(s[j])
            out.append(s[j + 1])
            j += 2
        else:
            out.append(s[j])
            j += 1
    return (String(unsafe_from_utf8=out), j + 1)


def unescaped_brace(lit: String) -> Bool:
    # drop {{ and }}, then any brace left is a placeholder
    var b = lit.as_bytes()
    var i = 0
    while i < len(b):
        var c = b[i]
        if c == B("{") or c == B("}"):
            if i + 1 < len(b) and b[i + 1] == c:
                i += 2
                continue
            return True
        i += 1
    return False


def starts_at(s: List[UInt8], i: Int, w: String) -> Bool:
    var wb = w.as_bytes()
    if i + len(wb) > len(s):
        return False
    for k in range(len(wb)):
        if s[i + k] != wb[k]:
            return False
    return True


# the length of a call name at i ("fmt.tprintf", "fmt.tprintfln") followed by "(", or 0
def call_len(s: List[UInt8], i: Int, w: String) -> Int:
    if not starts_at(s, i, w):
        return 0
    var j = i + len(w.as_bytes())
    if j < len(s) and s[j] == B("l") and starts_at(s, j, "ln"):
        j += 2
    if j < len(s) and s[j] == B("("):
        return j + 1 - i
    return 0


def main() raises:
    var dirs = List[String]()
    var args = argv()
    for k in range(1, len(args)):
        dirs.append(String(args[k]))
    if len(dirs) == 0:
        dirs.append("linux/src")
    var files = List[String]()
    for d in dirs:
        odin_files(d, files)
    var simple: List[String] = ["fmt.tprintf", "fmt.aprintf", "fmt.sprintf", "fmt.cprintf", "fmt.eprintf"]
    var with_target: List[String] = ["fmt.sbprintf", "fmt.bprintf", "fmt.fprintf", "fmt.wprintf"]
    var hits = 0
    for f in files:
        var s = List[UInt8](Path(f).read_bytes())
        var line_of = 0  # lines counted up to `counted`
        var counted = 0
        var n = len(s)
        var i = 0
        while i < n:
            if s[i] != B("f") or not starts_at(s, i, "fmt."):
                i += 1
                continue
            var skip = 0
            var second = False
            for w in simple:
                var l = call_len(s, i, w)
                if l > 0:
                    skip = l
            if skip == 0:
                for w in with_target:
                    var l = call_len(s, i, w)
                    if l > 0:
                        skip = l
                        second = True
            if skip == 0:
                i += 1
                continue
            var j = i + skip
            if second:
                var depth = 0
                while j < n:
                    var c = s[j]
                    if c == B("(") or c == B("["):
                        depth += 1
                    elif c == B(")") or c == B("]"):
                        depth -= 1
                    elif c == B(",") and depth == 0:
                        j += 1
                        break
                    j += 1
            while j < n and (s[j] == B(" ") or s[j] == B("\t") or s[j] == B("\n")):
                j += 1
            if j < n and (s[j] == B('"') or s[j] == B("`")):
                var r = read_str(s, j)
                if unescaped_brace(r[0]):
                    while counted < j:
                        if s[counted] == B("\n"):
                            line_of += 1
                        counted += 1
                    var shown = r[0].replace("\n", " ")
                    if len(shown.as_bytes()) > 70:
                        shown = String(unsafe_from_utf8=List[UInt8](shown.as_bytes()[0:70]))
                    print(f, "|", line_of + 1, "|", shown)
                    hits += 1
            i = j if j > i else i + 1
    print(hits, "format strings with an unescaped brace")
    if hits > 0:
        exit(1)
