package cft

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:sys/linux"

// A fake Chrome for Testing: the list, and one zip served from memory with Range, an ETag and
// faults on demand.
@(private="file") Server :: struct {
	version:     string,
	zip:         []u8,
	etag:        string,
	offline:     bool,
	cut_after:   int,   // the next zip body breaks off after this many bytes (once)
	cut_status:  int,   // answer the next zip request with this status
	requests:    [dynamic]Request,
	zip_bytes:   int,   // bytes of zip bodies served
	not_modified: int,  // 304s answered
}

@(private="file") list_etag :: proc(s: ^Server) -> string {
	return strings.concatenate({"\"list-", s.version, "\""}, context.temp_allocator)
}

@(private="file") fake_get :: proc(user: rawptr, req: Request, on_head: proc(user: rawptr, h: ^Head) -> bool, on_body: proc(user: rawptr, data: []u8) -> bool, cb: rawptr) -> (Net_Error, string) {
	s := cast(^Server)user
	append(&s.requests, req)
	if s.offline do return .Offline, "no route to host"
	body: []u8
	h := Head{status = 200, range_start = -1}
	if strings.has_suffix(req.url, ".json") {
		if req.if_none_match != "" && req.if_none_match == list_etag(s) {
			s.not_modified += 1
			h.status = 304
			on_head(cb, &h)
			return .Stopped, ""
		}
		h.etag = list_etag(s)
		text := strings.concatenate({`{"channels":{"Stable":{"version":"`, s.version, `","downloads":{"chrome":[{"platform":"linux64","url":"http://127.0.0.1:9/x/chrome-linux64.zip"},{"platform":"linux-arm64","url":"http://127.0.0.1:9/x/chrome-linux-arm64.zip"}]}}}}`}, context.temp_allocator)
		body = transmute([]u8)text
		h.length = i64(len(body))
	} else {
		if s.cut_status != 0 {
			h.status = s.cut_status
			s.cut_status = 0
			on_head(cb, &h)
			return .Stopped, ""
		}
		body = s.zip
		h.etag = s.etag
		h.length = i64(len(body))
		if req.range_from > 0 && (req.if_range == "" || req.if_range == s.etag) {
			if req.range_from >= i64(len(body)) {
				h.status = 416
				on_head(cb, &h)
				return .Stopped, ""
			}
			h.status = 206
			h.range_start, h.range_total = req.range_from, i64(len(body))
			body = body[req.range_from:]
			h.length = i64(len(body))
		}
	}
	if !on_head(cb, &h) do return .Stopped, ""
	at := 0
	for at < len(body) {
		n := min(10_000, len(body) - at)
		if s.cut_after > 0 && at + n > s.cut_after {
			n = s.cut_after - at
			if n > 0 && !on_body(cb, body[at:at + n]) do return .Stopped, ""
			s.zip_bytes += max(n, 0)
			s.cut_after = 0
			return .Interrupted, "connection reset"
		}
		if !on_body(cb, body[at:at + n]) do return .Stopped, ""
		if strings.has_suffix(req.url, ".zip") do s.zip_bytes += n
		at += n
	}
	return .None, ""
}

@(private="file") fake_smoke :: proc(bin, version: string) -> (string, bool) {
	if !exists(bin) do return "no such file", false
	return strings.concatenate({"Google Chrome for Testing ", version}, context.temp_allocator), true
}

@(private="file") fake_sleep :: proc(ms: int) {}

@(private="file") make_fetcher :: proc(name: string, s: ^Server) -> Fetcher {
	f: Fetcher
	fetcher_init(&f, test_dir(name), Transport{s, fake_get})
	f.loopback = true
	f.lkg_url = "http://127.0.0.1:9/lkg.json"
	f.platform = "linux64"
	f.sleep_ms = fake_sleep
	f.smoke = fake_smoke
	return f
}

@(private="file") new_server :: proc(version: string) -> Server {
	return Server{version = version, zip = MINI_ZIP, etag = "\"zip-1\""}
}

@(test)
test_first_start_downloads_and_links :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("first", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	f.smoke = smoke_run // the real one: the zip's chrome is a script that prints its version
	bin, v, fail := ensure(&f)
	defer { delete(bin); delete(v) }
	testing.expect_value(t, fail.kind, Fail_Kind.None)
	testing.expect_value(t, v, "1.2.3.4")
	testing.expect(t, strings.has_suffix(bin, "/1.2.3.4/chrome-linux64/chrome"), bin)
	testing.expect(t, file_size(bin) > 1 << 20)
	testing.expect_value(t, link_version(&f, "current"), "1.2.3.4")
	testing.expect_value(t, link_version(&f, "previous"), "")
	testing.expect_value(t, len(list_dir(path(f.root, "downloads"))), 0)
	testing.expect_value(t, fetcher_status(&f).phase, Phase.Done)
	st := state_load(&f)
	testing.expect_value(t, st.latest, "1.2.3.4")
	testing.expect_value(t, st.etag, "\"list-1.2.3.4\"")
	// the second start asks nothing
	n := len(s.requests)
	bin2, v2, fail2 := ensure(&f)
	defer { delete(bin2); delete(v2) }
	testing.expect_value(t, fail2.kind, Fail_Kind.None)
	testing.expect_value(t, bin2, bin)
	testing.expect_value(t, len(s.requests), n)
}

@(test)
test_download_resumes_where_it_broke :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	s.cut_after = 30_000
	f := make_fetcher("resume", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	bin, v, fail := ensure(&f)
	defer { delete(bin); delete(v) }
	testing.expect_value(t, fail.kind, Fail_Kind.None)
	zips: [dynamic]Request
	defer delete(zips)
	for r in s.requests do if strings.has_suffix(r.url, ".zip") do append(&zips, r)
	testing.expect_value(t, len(zips), 2)
	if len(zips) == 2 {
		testing.expect_value(t, zips[0].range_from, i64(0))
		testing.expect_value(t, zips[1].range_from, i64(30_000))
		testing.expect_value(t, zips[1].if_range, "\"zip-1\"")
	}
	testing.expect_value(t, s.zip_bytes, len(MINI_ZIP)) // no byte twice
	testing.expect(t, installed(&f, "1.2.3.4"))
}

@(test)
test_download_restarts_when_the_file_changed :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	s.cut_after = 20_000
	f := make_fetcher("changed", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	// the first try breaks; before the second the server has another file (a new ETag): it answers 200 in full
	f.sleep_ms = proc(ms: int) {}
	f.on_phase = proc(user: rawptr, phase: Phase, version: string, first_run: bool) {}
	s.etag = "\"zip-1\""
	// run the first attempt by hand to leave the part behind, then change the ETag
	z := Stable{version = "1.2.3.4", url = "http://127.0.0.1:9/x/chrome-linux64.zip", platform = "linux64"}
	f.attempts = 1
	_, fl := download(&f, z)
	testing.expect(t, fl.kind != .None)
	testing.expect_value(t, file_size(path(f.root, "downloads", "chrome-1.2.3.4-linux64.zip.part")), i64(20_000))
	s.etag = "\"zip-2\""
	f.attempts = 3
	zp, fl2 := download(&f, z)
	testing.expect_value(t, fl2.kind, Fail_Kind.None)
	testing.expect_value(t, file_size(zp), i64(len(MINI_ZIP)))
	zz, e := zip_open(zp)
	testing.expect_value(t, e, "")
	zip_close(&zz)
}

@(test)
test_offline_first_start_says_so :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	s.offline = true
	f := make_fetcher("offline", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	bin, v, fail := ensure(&f)
	testing.expect_value(t, bin, "")
	testing.expect_value(t, v, "")
	testing.expect_value(t, fail.kind, Fail_Kind.Offline)
	testing.expect_value(t, fail.msg, "Iris needs network once to fetch its engine.")
	testing.expect_value(t, link_version(&f, "current"), "")
	st := fetcher_status(&f)
	testing.expect_value(t, st.phase, Phase.Failed)
	testing.expect(t, st.first_run)
}

@(test)
test_not_enough_disk_is_said_before_downloading :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("disk", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	f.free = proc(p: string) -> i64 { return 100 << 10 }
	_, _, fail := ensure(&f)
	testing.expect_value(t, fail.kind, Fail_Kind.Disk)
	testing.expect(t, strings.contains(fail.msg, "disk space"), fail.msg)
	testing.expect_value(t, s.zip_bytes, 0) // not a byte of the zip
}

@(test)
test_a_damaged_download_is_refused :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	bad := make([]u8, len(MINI_ZIP))
	defer delete(bad)
	copy(bad, MINI_ZIP)
	bad[3000] ~= 0xFF
	s.zip = bad
	f := make_fetcher("damaged", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	_, _, fail := ensure(&f)
	testing.expect_value(t, fail.kind, Fail_Kind.Damaged)
	testing.expect_value(t, link_version(&f, "current"), "")
	testing.expect_value(t, len(list_dir(path(f.root, "downloads"))), 0)
	testing.expect(t, !exists(path(f.root, "1.2.3.4")))
}

@(test)
test_a_build_that_does_not_run_is_never_switched_to :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("smoke", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	bin, v, fail := ensure(&f)
	delete(bin); delete(v)
	testing.expect_value(t, fail.kind, Fail_Kind.None)
	s.version = "1.2.3.5"
	f.smoke = proc(bin, version: string) -> (string, bool) { return "error while loading shared libraries: libnss3.so", false }
	res, ver, fail2 := update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Failed)
	testing.expect_value(t, ver, "1.2.3.5")
	testing.expect_value(t, fail2.kind, Fail_Kind.Cannot_Start)
	testing.expect(t, strings.contains(fail2.msg, "library"), fail2.msg)
	testing.expect_value(t, link_version(&f, "current"), "1.2.3.4")
	testing.expect_value(t, link_version(&f, "next"), "")
	testing.expect(t, !exists(path(f.root, "1.2.3.5")))
	testing.expect_value(t, state_load(&f).bad, "1.2.3.5")
	// and it is not tried again
	f.smoke = fake_smoke
	res, _, _ = update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Skipped_Bad)
}

@(test)
test_update_is_staged_and_takes_over_at_next_start :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("update", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	f.now = proc() -> i64 { return 1_000_000 }
	b1, v1, fl := ensure(&f)
	delete(b1); delete(v1)
	testing.expect_value(t, fl.kind, Fail_Kind.None)
	// the same day: not asked
	res, _, _ := update_check(&f)
	testing.expect_value(t, res, Update_Result.Skipped_Recent)
	// a day later, the same Stable: the list's ETag is sent, 304, nothing downloaded
	f.now = proc() -> i64 { return 1_000_000 + 86_401 }
	zip_before := s.zip_bytes
	res, _, _ = update_check(&f)
	testing.expect_value(t, res, Update_Result.Up_To_Date)
	testing.expect_value(t, s.not_modified, 1)
	testing.expect_value(t, s.zip_bytes, zip_before)
	// a new Stable
	s.version = "1.2.4.0"
	ver: string
	fail: Fail
	res, ver, fail = update_check(&f, true)
	testing.expect_value(t, fail.kind, Fail_Kind.None)
	testing.expect_value(t, res, Update_Result.Staged)
	testing.expect_value(t, ver, "1.2.4.0")
	// the running one is untouched: current is still the old one, and its folder is there
	testing.expect_value(t, link_version(&f, "current"), "1.2.3.4")
	testing.expect_value(t, link_version(&f, "next"), "1.2.4.0")
	testing.expect(t, installed(&f, "1.2.3.4") && installed(&f, "1.2.4.0"))
	res, _, _ = update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Already_Staged)
	// the next start: the new one is current, the old one is the way back
	b2, v2, fl2 := ensure(&f)
	defer { delete(b2); delete(v2) }
	testing.expect_value(t, fl2.kind, Fail_Kind.None)
	testing.expect_value(t, v2, "1.2.4.0")
	testing.expect_value(t, link_version(&f, "current"), "1.2.4.0")
	testing.expect_value(t, link_version(&f, "previous"), "1.2.3.4")
	testing.expect_value(t, link_version(&f, "next"), "")
	// one more: the one before the previous is deleted
	s.version = "1.2.5.0"
	res, _, _ = update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Staged)
	testing.expect(t, !exists(path(f.root, "1.2.3.4")), "room made before the download")
	b3, v3, _ := ensure(&f)
	defer { delete(b3); delete(v3) }
	testing.expect_value(t, v3, "1.2.5.0")
	testing.expect_value(t, link_version(&f, "previous"), "1.2.4.0")
	testing.expect_value(t, len(list_dir(path(f.root, "downloads"))), 0)
	// the new one does not run: back to the one before, and it is not fetched again
	rb, ok := rollback(&f)
	defer delete(rb)
	testing.expect(t, ok)
	testing.expect_value(t, rb, "1.2.4.0")
	testing.expect_value(t, link_version(&f, "current"), "1.2.4.0")
	testing.expect_value(t, link_version(&f, "previous"), "")
	testing.expect(t, !exists(path(f.root, "1.2.5.0")))
	res, _, _ = update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Skipped_Bad)
}

@(test)
test_a_broken_current_falls_back_to_the_previous :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("fallback", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	b1, v1, _ := ensure(&f)
	delete(b1); delete(v1)
	s.version = "1.2.4.0"
	update_check(&f, true)
	b2, v2, _ := ensure(&f)
	delete(b2); delete(v2)
	testing.expect_value(t, link_version(&f, "current"), "1.2.4.0")
	// the program of the current build is cut short (a power cut, a full disk)
	fd, _ := create_file(path(f.root, "1.2.4.0", "chrome-linux64", "chrome"))
	write_all(fd, transmute([]u8)string("short"))
	linux.close(fd)
	b3, v3, fail := ensure(&f)
	defer { delete(b3); delete(v3) }
	testing.expect_value(t, fail.kind, Fail_Kind.None)
	testing.expect_value(t, v3, "1.2.3.4")
	testing.expect_value(t, link_version(&f, "current"), "1.2.3.4")
}

@(test)
test_a_server_error_is_not_retried_for_a_4xx :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	s.cut_status = 404
	f := make_fetcher("e404", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	_, _, fail := ensure(&f)
	testing.expect_value(t, fail.kind, Fail_Kind.Server)
	testing.expect(t, strings.contains(fail.msg, "404"), fail.msg)
	zips := 0
	for r in s.requests do if strings.has_suffix(r.url, ".zip") do zips += 1
	testing.expect_value(t, zips, 1)
}

@(test)
test_status_text_is_ascii :: proc(t: ^testing.T) {
	for s in ([]Status{
		{phase = .Resolving},
		{phase = .Downloading, version = "158.0.8127.107", got = 78 << 20, total = 150 << 20},
		{phase = .Downloading, version = "158.0.8127.107", got = 1 << 20, total = 150 << 20, retry_in = 5, msg = "The download broke off; trying again."},
		{phase = .Unpacking, version = "158.0.8127.107", got = 200 << 20, total = 450 << 20},
		{phase = .Testing, version = "158.0.8127.107"},
		{phase = .Done, version = "158.0.8127.107"},
		{phase = .Failed, msg = OFFLINE_MSG},
	}) {
		text := status_text(s)
		for c in transmute([]u8)text do testing.expect(t, c < 0x80, text)
	}
	testing.expect_value(t, progress_bar(50, 100, 10), "[#####-----]")
	testing.expect_value(t, progress_bar(0, 0, 4), "[----]")
	testing.expect_value(t, status_text({phase = .Downloading, version = "1.2.3.4", got = 50, total = 100}),
		fmt.tprintf("Downloading Chromium 1.2.3.4 %s  50%%  %s of %s", progress_bar(50, 100), size_text(50), size_text(100)))
}

_ :: sync

@(test)
test_another_iris_holding_the_lock_is_told_so :: proc(t: ^testing.T) {
	s := new_server("1.2.3.4")
	defer delete(s.requests)
	f := make_fetcher("busy", &s)
	defer { remove_all(f.root); fetcher_destroy(&f) }
	mkdir_all(f.root)
	// a second descriptor of the same file, as a second process has
	held, ok := lock_dir(path(f.root, ".lock"))
	testing.expect(t, ok)
	res, _, fail := update_check(&f, true)
	testing.expect_value(t, res, Update_Result.Busy)
	testing.expect_value(t, fail.kind, Fail_Kind.Busy)
	unlock(held)
	res2, _, _ := update_check(&f, true)
	testing.expect(t, res2 != Update_Result.Busy)
}
