package cft

// Getting Chromium: Chrome for Testing's Stable build, downloaded when Iris
// has none, kept updated, never swapped under a running browser.
//
// Under <data>/chromium/:
//   <version>/            one unpacked build (<top>/chrome inside; IRIS_OK says it is whole)
//   current  previous  next    links to a version: the one to run, the one to go back to,
//                              the one that takes over at the next start
//   downloads/            the zip as it comes (resumed after a break), and nothing else
//   state                 when Iris last asked, what Chrome for Testing said last (ETag), a version that did not run
//   .lock                 one process installs at a time
//
// Integrity, plainly: Chrome for Testing publishes no checksums or
// signatures. What protects the download is HTTPS to storage.googleapis.com
// (and the zip's own CRC-32s, which catch damage, not tampering). Nothing
// more is claimed.

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:time"

Phase :: enum u8 { Idle, Resolving, Downloading, Unpacking, Testing, Done, Failed }

Fail_Kind :: enum u8 { None, Offline, Server, Disk, Damaged, Cannot_Start, Busy, Cancelled, Other }

Fail :: struct {
	kind: Fail_Kind,
	msg:  string, // temporary memory or a literal
}

OFFLINE_MSG :: "Iris needs network once to fetch its engine."

/// what the UI shows (strings in temporary memory)
Status :: struct {
	phase:     Phase,
	version:   string,
	first_run: bool, // there is no engine yet: Iris waits for this
	got:       i64,  // bytes downloaded (of total), or unpacked
	total:     i64,
	retry_in:  int,  // seconds to the next try, when a download broke
	started:   time.Time,
	msg:       string, // why it failed, or what is going on
}

// ---------------------------------------------------------------- the network, as the fetcher sees it

Request :: struct {
	url:           string,
	range_from:    i64,    // > 0: only the bytes from here on
	if_range:      string, // the ETag the first bytes came with
	if_none_match: string,
}

Head :: struct {
	status:      int,
	length:      i64, // of the body that follows (-1 unknown)
	range_start: i64, // from Content-Range, -1 without one
	range_total: i64,
	etag:        string, // temporary
}

Net_Error :: enum u8 { None, Offline, Timeout, Interrupted, Stopped, Other }

/// get answers a request: on_head once when the headers are in (false stops), on_body for every piece
/// (false stops). None: the whole body came. Offline: no answer at all. Interrupted: it broke
/// after the headers. Stopped: a callback said stop.
Transport :: struct {
	user: rawptr,
	get:  proc(user: rawptr, req: Request, on_head: proc(user: rawptr, h: ^Head) -> bool, on_body: proc(user: rawptr, data: []u8) -> bool, cb: rawptr) -> (Net_Error, string),
}

// ---------------------------------------------------------------- the fetcher

Fetcher :: struct {
	root:       string, // <data>/chromium
	lkg_url:    string,
	platform:   string,
	loopback:   bool, // the tests' server on this machine is accepted too
	transport:  Transport,
	interval_s: i64, // between two asks of Chrome for Testing
	attempts:   int,
	backoff_s:  [4]int,
	now:        proc() -> i64,
	sleep_ms:   proc(ms: int),
	smoke:      proc(bin, version: string) -> (string, bool),
	free:       proc(p: string) -> i64, // free bytes where p is
	/// told on each change of phase (from the thread that works)
	on_phase:   proc(user: rawptr, phase: Phase, version: string, first_run: bool),
	user:       rawptr,

	mu:     sync.Mutex,
	st:     Status,
	first_run: bool, // set while Iris waits for the first engine
	cancel: bool,
}

fetcher_init :: proc(f: ^Fetcher, root: string, transport: Transport) {
	f.root = root
	f.lkg_url = LKG_URL
	f.platform = platform_name()
	f.transport = transport
	f.interval_s = 86400
	f.attempts = 5
	f.backoff_s = {2, 5, 10, 20}
	f.now = proc() -> i64 { return time.now()._nsec / 1_000_000_000 }
	f.sleep_ms = proc(ms: int) { time.sleep(time.Duration(ms) * time.Millisecond) }
	f.smoke = smoke_run
	f.free = free_bytes
}

fetcher_destroy :: proc(f: ^Fetcher) {
	delete(f.st.version)
	delete(f.st.msg)
	f.st = {}
}

fetcher_cancel :: proc(f: ^Fetcher) {
	sync.atomic_store(&f.cancel, true)
}

@(private) cancelled :: proc(f: ^Fetcher) -> bool {
	return sync.atomic_load(&f.cancel)
}

/// a copy of the status, its strings in temporary memory
fetcher_status :: proc(f: ^Fetcher) -> Status {
	sync.lock(&f.mu)
	defer sync.unlock(&f.mu)
	s := f.st
	s.version = strings.clone(f.st.version, context.temp_allocator)
	s.msg = strings.clone(f.st.msg, context.temp_allocator)
	return s
}

@(private) set_status :: proc(f: ^Fetcher, phase: Phase, version := "", msg := "") {
	first_run := f.first_run
	sync.lock(&f.mu)
	if phase != f.st.phase || version != f.st.version do f.st.got, f.st.total = 0, 0
	if f.st.phase == .Idle || f.st.phase == .Done || f.st.phase == .Failed do f.st.started = time.now()
	f.st.phase, f.st.first_run, f.st.retry_in = phase, first_run, 0
	delete(f.st.version)
	delete(f.st.msg)
	f.st.version = strings.clone(version)
	f.st.msg = strings.clone(msg)
	sync.unlock(&f.mu)
	if f.on_phase != nil do f.on_phase(f.user, phase, version, first_run)
}

@(private) set_progress :: proc(f: ^Fetcher, got, total: i64) {
	sync.lock(&f.mu)
	f.st.got, f.st.total = got, total
	sync.unlock(&f.mu)
}

@(private) set_retry :: proc(f: ^Fetcher, secs: int, msg: string) {
	sync.lock(&f.mu)
	f.st.retry_in = secs
	delete(f.st.msg)
	f.st.msg = strings.clone(msg)
	sync.unlock(&f.mu)
}

// ---------------------------------------------------------------- what is on disk

@(private) p_current :: proc(f: ^Fetcher) -> string { return path(f.root, "current") }
@(private) p_previous :: proc(f: ^Fetcher) -> string { return path(f.root, "previous") }
@(private) p_next :: proc(f: ^Fetcher) -> string { return path(f.root, "next") }
@(private) p_downloads :: proc(f: ^Fetcher) -> string { return path(f.root, "downloads") }

/// the version a link names (it must be one: a link edited by hand to point elsewhere is none)
link_version :: proc(f: ^Fetcher, name: string) -> string {
	t := read_link(path(f.root, name))
	return version_valid(t) ? t : ""
}

Meta :: struct {
	top:  string,
	size: i64, // of the chrome program
}

@(private) meta_of :: proc(f: ^Fetcher, version: string) -> (m: Meta, ok: bool) {
	if !version_valid(version) do return
	text := read_text(path(f.root, version, "IRIS_OK")) or_return
	m.top = kv_get(text, "top")
	if !strings.has_prefix(m.top, "chrome-") || strings.contains(m.top, "/") do return
	m.size = i64(parse_i64(kv_get(text, "chrome_size")))
	// the program is there, and as long as when it was unpacked (a power cut leaves shorter files)
	if file_size(path(f.root, version, m.top, "chrome")) != m.size || m.size <= 0 do return
	return m, true
}

@(private) parse_i64 :: proc(s: string) -> i64 {
	n: i64
	for c in transmute([]u8)s {
		if c < '0' || c > '9' do return 0
		n = n * 10 + i64(c - '0')
		if n > 1 << 50 do return 0
	}
	return n
}

/// a whole build of this version is unpacked and where it is
installed :: proc(f: ^Fetcher, version: string) -> bool {
	_, ok := meta_of(f, version)
	return ok
}

/// the program of a version (temporary memory)
binary_path :: proc(f: ^Fetcher, version: string) -> string {
	m, ok := meta_of(f, version)
	if !ok do return ""
	return path(f.root, version, m.top, "chrome")
}

State :: struct {
	last_check: i64,
	etag:       string,
	latest:     string,
	bad:        string, // a version that did not run here: not fetched again
}

state_load :: proc(f: ^Fetcher) -> (s: State) {
	text, ok := read_text(path(f.root, "state"))
	if !ok do return
	s.last_check = parse_i64(kv_get(text, "last_check"))
	s.etag = kv_get(text, "etag")
	s.latest = version_valid(kv_get(text, "latest")) ? kv_get(text, "latest") : ""
	s.bad = version_valid(kv_get(text, "bad")) ? kv_get(text, "bad") : ""
	return
}

state_save :: proc(f: ^Fetcher, s: State) {
	etag := strings.trim_space(s.etag)
	if strings.contains_any(etag, "\r\n") do etag = ""
	text := fmt.tprintf("last_check=%d\netag=%s\nlatest=%s\nbad=%s\n", s.last_check, etag, s.latest, s.bad)
	write_text(path(f.root, "state"), text)
}

/// the folders of versions and the leftovers of an install that did not finish
@(private) prune :: proc(f: ^Fetcher, keep: ..string) {
	for name in list_dir(f.root) {
		if strings.has_prefix(name, ".tmp-") {
			remove_all(path(f.root, name))
		} else if version_valid(name) {
			k := false
			for v in keep do if v == name do k = true
			if !k do remove_all(path(f.root, name))
		}
	}
}

/// downloads of other versions than this one are no use any more
@(private) clean_downloads :: proc(f: ^Fetcher, version: string) {
	for name in list_dir(p_downloads(f)) {
		if !strings.contains(name, version) do remove_all(path(p_downloads(f), name))
	}
}

// ---------------------------------------------------------------- asking Chrome for Testing

@(private) Body :: struct {
	data:   [dynamic]u8,
	status: int,
	etag:   string,
	big:    bool,
}

@(private) body_head :: proc(user: rawptr, h: ^Head) -> bool {
	b := cast(^Body)user
	b.status = h.status
	b.etag = strings.clone(h.etag)
	return h.status == 200
}

@(private) body_data :: proc(user: rawptr, data: []u8) -> bool {
	b := cast(^Body)user
	if len(b.data) + len(data) > 4 << 20 {
		b.big = true
		return false
	}
	append(&b.data, ..data)
	return true
}

/// Stable's version and zip, asking Chrome for Testing once (with the ETag from last time when
/// asked to: unchanged is not downloaded again)
resolve :: proc(f: ^Fetcher, etag := "") -> (s: Stable, new_etag: string, unchanged: bool, fail: Fail) {
	set_status(f, .Resolving)
	b: Body
	defer { delete(b.data); delete(b.etag) }
	var_err: Net_Error
	msg: string
	for attempt in 0 ..< 3 {
		var_err, msg = f.transport.get(f.transport.user, {url = f.lkg_url, if_none_match = etag}, body_head, body_data, &b)
		if var_err == .None || b.status == 304 || cancelled(f) do break
		if var_err == .Stopped && b.status != 0 && b.status < 500 do break
		if attempt < 2 do f.sleep_ms(1500)
	}
	if cancelled(f) do return {}, "", false, {.Cancelled, "stopped"}
	if b.status == 304 && etag != "" do return {}, strings.clone(etag, context.temp_allocator), true, {}
	if var_err == .Offline || (var_err != .None && b.status == 0) {
		return {}, "", false, {.Offline, OFFLINE_MSG}
	}
	if b.status != 200 do return {}, "", false, {.Server, fmt.tprintf("Chrome for Testing answered %d", b.status)}
	if var_err != .None || b.big do return {}, "", false, {.Server, "the list of Chrome versions did not arrive whole"}
	st, e := lkg_parse(b.data[:], f.platform, f.loopback, context.temp_allocator)
	if e != "" do return {}, "", false, {.Server, e}
	return st, strings.clone(b.etag, context.temp_allocator), false, {}
}

// ---------------------------------------------------------------- the download

@(private) Dl :: struct {
	f:        ^Fetcher,
	fd:       linux.Fd,
	url:      string,
	part:     string,
	meta:     string,
	have:     i64, // bytes of the file when this try began
	total:    i64,
	written:  i64,
	status:   int,
	restart:  bool, // the file is not the one the server means: start again
	unsat:    bool, // the server has nothing from there
	nospace:  bool,
	need:     i64,
	free:     i64,
	writeerr: bool,
}

/// how much room the unpacked build takes, as a multiple of the zip (measured: 413 MB from a 198 MB zip, 2.1 times; this is on the safe side)
UNPACK_FACTOR :: 3

@(private) dl_head :: proc(user: rawptr, h: ^Head) -> bool {
	d := cast(^Dl)user
	d.status = h.status
	switch h.status {
	case 206:
		if h.range_start != d.have || h.range_total <= 0 {
			d.restart = true
			return false
		}
		d.total = h.range_total
	case 200:
		d.total = h.length
		d.have = 0
		d.restart = false
	case 416:
		d.unsat = true
		return false
	case:
		return false
	}
	if d.total <= 0 {
		d.restart = true
		return false
	}
	d.free = d.f.free(d.f.root)
	d.need = (d.total - d.have) + d.total * UNPACK_FACTOR
	if d.free >= 0 && d.free < d.need {
		d.nospace = true
		return false
	}
	fd, ok := create_file(d.part, h.status == 206)
	if !ok {
		d.writeerr = true
		return false
	}
	d.fd = fd
	write_text(d.meta, fmt.tprintf("url=%s\netag=%s\ntotal=%d\n", d.url, h.etag, d.total))
	set_progress(d.f, d.have, d.total)
	return true
}

@(private) dl_body :: proc(user: rawptr, data: []u8) -> bool {
	d := cast(^Dl)user
	if cancelled(d.f) do return false
	if !write_all(d.fd, data) {
		d.writeerr = true
		return false
	}
	d.written += i64(len(data))
	set_progress(d.f, d.have + d.written, d.total)
	return true
}

/// the zip of a version in downloads/, got or resumed (its path, in temporary memory)
download :: proc(f: ^Fetcher, s: Stable) -> (zip_path: string, fail: Fail) {
	dir := p_downloads(f)
	mkdir_all(dir)
	clean_downloads(f, s.version)
	base := fmt.tprintf("chrome-%s-%s.zip", s.version, s.platform)
	zip_p := path(dir, base)
	part := strings.concatenate({zip_p, ".part"}, context.temp_allocator)
	meta := strings.concatenate({part, ".meta"}, context.temp_allocator)
	set_status(f, .Downloading, s.version)
	// a whole zip from an earlier run that stopped before unpacking
	if file_size(zip_p) > 0 {
		if z, e := zip_open(zip_p); e == "" {
			zip_close(&z)
			return zip_p, {}
		}
		remove_all(zip_p)
	}
	last: Net_Error
	last_msg: string
	got_any := false
	for attempt in 0 ..< f.attempts {
		if cancelled(f) do return "", {.Cancelled, "stopped"}
		d := Dl{f = f, fd = -1, url = s.url, part = part, meta = meta}
		// resume only what this URL started
		have := file_size(part)
		mt, mok := read_text(meta)
		if have > 0 && mok && kv_get(mt, "url") == s.url {
			d.have = have
		} else {
			remove_all(part)
			remove_all(meta)
		}
		etag := mok ? kv_get(mt, "etag") : ""
		req := Request{url = s.url}
		if d.have > 0 {
			req.range_from = d.have
			req.if_range = etag
		}
		last, last_msg = f.transport.get(f.transport.user, req, dl_head, dl_body, &d)
		if d.fd >= 0 do linux.close(d.fd)
		if d.written > 0 do got_any = true
		if cancelled(f) do return "", {.Cancelled, "stopped"}
		if d.nospace {
			return "", {.Disk, fmt.tprintf("Not enough disk space for Chromium: it needs about %d MB free and %d MB are free.", d.need >> 20, d.free >> 20)}
		}
		if d.writeerr do return "", {.Disk, "Chromium could not be written to the disk (is it full?)."}
		if d.unsat {
			// nothing past the end: the file is whole when it is as long as the server's total
			mt2, _ := read_text(meta)
			if d.have > 0 && parse_i64(kv_get(mt2, "total")) == d.have {
				if linux.rename(cstr(part), cstr(zip_p)) == .NONE {
					remove_all(meta)
					return zip_p, {}
				}
			}
			remove_all(part)
			remove_all(meta)
			continue
		}
		if d.restart {
			remove_all(part)
			remove_all(meta)
			continue
		}
		if last == .None && d.status >= 200 && d.status < 300 {
			if d.have + d.written == d.total {
				if linux.rename(cstr(part), cstr(zip_p)) != .NONE do return "", {.Disk, "Chromium's download could not be put in place."}
				remove_all(meta)
				return zip_p, {}
			}
			if d.have + d.written > d.total {
				remove_all(part)
				remove_all(meta)
			}
		} else if d.status >= 400 && d.status < 500 {
			return "", {.Server, fmt.tprintf("The download server answered %d.", d.status)}
		}
		// broke off, or a server in trouble: wait, and go on from where it stopped
		if attempt + 1 < f.attempts {
			secs := f.backoff_s[min(attempt, len(f.backoff_s) - 1)]
			for left := secs; left > 0; left -= 1 {
				set_retry(f, left, "The download broke off; trying again.")
				f.sleep_ms(1000)
				if cancelled(f) do return "", {.Cancelled, "stopped"}
			}
			set_retry(f, 0, "")
		}
	}
	if (last == .Offline || last == .Timeout) && !got_any do return "", {.Offline, OFFLINE_MSG}
	_ = last_msg
	return "", {.Server, "The download kept breaking off. Iris will try again next time."}
}

// ---------------------------------------------------------------- an install

@(private) unpack_progress :: proc(user: rawptr, bytes: u64) {
	f := cast(^Fetcher)user
	sync.lock(&f.mu)
	f.st.got += i64(bytes)
	sync.unlock(&f.mu)
}

/// Gets, unpacks and tries one build; when it runs, it is in <root>/<version>/ and whole.
/// It is not linked to anything.
install :: proc(f: ^Fetcher, s: Stable) -> (fail: Fail) {
	zip_p, fl := download(f, s)
	if fl.kind != .None do return fl
	set_status(f, .Unpacking, s.version)
	z, e := zip_open(zip_p)
	if e != "" {
		remove_all(zip_p)
		return {.Damaged, fmt.tprintf("The Chromium download is not usable: %s.", e)}
	}
	defer zip_close(&z)
	set_progress(f, 0, i64(z.total))
	free := f.free(f.root)
	need := i64(z.total) + i64(z.total) / 16 + 64 << 20
	if free >= 0 && free < need {
		return {.Disk, fmt.tprintf("Not enough disk space to unpack Chromium: it needs about %d MB free and %d MB are free.", need >> 20, free >> 20)}
	}
	tmp := path(f.root, strings.concatenate({".tmp-", s.version}, context.temp_allocator))
	remove_all(tmp)
	if !mkdir_all(tmp) do return {.Disk, "A folder for Chromium could not be made."}
	if msg := zip_extract(&z, tmp, unpack_progress, f); msg != "" {
		remove_all(tmp)
		if cancelled(f) do return {.Cancelled, "stopped"}
		// a bad zip is not kept to be unpacked again
		remove_all(zip_p)
		return {.Damaged, fmt.tprintf("Chromium could not be unpacked: %s.", msg)}
	}
	set_status(f, .Testing, s.version)
	bin := path(tmp, z.top, "chrome")
	size := file_size(bin)
	out, ok := f.smoke(bin, s.version)
	if !ok {
		remove_all(tmp)
		remove_all(zip_p)
		st := state_load(f)
		st.bad = s.version
		state_save(f, st)
		hint := strings.contains(out, "shared libraries") ? " A library it needs is missing here." : ""
		return {.Cannot_Start, fmt.tprintf("Chromium %s does not start on this machine (%s).%s", s.version, out, hint)}
	}
	first_line := out
	if i := strings.index_byte(first_line, '\n'); i >= 0 do first_line = first_line[:i]
	write_text(path(tmp, "IRIS_OK"), fmt.tprintf("version=%s\ntop=%s\nchrome_size=%d\nurl=%s\nunpacked=%d\nsmoke=%s\ninstalled=%d\n", s.version, z.top, size, s.url, z.total, first_line, f.now()))
	final := path(f.root, s.version)
	remove_all(final)
	if linux.rename(cstr(tmp), cstr(final)) != .NONE {
		remove_all(tmp)
		return {.Disk, "Chromium could not be put in place."}
	}
	remove_all(zip_p)
	remove_all(strings.concatenate({zip_p, ".part"}, context.temp_allocator))
	return {}
}

// ---------------------------------------------------------------- the two calls Iris makes

/// the program to run, and its version: what is linked as current, after a staged update has taken
/// over; the first start downloads it. The strings are the caller's (context.allocator).
ensure :: proc(f: ^Fetcher) -> (binary, version: string, fail: Fail) {
	f.first_run = false
	if !mkdir_all(f.root) do return "", "", {.Disk, "Iris's folder for Chromium could not be made."}
	lk, locked := lock_dir(path(f.root, ".lock"))
	defer if locked do unlock(lk)
	if locked {
		take_over(f)
		prune(f, link_version(f, "current"), link_version(f, "previous"), link_version(f, "next"))
	}
	cur := link_version(f, "current")
	if installed(f, cur) do return strings.clone(binary_path(f, cur)), strings.clone(cur), {}
	// the current one is broken or gone: the one before it
	prev := link_version(f, "previous")
	if installed(f, prev) {
		if !locked do return "", "", {.Busy, "Another Iris is busy with Chromium."}
		replace_link(p_current(f), prev)
		remove_all(p_previous(f))
		if version_valid(cur) {
			st := state_load(f)
			st.bad = cur
			state_save(f, st)
		}
		prune(f, prev, link_version(f, "next"))
		return strings.clone(binary_path(f, prev)), strings.clone(prev), {}
	}
	if !locked do return "", "", {.Busy, "Another Iris is busy with Chromium."}
	// the first start
	f.first_run = true
	set_status(f, .Resolving)
	s, etag, _, fl := resolve(f)
	if fl.kind != .None {
		set_status(f, .Failed, "", fl.msg)
		return "", "", fl
	}
	if installed(f, s.version) {
		// built, but never linked (the first start was cut short after unpacking)
	} else if fl2 := install(f, s); fl2.kind != .None {
		set_status(f, .Failed, s.version, fl2.msg)
		return "", "", fl2
	}
	replace_link(p_current(f), s.version)
	st := state_load(f)
	st.last_check, st.etag, st.latest = f.now(), etag, s.version
	state_save(f, st)
	prune(f, s.version)
	set_status(f, .Done, s.version)
	return strings.clone(binary_path(f, s.version)), strings.clone(s.version), {}
}

/// a staged update takes over: next becomes current, current becomes previous
@(private) take_over :: proc(f: ^Fetcher) {
	nxt := link_version(f, "next")
	if nxt == "" do return
	cur := link_version(f, "current")
	if !installed(f, nxt) || nxt == cur || (installed(f, cur) && !version_newer(nxt, cur)) {
		remove_all(p_next(f))
		return
	}
	if installed(f, cur) do replace_link(p_previous(f), cur)
	replace_link(p_current(f), nxt)
	remove_all(p_next(f))
}

/// the one before goes back as current, when the engine could not run (false: there is none).
/// The bad one is never fetched again.
rollback :: proc(f: ^Fetcher) -> (version: string, ok: bool) {
	lk, locked := lock_dir(path(f.root, ".lock"))
	if !locked do return "", false
	defer unlock(lk)
	prev := link_version(f, "previous")
	if !installed(f, prev) do return "", false
	cur := link_version(f, "current")
	replace_link(p_current(f), prev)
	remove_all(p_previous(f))
	if version_valid(cur) {
		st := state_load(f)
		st.bad = cur
		state_save(f, st)
	}
	prune(f, prev, link_version(f, "next"))
	return strings.clone(prev), true
}

Update_Result :: enum u8 { Skipped_Recent, Up_To_Date, Staged, Already_Staged, Skipped_Bad, Failed, Busy }

/// Asks Chrome for Testing (at most once in interval_s unless force) and, when its Stable is newer
/// than the one in use, downloads, unpacks and tries it and links it as next: it takes over at the
/// next ensure, never under a running browser. version is the Stable the answer named.
update_check :: proc(f: ^Fetcher, force := false) -> (res: Update_Result, version: string, fail: Fail) {
	f.first_run = false
	if !mkdir_all(f.root) do return .Failed, "", {.Disk, "Iris's folder for Chromium could not be made."}
	st := state_load(f)
	now := f.now()
	// a date in the future (the clock was wrong once) would stop every check: it counts as never
	if st.last_check > now do st.last_check = 0
	if !force && now - st.last_check < f.interval_s do return .Skipped_Recent, st.latest, {}
	lk, locked := lock_dir(path(f.root, ".lock"))
	if !locked do return .Busy, "", {.Busy, "Another Iris is busy with Chromium."}
	defer unlock(lk)
	s, etag, unchanged, fl := resolve(f, st.etag)
	if fl.kind != .None {
		set_status(f, .Failed, "", fl.msg)
		return .Failed, "", fl
	}
	st = state_load(f)
	st.last_check = now
	if unchanged {
		s = {version = st.latest}
	} else {
		st.etag, st.latest = etag, s.version
	}
	state_save(f, st)
	set_status(f, .Idle)
	cur := link_version(f, "current")
	if s.version == "" || !version_valid(s.version) || (installed(f, cur) && !version_newer(s.version, cur)) do return .Up_To_Date, s.version, {}
	if s.version == st.bad do return .Skipped_Bad, s.version, {}
	if link_version(f, "next") == s.version && installed(f, s.version) do return .Already_Staged, s.version, {}
	if unchanged {
		// the list is unchanged but its build was never staged: ask for it whole
		s2, _, _, fl2 := resolve(f)
		if fl2.kind != .None {
			set_status(f, .Failed, "", fl2.msg)
			return .Failed, s.version, fl2
		}
		s = s2
	}
	// room first: only the build in use and the new one stay (the one before it goes)
	prune(f, cur, s.version)
	remove_all(p_previous(f))
	if !installed(f, s.version) {
		if fl3 := install(f, s); fl3.kind != .None {
			// not asked for the day: the next start tries again, and goes on from the part of the zip it has
			st2 := state_load(f)
			st2.last_check = 0
			state_save(f, st2)
			set_status(f, .Failed, s.version, fl3.msg)
			return .Failed, s.version, fl3
		}
	}
	replace_link(p_next(f), s.version)
	prune(f, cur, s.version)
	set_status(f, .Done, s.version)
	return .Staged, s.version, {}
}

// ---------------------------------------------------------------- words for the screen (ASCII)

/// [#####-----] for a fraction of width cells
progress_bar :: proc(got, total: i64, width := 24, allocator := context.temp_allocator) -> string {
	b := make([]u8, width + 2, allocator)
	b[0], b[width + 1] = '[', ']'
	filled := 0
	if total > 0 do filled = int(min(i64(width), got * i64(width) / total))
	for i in 0 ..< width do b[i + 1] = i < filled ? '#' : '-'
	return string(b)
}

/// "63.2 MB" for a count of bytes
size_text :: proc(n: i64) -> string {
	if n >= 1 << 30 do return fmt.tprintf("%.2f GB", f64(n) / f64(1 << 30))
	return fmt.tprintf("%.1f MB", f64(n) / f64(1 << 20))
}

/// What a first-run screen or a toast says, in plain ASCII: one line, or two when a try broke.
status_text :: proc(s: Status) -> string {
	switch s.phase {
	case .Idle: return ""
	case .Resolving: return "Asking Chrome for Testing which version is current..."
	case .Downloading:
		pct := s.total > 0 ? int(s.got * 100 / s.total) : 0
		line := fmt.tprintf("Downloading Chromium %s %s %3d%%  %s of %s", s.version, progress_bar(s.got, s.total), pct, size_text(s.got), size_text(s.total))
		if s.retry_in > 0 do line = fmt.tprintf("%s\n%s Next try in %d s.", line, s.msg, s.retry_in)
		return line
	case .Unpacking:
		pct := s.total > 0 ? int(s.got * 100 / s.total) : 0
		return fmt.tprintf("Unpacking Chromium %s %s %3d%%", s.version, progress_bar(s.got, s.total), pct)
	case .Testing: return fmt.tprintf("Trying Chromium %s...", s.version)
	case .Done: return fmt.tprintf("Chromium %s is ready.", s.version)
	case .Failed: return s.msg
	}
	return ""
}

/// sleeps ms (for the command line's progress thread)
sleep_ms_default :: proc(ms: int) {
	time.sleep(time.Duration(ms) * time.Millisecond)
}
