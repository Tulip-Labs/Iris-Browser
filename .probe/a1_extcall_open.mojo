from std.ffi import external_call
def main() raises:
    var path = String("/tmp/probe-a1")
    var fd = external_call["open", Int32](path.unsafe_cstr_ptr(), Int32(66), Int32(384))
    print("fd", fd)
    var r = external_call["ftruncate", Int32](fd, Int(8192))
    print("ftruncate", r)
