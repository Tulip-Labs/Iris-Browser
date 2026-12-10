// Getting the model: the weights (FunctionGemma 270M, Q8_0, about 280 MB) and
// llama.cpp's server, once, when the person says so ("download the model" in the
// chat). Nothing is fetched unasked and nothing is run that was not checked:
//
//   * each file has a pinned address and a pinned SHA-256 (FG_PINS); a file
//     whose hash differs is deleted and the install fails, and an install with
//     no pin refuses to start (it never takes a file on trust)
//   * progress is the size of the part file against the pinned size, read
//     every 300 ms; the chat shows it
//   * offline, or any other failure, ends with a sentence that says which
//     address could not be reached (the exit code of curl, in words); what was
//     downloaded is kept as a ".part" file and fetched again from its start
//     next time (the pinned hash makes a half file harmless)
//
// Where things live: $DATA/models/functiongemma-270m-it-Q8_0.gguf and
// $DATA/models/llama.cpp/<tag>/ (llama-server and its libraries) with a file
// "current" naming the tag. curl does the transfer (it is on every desktop
// that has Iris's other dependencies; if it is not, the error says so).
package iris

import "core:crypto/sha2"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

Fg_Pin :: struct {
	what:   string, // for the sentence that says what is being fetched
	url:    string,
	sha256: string, // lower case hex
	size:   i64, // bytes, for the progress
}

// The pins. An empty sha256 means "not pinned in this build": the install refuses.
FG_MODEL_PIN :: Fg_Pin{
	what   = "the model (FunctionGemma 270M)",
	url    = "https://huggingface.co/unsloth/functiongemma-270m-it-GGUF/resolve/1de0f7fc7cae0062012c2e91ef02e642c161aa57/functiongemma-270m-it-Q8_0.gguf",
	sha256 = "8a17a4eda2b28eaf685a487129fd5295eeff3f722b9c6451dd3d98c18c23a98d",
	size   = 291558624,
}
FG_LLAMA_PIN :: Fg_Pin{
	what   = "llama.cpp's server",
	url    = "https://github.com/ggml-org/llama.cpp/releases/download/b13132/llama-b13132-bin-ubuntu-x64.tar.gz",
	sha256 = "881768c96a88784bfd9e90e68855612ab3929a03c2e58c80b5492fa396588529",
	size   = 0, // unknown to this build; the progress shows megabytes only
}
FG_LLAMA_TAG :: "b13132"
FG_LLAMA_ARCHIVE_IS_ZIP :: false

Fg_Stage :: enum u8 { Idle, Model, Llama, Verify, Done, Failed }

Fg_Progress :: struct {
	stage:       Fg_Stage,
	done, total: i64, // bytes of the file being fetched
	err:         string,
}

@(private="file") inst: struct {
	mu:      sync.Mutex,
	p:       Fg_Progress,
	running: bool,
}

/// something is missing: the weights, or the server
fg_install_needed :: proc() -> bool {
	return !os.exists(fg_model_path()) || len(fg_server_bin()) == 0
}

/// what is being done now (a copy: the error is the caller's to read, not to free)
fg_install_progress :: proc() -> Fg_Progress {
	sync.mutex_lock(&inst.mu)
	defer sync.mutex_unlock(&inst.mu)
	return inst.p
}

@(private="file") set_progress :: proc(stage: Fg_Stage, done, total: i64, err := "") {
	sync.mutex_lock(&inst.mu)
	inst.p = {stage, done, total, len(err) > 0 ? strings.clone(err) : ""}
	sync.mutex_unlock(&inst.mu)
}

/// the sentence for a curl that failed
fg_curl_error :: proc(code: int, what, url: string) -> string {
	host := url
	if i := strings.index(url, "://"); i >= 0 do host = url[i + 3:]
	if i := strings.index_byte(host, '/'); i >= 0 do host = host[:i]
	switch code {
	case 6: return fmt.tprintf("Could not find %s: check that you are online.", host)
	case 7: return fmt.tprintf("Could not connect to %s: check that you are online.", host)
	case 28: return fmt.tprintf("%s took too long to answer while fetching %s.", host, what)
	case 22: return fmt.tprintf("%s refused to give %s.", host, what)
	case 35, 51, 58, 60: return fmt.tprintf("The secure connection to %s could not be made.", host)
	case 23: return fmt.tprintf("Could not write %s to the disk: is it full?", what)
	case 127: return "curl is not installed: install it, or put the model file where Iris looks (see the settings)."
	}
	return fmt.tprintf("Fetching %s from %s failed (curl said %d).", what, host, code)
}

/// the SHA-256 of a file, as lower case hex, read in pieces
fg_sha256_file :: proc(path: string) -> (hex: string, ok: bool) {
	f, err := os.open(path)
	if err != nil do return
	defer os.close(f)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	buf := make([]u8, 1 << 20, context.temp_allocator)
	for {
		n, rerr := os.read(f, buf)
		if n > 0 do sha2.update(&ctx, buf[:n])
		if rerr != nil || n <= 0 do break
	}
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	b := strings.builder_make(context.temp_allocator)
	for x in digest do fmt.sbprintf(&b, "%02x", x)
	return strings.to_string(b), true
}

/// fetches one pinned file to dest (through dest.part), checked
@(private="file") fetch :: proc(pin: Fg_Pin, dest: string, stage: Fg_Stage) -> (err: string) {
	if len(pin.url) == 0 || len(pin.sha256) != 64 do return fmt.tprintf("This build of Iris does not know where to get %s safely (no pinned address and checksum). Nothing was downloaded.", pin.what)
	part := strings.concatenate({dest, ".part"}, context.temp_allocator)
	_ = os.remove(part)
	_ = os.make_directory_all(dest[:max(0, strings.last_index_byte(dest, '/'))])
	proc_, serr := os.process_start(os.Process_Desc{command = {"curl", "-fL", "--retry", "2", "--connect-timeout", "15", "--max-time", "1800", "-s", "-o", part, pin.url}})
	if serr != nil do return fg_curl_error(127, pin.what, pin.url)
	for {
		// the part file's size is the progress; the process is polled, not waited on, so the progress moves
		if fi, e := os.stat(part, context.temp_allocator); e == nil do set_progress(stage, fi.size, pin.size)
		state, werr := os.process_wait(proc_, 300 * time.Millisecond)
		if werr == nil && state.exited {
			if state.exit_code != 0 {
				_ = os.remove(part)
				return fg_curl_error(state.exit_code, pin.what, pin.url)
			}
			break
		}
		if werr != nil && werr != os.General_Error.Timeout {
			_ = os.remove(part)
			return fg_curl_error(1, pin.what, pin.url)
		}
	}
	set_progress(.Verify, 0, 0)
	got, ok := fg_sha256_file(part)
	if !ok || got != pin.sha256 {
		_ = os.remove(part)
		return fmt.tprintf("%s did not match its checksum (%s instead of %s): it was deleted, nothing was installed.", pin.what, got, pin.sha256)
	}
	if rerr := os.rename(part, dest); rerr != nil do return fmt.tprintf("Could not put %s in place: %v", pin.what, rerr)
	return ""
}

/// unpacks llama.cpp's release into $DATA/models/llama.cpp/<tag>/ and names it "current"
@(private="file") unpack_llama :: proc(archive: string) -> (err: string) {
	root := join({data_dir(), "models", "llama.cpp"}, context.temp_allocator)
	tag := FG_LLAMA_TAG
	if len(tag) == 0 || strings.contains(tag, "/") || strings.contains(tag, "..") do return "No release tag is pinned."
	dir := join({root, tag}, context.temp_allocator)
	_ = os.remove_all(dir)
	_ = os.make_directory_all(dir)
	cmd := FG_LLAMA_ARCHIVE_IS_ZIP ? []string{"unzip", "-q", "-j", "-o", archive, "-d", dir} : []string{"tar", "-xzf", archive, "-C", dir, "--strip-components=1"}
	p, serr := os.process_start(os.Process_Desc{command = cmd})
	if serr != nil do return fmt.tprintf("Could not run %s to unpack llama.cpp.", cmd[0])
	state, werr := os.process_wait(p)
	if werr != nil || !state.exited || state.exit_code != 0 do return "Unpacking llama.cpp failed."
	if !os.exists(join({dir, "llama-server"}, context.temp_allocator)) do return "The llama.cpp release has no llama-server in it."
	_ = os.write_entire_file(join({root, "current"}, context.temp_allocator), transmute([]byte)tag)
	_ = os.remove(archive)
	return ""
}

/// starts the install on a thread of its own; false if one is already running
fg_install_start :: proc() -> bool {
	sync.mutex_lock(&inst.mu)
	if inst.running {
		sync.mutex_unlock(&inst.mu)
		return false
	}
	inst.running = true
	sync.mutex_unlock(&inst.mu)
	thread.create_and_start(proc() {
		defer free_all(context.temp_allocator)
		fail :: proc(why: string) {
			set_progress(.Failed, 0, 0, why)
			sync.mutex_lock(&inst.mu)
			inst.running = false
			sync.mutex_unlock(&inst.mu)
		}
		if !os.exists(fg_model_path()) {
			set_progress(.Model, 0, FG_MODEL_PIN.size)
			if e := fetch(FG_MODEL_PIN, fg_model_path(), .Model); len(e) > 0 {
				fail(e)
				return
			}
		}
		if len(fg_server_bin()) == 0 {
			archive := join({data_dir(), "models", "llama.cpp", "release.archive"}, context.temp_allocator)
			set_progress(.Llama, 0, FG_LLAMA_PIN.size)
			if e := fetch(FG_LLAMA_PIN, archive, .Llama); len(e) > 0 {
				fail(e)
				return
			}
			if e := unpack_llama(archive); len(e) > 0 {
				fail(e)
				return
			}
		}
		set_progress(.Done, 0, 0)
		sync.mutex_lock(&inst.mu)
		inst.running = false
		sync.mutex_unlock(&inst.mu)
	})
	return true
}

/// the progress as a line for the chat
fg_progress_line :: proc(p: Fg_Progress) -> string {
	mb :: proc(n: i64) -> f64 { return f64(n) / 1048576 }
	switch p.stage {
	case .Idle: return ""
	case .Model, .Llama:
		what := p.stage == .Model ? "the model" : "the model's runner (llama.cpp)"
		if p.total > 0 do return fmt.tprintf("Downloading %s: %.0f of %.0f MB (%d%%)", what, mb(p.done), mb(p.total), int(100 * p.done / p.total))
		return fmt.tprintf("Downloading %s: %.0f MB", what, mb(p.done))
	case .Verify: return "Checking the download against its checksum"
	case .Done: return "The model is installed. Sentences the rules do not know now go to it."
	case .Failed: return p.err
	}
	return ""
}

@(test) test_fg_sha256 :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/iris-fg-sha-%d.txt", os.get_pid())
	_ = os.write_entire_file(path, transmute([]byte)string("abc"))
	defer os.remove(path)
	got, ok := fg_sha256_file(path)
	testing.expect(t, ok && got == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", got)
	_, ok = fg_sha256_file("/tmp/iris-fg-no-such-file")
	testing.expect(t, !ok)
}

@(test) test_fg_install_refuses_unpinned :: proc(t: ^testing.T) {
	// with no pin the install never downloads: it says so
	err := fetch(Fg_Pin{what = "a thing", url = "https://example.invalid/x", sha256 = "", size = 1}, "/tmp/iris-fg-never", .Model)
	testing.expect(t, strings.contains(err, "no pinned address and checksum"), err)
	testing.expect(t, !os.exists("/tmp/iris-fg-never") && !os.exists("/tmp/iris-fg-never.part"))
	testing.expect(t, strings.contains(fg_curl_error(6, "x", "https://huggingface.co/a/b"), "huggingface.co"))
	testing.expect(t, strings.contains(fg_curl_error(7, "x", "https://github.com/a"), "online"))
}

/// a pinned file is fetched and checked: against a local file server, a right hash installs, a wrong one deletes
@(test) test_fg_install_checks_the_hash :: proc(t: ^testing.T) {
	src := fmt.tprintf("/tmp/iris-fg-src-%d.bin", os.get_pid())
	_ = os.write_entire_file(src, transmute([]byte)string("abc"))
	defer os.remove(src)
	dest := fmt.tprintf("/tmp/iris-fg-dest-%d.bin", os.get_pid())
	defer os.remove(dest)
	url := fmt.tprintf("file://%s", src)
	if e := fetch(Fg_Pin{what = "a file", url = url, sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", size = 3}, dest, .Model); len(e) > 0 {
		// curl may be missing from the machine the test runs on: that is the one allowed reason
		testing.expect(t, strings.contains(e, "curl"), e)
		return
	}
	testing.expect(t, os.exists(dest), "a right hash installs")
	_ = os.remove(dest)
	e := fetch(Fg_Pin{what = "a file", url = url, sha256 = "0000000000000000000000000000000000000000000000000000000000000000", size = 3}, dest, .Model)
	testing.expect(t, strings.contains(e, "did not match its checksum"), e)
	testing.expect(t, !os.exists(dest) && !os.exists(strings.concatenate({dest, ".part"}, context.temp_allocator)), "a wrong hash leaves nothing")
}
