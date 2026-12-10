// A zip, unpacked into a folder: what an extension release comes as (uBlock Origin Lite's
// uBOLite_<version>.chromium.zip) or what a person picks as "an extension file".
//
// The invariants (each one is checked before a byte is written, not after):
//   - every entry's name stays inside the folder (no "..", no absolute name, no backslash, no NUL)
//   - at most ZIP_MAX_ENTRIES entries, ZIP_MAX_ENTRY bytes each, ZIP_MAX_TOTAL bytes in all
//   - the sizes the central directory states are the sizes that come out (and the CRC-32 agrees)
//   - an entry's data lies inside the file
// Not supported (said as an error): zip64, encryption, methods other than stored and deflate.
// Cost: one pass over the zip, the whole zip in memory (an extension is a few MB).
package iris

import "core:bytes"
import "core:compress/zlib"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strings"

ZIP_MAX_ENTRIES :: 4000
ZIP_MAX_ENTRY :: 48 << 20
ZIP_MAX_TOTAL :: 160 << 20

@(private="file") u16le :: proc(b: []u8, at: int) -> int { return int(b[at]) | int(b[at + 1]) << 8 }
@(private="file") u32le :: proc(b: []u8, at: int) -> int { return int(b[at]) | int(b[at + 1]) << 8 | int(b[at + 2]) << 16 | int(b[at + 3]) << 24 }

/// a name that stays inside the folder it is unpacked into
zip_name_ok :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 400 || name[0] == '/' do return false
	for c in transmute([]u8)name do if c == 0 || c == '\\' do return false
	parts := strings.split(name, "/", context.temp_allocator)
	for p in parts do if p == ".." do return false
	return true
}

/// unpacks data (a zip) into dest; err says what is wrong ("" when nothing is). manifest_dir is the
/// folder inside dest that holds manifest.json ("" when it is dest itself).
zip_unpack :: proc(data: []u8, dest: string) -> (manifest_dir: string, err: string) {
	n := len(data)
	if n < 22 do return "", "that is not a zip file"
	// the end of central directory record: its signature, searched from the end
	eocd := -1
	for i := n - 22; i >= max(0, n - 22 - 65535); i -= 1 {
		if u32le(data, i) == 0x06054b50 {
			eocd = i
			break
		}
	}
	if eocd < 0 do return "", "that is not a zip file"
	count := u16le(data, eocd + 10)
	cd_off := u32le(data, eocd + 16)
	if count == 0xffff || cd_off == 0xffffffff || cd_off < 0 do return "", "zip64 files are not supported"
	if count > ZIP_MAX_ENTRIES do return "", "the zip has too many files"
	// pass one: the directory, checked whole
	Item :: struct { name: string, method, crc, csize, usize, local: int }
	items := make([dynamic]Item, 0, count, context.temp_allocator)
	at := cd_off
	total := 0
	for _ in 0 ..< count {
		if at < 0 || at + 46 > n || u32le(data, at) != 0x02014b50 do return "", "the zip's directory is damaged"
		flags := u16le(data, at + 8)
		it := Item{method = u16le(data, at + 10), crc = u32le(data, at + 16), csize = u32le(data, at + 20), usize = u32le(data, at + 24), local = u32le(data, at + 42)}
		nl, el, cl := u16le(data, at + 28), u16le(data, at + 30), u16le(data, at + 32)
		if at + 46 + nl + el + cl > n do return "", "the zip's directory is damaged"
		it.name = string(data[at + 46:at + 46 + nl])
		at += 46 + nl + el + cl
		if flags & 1 != 0 do return "", "encrypted zips are not supported"
		if !zip_name_ok(it.name) do return "", "the zip has a file name that leaves its folder"
		if strings.has_suffix(it.name, "/") do continue
		if it.method != 0 && it.method != 8 do return "", "the zip uses a compression that is not supported"
		if it.usize < 0 || it.usize > ZIP_MAX_ENTRY || it.csize < 0 do return "", "a file in the zip is too large"
		if it.method == 8 && it.csize * 1032 + 1024 < it.usize do return "", "a file in the zip claims more than deflate can make"
		if it.method == 0 && it.csize != it.usize do return "", "the zip's directory is damaged"
		total += it.usize
		if total > ZIP_MAX_TOTAL do return "", "the zip unpacks to too much"
		append(&items, it)
	}
	// where manifest.json is: at the top, or in the one folder that holds everything
	best := ""
	for it in items {
		if it.name == "manifest.json" {
			best = ""
			break
		}
		if strings.has_suffix(it.name, "/manifest.json") && strings.count(it.name, "/") == 1 && len(best) == 0 do best = it.name[:len(it.name) - len("manifest.json")]
	}
	has_top := false
	for it in items do if it.name == "manifest.json" do has_top = true
	if !has_top && len(best) == 0 do return "", "there is no manifest.json in the zip (it is not an extension)"
	// pass two: each file, its data checked against what the directory said
	for it in items {
		if it.local < 0 || it.local + 30 > n || u32le(data, it.local) != 0x04034b50 do return "", "the zip is damaged"
		start := it.local + 30 + u16le(data, it.local + 26) + u16le(data, it.local + 28)
		if start < 0 || start + it.csize > n do return "", "the zip is damaged"
		raw := data[start:start + it.csize]
		body: []u8
		buf: bytes.Buffer
		defer bytes.buffer_destroy(&buf)
		if it.method == 0 {
			body = raw
		} else {
			if zlib.inflate_from_byte_array_raw(raw, &buf, it.usize) != nil do return "", "a file in the zip is damaged"
			body = bytes.buffer_to_bytes(&buf)
		}
		if len(body) != it.usize do return "", "a file in the zip is not the size the zip says"
		if int(hash.crc32(body)) != it.crc do return "", "a file in the zip is damaged (its checksum differs)"
		path := join({dest, it.name}, context.temp_allocator)
		make_dirs(filepath.dir(path))
		if !write_file(path, body) do return "", "a file of the zip could not be written"
	}
	return strings.clone(best), ""
}

/// the folder removed with everything in it (a folder Iris made itself)
remove_tree :: proc(path: string) {
	if len(path) < 8 || path == "/" do return
	os.remove_all(path)
}
