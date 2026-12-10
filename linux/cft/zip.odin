package cft

// Reading and unpacking the engine's zip: the central directory is read first
// and checked (names, one top folder, a chrome file in it, sizes), then each
// entry is inflated straight to its file, its CRC-32 checked. zip64 and
// encryption are not supported (Chrome's zip needs neither).

import "core:strings"
import "core:sys/linux"

Zip_Entry :: struct {
	name:    string,
	method:  u16,
	crc:     u32,
	csize:   u64,
	usize:   u64,
	offset:  u64,
	mode:    u32, // the Unix mode of the file (0 when the zip says none)
	is_dir:  bool,
}

Zip :: struct {
	fd:      linux.Fd,
	size:    i64,
	entries: [dynamic]Zip_Entry,
	total:   u64, // bytes of all the files, unpacked
	top:     string, // the folder everything is in
}

MAX_ENTRIES :: 20000
MAX_UNPACKED :: u64(6) << 30

@(private) u16le :: proc(b: []u8, at: int) -> u16 { return u16(b[at]) | u16(b[at + 1]) << 8 }
@(private) u32le :: proc(b: []u8, at: int) -> u32 { return u32(u16le(b, at)) | u32(u16le(b, at + 2)) << 16 }

zip_close :: proc(z: ^Zip) {
	if z.fd >= 0 do linux.close(z.fd)
	z.fd = -1
	for e in z.entries do delete(e.name)
	delete(z.entries)
	delete(z.top)
	z^ = {fd = -1}
}

/// a name that stays inside the folder it is unpacked into
@(private) name_safe :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 1024 || name[0] == '/' do return false
	if strings.contains_any(name, "\\\x00") do return false
	rest := strings.trim_suffix(name, "/")
	for part in strings.split_iterator(&rest, "/") {
		if part == "" || part == "." || part == ".." do return false
	}
	return true
}

/// Opens a zip and reads its directory. The whole zip is checked here, before
/// a byte of it is written anywhere: err says what is wrong ("" when nothing).
zip_open :: proc(file: string) -> (z: Zip, err: string) {
	z.fd = -1
	fd, e := linux.open(cstr(file), {.CLOEXEC}) // not inherited by a program that Iris starts
	if e != .NONE do return z, "the download cannot be opened"
	z.fd = fd
	st: linux.Stat
	if linux.fstat(fd, &st) != .NONE {
		zip_close(&z)
		return z, "the download cannot be read"
	}
	z.size = i64(st.size)
	if z.size < 22 {
		zip_close(&z)
		return z, "the download is too short to be a zip"
	}
	// the end record: in the last 64 KB + 22 bytes
	tail_n := int(min(z.size, 65535 + 22))
	tail := make([]u8, tail_n, context.temp_allocator)
	if n, pe := linux.pread(fd, tail, z.size - i64(tail_n)); pe != .NONE || n != tail_n {
		zip_close(&z)
		return z, "the download cannot be read"
	}
	eocd := -1
	for i := tail_n - 22; i >= 0; i -= 1 {
		if u32le(tail, i) == 0x06054b50 {
			eocd = i
			break
		}
	}
	if eocd < 0 {
		zip_close(&z)
		return z, "the download is not a zip (no end record)"
	}
	count := int(u16le(tail, eocd + 10))
	cd_size := u32le(tail, eocd + 12)
	cd_off := u32le(tail, eocd + 16)
	if count == 0xFFFF || cd_size == 0xFFFFFFFF || cd_off == 0xFFFFFFFF {
		zip_close(&z)
		return z, "a zip64 archive (not supported)"
	}
	if count == 0 || count > MAX_ENTRIES {
		zip_close(&z)
		return z, "the zip has no files or too many"
	}
	if i64(cd_off) + i64(cd_size) > z.size || cd_size > 64 << 20 {
		zip_close(&z)
		return z, "the zip's directory is outside the file"
	}
	cd := make([]u8, int(cd_size), context.temp_allocator)
	if n, pe := linux.pread(fd, cd, i64(cd_off)); pe != .NONE || n != len(cd) {
		zip_close(&z)
		return z, "the download cannot be read"
	}
	at := 0
	for i in 0 ..< count {
		if at + 46 > len(cd) || u32le(cd, at) != 0x02014b50 {
			zip_close(&z)
			return z, "the zip's directory is damaged"
		}
		flags := u16le(cd, at + 8)
		ent := Zip_Entry{
			method = u16le(cd, at + 10),
			crc    = u32le(cd, at + 16),
			csize  = u64(u32le(cd, at + 20)),
			usize  = u64(u32le(cd, at + 24)),
			offset = u64(u32le(cd, at + 42)),
		}
		nlen, xlen, clen := int(u16le(cd, at + 28)), int(u16le(cd, at + 30)), int(u16le(cd, at + 32))
		made_by := u16le(cd, at + 4)
		ext_attr := u32le(cd, at + 38)
		if made_by >> 8 == 3 do ent.mode = ext_attr >> 16
		if at + 46 + nlen + xlen + clen > len(cd) {
			zip_close(&z)
			return z, "the zip's directory is damaged"
		}
		name := string(cd[at + 46:at + 46 + nlen])
		at += 46 + nlen + xlen + clen
		if flags & 1 != 0 {
			zip_close(&z)
			return z, "an encrypted zip (not supported)"
		}
		if ent.usize == 0xFFFFFFFF || ent.csize == 0xFFFFFFFF || ent.offset == 0xFFFFFFFF {
			zip_close(&z)
			return z, "a zip64 archive (not supported)"
		}
		if !name_safe(name) {
			zip_close(&z)
			return z, "the zip has a file name that leaves its folder"
		}
		if ent.method != 0 && ent.method != 8 {
			zip_close(&z)
			return z, "the zip uses a compression Iris does not read"
		}
		ent.name = strings.clone(name)
		ent.is_dir = strings.has_suffix(name, "/")
		if !ent.is_dir do z.total += ent.usize
		if ent.offset + ent.csize > u64(z.size) {
			delete(ent.name)
			zip_close(&z)
			return z, "a file in the zip is outside the download"
		}
		append(&z.entries, ent)
		_ = i
	}
	if z.total > MAX_UNPACKED {
		zip_close(&z)
		return z, "the zip unpacks to an unreasonable size"
	}
	// one folder holds everything, and a chrome file is in it
	first := z.entries[0].name
	slash := strings.index_byte(first, '/')
	if slash <= 0 {
		zip_close(&z)
		return z, "the zip's files are not in one folder"
	}
	top := first[:slash]
	for ent in z.entries {
		if !strings.has_prefix(ent.name, top) || len(ent.name) <= len(top) || ent.name[len(top)] != '/' {
			zip_close(&z)
			return z, "the zip's files are not in one folder"
		}
	}
	if !strings.has_prefix(top, "chrome-") {
		zip_close(&z)
		return z, "the zip is not Chrome's"
	}
	want := strings.concatenate({top, "/chrome"}, context.temp_allocator)
	found := false
	for ent in z.entries do if ent.name == want && !ent.is_dir && ent.usize > 1 << 20 do found = true
	if !found {
		zip_close(&z)
		return z, "the zip has no chrome program in it"
	}
	z.top = strings.clone(top)
	return z, ""
}

@(private) Entry_Reader :: struct {
	fd:  linux.Fd,
	at:  i64,
	end: i64,
}

@(private) entry_fill :: proc(user: rawptr, buf: []u8) -> int {
	r := cast(^Entry_Reader)user
	n := min(i64(len(buf)), r.end - r.at)
	if n <= 0 do return 0
	for {
		got, e := linux.pread(r.fd, buf[:n], r.at)
		if e == .EINTR do continue
		if e != .NONE || got <= 0 do return 0
		r.at += i64(got)
		return got
	}
}

@(private) Out :: struct {
	fd:      linux.Fd,
	ok:      bool,
	into:    ^[dynamic]u8, // symlink targets are kept in memory
	progress: proc(user: rawptr, bytes: u64),
	puser:   rawptr,
	left:    u64, // the bytes this entry may still write: what its directory entry declared
	over:    bool, // it tried to write more than that
}

@(private) out_write :: proc(user: rawptr, data: []u8) -> bool {
	o := cast(^Out)user
	// the invariant: an entry never writes past the size its directory declares, so
	// a lying or damaged zip stops at once instead of filling the disk first
	if u64(len(data)) > o.left {
		o.over = true
		return false
	}
	o.left -= u64(len(data))
	if o.into != nil {
		if len(o.into) + len(data) > 4096 do return false
		append(o.into, ..data)
	} else if !write_all(o.fd, data) do return false
	if o.progress != nil do o.progress(o.puser, u64(len(data)))
	return true
}

/// the unpacked file's bytes, or false: used by an entry of a zip
@(private) entry_data :: proc(z: ^Zip, ent: ^Zip_Entry, inf: ^Inflater, out: ^Out) -> (string, bool) {
	hdr: [30]u8
	if n, e := linux.pread(z.fd, hdr[:], i64(ent.offset)); e != .NONE || n != 30 do return "the download cannot be read", false
	if u32le(hdr[:], 0) != 0x04034b50 do return "a file in the zip is damaged (no header)", false
	start := i64(ent.offset) + 30 + i64(u16le(hdr[:], 26)) + i64(u16le(hdr[:], 28))
	if start + i64(ent.csize) > z.size do return "a file in the zip is outside the download", false
	rd := Entry_Reader{z.fd, start, start + i64(ent.csize)}
	n: u64
	crc: u32
	if ent.method == 0 {
		if ent.csize != ent.usize do return "a stored file in the zip has two sizes", false
		buf := inf.out[:IN_CAP]
		for {
			got := entry_fill(&rd, buf)
			if got == 0 do break
			crc = crc32_update(crc, buf[:got])
			n += u64(got)
			if !out_write(out, buf[:got]) {
				if out.over do return "a file in the zip is bigger than its directory says", false
				return "the file could not be written (the disk is full?)", false
			}
		}
	} else {
		e: Inflate_Error
		n, crc, e = inflate(inf, Source{entry_fill, rawptr(&rd)}, out_write, out)
		switch e {
		case .None:
		case .Sink_Failed:
			if out.over do return "a file in the zip is bigger than its directory says", false
			return "the file could not be written (the disk is full?)", false
		case .Truncated: return "a file in the zip is cut short", false
		case .Bad_Block, .Bad_Code, .Bad_Distance: return "a file in the zip is damaged", false
		}
	}
	if n != ent.usize do return "a file in the zip is not the size its directory says", false
	if crc != ent.crc do return "a file in the zip fails its checksum (CRC-32)", false
	return "", true
}

/// a link inside the folder that points at something below it
@(private) link_target_ok :: proc(t: string) -> bool {
	if len(t) == 0 || t[0] == '/' || strings.contains(t, "\x00") do return false
	rest := t
	for part in strings.split_iterator(&rest, "/") do if part == ".." do return false
	return true
}

/// Unpacks every file of z into dest (which exists and is empty). progress gets the
/// bytes written as they are. Files keep their Unix mode (executable or not;
/// nothing is set-uid). err says what went wrong ("" when nothing did).
zip_extract :: proc(z: ^Zip, dest: string, progress: proc(user: rawptr, bytes: u64) = nil, user: rawptr = nil) -> (err: string) {
	inf := inflater_make()
	defer inflater_destroy(inf)
	for &ent in z.entries {
		target := path(dest, ent.name)
		if ent.is_dir {
			if !mkdir_all(target) do return "a folder could not be made"
			continue
		}
		if i := strings.last_index_byte(target, '/'); i > 0 do if !mkdir_all(target[:i]) do return "a folder could not be made"
		if ent.mode & 0o170000 == 0o120000 {
			buf: [dynamic]u8
			defer delete(buf)
			o := Out{fd = -1, into = &buf, left = ent.usize}
			if msg, ok := entry_data(z, &ent, inf, &o); !ok do return msg
			t := string(buf[:])
			if !link_target_ok(t) do return "the zip has a link that leaves its folder"
			if linux.symlink(cstr(t), cstr(target)) != .NONE do return "a link could not be made"
			continue
		}
		fd, ok := create_file(target, exclusive = true)
		if !ok do return "a file could not be created (or the zip names a path twice)"
		o := Out{fd = fd, progress = progress, puser = user, left = ent.usize}
		msg, good := entry_data(z, &ent, inf, &o)
		if good && linux.fsync(fd) != .NONE {
			msg, good = "the file could not reach the disk", false
		}
		perm := ent.mode & 0o111 != 0 ? linux.Mode{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP, .IROTH, .IXOTH} : linux.Mode{.IRUSR, .IWUSR, .IRGRP, .IROTH}
		if good do linux.fchmod(fd, perm)
		linux.close(fd)
		if !good do return msg
	}
	return ""
}
