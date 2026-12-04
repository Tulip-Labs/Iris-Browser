from std.ffi import external_call
from std.memory import UnsafePointer
def main() raises:
    var ts = InlineArray[Int64, 2](fill=0)
    _ = external_call["clock_gettime", Int32](Int32(1), ts.unsafe_ptr())
    print("mono", Int(ts[0]) * 1000000000 + Int(ts[1]))
