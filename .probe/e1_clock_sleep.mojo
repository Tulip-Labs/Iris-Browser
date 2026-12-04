from std.ffi import external_call
from std.time import perf_counter_ns, sleep
def main() raises:
    var t0 = perf_counter_ns()
    _ = external_call["sched_yield", Int32]()
    _ = external_call["usleep", Int32](Int32(50))
    sleep(0.0001)
    print("elapsed ns", perf_counter_ns() - t0)
