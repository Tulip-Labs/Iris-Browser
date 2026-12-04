import std.atomic as at
def main() raises:
    var a = at.Atomic[UInt64](UInt64(5))
    print(a.load(), a.fetch_add(UInt64(2)))
