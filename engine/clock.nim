## clock.nim: milliseconds on the monotonic clock.
import std/monotimes

proc nowMs*(): int64 = getMonoTime().ticks div 1_000_000
