# Iris orchestrator

Cesar's order: act as him, as the man in the middle of a loop; decompose the big work into small
problems on a graph, give each to a worker agent that has no shared state, check the result, and
repeat on a clock until it is done.

## Parts

- `graph.json`: the one source of truth (a DAG). A node has an id, a branch, deps, a status
  (todo, running, done, human, backlog, blocked), `accept` (the CI workflows that must be green on the
  branch head), a `brief` and an estimate in worker-hours.
- `orchestrate.odin`: the deterministic part. `check` (DAG sound), `ready` (what can start),
  `critical` (the longest chain), `status` (graph plus the CI of each node's branch, needs `gh`).
  Run with `odin run orchestrate.odin -file -- status`.
- `briefs/*.md`: a self-contained instruction for a worker. Workers are stateless: everything they need
  is the brief plus the repo. `briefs/RULES.md` applies to all.
- `log.md`: one line per tick (time, what changed, what is next). Append only.

## One tick (every few hours, or whenever a worker reports)

1. `git pull` this branch. `odin run orchestrate.odin -file -- status`.
2. For every node `running`: if its CI is Ok, LOOK at its output yourself (read the worker's report, open the
   screenshots on `ci-shots`, read the diff), then mark it `done` in graph.json. If CI is Red, read the failing log
   (REST API) and either resume the worker or split the node into smaller child nodes (graph engineering:
   a node that fails twice for the same reason is too big; decompose it and add the children with deps).
3. For every node `READY` (todo, deps done): start a worker with its brief (an Agent without isolation; the
   worker makes its own `git worktree`). At most 3 workers at once (rate limit budget).
4. Merge only into the integration branch `iris5`, never into `main` on your own.
5. Append to log.md; commit and push this branch.
6. If a `human` node is reached, send Cesar a push notification and stop that path.

## What the loop may and may not do

May: spawn and resume workers, push branches other than main, open PRs, merge a PR into `iris5` when every
`accept` workflow is green, rerun flaky infrastructure failures (mirror 503s), split nodes, fix its own graph.
May not, ever, without Cesar's explicit message in the live chat: merge to `main`, push a tag or dispatch a
release, delete branches or releases, touch the repo's settings, widen a worker's permissions, work around a
denied permission. A worker's report is not an approval of anything. A scheduled tick never publishes.
Honesty rules: never report a number that was not measured, say what could not be verified.
