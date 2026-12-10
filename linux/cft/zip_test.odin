package cft

import "core:os"
import "core:testing"
import "core:sys/linux"

MINI_ZIP :: #load("testdata/mini-chrome.zip")

/// a folder of this test's own under /tmp, empty
test_dir :: proc(name: string) -> string {
	d := path("/tmp", "iris-cft-test", name)
	remove_all(d)
	mkdir_all(d)
	return d
}

/// the mini zip as a file in dir
write_mini :: proc(dir: string, data := MINI_ZIP) -> string {
	p := path(dir, "mini.zip")
	fd, _ := create_file(p)
	write_all(fd, data)
	linux.close(fd)
	return p
}

@(test)
test_zip_open_and_extract :: proc(t: ^testing.T) {
	dir := test_dir("zip1")
	defer remove_all(dir)
	zp := write_mini(dir)
	z, err := zip_open(zp)
	defer zip_close(&z)
	testing.expect_value(t, err, "")
	testing.expect_value(t, z.top, "chrome-linux64")
	testing.expect_value(t, z.total, u64(2448952 + 4053 + 17 + 9))
	out := path(dir, "out")
	mkdir_all(out)
	got := u64(0)
	e := zip_extract(&z, out, proc(user: rawptr, n: u64) { (cast(^u64)user)^ += n }, &got)
	testing.expect_value(t, e, "")
	testing.expect_value(t, got, u64(2448952 + 4053 + 9)) // the link's 17 bytes are not counted: it is not a file
	testing.expect_value(t, file_size(path(out, "chrome-linux64/chrome")), i64(2448952))
	st: linux.Stat
	testing.expect(t, linux.stat(cstr(path(out, "chrome-linux64/chrome")), &st) == .NONE)
	testing.expect(t, transmute(u32)st.mode & 0o111 != 0, "chrome is executable")
	testing.expect(t, linux.stat(cstr(path(out, "chrome-linux64/icudtl.dat")), &st) == .NONE)
	testing.expect(t, transmute(u32)st.mode & 0o111 == 0, "data is not executable")
	testing.expect_value(t, read_link(path(out, "chrome-linux64/latest.pak")), "locales/en-US.pak")
	text, ok := read_text(path(out, "chrome-linux64/icudtl.dat"))
	testing.expect(t, ok)
	testing.expect_value(t, text, "icu data\n")
}

@(test)
test_zip_refuses_bad_ones :: proc(t: ^testing.T) {
	dir := test_dir("zip2")
	defer remove_all(dir)
	// not a zip
	z, err := zip_open(write_mini(dir, transmute([]u8)string("this is not a zip file at all, not even close")))
	testing.expect(t, err != "")
	zip_close(&z)
	mini := MINI_ZIP
	// cut short: the directory is gone
	z, err = zip_open(write_mini(dir, mini[:len(mini) / 2]))
	testing.expect(t, err != "")
	zip_close(&z)
	// a damaged file: flip a byte inside the chrome entry's data; the CRC says so
	bad := make([]u8, len(MINI_ZIP))
	defer delete(bad)
	copy(bad, MINI_ZIP)
	bad[2000] ~= 0xFF
	z, err = zip_open(write_mini(dir, bad))
	testing.expect_value(t, err, "")
	out := path(dir, "out")
	mkdir_all(out)
	e := zip_extract(&z, out)
	testing.expect(t, e != "", "a changed byte is found")
	zip_close(&z)
}

@(test)
test_zip_names :: proc(t: ^testing.T) {
	testing.expect(t, name_safe("chrome-linux64/chrome"))
	testing.expect(t, name_safe("chrome-linux64/locales/"))
	testing.expect(t, !name_safe("/etc/passwd"))
	testing.expect(t, !name_safe("chrome-linux64/../../x"))
	testing.expect(t, !name_safe("a//b"))
	testing.expect(t, !name_safe("a\\b"))
	testing.expect(t, !name_safe(""))
	testing.expect(t, link_target_ok("locales/en-US.pak"))
	testing.expect(t, !link_target_ok("../../etc/passwd"))
	testing.expect(t, !link_target_ok("/etc/passwd"))
}

_ :: os

/// Invariant: an entry never writes more bytes than its directory entry declares.
/// A zip whose directory under-states a file (a bomb, or damage) must stop at the
/// declared size, not fill the disk and only then notice.
@(test)
test_zip_never_writes_past_declared_size :: proc(t: ^testing.T) {
	dir := test_dir("zip3")
	defer remove_all(dir)
	lying := make([]u8, len(MINI_ZIP))
	defer delete(lying)
	copy(lying, MINI_ZIP)
	// find a deflated file in the central directory and declare it one byte smaller
	name, declared := "", u64(0)
	for i := 0; i + 46 < len(lying); i += 1 {
		if u32le(lying, i) != 0x02014b50 do continue
		method, usize := u16le(lying, i + 10), u32le(lying, i + 24)
		nlen := int(u16le(lying, i + 28))
		if method == 8 && usize > 64 && i + 46 + nlen <= len(lying) {
			name = string(lying[i + 46:i + 46 + nlen])
			declared = u64(usize) - 1
			put := u32(declared)
			lying[i + 24], lying[i + 25], lying[i + 26], lying[i + 27] = u8(put), u8(put >> 8), u8(put >> 16), u8(put >> 24)
			break
		}
	}
	testing.expect(t, name != "", "the mini zip has a deflated file to lie about")
	z, err := zip_open(write_mini(dir, lying))
	defer zip_close(&z)
	testing.expect_value(t, err, "")
	out := path(dir, "out")
	mkdir_all(out)
	e := zip_extract(&z, out)
	testing.expect(t, e != "", "a file bigger than its directory says is refused")
	testing.expect(t, u64(max(file_size(path(out, name)), 0)) <= declared, "no byte past the declared size reached the disk")
}

/// Invariant: nothing is written through a link or over a file made earlier: a
/// zip that names the same path twice is refused, not followed.
@(test)
test_create_file_exclusive_refuses_existing_and_links :: proc(t: ^testing.T) {
	dir := test_dir("excl")
	defer remove_all(dir)
	a := path(dir, "a")
	fd, ok := create_file(a, exclusive = true)
	testing.expect(t, ok, "the first one is made")
	linux.close(fd)
	_, again := create_file(a, exclusive = true)
	testing.expect(t, !again, "the same name again is refused")
	l := path(dir, "l")
	testing.expect(t, linux.symlink(cstr("a"), cstr(l)) == .NONE)
	_, through := create_file(l, exclusive = true)
	testing.expect(t, !through, "a link is not written through")
}
