// A stand-in for the fetch agent's part (chromium_fetch.odin): where Chromium is, and whether
// a newer one is there to fetch. The real one downloads Chrome for Testing on first run; this
// reads IRIS_CHROMIUM_BIN, which names a binary already on disk. Whoever merges the fetch
// agent's file deletes this one: the two procedures below are its contract.
package iris

import "core:os"
import "core:strings"

/// the Chromium binary to run: its path and version, and whether there is one
chromium_ensure :: proc() -> (binary_path: string, version: string, ok: bool) {
	p := env("IRIS_CHROMIUM_BIN")
	if len(p) == 0 || !os.exists(p) do return "", "", false
	v := env("IRIS_CHROMIUM_VERSION")
	if len(v) == 0 do v = "unknown"
	return strings.clone(p), v, true
}

/// looks for a newer Chromium in the background (nothing to look for here)
chromium_update_check_async :: proc() {}
