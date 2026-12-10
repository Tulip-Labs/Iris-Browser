package cft

// The few file operations the fetcher needs, on Linux's own calls (so a link
// can be replaced atomically, a file reaches the disk before it is trusted,
// and one process holds the lock).

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sys/linux"

cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

path :: proc(parts: ..string) -> string {
	return strings.join(parts, "/", context.temp_allocator)
}

exists :: proc(p: string) -> bool {
	st: linux.Stat
	return linux.lstat(cstr(p), &st) == .NONE
}

is_dir :: proc(p: string) -> bool {
	st: linux.Stat
	if linux.stat(cstr(p), &st) != .NONE do return false
	return (transmute(u32)st.mode) & 0o170000 == 0o040000
}

/// size of a regular file (following links), or -1
file_size :: proc(p: string) -> i64 {
	st: linux.Stat
	if linux.stat(cstr(p), &st) != .NONE do return -1
	if (transmute(u32)st.mode) & 0o170000 != 0o100000 do return -1
	return i64(st.size)
}

mkdir_all :: proc(p: string) -> bool {
	if is_dir(p) do return true
	if os.make_directory_all(p) == nil do return true
	return is_dir(p) // another thread or process made it first
}

/// removes a file, a link, or a folder with everything in it; true when it is gone
remove_all :: proc(p: string) -> bool {
	st: linux.Stat
	if linux.lstat(cstr(p), &st) != .NONE do return true
	if (transmute(u32)st.mode) & 0o170000 == 0o040000 {
		if os.remove_all(p) != nil do return !exists(p)
		return true
	}
	return linux.unlink(cstr(p)) == .NONE
}

/// names in a folder (no . or ..), copied with allocator; nil when it cannot be read
list_dir :: proc(p: string, allocator := context.temp_allocator) -> []string {
	d, oerr := os.open(p)
	if oerr != nil do return nil
	defer os.close(d)
	fis, err := os.read_dir(d, -1, context.temp_allocator)
	if err != nil do return nil
	names := make([dynamic]string, 0, len(fis), allocator)
	for fi in fis do append(&names, strings.clone(fi.name, allocator))
	return names[:]
}

read_text :: proc(p: string, allocator := context.temp_allocator) -> (string, bool) {
	fd, err := linux.open(cstr(p), {.CLOEXEC})
	if err != .NONE do return "", false
	defer linux.close(fd)
	buf := make([dynamic]u8, 0, 4096, allocator)
	chunk: [4096]u8
	for len(buf) < 1 << 20 {
		n, e := linux.read(fd, chunk[:])
		if e != .NONE do return "", false
		if n <= 0 do break
		append(&buf, ..chunk[:n])
	}
	return string(buf[:]), true
}

/// a small file written whole through a temporary one that reaches the disk first
write_text :: proc(p: string, text: string) -> bool {
	tmp := strings.concatenate({p, ".tmp"}, context.temp_allocator)
	fd, err := linux.open(cstr(tmp), {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, {.IRUSR, .IWUSR})
	if err != .NONE do return false
	data := transmute([]u8)text
	at := 0
	for at < len(data) {
		n, e := linux.write(fd, data[at:])
		if e != .NONE || n <= 0 {
			linux.close(fd)
			linux.unlink(cstr(tmp))
			return false
		}
		at += n
	}
	ok := linux.fsync(fd) == .NONE
	linux.close(fd)
	if !ok || linux.rename(cstr(tmp), cstr(p)) != .NONE {
		linux.unlink(cstr(tmp))
		return false
	}
	return true
}

/// the value of key= in a small "key=value" text file
kv_get :: proc(text, key: string) -> string {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, key) && len(line) > len(key) && line[len(key)] == '=' do return line[len(key) + 1:]
	}
	return ""
}

/// where a link points ("" when it is none)
read_link :: proc(p: string) -> string {
	buf: [512]u8
	n, err := linux.readlink(cstr(p), buf[:])
	if err != .NONE || n <= 0 || n >= len(buf) do return ""
	return strings.clone(string(buf[:n]), context.temp_allocator)
}

/// a link at p to target, replacing any other at once (a link is made beside it and renamed over it)
replace_link :: proc(p, target: string) -> bool {
	tmp := strings.concatenate({p, ".new"}, context.temp_allocator)
	linux.unlink(cstr(tmp))
	if linux.symlink(cstr(target), cstr(tmp)) != .NONE do return false
	if linux.rename(cstr(tmp), cstr(p)) != .NONE {
		linux.unlink(cstr(tmp))
		return false
	}
	return true
}

/// free bytes for an ordinary user on the disk that holds p (the nearest folder that exists)
free_bytes :: proc(p: string) -> i64 {
	at := p
	for !exists(at) {
		i := strings.last_index_byte(at, '/')
		if i <= 0 do break
		at = at[:i]
	}
	fs: linux.Stat_FS
	if linux.statfs(cstr(at), &fs) != .NONE do return -1
	return i64(fs.bavail) * i64(fs.bsize)
}

/// the lock of a folder's installs: held until closed; false when another process has it.
/// A lock is shared with every child forked while it is held (until that child runs exec, which
/// closes it), so a refusal is asked again for a moment: a real second Iris holds it for the
/// whole download, a program being started by this one for a few milliseconds.
LOCK_RETRIES :: 30
LOCK_RETRY_MS :: 10

lock_dir :: proc(p: string) -> (fd: linux.Fd, ok: bool) {
	f, err := linux.open(cstr(p), {.RDWR, .CREAT, .CLOEXEC}, {.IRUSR, .IWUSR})
	if err != .NONE do return -1, false
	for _ in 0 ..< LOCK_RETRIES {
		if linux.flock(f, {.EX, .NB}) == .NONE do return f, true
		ts := linux.Time_Spec{time_sec = 0, time_nsec = LOCK_RETRY_MS * 1_000_000}
		linux.nanosleep(&ts, nil)
	}
	linux.close(f)
	return -1, false
}

unlock :: proc(fd: linux.Fd) {
	linux.close(fd)
}

/// a file for writing a download or an extracted file: created or truncated, readable by you alone until it is finished
create_file :: proc(p: string, append_to := false, exclusive := false) -> (linux.Fd, bool) {
	flags := linux.Open_Flags{.WRONLY, .CREAT, .CLOEXEC}
	if !append_to do flags += {.TRUNC}
	// exclusive: the name must be new and is never a link (nothing is written through one)
	if exclusive do flags += {.EXCL, .NOFOLLOW}
	if exclusive do flags -= {.TRUNC}
	fd, err := linux.open(cstr(p), flags, {.IRUSR, .IWUSR})
	if err != .NONE do return -1, false
	if append_to do linux.lseek(fd, 0, .END)
	return fd, true
}

write_all :: proc(fd: linux.Fd, data: []u8) -> bool {
	at := 0
	for at < len(data) {
		n, e := linux.write(fd, data[at:])
		if e == .EINTR do continue
		if e != .NONE || n <= 0 do return false
		at += n
	}
	return true
}

_ :: runtime
