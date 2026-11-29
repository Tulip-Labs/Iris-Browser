// Iris Lab: /lab opens a page in a tab where the portrait moves (p5.js: the
// rainbow, the pointer, a click, the stars). It is the one place Iris uses
// JavaScript for show; the window itself is Odin. The page is one file built
// by lab/build.py (p5.js 1.11.2, LGPL-2.1, unmodified, inlined) and built into
// the program, written to the data folder when missing or changed, and opened
// from there with the theme in its address.
package iris

import "core:fmt"
import "core:os"
import "core:strings"

@(private="file") LAB_HTML := #load("../resources/lab.html")

/// the lab's address (the file is written first)
lab_url :: proc() -> string {
	dir := data_path("lab", context.temp_allocator)
	make_dirs(dir)
	path := strings.concatenate({dir, "/iris-lab.html"}, context.temp_allocator)
	if fi, err := os.stat(path, context.temp_allocator); err != nil || fi.size != i64(len(LAB_HTML)) do write_file(path, LAB_HTML)
	return fmt.tprintf("file://%s?theme=%s", path, theme.dark ? "dark" : "light")
}
