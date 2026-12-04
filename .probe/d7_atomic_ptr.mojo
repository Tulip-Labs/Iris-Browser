from std.atomic import Atomic
from std.memory import UnsafePointer
def main() raises:
    var x = List[UInt64](length=2, fill=UInt64(5))
    var p = x.unsafe_ptr()
    var v = Atomic.load(p)
    Atomic.store(p, UInt64(9))
    print("ptr atomic", v, x[0])
