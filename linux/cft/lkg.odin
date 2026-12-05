package cft

import "core:encoding/json"
import "core:strings"

// Chrome for Testing's "last known good" list. Iris reads the Stable entry
// and the zip of this machine's platform, and nothing else from it.

LKG_URL :: "https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json"
DOWNLOAD_HOST :: "storage.googleapis.com"
DOWNLOAD_PREFIX :: "https://" + DOWNLOAD_HOST + "/chrome-for-testing-public/"

@(private) Lkg_Download :: struct {
	platform: string,
	url:      string,
}

@(private) Lkg_Channel :: struct {
	channel:   string,
	version:   string,
	revision:  string,
	downloads: struct {
		chrome: []Lkg_Download,
	},
}

@(private) Lkg_Doc :: struct {
	timestamp: string,
	channels:  struct {
		Stable: Lkg_Channel `json:"Stable"`,
	},
}

Stable :: struct {
	version:  string,
	url:      string,
	platform: string,
}

/// the platform name Chrome for Testing uses for this machine
platform_name :: proc() -> string {
	when ODIN_ARCH == .arm64 {
		return "linux-arm64"
	} else {
		return "linux64"
	}
}

/// the zip's name inside its folder: chrome-linux64.zip, chrome-linux-arm64.zip
zip_name :: proc(platform: string) -> string {
	return strings.concatenate({"chrome-", platform, ".zip"}, context.temp_allocator)
}

/// An address Iris may download the engine from: the one Chrome for Testing's
/// own host serves for this version and platform, nothing else. (With loopback,
/// an address on this machine too: for the tests, never reachable from a list.)
url_allowed :: proc(url, version, platform: string, loopback := false) -> bool {
	if strings.contains_any(url, " \r\n\t\\?#\"'<>") || strings.contains(url, "..") do return false
	if loopback && (strings.has_prefix(url, "http://127.0.0.1:") || strings.has_prefix(url, "http://localhost:")) {
		return strings.has_suffix(url, zip_name(platform))
	}
	want := strings.concatenate({DOWNLOAD_PREFIX, version, "/", platform, "/", zip_name(platform)}, context.temp_allocator)
	return url == want
}

/// the Stable version and the zip for platform, from the list's text (strings are copied)
lkg_parse :: proc(data: []u8, platform: string, loopback := false, allocator := context.allocator) -> (s: Stable, err: string) {
	doc: Lkg_Doc
	if json.unmarshal(data, &doc, allocator = context.temp_allocator) != nil do return {}, "the list of Chrome versions could not be read"
	ch := doc.channels.Stable
	if !version_valid(ch.version) do return {}, "the list has no Stable version"
	for d in ch.downloads.chrome {
		if d.platform != platform do continue
		if !url_allowed(d.url, ch.version, platform, loopback) do return {}, "the list names a download address Iris does not accept"
		return {version = strings.clone(ch.version, allocator), url = strings.clone(d.url, allocator), platform = strings.clone(platform, allocator)}, ""
	}
	return {}, strings.concatenate({"Chrome for Testing has no Stable build for ", platform}, context.temp_allocator)
}
