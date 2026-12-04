from std.atomic import Atomic
from std.memory import UnsafePointer
def main() raises:
    var x = List[UInt64](length=2, fill=UInt64(5))
    var a = Atomic[DType.uint64](UInt64(5))
    print("obj", a.load())
