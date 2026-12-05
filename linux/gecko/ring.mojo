# ring.mojo: the shared-memory ring, Mojo side (a reader). The layout is
# documented once, in ring/ring.odin (the Odin side); this follows it.
#
#   mojo build ring.mojo -o ring-mojo && ./ring-mojo read /proc/PID/fd/N
#
# It checks the test stream of linux/gecko/ringtest: every byte of every frame.
#
# Mojo has no stable atomics-on-raw-memory API to lean on here, so this reader
# touches the mapping only through libc's memcpy and lseek/mmap by address: each
# call is opaque to the compiler, which makes it a compiler barrier, and on
# x86-64 (total store order) plain loads and stores already have acquire and
# release effect. The cost is a call per load, so this reader is the slowest of
# the four; the test is for tearing, not for speed.
from std.ffi import external_call
from std.sys import argv, exit
from std.time import perf_counter_ns

comptime HEADER = 256
comptime HEAD_AT = 64
comptime TAIL_AT = 128
comptime READY_AT = 16
comptime PAD = 0xFFFFFFFF


def load_u64(addr: Int, mut scratch: List[UInt8]) -> UInt64:
    _ = external_call["memcpy", Int](Int(scratch.unsafe_ptr()), addr, 8)
    var v = UInt64(0)
    for i in range(8):
        v |= UInt64(scratch[i]) << UInt64(8 * i)
    return v


def load_u32(addr: Int, mut scratch: List[UInt8]) -> UInt32:
    _ = external_call["memcpy", Int](Int(scratch.unsafe_ptr()), addr, 4)
    var v = UInt32(0)
    for i in range(4):
        v |= UInt32(scratch[i]) << UInt32(8 * i)
    return v


def store_u64(addr: Int, v: UInt64, mut scratch: List[UInt8]):
    for i in range(8):
        scratch[i] = UInt8((v >> UInt64(8 * i)) & 255)
    _ = external_call["memcpy", Int](addr, Int(scratch.unsafe_ptr()), 8)


def store_u32(addr: Int, v: UInt32, mut scratch: List[UInt8]):
    for i in range(4):
        scratch[i] = UInt8((v >> UInt32(8 * i)) & 255)
    _ = external_call["memcpy", Int](addr, Int(scratch.unsafe_ptr()), 4)


def main() raises:
    var args = argv()
    if len(args) != 3 or String(args[1]) != "read":
        print("usage: ring-mojo read PATH")
        exit(2)
    var path = List[UInt8](String(args[2]).as_bytes())
    path.append(0)
    var fd = external_call["open", Int32](Int(path.unsafe_ptr()), Int32(2))
    if fd < 0:
        var ep = external_call["__errno_location", Int]()
        var eb = List[UInt8](length=4, fill=0)
        _ = external_call["memcpy", Int](Int(eb.unsafe_ptr()), ep, 4)
        var en = Int(eb[0]) + 256 * Int(eb[1])
        print("cannot open", String(args[2]), "errno", en, "path bytes", len(path))
        exit(1)
    var total = external_call["lseek", Int](fd, Int(0), Int32(2))
    var base = external_call["mmap", Int](Int(0), total, Int32(3), Int32(1), fd, Int(0))
    if base == -1 or total <= HEADER:
        print("mmap failed")
        exit(1)
    var sc = List[UInt8](length=8, fill=0)
    if load_u64(base, sc) != 0x474E495253495249:
        print("not a ring:", String(args[2]))
        exit(1)
    var cap = Int(load_u32(base + 12, sc))
    if cap + HEADER != total:
        print("not a ring (size):", String(args[2]))
        exit(1)
    var mask = UInt64(cap - 1)
    store_u32(base + READY_AT, UInt32(1), sc)

    var buf = List[UInt8](length=1024, fill=0)
    var frames = 0
    var nbytes = 0
    var errors = 0
    var next = UInt32(1)
    var t0 = perf_counter_ns()
    while True:
        var tail = load_u64(base + TAIL_AT, sc)
        var head = load_u64(base + HEAD_AT, sc)
        if tail == head:
            _ = external_call["sched_yield", Int32]()
            continue
        var at = Int(tail & mask)
        var p = base + HEADER + at
        var length = load_u32(p, sc)
        if length == UInt32(PAD):
            store_u64(base + TAIL_AT, tail + UInt64(cap - at), sc)
            continue
        var n = Int(length)
        var seq = load_u32(p + 4, sc)
        _ = external_call["memcpy", Int](Int(buf.unsafe_ptr()), p + 8, n)
        store_u64(base + TAIL_AT, tail + UInt64(8 + ((n + 7) & ~7)), sc)
        if n == 4 and buf[0] == 68 and buf[1] == 79 and buf[2] == 78 and buf[3] == 69:
            break
        if seq != next or n != 1 + Int((UInt64(seq) * 37) % 300):
            errors += 1
            next = seq
        for i in range(n):
            if buf[i] != UInt8((UInt64(seq) * 131 + UInt64(i) * 7) & 255):
                errors += 1
                break
        next += 1
        frames += 1
        nbytes += n
    var s = Float64(perf_counter_ns() - t0) / 1e9
    print("READ lang=mojo frames=" + String(frames) + " bytes=" + String(nbytes) + " errors=" + String(errors) + " seconds=" + String(s) + " frames_per_s=" + String(Float64(frames) / s))
    if errors > 0:
        exit(1)
