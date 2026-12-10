# Rules for every worker (binding)

- Repo: Tulip-Labs/Iris-Browser (remote `origin`). Make your OWN worktree from the branch named in your brief:
  `git fetch origin '+refs/heads/*:refs/remotes/origin/*' && git worktree add -b <branch> /home/claude/wt-<name> origin/<base>`.
- Only Odin, Rust, Nim and Mojo are committed as source languages (workflow shell, SVG and text assets are fine; no Python, JS or TS files).
- NO em-dashes anywhere (code, comments, docs, commits, PR text, UI strings, test data). UI text is ASCII only.
- Every commit message ends with exactly these two lines:
  Co-Authored-By: Claude Sonnet 5.5 <noreply@anthropic.com>
  Claude-Session: https://claude.ai/code/session_01MEhVsDAtddHtugfn8RWK2X
- PR bodies end with: `Generated with [Claude Code](https://claude.com/claude-code)` and the same session URL.
- Odin fmt strings: braces are doubled (tools/check-fmt-braces.mojo checks it in CI).
- Never push tags, never force-push, never merge to main, never delete branches or releases. Only the user approves things;
  if a tool call is denied or a permission is refused, stop that path and report it instead of working around it.
- GitHub is REST only (GraphQL is blocked; `gh api` works). Bash has no general network: builds and runs happen in
  GitHub Actions on your pushed branch. Screenshots go to the `ci-shots` orphan branch under <area>/<sha7>/; if that push is
  denied, report it.
- Be honest: separate what you measured from what you assumed, label CI numbers (software GL, shared runner), LOOK at
  every screenshot yourself before saying it is good, list gaps and doubts.
- Done means: branch + head sha, CI run ids with each job's conclusion, measured numbers, gaps, doubts.
- The product is a light-only ASCII liquid glass browser (white-to-colour gradient, then the grid, flat square panes, SVG
  for graphics), Chromium (Chrome for Testing Stable, downloaded, never bundled) as a remote view in a private sway,
  controlled by Iris's own CDP client over a pipe. It must work on KDE Plasma, GNOME and niri (any Wayland desktop).

# Engineering method (how to think; applies to every worker and to the loop itself)

Programming logic. State the invariant before you write the code ("a frame is damaged only when a pixel changed",
"the current symlink always points at a smoke-tested version"), then make the code unable to break it (types, early
returns, one owner per resource, no hidden state) and write the check that would catch it breaking. Prefer total
functions and explicit error returns to cleverness. Every loop has a bound and every wait has a timeout. Name the cost
of each piece (O(n) per frame? per request? per keystroke?) and put the cheap path first.

Engineering logic. Decompose until each piece has one input, one output and one test. Find the root cause before the
fix: reproduce minimally, form one falsifiable hypothesis, change one thing, observe, keep or revert (bisect when it is
a regression). A fix without a test that failed before it is a guess. Make failure visible (a log line that names the
state, a CI check that fails) rather than silent. Cheap reversible steps first, irreversible ones last and gated.
Never trust a number you did not measure on the code you are shipping.

Research engineering. A claim needs a source or a measurement. Measure with a control (stock Chromium, the previous
build), repeat (at least 5 runs, report median and spread), change one variable at a time, keep the held-out data
untouched, and write down what would change your mind. Distinguish: measured, read in a source, assumed. Report
negative results and the cases that still fail; they are the most useful part. Reproducibility: pin versions, print
the exact versions and commands used, keep raw outputs.
