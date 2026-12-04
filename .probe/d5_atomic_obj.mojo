from std.atomic import Atomic
def main() raises:
    var a = Atomic[DType.uint64](5)
    print("obj", a.load())
