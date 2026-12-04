from std.atomic import fence, Consistency
def main() raises:
    fence[Consistency.ACQUIRE]()
    print("fence ok")
