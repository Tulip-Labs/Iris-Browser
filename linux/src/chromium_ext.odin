// Extensions in the Chromium engine.
//
// The way an extension gets into this browser is Extensions.loadUnpacked over the DevTools pipe
// (the Extensions domain wants --enable-unsafe-extension-debugging and a pipe, which Iris has: the
// pipe is Iris's alone). What each other way does on the downloaded Chrome for Testing is said by
// the probe below (ext_probe, a test run: IRIS_ENGINE_TEST=1 and IRIS_EXT_PROBE=<folder>), whose
// answers are in the CI log: measured there, not assumed here.
package iris

import "core:encoding/json"
import "core:fmt"
import "core:strings"

/// a test run: tries what a person's extension would need and says what Chromium answered
ext_probe :: proc() {
	dir := env("IRIS_EXT_PROBE")
	if len(dir) == 0 do return
	engine_log("ext probe: browser %s", ce.version)
	// every way to ask what is installed, said as it answers (an unknown method is an answer too)
	cdp_send("", "Extensions.getExtensions", "", proc(r: ^Cdp_Reply, _: rawptr) {
		engine_log("ext probe: Extensions.getExtensions: ok=%v %s", r.ok, r.ok ? r.result : r.message)
	})
	params := fmt.tprintf(`{{"path":%s}}`, json_str(dir, context.temp_allocator))
	cdp_send("", "Extensions.loadUnpacked", params, proc(r: ^Cdp_Reply, _: rawptr) {
		engine_log("ext probe: Extensions.loadUnpacked: ok=%v id=%s %s", r.ok, cdp_r_str(r, "id"), r.ok ? "" : r.message)
		if !r.ok do return
		// the extension's popup, in a window of its own (what a toolbar button would open): is it a
		// window of the private compositor that Iris can place and capture, and does Chromium let it
		// be small while the browser runs as a kiosk?
		popup := fmt.tprintf("chrome-extension://%s/popup.html", cdp_r_str(r, "id"))
		cdp_send("", "Target.createTarget", fmt.tprintf(`{{"url":%s,"newWindow":true,"width":320,"height":240}}`, json_str(popup, context.temp_allocator)), proc(r: ^Cdp_Reply, _: rawptr) {
			engine_log("ext probe: popup target: ok=%v id=%s %s", r.ok, cdp_r_str(r, "targetId"), r.ok ? "" : r.message)
			tid := strings.clone(cdp_r_str(r, "targetId"))
			cdp_send("", "Browser.getWindowForTarget", fmt.tprintf(`{{"targetId":"%s"}}`, tid), proc(r: ^Cdp_Reply, _: rawptr) {
				engine_log("ext probe: popup window before: ok=%v %s", r.ok, r.ok ? r.result : r.message)
				wid := cdp_r_int(r, "windowId")
				if wid != 0 do cdp_send("", "Browser.setWindowBounds", fmt.tprintf(`{{"windowId":%d,"bounds":{{"windowState":"normal","left":120,"top":80,"width":320,"height":240}}}}`, wid), proc(r: ^Cdp_Reply, _: rawptr) {
					engine_log("ext probe: setWindowBounds normal 320x240: ok=%v %s", r.ok, r.ok ? "" : r.message)
				})
			})
			delete(tid)
		})
		// then, a few seconds later, what the compositor and Chromium have made of it
		after(2500, proc(_: rawptr) {
			rv_sway_command(ce.ipc, "fullscreen disable; floating enable; resize set 320 240; move position 120 80", proc(ok: bool) {
				engine_log("ext probe: sway placed the newest window: %v", ok)
			})
		}, nil)
		after(5000, proc(_: rawptr) {
			ext_probe_targets()
			cdp_send("", "Extensions.getExtensions", "", proc(r: ^Cdp_Reply, _: rawptr) {
				engine_log("ext probe: Extensions.getExtensions after the load: ok=%v %s", r.ok, r.ok ? r.result : r.message)
			})
		}, nil)
	})
	// the same folder as a MV2-or-MV3 question: the manifest's own version is in the folder
	if mv2 := env("IRIS_EXT_PROBE_MV2"); len(mv2) > 0 {
		cdp_send("", "Extensions.loadUnpacked", fmt.tprintf(`{{"path":%s}}`, json_str(mv2, context.temp_allocator)), proc(r: ^Cdp_Reply, _: rawptr) {
			engine_log("ext probe: Extensions.loadUnpacked (a manifest version 2 extension): ok=%v id=%s %s", r.ok, cdp_r_str(r, "id"), r.ok ? "" : r.message)
		})
	}
}

@(private="file") ext_probe_targets :: proc() {
	cdp_send("", "Target.getTargets", "", proc(r: ^Cdp_Reply, _: rawptr) {
		v := cdp_r_tree(r)
		o, _ := v.(json.Object)
		arr, _ := o["targetInfos"].(json.Array)
		for e in arr {
			t, _ := e.(json.Object)
			url, _ := t["url"].(json.String)
			kind, _ := t["type"].(json.String)
			id, _ := t["targetId"].(json.String)
			engine_log("ext probe: target %s %s %s", kind, id, url)
		}
		engine_log("ext probe: %d targets in all", len(arr))
	})
}
