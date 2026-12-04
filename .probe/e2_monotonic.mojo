from std.ffi import external_call
def main() raises:
    var ts = List[Int64](length=2, fill=Int64(0))
    _ = external_call["clock_gettime", Int32](Int32(1), ts.unsafe_ptr())
    print("mono", Int(ts[0]) * 1000000000 + Int(ts[1]))
