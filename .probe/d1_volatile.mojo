from std.ffi import external_call
from std.memory import UnsafePointer
def mapit() raises -> UnsafePointer[UInt8, MutAnyOrigin]:
    var path = String("/tmp/probe-x")
    var fd = external_call["open", Int32](path.unsafe_ptr(), Int32(66), Int32(384))
    _ = external_call["ftruncate", Int32](fd, Int(8192))
    return external_call["mmap", UnsafePointer[UInt8, MutAnyOrigin]](Int(0), Int(8192), Int32(3), Int32(1), fd, Int(0))

def main() raises:
    var p = mapit()
    var q = (p + 64).bitcast[UInt64]()
    q.store[volatile=True](UInt64(77))
    var v = q.load[volatile=True]()
    print("vol", v)
