// The Iris orchestrator's scheduler: a deterministic task graph, so the loop that
// reads it (a person, or a scheduled Claude session) spends its thinking on
// judgement and not on bookkeeping.
//
//   odin run orchestrate.odin -file -- check            the graph is a DAG, every dep exists
//   odin run orchestrate.odin -file -- ready            todo nodes whose deps are all done
//   odin run orchestrate.odin -file -- critical         the longest chain of unfinished work
//   odin run orchestrate.odin -file -- status           graph + CI of each node's branch (needs gh)
//   odin run orchestrate.odin -file -- status --offline the same without asking GitHub
//
// graph.json is the single source of truth; briefs/*.md say how a worker does a node.
package orchestrate

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"

REPO :: "Tulip-Labs/Iris-Browser"

Node :: struct {
	id, title, branch, status, owner, brief, gate: string,
	deps, accept:                                   [dynamic]string,
	est:                                            f64, // hours of one worker
}

str_of :: proc(o: json.Object, k: string) -> string {
	if v, ok := o[k]; ok {
		if s, is := v.(json.String); is do return string(s)
	}
	return ""
}

strs_of :: proc(o: json.Object, k: string) -> [dynamic]string {
	out: [dynamic]string
	if v, ok := o[k]; ok {
		if a, is := v.(json.Array); is {
			for e in a {
				if s, ok2 := e.(json.String); ok2 do append(&out, string(s))
			}
		}
	}
	return out
}

load :: proc(path: string) -> (nodes: [dynamic]Node, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("cannot read", path)
		return
	}
	root, perr := json.parse(data)
	if perr != nil {
		fmt.eprintln("graph.json does not parse:", perr)
		return
	}
	obj, is_obj := root.(json.Object)
	if !is_obj {
		fmt.eprintln("graph.json: the top level must be an object")
		return
	}
	arr, is_arr := obj["nodes"].(json.Array)
	if !is_arr {
		fmt.eprintln("graph.json: missing nodes array")
		return
	}
	for e in arr {
		o, is_o := e.(json.Object)
		if !is_o do continue
		n := Node{
			id     = str_of(o, "id"),
			title  = str_of(o, "title"),
			branch = str_of(o, "branch"),
			status = str_of(o, "status"),
			owner  = str_of(o, "owner"),
			brief  = str_of(o, "brief"),
			gate   = str_of(o, "gate"),
			deps   = strs_of(o, "deps"),
			accept = strs_of(o, "accept"),
		}
		if v, has := o["est"]; has {
			#partial switch x in v {
			case json.Float:
				n.est = f64(x)
			case json.Integer:
				n.est = f64(x)
			}
		}
		append(&nodes, n)
	}
	return nodes, true
}

index_of :: proc(nodes: []Node, id: string) -> int {
	for n, i in nodes do if n.id == id do return i
	return -1
}

STATUSES :: [?]string{"todo", "running", "done", "human", "backlog", "blocked"}

// Kahn's algorithm: every dep exists, ids are unique, statuses are known, no cycle
check :: proc(nodes: []Node) -> bool {
	good := true
	for n, i in nodes {
		if n.id == "" {
			fmt.eprintln("node", i, "has no id")
			good = false
		}
		for m, j in nodes do if j < i && m.id == n.id {
			fmt.eprintfln("duplicate id %s", n.id)
			good = false
		}
		known := false
		for s in STATUSES do if s == n.status do known = true
		if !known {
			fmt.eprintfln("%s: unknown status '%s'", n.id, n.status)
			good = false
		}
		for d in n.deps do if index_of(nodes, d) < 0 {
			fmt.eprintfln("%s: dep '%s' does not exist", n.id, d)
			good = false
		}
		if n.status == "done" || n.status == "running" {
			for d in n.deps {
				k := index_of(nodes, d)
				if k >= 0 && nodes[k].status != "done" && n.status == "done" {
					fmt.eprintfln("%s is done but its dep %s is not", n.id, d)
					good = false
				}
			}
		}
	}
	if !good do return false
	indeg := make([]int, len(nodes))
	defer delete(indeg)
	for n, i in nodes do indeg[i] = len(n.deps)
	queue: [dynamic]int
	defer delete(queue)
	for d, i in indeg do if d == 0 do append(&queue, i)
	seen := 0
	for len(queue) > 0 {
		x := queue[0]
		ordered_remove(&queue, 0)
		seen += 1
		for m, j in nodes {
			for d in m.deps do if d == nodes[x].id {
				indeg[j] -= 1
				if indeg[j] == 0 do append(&queue, j)
			}
		}
	}
	if seen != len(nodes) {
		fmt.eprintln("the graph has a cycle")
		return false
	}
	return true
}

deps_done :: proc(nodes: []Node, n: Node) -> bool {
	for d in n.deps {
		k := index_of(nodes, d)
		if k < 0 || nodes[k].status != "done" do return false
	}
	return true
}

// the longest remaining chain (by estimated hours) that ends at each node
finish :: proc(nodes: []Node, memo: []f64, seen: []bool, i: int) -> f64 {
	if seen[i] do return memo[i]
	seen[i] = true
	best := 0.0
	for d in nodes[i].deps {
		k := index_of(nodes, d)
		if k >= 0 {
			v := finish(nodes, memo, seen, k)
			if v > best do best = v
		}
	}
	own := nodes[i].status == "done" ? 0.0 : nodes[i].est
	memo[i] = best + own
	return memo[i]
}

critical :: proc(nodes: []Node) {
	memo := make([]f64, len(nodes))
	seen := make([]bool, len(nodes))
	defer delete(memo)
	defer delete(seen)
	top, topv := -1, -1.0
	for n, i in nodes {
		if n.status == "backlog" do continue
		v := finish(nodes, memo, seen, i)
		if v > topv {
			top, topv = i, v
		}
	}
	if top < 0 do return
	fmt.printfln("critical path: about %.1f worker-hours", topv)
	chain: [dynamic]int
	defer delete(chain)
	cur := top
	for cur >= 0 {
		append(&chain, cur)
		nxt, nv := -1, -1.0
		for d in nodes[cur].deps {
			k := index_of(nodes, d)
			if k >= 0 && memo[k] > nv {
				nxt, nv = k, memo[k]
			}
		}
		cur = nxt
	}
	for j := len(chain) - 1; j >= 0; j -= 1 {
		n := nodes[chain[j]]
		fmt.printfln("  %s%s  [%s]  %s", n.id, j > 0 ? " ->" : "", n.status, n.title)
	}
}

gh :: proc(args: ..string) -> (out: string, ok: bool) {
	cmd: [dynamic]string
	defer delete(cmd)
	append(&cmd, "gh")
	for a in args do append(&cmd, a)
	state, so, se, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.allocator)
	defer delete(se)
	if err != nil || !state.success {
		delete(so)
		return "", false
	}
	return strings.trim_space(string(so)), true
}

Verdict :: enum {
	None, // no branch or nothing to accept
	Pending,
	Red,
	Ok,
}

verdict_of :: proc(n: Node, offline: bool) -> (v: Verdict, why: string) {
	if n.branch == "" || len(n.accept) == 0 do return .None, ""
	if offline do return .Pending, "offline"
	sha, ok := gh("api", fmt.tprintf("repos/%s/branches/%s", REPO, n.branch), "--jq", ".commit.sha")
	if !ok || sha == "" do return .Pending, "branch not on origin yet"
	runs, ok2 := gh("api", fmt.tprintf("repos/%s/actions/runs?head_sha=%s&per_page=60", REPO, sha), "--jq",
		`.workflow_runs[] | "\(.name)|\(.status)|\(.conclusion)"`)
	if !ok2 do return .Pending, "cannot read runs"
	lines := strings.split_lines(runs, context.temp_allocator)
	all_ok := true
	detail: [dynamic]string
	for want in n.accept {
		found := false
		for l in lines {
			parts := strings.split(l, "|", context.temp_allocator)
			if len(parts) < 3 || parts[0] != want do continue
			found = true // the first line is the newest run of that workflow
			if parts[1] != "completed" {
				all_ok = false
				append(&detail, fmt.tprintf("%s: %s", want, parts[1]))
			} else if parts[2] != "success" {
				append(&detail, fmt.tprintf("%s: %s", want, parts[2]))
				return .Red, strings.join(detail[:], "; ", context.temp_allocator)
			}
			break
		}
		if !found {
			all_ok = false
			append(&detail, fmt.tprintf("%s: not run at %s", want, sha[:7]))
		}
	}
	if all_ok do return .Ok, fmt.tprintf("head %s", sha[:7])
	return .Pending, strings.join(detail[:], "; ", context.temp_allocator)
}

main :: proc() {
	args := os.args[1:]
	cmd := len(args) > 0 ? args[0] : "status"
	offline := false
	for a in args do if a == "--offline" do offline = true
	nodes, ok := load("graph.json")
	if !ok do os.exit(2)
	if !check(nodes[:]) do os.exit(1)
	switch cmd {
	case "check":
		fmt.printfln("graph ok: %d nodes", len(nodes))
	case "ready":
		for n in nodes do if n.status == "todo" && deps_done(nodes[:], n) {
			fmt.printfln("%s\t%s\tbrief=%s", n.id, n.title, n.brief)
		}
	case "critical":
		critical(nodes[:])
	case "status":
		for n in nodes {
			ready := n.status == "todo" && deps_done(nodes[:], n)
			tag := n.status
			if ready do tag = "READY"
			v, why := verdict_of(n, offline)
			ci := ""
			switch v {
			case .None:
			case .Pending:
				ci = fmt.tprintf("  CI pending (%s)", why)
			case .Red:
				ci = fmt.tprintf("  CI RED (%s)", why)
			case .Ok:
				ci = fmt.tprintf("  CI ok (%s)", why)
			}
			gate := n.gate != "" ? fmt.tprintf("  GATE: %s", n.gate) : ""
			fmt.printfln("%-18s %-8s %s%s%s", n.id, tag, n.title, ci, gate)
		}
		fmt.println()
		critical(nodes[:])
	case:
		fmt.eprintln("usage: orchestrate check | ready | critical | status [--offline]")
		os.exit(2)
	}
}
