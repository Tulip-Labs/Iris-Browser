from std.atomic import fence, Ordering
def main() raises:
    fence[Ordering.ACQUIRE]()
