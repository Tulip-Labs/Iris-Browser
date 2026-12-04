from std.sys import argv
def main() raises:
    var a = argv()
    print(len(a))
    var f = open("/tmp/probe-f1", "w")
    f.write("x\n")
    f.close()
