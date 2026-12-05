# engine

A scraping and automation engine that drives Zen Browser (or Firefox) over Marionette, with four
parts that know each other only through a small interface each:

| part | language | file | what it does |
|---|---|---|---|
| process manager | Odin | `process_manager.odin` | starts a browser in its own process group, keeps it from outliving the engine, reads its memory and CPU |
| network gateway | Rust | `network_gateway.rs`, `gateway/` | a tokio TCP client for Marionette behind a C ABI; also the frame ring (`ring.rs`) |
| frame parser | Mojo | `parser.mojo` | tokenizes Marionette frames in place (offsets into the buffer, no copies) |
| tab pool, supervisor, CLI, config | Nim | `tab_pool.nim`, `supervisor.nim`, `jobqueue.nim`, `jobfile.nim`, `main.nim`, `config.nim`, ... | reuses tabs per domain, scrubs them, runs N browsers, writes metrics |

## What this is, and what it is not

* Gecko has **no embedding API**. This engine does not embed Gecko. It starts a **separate browser
  process** (Zen, or Firefox) with its own profile and talks to it over Marionette, the remote
  control port that Firefox itself ships. Nothing here replaces Iris' own rendering, and none of it
  runs inside Iris (the Android and desktop apps do not use it).
* The profile it writes (`user.js`) suits a scraper and would break a normal browser: no images,
  no WebGL, no WebRTC, no service workers, no history, one content process, no JIT. It is written
  to the engine's own profile directories only.
* "Zero CPU cycles" is not claimed anywhere. CPU time per job is measured and reported.
* Nothing in this repository's workflows fetches or scrapes a third-party site. Every CI run talks
  to pages served on 127.0.0.1 by `tests/pagesrv.nim`. Real scraping belongs on your own machine
  or a self-hosted runner (see the end).
* Linux only (it reads `/proc`, uses `setsid`, `prctl`, shared memory).

## Which browser ran in CI

**Zen 1.25b** (`zen.linux-x86_64.tar.xz` from the release page, Gecko rv:161), on `ubuntu-24.04`
runners (4 vCPUs) inside an `archlinux` container. The CI action tries Zen first and falls back to
Firefox ESR; every job prints which one it got (`Browser that ran: ...`). Firefox did not have to
be used. Zen behaved like Firefox for everything the engine does.

## How it fits together

```
 engine (Nim)  ──────────────────────────────────────────────────────────────
  main / supervisor ── one thread per browser instance ── sharded work-stealing job queue
        │                       │                              (affinity per domain, politeness delay,
        │                       │                               backpressure, retries, dead letters)
        │                 tab pool (per instance)
        │                  domain -> warm tabs, reuse, steal, scrub before reuse
        │                       │
        │              marionette.nim ── frames out/in ──> libgateway.so (Rust, tokio)
        │                       │                                  │ TCP, <len>:<json>
        │                       └─ frames ─> engine-parser (Mojo)  │
        │                          (a worker over pipes; or std/json)
        └─ libprocman.so (Odin) ── setsid, PDEATHSIG, watchdog, group stats ──> zen / firefox
                                                                      └ content / utility processes
```

* **Odin** (`process_manager.odin`) is a shared library with a C ABI. Each slot is one browser:
  `pm_spawn` starts it with `setsid` (its own process group) from a long-lived thread (`PR_SET_PDEATHSIG`
  belongs to the thread that forked), plus a **watchdog** child that reads a pipe the engine holds
  open: when the pipe closes (the engine died by any means, `kill -9` included) the watchdog kills
  the whole group. Signal handlers, `atexit` and Odin's `assertion_failure_proc` kill the groups on
  a panic, and the first SIGTERM/SIGINT only sets a flag (a graceful drain), the second kills.
  `pm_group_stats` reads `/proc` for live and zombie members, RSS and CPU ticks of the group.
* **Rust** (`network_gateway.rs`) reads Marionette frames (`<len>:<json>`, the server speaks
  first) into one reused buffer and hands out `(ptr, len)` of the whole frame. The buffer grows
  only when one frame is bigger than the buffer, never per frame (`stats` has the counters).
  Tested with a fake Marionette server: one byte at a time, a split length prefix, 8 and 64 MiB
  frames, a burst of 10k frames, timeouts, a dropped connection, reconnect with backoff, the C ABI.
* **Mojo** (`parser.mojo`) is an iterative JSON tokenizer that writes token offsets, not strings.
  It checks UTF-8, escapes, numbers, depth and token limits. Mojo 1.2 cannot export a C ABI, so it
  runs as a worker process over pipes; if it is missing the engine uses `std/json`. `--verify`
  cross-checks every frame against `std/json`.
* **Nim** is the rest: the tab pool, the supervisor, the queue, the job file, the CLI, `config.nim`
  (the `user.js` as a table), the metrics.

### A few things learned about Marionette on the way

* There is **no command-line flag for the port**: it is the pref `marionette.port`, written to
  `user.js`.
* Scripts in the chrome context need `MOZ_REMOTE_ALLOW_SYSTEM_ACCESS=1` in the environment (the
  flag `--remote-allow-system-access` alone was not enough with this build). The engine sets both.
  Chrome scripts are used for the "memory-pressure" notification and the cookie scrub.
* `--safe-mode` and `--private-window` both worked in CI with the other flags; the default is off
  for both (`LaunchFlags` in `config.nim`).

## Using it

```
nim r engine/build.nim all           # libprocman.so (Odin), libgateway.so (Rust), engine-parser (Mojo), engine, tests
engine/out/engine fetch URL...       # one JSON line per page
engine/out/engine run jobs.cfg --instances 4 --tabs 4 --zen /path/to/zen --metrics m.jsonl --results r.jsonl --dead dead.jsonl
engine/out/engine bench URL 50       # cold vs reused tab vs a new tab each time
engine/out/engine prefs              # the user.js table, with why / can break / measured effect
engine/out/engine measure memory|idle|applied ...
```

The job file (`jobs/example.cfg`, parsed with Nim's `parsecfg`) has `[batch]` settings, `[domain.NAME]`
politeness rules (`delayMs`), `[urls]` (named URLs) and `[gen.NAME]` generators (a template, domains,
ports, a count). `--recycle-mb N`, `--recycle-jobs N`, `--minimize-every N` set the memory policy
(below). A first SIGTERM drains: running jobs finish, nothing new starts, the browsers are killed,
the summary is written.

Supervisor behaviour: a sharded queue with work stealing and per-domain affinity (a domain's jobs go
to the instance that has its warm tab, another instance steals when idle), a politeness delay per
domain, a bounded queue (backpressure on the submitter), retries with backoff, a dead-letter file,
a health check per instance (a wedged job past `wedgeMs` gets a **hard kill first**, then a restart),
metrics as JSON lines every few seconds and a summary at the end.

## What was verified in CI, and the numbers

Everything below is from the CI run for this branch (Zen 1.25b, 4 vCPU runner, local pages only).
The workflow is `.github/workflows/engine.yml`; the job summary of each run holds these tables.
Numbers move by a few percent from run to run; they are one run's, not averages, unless it says so.

### No browser outlives the engine (the harness)

After each scenario the harness counts processes whose executable is in the browser's folder, the
engine's own processes (the watchdogs are forks of it), and zombies.

| scenario | result |
|---|---|
| a. normal exit | 0 browser processes, 0 engine processes, 0 zombies |
| b. `kill -9` of the engine, idle | 4 browser processes -> 0 (the watchdog), 0 zombies |
| b. `kill -9` of the engine, during a page load | 4 -> 0, 0 zombies, cleaned in 25 ms |
| c. a batch that fails (a page that crashes the tab) | exit 3, the 2 good pages done, hard kill and restart happened, 0 left |
| d. a panic: Odin `panic`, Odin `assert`, a null write (SIGSEGV), `abort()`, a Nim exception, a Nim defect, `quit()`, SIGTERM | 4 -> 0 each, 0 zombies |
| e. SIGTERM during a job file | exit 0, drained, 8 -> 0 browser processes |

After every load and soak run the engine counts "left after kill" and its own zombies at the end (both
0 in every run), and the job fails if a browser process of that folder is still alive.
"Zombie peak" in the tables below is a transient: a killed browser that its parent has not reaped
yet at the moment of a sample. It was 0 or 1.

### Scrub, and a tab reused 50 times

A cookie, `localStorage`, `sessionStorage` and IndexedDB are set on a page; the tab goes back to the
pool, is reused for the same domain, and the next page sees none of them (the server also sees an
empty cookie header). Both scrub levels pass (`content`, and `full` which also clears the HTTP cache
and cookies of every origin attribute from the chrome side).

50 fetches of one local page (`engine bench`), startup 2.3 s (spawn to a Marionette session):

| | total p50 | total p95 | navigate p50 | scrub p50 |
|---|---|---|---|---|
| cold (the first fetch, opens the tab) | 81 ms | | 58 ms | 13 ms |
| reused tab (pool hit, 50 of 50) | 17 ms | 28 ms | 11 ms | 4 ms |
| a new tab each time (open, navigate, close) | 32 ms | 55 ms | 9 ms | |

A reused tab saves the cost of opening one (about 15 ms here, the difference between the last two
rows) and the cold start. **Navigation is not 0 ms**: 11 ms for a page on the same machine, and a real
site adds its network time. With the std/json parser instead of Mojo the numbers are the same within
noise (reused p50 18 ms): at one frame per command the parser is not the cost. The Mojo worker spent
25 ms in total over the 508 commands of that run.

### Load: jobs per second by instances and tabs per instance

The mix (`jobs/load.cfg`): 1600 fast pages, 250 slow (120 ms), 150 redirects (3 hops), 100 pages of
400 KB, 60 of 8 MB, over 12 hosts and 4 ports, **plus 5 pages that hang, loop or crash the tab** to
exercise the hard kill, restart, retry and dead letter. 2161 jobs succeed, 8 fail and 4 end in the
dead-letter file, in every run (that is the point of those 5 pages). The runner has 4 vCPUs.

| instances | tabs | jobs/s | p50 ms | p95 ms | p99 ms | reuse hit rate | PSS peak, all browsers (MB) | PSS per instance, max (MB) | browser CPU ms per job |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 2 | 14.5 | 17 | 138 | 163 | 0.91 | 923 | 923 | 65 |
| 1 | 8 | 15.6 | 20 | 140 | 153 | 0.96 | 965 | 965 | 55 |
| 2 | 2 | 27.5 | 21 | 141 | 164 | 0.57 | 1699 | 1043 | 56 |
| 2 | 8 | 27.8 | 22 | 141 | 185 | 0.85 | 1745 | 976 | 52 |
| 4 | 2 | 34.0 | 51 | 183 | 281 | 0.80 | 2264 | 711 | 77 |
| 4 | 8 | 35.4 | 51 | 185 | 266 | 0.94 | 2275 | 691 | 88 |
| 8 | 2 | 23.5 | 189 | 493 | 841 | 0.83 | 3608 | 561 | 163 |
| 8 | 8 | 28.8 | 143 | 378 | 688 | 0.96 | 3916 | 587 | 135 |

What this says, honestly:

* **Scaling stops at 4 instances on 4 vCPUs.** 1 -> 2 instances gives about 1.8x jobs/s (15 -> 28), 2 -> 4 a
  little more (35 at best, 2.3x of one instance), and 8 instances are *slower* (24 to 29 jobs/s) with p50
  latency of 140 to 190 ms against 21 to 51 ms. The browsers are CPU bound; the CPU time per job rises
  from 55 to 160 ms as the instances compete for the cores. More cores would move that point; this runner
  cannot show it. (An earlier run of the same matrix gave 17, 27, 30 and 30 jobs/s at 1, 2, 4 and 8
  instances: the shape is the same, the numbers move by 10 to 30 percent between runs on shared runners.)
* The tab pool size does not matter much for throughput here: a browser runs one command at a time
  per connection, so tabs are for reuse (a warm tab per domain), not for concurrency. More tabs
  raise the reuse hit rate (0.68 -> 0.85 at 2 instances) because a domain keeps its tab.
* Memory is 0.56 to 1.04 GB of PSS per instance (peak), summed over all of its processes. A
  browser's first start takes 2.3 s alone, and up to about 12 s when 8 start at once on 4 cores (seen in an earlier run).

### Soak: 4 minutes, 4 instances, and what memory does

The same kind of pages for 240 s with 4 instances x 4 tabs, with the memory policy off, and on.

| policy | jobs ok | jobs/s | PSS total after 30 s | PSS total at 240 s | failures |
|---|---|---|---|---|---|
| none | 10244 | 42.0 | 2669 MB | **8927 MB** | 0 |
| `--minimize-every 25 --recycle-mb 1000 --recycle-jobs 700` | 9260 | 38.1 | 1652 MB | **1514 MB** | 0 |

**Without a policy the browsers grow without bound** (about 30 MB a second over the four;
2.2 GB per instance after 4 minutes, still rising): a heavy page leaves memory behind that is not returned. With the
memory-pressure notification every 25 jobs the total stays flat at about 1.5 to 1.8 GB, for a
throughput cost of about 9 percent here (an earlier run: 6 percent). In that run the recycle path (replace a
browser after 700 jobs, or when its PSS stays above the cap after a memory-pressure) fired 12 times, with no failed job.
Zombies: 0 throughout. So long runs need `--minimize-every`; `--recycle-*` is the second line.

### The profile against default headless (extension 2)

**RAM and processes** (`engine measure memory`; a headless browser with only the Marionette port set,
against the engine's profile, on the same 5 local pages and then 20 rounds of them; PSS summed over
every process of the browser):

| step (cumulative) | processes | idle PSS | after 5 pages | after 20 rounds | after memory-pressure | CPU ms per page load |
|---|---|---|---|---|---|---|
| default headless | 11 | 685 MB | 917 MB | 1422 MB | | 85 |
| + privacy | 11 | 636 | 892 | 1445 | | 84 |
| + procs | 4 | 651 | 873 | 1407 | | 86 |
| + caches | 4 | 626 | 859 | 1540 | | 69 |
| + js | 4 | 571 | 792 | 1517 | | 67 |
| + media | 4 | 553 | 777 | 1473 | **488** | 52 |

Each group alone on top of the defaults (so the groups are not only measured in order):

| group alone | processes | idle PSS | after 5 pages | after 20 rounds | CPU ms per page load |
|---|---|---|---|---|---|
| procs | 4 | 658 | 872 | 1377 | 83 |
| caches | 11 | 696 | 917 | 1577 | 68 |
| js | 11 | 646 | 832 | 1367 | 87 |
| media | 11 | 675 | 902 | 1390 | 68 |

What turned out weaker than the claims:

* **Fewer processes is not less memory.** The procs group takes the browser from 11 processes to 4,
  but PSS (which counts shared pages once) barely moves: +15 MB idle, -19 MB after pages. RSS summed
  over processes would have shown a big saving that is not real.
* **The pref caps do not stop growth.** Idle memory goes down 19 percent (685 -> 553 MB) and after the
  pages 15 percent, but after 20 rounds the full profile is at 1473 MB against 1422 MB for the
  defaults. The `caches` group even adds about 130 MB there (without a cache, repeated heavy pages
  are fetched and decoded again, and the memory is not given back before the next round).
* **What does cut memory is the memory-pressure notification** in the chrome context (what
  `about:memory` calls "Minimize memory usage"): 1473 MB -> **488 MB**, minus 67 percent. It costs CPU:
  with `--minimize-every 10` on one instance the PSS peak fell from 863 MB to 532 MB, jobs/s from 11.2
  to 9.1 and CPU per job rose from 97 to 165 ms. In the soak, every 25 jobs was enough to stop the growth.
* The JS group (JIT off) is the biggest single saving (-56 MB idle, -67 MB after pages) and costs
  7x on JS-heavy pages (a 20M-iteration loop: 68 ms -> 488 ms). For scraping mostly static pages that
  is a good trade; for heavy single-page apps it is not.

**What breaks at each cap** (the local `/features` page, `ok` / `NO`): all features pass with the
defaults except WebGL and WebGL 2 (`NO` in the default headless build on the CI runner, with or without
our prefs). Adding the groups: privacy, procs, caches break nothing on that page (`history.back()` and
`localStorage` still work; the caches and history prefs do reduce what the browser remembers); js
slows JS 7x; media breaks audio, images, service workers and WebRTC (as intended, the prefs turn them off).
The per-pref "can break" column in `engine prefs` lists the rest (no Safe Browsing warnings, no
OCSP, 1 MB `localStorage`, ...).

**Startup and per-job latency, cold vs reused**: ready (spawn until Marionette answers, `ready ms` of
`engine measure memory`): 1560 ms with the defaults, 1596 ms with all groups, so the caps do not make a start
faster; the engine's bench measures 2.3 s from spawn to a new session (it also starts the parser and a session). Per-job latency: see the 50-fetch table above
(cold 81 ms, reused 17 ms, new tab each time 32 ms).

**The prefs the browser really has**: `engine measure applied` reads every pref of the table from the running browser (chrome context) and
compares. **177 of 179 have the value of the table.** The two that do not: `toolkit.telemetry.server` is
locked by Zen to `data:,` (no server either way), and `media.utility-process.enabled` is locked to `true`
(so the utility process stays; it is the 4th process of the 4). Nothing else was ignored or overridden.

### Does it phone home? (extension 2b)

A network namespace with no route out; every DNS name resolves to a sink on 127.0.0.1 that logs the
name, and a catch-all route sends every TCP SYN to a listener that logs the destination. The browser
starts, loads the 5 local pages and stays idle for 60 s. Names the browser looked up:

| | default headless | the engine's profile |
|---|---|---|
| DNS names looked up | `firefox.settings.services.mozilla.com` (2.6 s), `aus5.mozilla.org` (22 s, update check), `update.googleapis.com` (42 s), `ciscobinary.openh264.org` (52 s, plugin download), `edgedl.me.gvt1.com` (60 s, Widevine), `www.google.com` (64 s) | **`firefox.settings.services.mozilla.com`** (2.6 s), nothing else |
| TCP connections that reached the sink | 154 | 40 (all retries of the one name, over about 15 s) |
| TLS handshakes with a name (SNI) | `aus5.mozilla.org`, `www.google.com` | none |

So the profile silences update checks, plugin downloads and the Google lookups, but **not Remote Settings**: the browser
still resolves `firefox.settings.services.mozilla.com` 2.6 s after start and keeps trying to connect (40 attempts in
about 15 s) even though `services.settings.server` was pointed at a closed local port and the check
`engine measure applied` confirms that pref has that value. What asks for it was not found. With the
first profile of this work (before the prefs for the plugin manager and system add-on updates) `update.googleapis.com`
was still looked up too; those prefs silenced it. Nothing is sent to it in these runs (the sink does not answer a TLS
handshake), so what the browser would have sent is not known. If you need a hard guarantee, block the name in
the firewall or `/etc/hosts`; the prefs are not enough.

### CPU time per job

Browser CPU (user + system, from `/proc` over the process group) per successful job, from the load
runs: 52 ms (1 instance) to 163 ms (8 instances competing for 4 cores); the soak with the policy off:
89 ms, on: 90 ms. Per page load in `measure memory`: 85 ms (defaults) down to 52 ms (all groups).
These are measured values, never a claim of "zero".

### Fuzzing, sanitizers, lints

| check | result |
|---|---|
| Mojo parser, 30 s fuzz (random and mutated frames, bad UTF-8, deep nesting, 16 MB token floods) built with `-D ASSERT=all` | 11.5 million inputs, 1.36 million accepted, 10.1 million rejected, no crash |
| Mojo parser tests | all pass; bench (release): 226 MB/s on small frames (1.7 M frames/s), 595 MB/s on one big string, 125 MB/s on many tokens (22 M tokens/s) |
| Rust gateway, 20 s fuzz of frame boundaries (release) | 54868 random streams cut at random points, same frames out as in |
| Rust under AddressSanitizer (nightly, `-Zbuild-std`) | all 12 gateway tests and the fuzz pass (887 streams in 10 s) |
| Rust under Miri (the frame splitter) | pass |
| `cargo clippy --all-targets -- -D warnings` | clean |
| Odin | `-vet`, exports checked with `nm` |
| Nim | unit tests of the tab pool, the queue and the job file |

The Rust burst test: 9999 frames in odd chunks at 5.8 M frames/s (179 MB/s) in release, with 0 buffer
growths.

## The frame ring (extension 4)

`RING.md` is the one layout file. A single-producer single-consumer ring in shared memory
(`/dev/shm/NAME`, mapped `MAP_SHARED`): `head` and `tail` in their own cache lines, length-prefixed
frames, 8-byte aligned, never wrapping (a pad frame fills the end). The Rust side writes a frame
once (`Producer::push`, and the C ABI `gw_ring_create`, `gw_ring_push`, `gw_next_frame_to_ring`);
the Mojo parser tokenizes it where it lies (`engine-parser ring PATH`: a `Span` into the mapping, no
copy). The C-ABI pointer hand-off (`gw_next_frame`) is unchanged and is what the engine uses.

**A four-language test:** an Odin writer (`ringtest/ring_writer.odin`) wrote 600000 frames of 60 to
1460 bytes through a 64 KiB ring (so it wrapped and filled thousands of times); Rust, Nim
(`tests/ring_reader.nim`) and Mojo readers each read all 600000 frames in order with every length,
sequence number and filler byte intact: 0 bad frames in each.

**Benchmark** (`ringbench`: Rust producer, a separate consumer process; ring 4 MiB, pipe set to 1 MiB,
loopback TCP with `TCP_NODELAY`; the consumer checks every frame's ends and sequence). "Copies per
payload byte" counts user-space copies on the ring (1: the one `memcpy` into the ring), and kernel copies
on pipe and TCP (2: into the kernel, out of it), plus bytes the consumer moved down its buffer.

Producer to consumer, local, one run (a second run on another runner gave the same shape; the ring
was 8 to 10 M frames/s at 256 B, the pipe 1.1 to 1.3 M, TCP 0.2 to 0.35 M). The last three rows of the first table
have the consumer read every byte, like a tokenizer; the earlier rows only look at the ends of each frame:

| transport | frame | mode | frames/s | MB/s | p50 us | p99 us | copies per payload byte | CPU ms (producer + consumer) | ok |
|---|---|---|---|---|---|---|---|---|---|
| ring | 256 B | saturated | 8160593 | 2089 | 0.4 | 15.4 | 1.00 | 123 + 131 | yes |
| pipe | 256 B | saturated | 1320548 | 338 | 1.3 | 5.1 | 2.03 | 758 + 748 | yes |
| tcp | 256 B | saturated | 348562 | 89 | 6.4 | 23.9 | 2.03 | 2870 + 2504 | yes |
| ring | 4 KiB | saturated | 3393686 | 13900 | 0.6 | 2.5 | 1.00 | 60 + 68 | yes |
| pipe | 4 KiB | saturated | 710116 | 2909 | 2.5 | 4.1 | 2.00 | 283 + 281 | yes |
| tcp | 4 KiB | saturated | 309374 | 1267 | 6.1 | 23.5 | 2.00 | 647 + 535 | yes |
| ring | 64 KiB | saturated | 340952 | 22345 | 3.3 | 5.9 | 1.00 | 60 + 67 | yes |
| pipe | 64 KiB | saturated | 66310 | 4346 | 20.6 | 75.7 | 2.00 | 303 + 302 | yes |
| tcp | 64 KiB | saturated | 102781 | 6736 | 14.7 | 28.1 | 2.00 | 195 + 138 | yes |
| ring | 1 MiB | saturated | 23264 | 24395 | 41.5 | 62.7 | 1.00 | 67 + 72 | yes |
| pipe | 1 MiB | saturated | 3603 | 3778 | 288.7 | 720.5 | 2.03 | 245 + 350 | yes |
| tcp | 1 MiB | saturated | 8068 | 8460 | 123.1 | 346.6 | 2.00 | 187 + 148 | yes |
| ring | 256 B | paced | 10205 | 3 | 0.4 | 4.3 | 1.00 | 3921 + 3928 | yes |
| pipe | 256 B | paced | 10205 | 3 | 9.4 | 29.4 | 2.03 | 3920 + 161 | yes |
| tcp | 256 B | paced | 10206 | 3 | 12.5 | 193.0 | 2.03 | 3920 + 271 | yes |
| ring | 4 KiB | paced | 10205 | 42 | 0.7 | 1.8 | 1.00 | 3921 + 3928 | yes |
| pipe | 4 KiB | paced | 10205 | 42 | 10.6 | 225.1 | 2.00 | 3920 + 192 | yes |
| tcp | 4 KiB | paced | 10206 | 42 | 17.5 | 33.7 | 2.00 | 3920 + 300 | yes |
| ring | 64 KiB | paced | 2041 | 134 | 5.7 | 9.3 | 1.00 | 386 + 3927 | yes |
| pipe | 64 KiB | paced | 2041 | 134 | 47.3 | 238.2 | 2.00 | 419 + 211 | yes |
| tcp | 64 KiB | paced | 2041 | 134 | 49.4 | 337.8 | 2.00 | 462 + 184 | yes |
| ring | 1 MiB | paced | 204 | 214 | 108.1 | 193.6 | 1.00 | 85 + 2983 | yes |
| pipe | 1 MiB | paced | 204 | 214 | 544.7 | 913.7 | 2.00 | 177 + 178 | yes |
| tcp | 1 MiB | paced | 204 | 214 | 234.3 | 624.9 | 2.00 | 173 + 112 | yes |
| ring | 4 KiB | saturated | 252105 | 1033 | 2928.4 | 4125.0 | 1.00 | 130 + 405 | yes |
| pipe | 4 KiB | saturated | 225865 | 925 | 1017.2 | 1294.2 | 2.00 | 106 + 443 | yes |
| tcp | 4 KiB | saturated | 254078 | 1041 | 3615.8 | 4414.1 | 2.00 | 84 + 394 | yes |
| ring | 64 KiB | saturated | 15849 | 1039 | 2908.6 | 4097.5 | 1.00 | 164 + 513 | yes |
| pipe | 64 KiB | saturated | 14325 | 939 | 1427.8 | 2201.8 | 2.07 | 67 + 559 | yes |
| tcp | 64 KiB | saturated | 15996 | 1048 | 3689.4 | 4413.3 | 2.06 | 68 + 500 | yes |

The same frames into the Mojo parser, which tokenizes them completely (from the ring in place, or from a pipe
into one big buffer, the best case for a pipe reader):

| into the Mojo parser | frame | frames/s | MB/s | copies per payload byte |
|---|---|---|---|---|---|
| ring | 256 B | 1970454 | 504 | 1.00 |
| pipe | 256 B | 1657387 | 424 | 2.03 |
| ring | 4 KiB | 235236 | 964 | 1.00 |
| pipe | 4 KiB | 209819 | 859 | 2.00 |
| ring | 64 KiB | 11273 | 739 | 1.00 |
| pipe | 64 KiB | 9940 | 651 | 2.07 |
|

What this shows, and what it does not:

* **The hand-off itself is much cheaper through the ring**: 8 to 10 M frames/s against 1.1 to 1.3 M (pipe) and
  0.2 to 0.35 M (TCP) for 256-byte frames, 1 copy against 2, p50 latency at a paced 10k frames/s of 0.4 to 0.6 us
  against 7 to 9 us (pipe) and 12 to 15 us (TCP). Large frames: 22 to 45 GB/s through the ring (it stays in
  cache), 3 to 8 GB/s through the kernel.
* **End to end into the Mojo parser the win is small and not steady**: over three runs the ring gave +4 to +19
  percent frames/s at 256 B, +12 to +21 percent at 4 KiB, and from -30 to +15 percent at 64 KiB (in the last run the
  pipe was faster there). Tokenizing, not moving bytes, is the cost (125 to 600 MB/s against GB/s for the hand-off).
* **It costs a CPU while waiting.** The consumer spins, yields, then sleeps in 50 us steps, and in the
  paced runs it used a full core (about 3.9 s of CPU in a 4 s run) where the pipe reader used 0.09 to
  0.3 s. A pipe reader blocks and costs nothing while idle.
* **A browser job does not produce frames at these rates**: a few Marionette commands per job (508 commands
  for 150 fetches in the bench) and 15 to 30 jobs a second in the load runs. At that rate the pipe is not the bottleneck and the engine
  does not need the ring.
* So the ring is **built, tested and measured, but not wired into the supervisor's job path**. Doing
  that also means the parser has to send its per-frame answers back (today over the pipe worker's
  stdout), which would bring a pipe back for the small answers. The engine keeps the pipe worker (and
  `std/json` as fallback). The ring is there for a future high-rate use (a recorder, a single process
  reading many connections), and as a tested layout.

## The CI

`.github/workflows/engine.yml` (push and pull request touching `engine/**`):

* `odin`, `rust` (build, clippy, tests, fuzz), `rust-sanitize` (Miri and ASan, informational),
  `mojo` (tests, bench, 30 s fuzz with assertions on), `nim-unit`, `build` (everything, then the
  real-browser end-to-end, scrub, bench, and the zombie harness).
* `load` (matrix: instances 1, 2, 4, 8 x tabs 2, 8), `soak` (policy none and recycle),
  `measure-memory`, `phone-home`, `ring`.
* Each job writes its tables to the job summary (`$GITHUB_STEP_SUMMARY`); artifacts are uploaded too
  (they can be hard to download from some networks, so everything that matters is also in the log).
* `engine-nightly.yml` runs the whole workflow with the `bench` job on: a fixed benchmark compared with
  the previous nightly result, failing on a regression of more than 30 percent.
* **No workflow fetches a third-party site.** All load and soak runs use local servers (many host
  names in `/etc/hosts` pointing at 127.0.0.1, many ports; fast, slow, redirect, big, heavy, hang and
  crash pages).
* `engine-selfhosted.yml`: **disabled by default.** A `workflow_dispatch` workflow with `runs-on` taken
  from an input (`["self-hosted","linux"]`), that refuses to run on a GitHub-hosted runner and runs only
  when the repository variable `ENGINE_SELFHOSTED` is `enabled`. It takes a job file from `engine/jobs/`.
  Set up a runner on your own machine, build once, commit a job file, start it by hand. Respect the sites'
  terms and set `delayMs` for the domains.

## Deviations from the brief, and what was not verified

* **Measured effect per pref**: the table in `config.nim` carries a measured effect for each pref
  *group*, not for each single pref. Measuring about 150 prefs one by one was not done; each group is
  measured on its own and cumulatively (above). The same table is printed by `engine prefs`.
* **Mojo cannot export a C ABI** (Mojo 1.2), so the parser is a worker process over pipes with a
  `std/json` fallback; the zero-copy part is real inside the worker and in the ring reader, not across
  the Nim/Mojo boundary of the default path.
* **The ring is not in the default path** (see above): it won the micro-benchmark and not enough
  end to end, and it costs a CPU while waiting.
* **The Mojo worker is built for a baseline x86-64 CPU** (`--target-cpu x86-64-v2`). Built for the host CPU, it died at its first
  frame on CI runners whose CPU differed from the build runner's (the runners are a mix of AMD EPYC 7763 without
  AVX-512 and Intel/AMD with it); the engine now retries once and falls back to `std/json`, and counts both in the
  summary (`parser_restarts`, `parser_fallbacks`: 0 in the final run). The cause (an illegal instruction) is inferred from
  the pattern, not from a core dump.
* **Cargo.lock** was generated by CI (no registry access from the dev sandbox) and committed from the CI
  log; `cargo build --locked` is used from then on.
* **The Mojo, Nim and Odin code was written without a local Nim or Mojo toolchain** (only Odin and Rust
  could be compiled where the code was written), so every Nim and Mojo change was checked by CI only.
* **One commit lacks the Co-Authored-By and Claude-Session trailers** ("engine: Nim fixes"); the history
  was not rewritten (no force push).
* **Not verified**: Firefox (as opposed to Zen) was not run in CI; macOS and Windows are not supported;
  more than 4 vCPUs (so where scaling stops on a bigger machine is unknown); sites with real bot
  detection, TLS, large cookies, logins (only local pages were tested); aarch64.
* **The nightly benchmark** (`bench` job) is configured and was run manually (skipped in normal runs);
  its regression comparison needs a previous nightly result to exist, so the first run only stores one.
* **Unknown**: what asks for `firefox.settings.services.mozilla.com` at startup with the engine's profile (see the
  phone-home table); Zen locks two prefs of the table (`toolkit.telemetry.server`, `media.utility-process.enabled`).
