# The frame ring: layout

One file describes the ring. `ring.rs` (Rust, the writer and a reader), `parser.mojo`
(the Mojo reader), `ringtest/ring_writer.odin` (an Odin writer) and
`tests/ring_reader.nim` (a Nim reader) all follow it.

A single producer writes length-prefixed frames into a block of shared memory. A single
consumer reads them where they lie. Nothing is copied on the reading side and no system call
is made per frame. Positions only grow; they are never reset.

## The file

A file on a tmpfs (`/dev/shm/NAME`; `memfd_create` plus passing the descriptor would do as
well, the layout is the same). The producer creates it, `ftruncate`s it to
`4096 + capacity` bytes and maps it `MAP_SHARED`. The consumer opens it and maps it. All
integers are little endian. The capacity is a power of two, at least 4096.

| offset | size | field | who writes |
|---|---|---|---|
| 0 | u64 | `magic` = the bytes `IRISRING` (0x474E495253495249) | producer, last of the header, release |
| 8 | u32 | `version` = 1 | producer |
| 12 | u32 | `header_size` = 4096 | producer |
| 16 | u64 | `capacity` (bytes of the data area) | producer |
| 64 | u64 | `head`: bytes the producer has published | producer, release |
| 128 | u64 | `tail`: bytes the consumer has given back | consumer, release |
| 192 | u32 | `closed`: 1 when the producer will write no more | producer, release |
| 4096 | capacity | the data area | |

`head`, `tail` and `closed` are each alone in a 64-byte cache line (they sit at 64, 128 and
192; the lines 0 to 63 hold the constants), so the two sides never write to the same line.
The consumer finds `capacity` from the file size (`size - 4096`) and checks it against the header.

## Frames

A position `p` maps to the byte `4096 + (p mod capacity)`. A frame starts at an offset that
is a multiple of 8:

| offset in the frame | size | field |
|---|---|---|
| 0 | u32 | `len`: payload bytes |
| 4 | u32 | `tag`: 0 = data, 1 = pad |
| 8 | len | the payload (the whole Marionette frame, `<len>:` prefix included) |
| 8 + len | 0 to 7 | zero padding to a multiple of 8 |

A data frame takes `8 + align8(len)` bytes.

A frame never wraps around the end of the data area. When the next frame does not fit in
what is left before the end, the producer writes a pad frame (`tag` 1, `len` = the bytes
left minus 8) that fills the rest, and starts the real frame at offset 0. The consumer
skips a pad frame (`8 + len` bytes). So a frame is always one contiguous slice of the
mapping, which is what a tokenizer that works in place needs.

A frame may be at most `capacity / 2 - 8` payload bytes, so that a pad plus the frame always
fit in an empty ring.

## Protocol

Producer, to write a frame of `n` bytes:

1. `total = 8 + align8(n)`; `off = head mod capacity`; `rem = capacity - off`.
2. `need = total` if `total <= rem`, else `rem + total` (the pad counts).
3. If `capacity - (head - tail) < need`: reload `tail` (acquire); if it is still not enough,
   the ring is full: wait (spin, yield, sleep) or return.
4. If a pad is needed, write it at `off`, advance `pos` by `rem`.
5. Write `len`, `tag`, the payload at `pos mod capacity`; advance `pos` by `total`.
6. Store `head = pos` with release. This is the only store the consumer waits for: the pad
   and the frame become visible together.

To finish: store `closed = 1` (release).

Consumer:

1. Load `head` (acquire). While `tail < head`: read the frame at `tail mod capacity`, skip
   pads, process the payload in place, advance `tail`.
2. Store `tail` (release) once for the whole batch. The payload memory belongs to the
   producer again from then on: nothing may keep a pointer into it.
3. When `tail == head`: if `closed` is set, load `head` once more (frames written just before
   the close) and stop if it is still equal; else wait.

The consumer must not store to the data area. Neither side takes a lock.

## What it relies on

* x86-64 or another machine where an aligned 64-bit access is atomic, and the acquire and
  release orderings above (Rust and Mojo use atomic operations; Odin uses `intrinsics`
  atomics; Nim uses `atomics`). On x86-64 these are plain loads and stores plus compiler
  barriers.
* One producer thread and one consumer thread at a time. Two producers would corrupt it.
* Both sides on one host (shared memory).

## Where it does not help

The ring removes the copy through the kernel and the system call per frame. It does not make a
parser faster when the parser is the bottleneck, and it needs the consumer to wait for new
frames: a spinning consumer uses a CPU. See `README.md` for the measured numbers.
