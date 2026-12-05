# content_filter.mojo: a network-rule matcher in Mojo, built to be measured against
# adblock-rust (Brave's engine, core/src/adblock_ffi.rs, which Iris ships) on the same
# rule file and the same URLs. CI runs both (.github/workflows/gecko-view.yml) and
# prints which one is faster; the one that wins stays behind the same question:
# "should this request (url) be blocked?"
#
#   mojo run content_filter.mojo RULES URLS
#   prints: FILTER engine=mojo rules=N urls=N blocked=N build_ms=.. match_ms=.. ns_per_url=..
#
# The rule subset, the same in both:
#   ||host^              the host and its subdomains
#   ||host/path          the host and its subdomains, the path beginning so
#   /text                the text anywhere in the address (indexed by its longest word)
#   @@ before any of them: an exception, which lets what the other rules block through
#
# Mojo has no C ABI export, so this cannot be linked into Iris the way the Rust core
# is; it would run as a worker process (as engine/parser.mojo does in the Zen branch)
# or be called through the bridge's /f endpoint. The numbers say whether that is worth it.
from std.pathlib import Path
from std.sys import argv, exit
from std.time import perf_counter_ns


def B(c: String) -> UInt8:
    return UInt8(ord(c))


def sub(s: List[UInt8], a: Int, b: Int) -> String:
    var out = List[UInt8]()
    for i in range(a, b):
        out.append(s[i])
    return String(unsafe_from_utf8=out)


def is_word(c: UInt8) -> Bool:
    return (c >= B("a") and c <= B("z")) or (c >= B("A") and c <= B("Z")) or (c >= B("0") and c <= B("9"))


# the longest run of letters and digits of s
def longest_word(s: List[UInt8]) -> String:
    var best_a = 0
    var best_b = 0
    var i = 0
    while i < len(s):
        if is_word(s[i]):
            var j = i
            while j < len(s) and is_word(s[j]):
                j += 1
            if j - i > best_b - best_a:
                best_a = i
                best_b = j
            i = j
        else:
            i += 1
    return sub(s, best_a, best_b)


def has_prefix(s: List[UInt8], a: Int, b: Int, p: String) -> Bool:
    var pb = p.as_bytes()
    if b - a < len(pb):
        return False
    for k in range(len(pb)):
        if s[a + k] != pb[k]:
            return False
    return True


def add_path(mut d: Dict[String, List[String]], host: String, path: String) raises:
    if host in d:
        d[host].append(path)
    else:
        var l = List[String]()
        l.append(path)
        d[host] = l^


def main() raises:
    var args = argv()
    if len(args) != 3:
        print("usage: content_filter RULES URLS")
        exit(2)
    var t0 = perf_counter_ns()
    var rules = List[UInt8](Path(String(args[1])).read_bytes())
    var hosts = Dict[String, Bool]()
    var host_paths = Dict[String, List[String]]()
    var generic = Dict[String, List[String]]()
    var exc_hosts = Dict[String, Bool]()
    var exc_paths = Dict[String, List[String]]()
    var nrules = 0
    var i = 0
    while i < len(rules):
        var j = i
        while j < len(rules) and rules[j] != B("\n"):
            j += 1
        if j > i:
            nrules += 1
            var a = i
            var exc = False
            if has_prefix(rules, a, j, "@@"):
                exc = True
                a += 2
            if has_prefix(rules, a, j, "||"):
                a += 2
                var k = a
                while k < j and rules[k] != B("^") and rules[k] != B("/"):
                    k += 1
                var host = sub(rules, a, k)
                if k < j and rules[k] == B("/"):
                    var path = sub(rules, k, j)
                    if exc:
                        add_path(exc_paths, host, path)
                    else:
                        add_path(host_paths, host, path)
                elif exc:
                    exc_hosts[host] = True
                else:
                    hosts[host] = True
            else:
                var pat = List[UInt8]()
                for k in range(a, j):
                    pat.append(rules[k])
                add_path(generic, longest_word(pat), sub(rules, a, j))
        i = j + 1
    var build_ms = Float64(perf_counter_ns() - t0) / 1e6

    var urls = List[UInt8](Path(String(args[2])).read_bytes())
    var nurls = 0
    var blocked = 0
    var t1 = perf_counter_ns()
    i = 0
    while i < len(urls):
        var j = i
        while j < len(urls) and urls[j] != B("\n"):
            j += 1
        if j > i:
            nurls += 1
            # the host: after "://", up to / ? : # or the end
            var hs = i
            for k in range(i, j - 2):
                if urls[k] == B(":") and urls[k + 1] == B("/") and urls[k + 2] == B("/"):
                    hs = k + 3
                    break
            var he = hs
            while he < j and urls[he] != B("/") and urls[he] != B("?") and urls[he] != B(":") and urls[he] != B("#"):
                he += 1
            var pe = he
            while pe < j and urls[pe] != B("?") and urls[pe] != B("#"):
                pe += 1
            var hit = False
            # the host's own name and each parent domain of it
            var s = hs
            while s < he and not hit:
                var h = sub(urls, s, he)
                if h in hosts:
                    hit = True
                elif h in host_paths:
                    for p in host_paths[h]:
                        if has_prefix(urls, he, pe, p):
                            hit = True
                            break
                while s < he and urls[s] != B("."):
                    s += 1
                s += 1
            if not hit and len(generic) > 0:
                var whole = sub(urls, i, j)
                var k = i
                while k < j and not hit:
                    if is_word(urls[k]):
                        var m = k
                        while m < j and is_word(urls[m]):
                            m += 1
                        var tok = sub(urls, k, m)
                        if tok in generic:
                            for p in generic[tok]:
                                if whole.find(p) >= 0:
                                    hit = True
                                    break
                        k = m
                    else:
                        k += 1
            if hit:
                var allowed = False
                var s2 = hs
                while s2 < he and not allowed:
                    var h = sub(urls, s2, he)
                    if h in exc_hosts:
                        allowed = True
                    elif h in exc_paths:
                        for p in exc_paths[h]:
                            if has_prefix(urls, he, pe, p):
                                allowed = True
                                break
                    while s2 < he and urls[s2] != B("."):
                        s2 += 1
                    s2 += 1
                if not allowed:
                    blocked += 1
        i = j + 1
    var match_ms = Float64(perf_counter_ns() - t1) / 1e6
    print(
        "FILTER engine=mojo rules=" + String(nrules) + " urls=" + String(nurls) + " blocked=" + String(blocked)
        + " build_ms=" + String(build_ms) + " match_ms=" + String(match_ms) + " ns_per_url=" + String(match_ms * 1e6 / Float64(nurls))
    )
