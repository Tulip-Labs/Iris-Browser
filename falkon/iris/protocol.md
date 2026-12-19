# iris-engine: the socket between Iris and its Falkon engine

Iris (Odin, `linux/src`) starts `iris-engine` as a client of its private
compositor (a headless sway) with one end of a Unix socket pair in
`IRIS_ENGINE_FD`. Every message is one line of JSON. Iris draws the whole
interface; the engine draws only pages, in one full-screen window (the
*stage*) that Iris captures and shows in its own window.

Tab ids that Iris makes are below 2^20; tabs the engine opens itself (pop-ups,
`target=_blank`) get ids from 2^20 up and are reported with `tab_opened`.

## Iris to engine (`op`)

| op | fields | |
|---|---|---|
| `hello` | `dark`, `bg` (#rrggbb), `data` (Iris's data folder) | first message |
| `containers` | `list`: `[{id, name, color, kind}]` | named containers (kind `named`); `private` and `tmp-*` need none |
| `tab_new` | `id`, `container`, `url`, `select` | container `""` is the default one, `private` the private container, `tmp-N` a temporary one |
| `tab_close` | `id` | a temporary or the private container goes with its last tab |
| `load` | `id`, `url` | |
| `nav` | `id`, `do`: `back` `forward` `reload` `reload_bypass` `stop` | |
| `zoom` | `id`, `step`: -1, 0 (reset), 1 | |
| `mute` | `id`, `on` | |
| `find` | `id`, `text`, `back` | `find_stop` `id` |
| `edit` | `id`, `do`: `cut` `copy` `paste` `select_all` `undo` `redo` | |
| `context_do` | `id`, `do`: `copy_link` `copy_image` `save_image` `save_link` `save_page` `view_source` `copy_media` | after a `context` event |
| `layout` | `panes`: `[{id, x, y, w, h}]`, `focus`, `gap_color` | which tabs show where on the stage (logical pixels); one pane, or two for split view |
| `answer` | `req`, `ok`, `text`, `user`, `pass`, `always` | to a `dialog` |
| `shields` | `level`: `off` `standard` `aggressive`; `off_sites`: `[host]` | both engines: Falkon's AdBlock and Brave's adblock-rust |
| `download_cancel` | `id` | |
| `forget_container` | `id` | its cookies, storage and cache |
| `clear` | `what`: `[cookies, cache, storage]` | the default container |
| `clipboard` | `text` | the desktop copied this: the pages paste it |
| `check_update` | `repo` | the newest release on GitHub |
| `quit` | | |

## Engine to Iris (`ev`)

| ev | fields |
|---|---|
| `ready` | `falkon` (version), `qt` |
| `tab` | `id`, `url`, `title`, `loading`, `progress`, `back`, `fwd`, `secure`, `audio`, `muted`, `zoom` |
| `tab_opened` | `id`, `from`, `container`, `url`, `background` |
| `icon` | `id`, `w`, `h`, `rgba` (base64, premultiplied RGBA) |
| `committed` | `id`, `url`, `title`, `private` (history; nothing is sent for private tabs' titles twice) |
| `hover` | `id`, `url` |
| `context` | `id`, `x`, `y`, `link`, `link_text`, `image`, `media`, `selection`, `editable`, `can_paste` |
| `dialog` | `req`, `id`, `kind`: `alert` `confirm` `prompt` `auth` `permission` `cert` `password`; `text`, `default`, `origin`, `feature`, `host` |
| `fullscreen` | `id`, `on` |
| `blocked` | `id`, `count`, `falkon`, `brave` |
| `find` | `id`, `matches`, `active` |
| `download` | `id`, `name`, `path`, `received`, `total`, `state`: `progress` `done` `failed` `cancelled` |
| `close` | `id` (the page asked to close) |
| `crashed` | `id` |
| `cursor` | `shape`: `default` `pointer` `text` `grab` `ew-resize` `ns-resize` |
| `clipboard` | `text` (a page copied it: Iris puts it on the desktop's clipboard) |
| `update` | `tag`, `url` |
