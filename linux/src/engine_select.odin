// Which page engine this binary has. CEF (Chromium, cef_*.odin) is the
// default; `-define:IRIS_ENGINE_GECKO=true` builds the Gecko one instead
// (gecko_*.odin: Firefox or Zen, hidden, shown by Iris; see gecko_engine.odin).
// Every cef_*.odin file but the two generated bindings (cef_capi.odin and
// cef_gen.odin: declarations only, nothing links unless used) is inside
// `when !ENGINE_GECKO`, and every gecko_*.odin file is inside
// `when ENGINE_GECKO`, so exactly one engine provides engine_api.odin's calls.
package iris

ENGINE_GECKO :: #config(IRIS_ENGINE_GECKO, false)
