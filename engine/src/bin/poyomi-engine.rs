//! Command-line front end for the source engine: one JSON request per stdin line, one JSON response per stdout line.
//!
//! With `POYOMI_HOST_STDIO=1`, host operations (network, web views) are not performed by the engine itself but
//! forwarded to the driver: the engine prints `{"host": <request>}` and reads the driver's JSON reply from stdin.
//! This lets tests serve web views with a real browser, the same way the iOS app serves them with WKWebView.
use std::ffi::{CStr, CString, c_char, c_void};
use std::io::{self, BufRead, Write};

unsafe extern "C" {
    fn strdup(value: *const c_char) -> *mut c_char;
}

extern "C" fn stdio_host(input: *const c_char, _context: *mut c_void) -> *mut c_char {
    let request = unsafe { CStr::from_ptr(input) }.to_string_lossy().into_owned();
    let request: serde_json::Value = serde_json::from_str(&request).unwrap_or(serde_json::Value::Null);
    {
        let mut out = io::stdout().lock();
        let _ = writeln!(out, "{}", serde_json::json!({ "host": request }));
        let _ = out.flush();
    }
    let mut reply = String::new();
    if io::stdin().lock().read_line(&mut reply).unwrap_or(0) == 0 {
        reply = r#"{"error":"Host closed"}"#.into();
    }
    let reply = CString::new(reply.trim_end()).unwrap_or_else(|_| CString::new("{}").unwrap());
    unsafe { strdup(reply.as_ptr()) }
}

fn main() {
    let host_stdio = std::env::var("POYOMI_HOST_STDIO").is_ok();
    loop {
        let mut line = String::new();
        if io::stdin().lock().read_line(&mut line).unwrap_or(0) == 0 {
            break;
        }
        let line = line.trim_end().to_owned();
        if line.is_empty() {
            continue;
        }
        let result = std::panic::catch_unwind(|| -> anyhow::Result<serde_json::Value> {
            let input: serde_json::Value = serde_json::from_str(&line)?;
            let callback: Option<poyomi_source_engine::libs::HostCallback> = if host_stdio { Some(stdio_host) } else { None };
            poyomi_source_engine::runtime::request(&input, callback, 0)
        });
        let mut out = match result {
            Ok(Ok(value)) => serde_json::json!({ "result": value }),
            Ok(Err(e)) => serde_json::json!({ "error": e.to_string() }),
            Err(_) => serde_json::json!({ "error": "Runtime panic" }),
        };
        if let Some(challenge) = poyomi_source_engine::runtime::take_challenge() {
            out["challenge"] = serde_json::json!(challenge);
        }
        let mut stdout = io::stdout().lock();
        let _ = writeln!(stdout, "{out}");
        let _ = stdout.flush();
    }
}
