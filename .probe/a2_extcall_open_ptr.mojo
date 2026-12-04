from std.ffi import external_call
def main() raises:
    var path = String("/tmp/probe-a2")
    var fd = external_call["open", Int32](path.unsafe_ptr(), Int32(66), Int32(384))
    print("fd", fd)
