// The model off the typing path. A plan that needs the model takes about half a
// second warm and several seconds the first time (the server starts), so it is
// never asked for on the thread that draws the window or reads the keys:
//
//   fg_plan_async(text, ctx, token, done)
//
// copies what the plan needs (the tabs and spaces, as plain data), asks on a
// thread of its own, and calls done(token, outcome) on Iris's main loop when
// the answer is there. The rules that are sure (fg_rules) are NOT asynchronous:
// ask them first with fg_plan_now, which costs microseconds, and only call
// fg_plan_async for what they leave.
package iris

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

/// what a plan needs to know of the browser, as plain data that a thread may hold: copy it
/// with fg_context_of on the main thread
Fg_Context :: struct {
	tabs:    []W_Tab,
	spaces:  []W_Space,
	now:     i64,
	cur_tab: int,
	space:   string,
}

/// the world as the planner needs it, copied to the heap (free it with fg_context_free)
fg_context_of :: proc(w: ^World) -> ^Fg_Context {
	a := runtime.heap_allocator()
	c := new(Fg_Context, a)
	c.now, c.cur_tab = w.now, w.cur_tab
	c.space = strings.clone(w.space, a)
	// the tabs a plan can name: at most 40, their text cut (a title is a few words)
	n := min(len(w.tabs), 40)
	c.tabs = make([]W_Tab, n, a)
	for i in 0 ..< n {
		t := w.tabs[i]
		t.title = strings.clone(t.title[:min(len(t.title), 120)], a)
		t.url = strings.clone(t.url[:min(len(t.url), 300)], a)
		t.host = strings.clone(t.host, a)
		t.space = strings.clone(t.space, a)
		c.tabs[i] = t
	}
	c.spaces = make([]W_Space, len(w.spaces), a)
	for s, i in w.spaces do c.spaces[i] = {id = strings.clone(s.id, a), name = strings.clone(s.name, a), private = s.private}
	return c
}

fg_context_free :: proc(c: ^Fg_Context) {
	if c == nil do return
	a := runtime.heap_allocator()
	for t in c.tabs {
		delete(t.title, a)
		delete(t.url, a)
		delete(t.host, a)
		delete(t.space, a)
	}
	for s in c.spaces {
		delete(s.id, a)
		delete(s.name, a)
	}
	delete(c.tabs, a)
	delete(c.spaces, a)
	delete(c.space, a)
	free(c, a)
}

/// the world a context describes (no chats: the planner does not need them)
fg_world_of :: proc(c: ^Fg_Context) -> World {
	return World{tabs = c.tabs, spaces = c.spaces, now = c.now, cur_tab = c.cur_tab, space = c.space}
}

/// the plan the rules are sure of, at once, on the caller's thread; false if the model is needed
fg_plan_now :: proc(w: ^World, text: string) -> (o: Fg_Outcome, ok: bool) {
	t := strings.trim_space(text)
	calls, got := fg_rules_ready(w, t)
	if !got do return
	v, _ := check_plan(w, calls, t)
	if !v.ok do return
	o = Fg_Outcome{calls = calls, source = .Rules, verdict = v}
	for c in calls do if tool_confirms(c.tool) do o.confirm = true
	return o, true
}

/// an outcome copied to the heap, so it can leave the thread that made it
@(private="file") outcome_clone :: proc(o: Fg_Outcome) -> Fg_Outcome {
	a := runtime.heap_allocator()
	out := o
	out.calls = make([]Call, len(o.calls), a)
	for c, i in o.calls {
		out.calls[i].tool = strings.clone(c.tool, a)
		out.calls[i].args = make([]Arg, len(c.args), a)
		for x, k in c.args do out.calls[i].args[k] = {strings.clone(x.key, a), strings.clone(x.val, a)}
	}
	out.say, out.raw, out.err = strings.clone(o.say, a), strings.clone(o.raw, a), strings.clone(o.err, a)
	out.verdict = {o.verdict.ok, strings.clone(o.verdict.rule, a), strings.clone(o.verdict.why, a)}
	out.tools = nil
	return out
}

/// the outcome's heap strings freed (after the done callback)
fg_outcome_free :: proc(o: ^Fg_Outcome) {
	a := runtime.heap_allocator()
	for c in o.calls {
		for x in c.args {
			delete(x.key, a)
			delete(x.val, a)
		}
		delete(c.args, a)
		delete(c.tool, a)
	}
	delete(o.calls, a)
	delete(o.say, a)
	delete(o.raw, a)
	delete(o.err, a)
	delete(o.verdict.rule, a)
	delete(o.verdict.why, a)
}

Fg_Done :: proc(token: rawptr, o: ^Fg_Outcome)

@(private="file") Job :: struct {
	text:  string,
	ctx:   ^Fg_Context,
	token: rawptr,
	done:  Fg_Done,
}

@(private="file") Answer :: struct {
	token: rawptr,
	done:  Fg_Done,
	out:   Fg_Outcome,
}

@(private="file") pending_mu: sync.Mutex
@(private="file") pending: int

/// how many plans may wait for the model at once: the next one is told the model is busy
FG_MAX_PENDING :: 4

/// asks the model, on a thread of its own; done runs on the main loop with the outcome (valid during
/// the call: copy what you keep). The context is taken over (freed here). A model that is off,
/// not installed or busy answers at once, with err set, so the caller can plan another way.
fg_plan_async :: proc(text: string, ctx: ^Fg_Context, token: rawptr, done: Fg_Done) {
	a := runtime.heap_allocator()
	sync.mutex_lock(&pending_mu)
	busy := pending >= FG_MAX_PENDING
	if !busy do pending += 1
	sync.mutex_unlock(&pending_mu)
	if busy || !fg_available() {
		fg_context_free(ctx)
		ans := new(Answer, a)
		ans.token, ans.done = token, done
		ans.out.err = busy ? strings.clone("the model is busy", a) : strings.clone("the model is not installed or is off", a)
		fg_idle(ans)
		return
	}
	job := new(Job, a)
	job^ = {strings.clone(text, a), ctx, token, done}
	thread.create_and_start_with_poly_data(job, proc(job: ^Job) {
		defer free_all(context.temp_allocator)
		w := fg_world_of(job.ctx)
		o := fg_plan_with(fg_default_config(), &w, job.text)
		ans := new(Answer, runtime.heap_allocator())
		ans.token, ans.done, ans.out = job.token, job.done, outcome_clone(o)
		fg_context_free(job.ctx)
		delete(job.text, runtime.heap_allocator())
		free(job, runtime.heap_allocator())
		sync.mutex_lock(&pending_mu)
		pending -= 1
		sync.mutex_unlock(&pending_mu)
		fg_idle(ans)
	}, self_cleanup = true)
}

/// tests deliver on the thread that finished (there is no main loop): set it true to
fg_sync_delivery: bool

/// the answer, delivered on the main loop
@(private="file") fg_idle :: proc(ans: ^Answer) {
	if fg_sync_delivery {
		ans.done(ans.token, &ans.out)
		fg_outcome_free(&ans.out)
		free(ans, runtime.heap_allocator())
		return
	}
	g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, proc "c" (d: rawptr) -> gboolean {
		context = main_context
		a := cast(^Answer)d
		a.done(a.token, &a.out)
		fg_outcome_free(&a.out)
		free(a, runtime.heap_allocator())
		return 0
	}, ans, nil)
}

// ---------------------------------------------------------------- tests

@(private="file") async_seen: struct { n: int, calls: int, tool: string, on_other_thread: bool, main_id: int }

/// the plan is asked for on another thread and the caller is not held: with the stand-in server (IRIS_FAKE_LLAMA)
@(test) test_fg_plan_async_does_not_block :: proc(t: ^testing.T) {
	fake := env("IRIS_FAKE_LLAMA")
	if len(fake) == 0 do return
	_ = os.set_env("IRIS_LLAMA_SERVER", fake)
	model := fmt.tprintf("/tmp/iris-fg-async-%d.gguf", os.get_pid())
	_ = os.write_entire_file(model, transmute([]byte)string("x"))
	_ = os.set_env("IRIS_MODEL", model)
	defer os.remove(model)
	fg_sync_delivery = true
	defer fg_sync_delivery = false
	w := fg_world(0)
	async_seen = {main_id = int(sync.current_thread_id())}
	t0 := ms_mono()
	// a sentence the rules do not answer, so the (cold) server is asked
	fg_plan_async("the volume of the sea is too loud", fg_context_of(&w), nil, proc(token: rawptr, o: ^Fg_Outcome) {
		async_seen.n += 1
		async_seen.calls = len(o.calls)
		async_seen.on_other_thread = int(sync.current_thread_id()) != async_seen.main_id
		if len(o.calls) > 0 do async_seen.tool = strings.clone(o.calls[0].tool)
	})
	returned := ms_mono() - t0
	testing.expectf(t, returned < 50, "fg_plan_async held its caller for %.0f ms", returned)
	for async_seen.n == 0 && ms_mono() - t0 < 15000 do time.sleep(20 * time.Millisecond)
	testing.expect_value(t, async_seen.n, 1)
	testing.expect(t, async_seen.on_other_thread, "the answer was made on another thread")
	// the stand-in always answers reload_page; the world has a page in front, so it is a plan that passes
	testing.expect_value(t, async_seen.tool, "reload_page")
	fg_shutdown()
	// a model that is off answers at once, with why
	_ = os.set_env("IRIS_NO_MODEL", "1")
	defer _ = os.unset_env("IRIS_NO_MODEL")
	async_seen = {main_id = int(sync.current_thread_id())}
	fg_plan_async("anything", fg_context_of(&w), nil, proc(token: rawptr, o: ^Fg_Outcome) {
		async_seen.n += 1
		async_seen.tool = len(o.err) > 0 ? "err" : "ok"
	})
	for async_seen.n == 0 && ms_mono() - t0 < 20000 do time.sleep(10 * time.Millisecond)
	testing.expect_value(t, async_seen.tool, "err")
}
