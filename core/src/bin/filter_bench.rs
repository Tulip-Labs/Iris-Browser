//! adblock-rust's side of the matcher benchmark (linux/gecko/content_filter.mojo
//! is the other side): the same rule file and URL file, the same questions.
//!   filter_bench RULES URLS
//! prints: engine, rules, urls, blocked, build_ms, match_ms, ns_per_url
use iris_core::adblock_ffi::*;
use std::ffi::CString;
use std::time::Instant;

fn main() {
    let a: Vec<String> = std::env::args().collect();
    if a.len() < 3 {
        eprintln!("usage: filter_bench RULES URLS");
        std::process::exit(2);
    }
    let rules = std::fs::read(&a[1]).expect("rules");
    let urls: Vec<CString> = std::fs::read_to_string(&a[2]).expect("urls").lines().map(|l| CString::new(l).unwrap()).collect();
    let nrules = rules.split(|b| *b == b'\n').filter(|l| !l.is_empty()).count();
    let src = CString::new("https://page.test/").unwrap();
    let ty = CString::new("script").unwrap();

    let t0 = Instant::now();
    let engine = unsafe {
        let b = iris_adblock_builder_create();
        iris_adblock_builder_add_list(b, rules.as_ptr(), rules.len());
        let e = iris_adblock_build(b);
        iris_adblock_builder_destroy(b);
        e
    };
    let build_ms = t0.elapsed().as_secs_f64() * 1000.0;
    assert!(!engine.is_null());

    let t1 = Instant::now();
    let mut blocked = 0usize;
    for u in &urls {
        let mut v = IrisVerdict { action: 0, payload: std::ptr::null_mut() };
        unsafe {
            iris_adblock_check(engine, u.as_ptr(), src.as_ptr(), ty.as_ptr(), &mut v);
            if v.action == IRIS_BLOCK {
                blocked += 1;
            }
            iris_verdict_free(&mut v);
        }
    }
    let match_ms = t1.elapsed().as_secs_f64() * 1000.0;
    println!(
        "FILTER engine=adblock-rust rules={nrules} urls={} blocked={blocked} build_ms={build_ms:.1} match_ms={match_ms:.1} ns_per_url={:.0}",
        urls.len(),
        match_ms * 1e6 / urls.len() as f64
    );
}
