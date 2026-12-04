from std.ffi import external_call
from std.memory import UnsafePointer
from std.os.atomic import Atomic
def main() raises:
    var path = String("/tmp/probe-d2")
    var fd = external_call["open", Int32](path.unsafe_cstr_ptr(), Int32(66), Int32(384))
    _ = external_call["ftruncate", Int32](fd, Int(8192))
    var p = external_call["mmap", UnsafePointer[UInt8, MutAnyOrigin]](Int(0), Int(8192), Int32(3), Int32(1), fd, Int(0))
    var q = (p + 64).bitcast[Scalar[DType.uint64]]()
    Atomic[DType.uint64].store(q, UInt64(77))
    var v = Atomic[DType.uint64].load(q)
    print("atomic", v)
