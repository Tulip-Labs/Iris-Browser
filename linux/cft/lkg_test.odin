package cft

import "core:os"
import "core:testing"

SAMPLE :: #load("testdata/lkg-sample.json")

@(test)
test_version_compare :: proc(t: ^testing.T) {
	testing.expect(t, version_newer("158.0.8127.107", "158.0.8127.99"))
	testing.expect(t, version_newer("159.0.1.0", "158.9.9999.999"))
	testing.expect(t, !version_newer("158.0.8127.107", "158.0.8127.107"))
	testing.expect(t, version_newer("158.0.8127.107", "garbage"))
	testing.expect(t, !version_newer("garbage", "1.0.0.0"))
	testing.expect(t, !version_valid("158.0.8127"))
	testing.expect(t, !version_valid("158.0.8127.1.2"))
	testing.expect(t, !version_valid("../../etc"))
	testing.expect(t, !version_valid("1.2.3.-4"))
	testing.expect(t, version_valid("0.0.0.0"))
}

@(test)
test_lkg_parse :: proc(t: ^testing.T) {
	s, err := lkg_parse(SAMPLE, "linux64")
	defer { delete(s.version); delete(s.url); delete(s.platform) }
	testing.expect_value(t, err, "")
	testing.expect_value(t, s.version, "158.0.8127.107")
	testing.expect_value(t, s.url, "https://storage.googleapis.com/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip")
	s2, err2 := lkg_parse(SAMPLE, "linux-arm64")
	defer { delete(s2.version); delete(s2.url); delete(s2.platform) }
	testing.expect_value(t, err2, "")
	testing.expect_value(t, s2.url, "https://storage.googleapis.com/chrome-for-testing-public/158.0.8127.107/linux-arm64/chrome-linux-arm64.zip")
	_, err3 := lkg_parse(SAMPLE, "linux-riscv")
	testing.expect(t, err3 != "")
	_, err4 := lkg_parse(transmute([]u8)string("{not json"), "linux64")
	testing.expect(t, err4 != "")
}

@(test)
test_lkg_urls_are_google_only :: proc(t: ^testing.T) {
	v := "158.0.8127.107"
	good := "https://storage.googleapis.com/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip"
	testing.expect(t, url_allowed(good, v, "linux64"))
	testing.expect(t, !url_allowed("http://storage.googleapis.com/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, !url_allowed("https://evil.example/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, !url_allowed("https://storage.googleapis.com.evil.example/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, !url_allowed("https://storage.googleapis.com/other-bucket/158.0.8127.107/linux64/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, !url_allowed("https://storage.googleapis.com/chrome-for-testing-public/157.0.1.1/linux64/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, !url_allowed("https://storage.googleapis.com/chrome-for-testing-public/158.0.8127.107/linux64/chrome-linux64.zip?x=1", v, "linux64"))
	testing.expect(t, !url_allowed("http://127.0.0.1:8000/x/chrome-linux64.zip", v, "linux64"))
	testing.expect(t, url_allowed("http://127.0.0.1:8000/x/chrome-linux64.zip", v, "linux64", loopback = true))
	testing.expect(t, !url_allowed("http://127.0.0.1.evil.example/x/chrome-linux64.zip", v, "linux64", loopback = true))
	// a list that names another host is refused as a whole
	evil := `{"channels":{"Stable":{"version":"158.0.8127.107","downloads":{"chrome":[{"platform":"linux64","url":"https://evil.example/chrome-linux64.zip"}]}}}}`
	_, err := lkg_parse(transmute([]u8)string(evil), "linux64")
	testing.expect(t, err != "")
}

_ :: os
