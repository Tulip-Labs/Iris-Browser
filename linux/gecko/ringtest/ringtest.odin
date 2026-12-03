// The ring's test and benchmark program (Odin side).
//
//   ringtest write FRAMES     makes a ring, prints "RING /proc/PID/fd/N", waits for a
//                             reader to attach, writes FRAMES frames and a final DONE
//   ringtest read PATH        reads a ring (a writer in any language), checks every frame
//
// The frames are checked the same way in all four languages: frame seq has
// 1 + seq * 37 % 300 bytes, and byte i of it is (seq * 131 + i * 7) & 255. A
// torn or misplaced frame breaks one of those. The last frame is "DONE".
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/linux"
import "core:time"
import ring "iris:gecko/ring"

frame_len :: proc(seq: u32) -> int { return 1 + int(u64(seq) * 37 % 300) }
frame_byte :: proc(seq: u32, i: int) -> u8 { return u8(u64(seq) * 131 + u64(i) * 7) }

main :: proc() {
	if len(os.args) < 3 {
		fmt.eprintln("usage: ringtest write FRAMES | read PATH")
		os.exit(2)
	}
	switch os.args[1] {
	case "write":
		frames, _ := strconv.parse_int(os.args[2])
		r, ok := ring.create(1 << 16)
		if !ok {
			fmt.eprintln("no ring")
			os.exit(1)
		}
		fmt.printfln("RING /proc/%d/fd/%d", os.get_pid(), int(r.fd))
		// a reader has attached when it sets ready (offset 16)
		for (cast(^u32)&r.base[16])^ == 0 do time.sleep(5 * time.Millisecond)
		t0 := time.now()
		buf: [512]u8
		for s in 1 ..= frames {
			seq := u32(s)
			n := frame_len(seq)
			for i in 0 ..< n do buf[i] = frame_byte(seq, i)
			for !ring.push(&r, buf[:n]) do linux.sched_yield()
		}
		done := [4]u8{'D', 'O', 'N', 'E'}
		for !ring.push(&r, done[:]) do linux.sched_yield()
		el := time.duration_seconds(time.since(t0))
		fmt.printfln("WROTE frames=%d full_waits=%d seconds=%.3f", frames, r.full, el)
		// stay until the reader has taken everything (the memory is ours)
		for ring.used(&r) > 0 do time.sleep(2 * time.Millisecond)
		time.sleep(50 * time.Millisecond)
	case "read":
		fd, err := linux.open(fmt.ctprintf("%s", os.args[2]), {.RDWR})
		if err != nil {
			fmt.eprintln("cannot open", os.args[2])
			os.exit(1)
		}
		r, ok := ring.attach(fd)
		if !ok {
			fmt.eprintln("not a ring")
			os.exit(1)
		}
		(cast(^u32)&r.base[16])^ = 1
		t0 := time.now()
		buf: [1024]u8
		next := u32(1)
		frames, bytes, errors := 0, 0, 0
		for {
			n, seq, got, _ := ring.pop(&r, buf[:])
			if !got {
				linux.sched_yield()
				continue
			}
			if n == 4 && string(buf[:4]) == "DONE" do break
			if seq != next || n != frame_len(seq) {
				errors += 1
				next = seq
			}
			for i in 0 ..< n do if buf[i] != frame_byte(seq, i) {
				errors += 1
				break
			}
			next += 1
			frames += 1
			bytes += n
		}
		el := time.duration_seconds(time.since(t0))
		fmt.printfln("READ lang=odin frames=%d bytes=%d errors=%d seconds=%.3f frames_per_s=%.0f", frames, bytes, errors, el, f64(frames) / el)
		if errors > 0 do os.exit(1)
	}
}
