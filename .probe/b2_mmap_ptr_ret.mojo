from std.ffi import external_call
from std.memory import UnsafePointer
def main() raises:
    var path = String("/tmp/probe-b2")
    var fd = external_call["open", Int32](path.unsafe_cstr_ptr(), Int32(66), Int32(384))
    _ = external_call["ftruncate", Int32](fd, Int(8192))
    var p = external_call["mmap", UnsafePointer[UInt8, MutAnyOrigin]](Int(0), Int(8192), Int32(3), Int32(1), fd, Int(0))
    p[0] = 42
    print("read", p[0])
