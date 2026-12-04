from std.os.atomic import fence, Consistency
def main() raises:
    fence[Consistency.ACQUIRE]()
    fence[Consistency.RELEASE]()
    print("fence ok")
