// Apple Watch sync: sends the latest limit readings to a small relay (a
// Cloudflare Worker, relay/worker.js) that the watch app reads.
//
// Off until it's switched on from the menu. When on, the Mac holds a random
// 256-bit token and shows an 8-digit code; typing the code on the watch hands
// it the token once. Only percentages, reset times and which service is busy
// leave the Mac: never an account, email or credential.
//
// shortcut: a hosted relay because a free Apple ID can't use iCloud
// (CloudKit); swap to CloudKit once the paid developer account is active.

use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::platform::tray::WallMenu;
use crate::poller::Shared;

const RELAY: &str = "https://tokenrunway-relay.hangi87.workers.dev";
/// The relay's free plan allows 1,000 writes a day; at most one per 2 min
/// stays under it.
const MIN_GAP: Duration = Duration::from_secs(120);
/// Sent even when nothing changed, so the watch can tell the Mac is alive.
const HEARTBEAT: Duration = Duration::from_secs(15 * 60);
/// How long a pairing code works (the relay drops it then too).
const CODE_LIFE: Duration = Duration::from_secs(600);

#[derive(serde::Serialize, serde::Deserialize, Default)]
struct State {
    enabled: bool,
    token: String,
}

fn state_path() -> std::path::PathBuf {
    crate::auth::default_data_dir().join("watch-sync.json")
}

fn load() -> State {
    std::fs::read(state_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

fn random_hex(bytes: usize) -> Option<String> {
    let mut buf = vec![0u8; bytes];
    getrandom::fill(&mut buf).ok()?;
    Some(buf.iter().map(|b| format!("{b:02x}")).collect())
}

fn new_pair_code() -> Option<String> {
    let mut buf = [0u8; 8];
    getrandom::fill(&mut buf).ok()?;
    Some(buf.iter().map(|b| char::from(b'0' + b % 10)).collect())
}

#[derive(Default)]
struct Status {
    on: bool,
    /// the code to type on the watch, and when it was made
    code: Option<(String, Instant)>,
    /// a new code is wanted; the worker thread asks the relay for it
    want_code: bool,
    error: Option<String>,
    /// what was last sent and when, to skip unchanged readings
    sent: Option<(serde_json::Value, Instant)>,
}

static STATUS: Mutex<Option<Status>> = Mutex::new(None);

/// At launch: start the sync thread, which idles while the switch is off.
pub fn init(data: &Shared) {
    if let Ok(mut s) = STATUS.lock() {
        *s = Some(Status { on: load().enabled, ..Default::default() });
    }
    let data = data.clone();
    let _ = std::thread::Builder::new().name("watch-sync".into()).spawn(move || {
        let agent = ureq::Agent::config_builder().timeout_global(Some(Duration::from_secs(15))).build().new_agent();
        loop {
            tick(&agent, &data);
            std::thread::sleep(Duration::from_secs(5));
        }
    });
}

/// The menu's switch. Switching on shows a pairing code right away.
pub fn toggle() {
    let mut st = load();
    st.enabled = !st.enabled;
    if st.enabled && st.token.len() != 64 {
        let Some(t) = random_hex(32) else { return };
        st.token = t;
    }
    crate::web::write_private(&state_path(), &st);
    if let Ok(mut s) = STATUS.lock() {
        let s = s.get_or_insert_with(Default::default);
        *s = Status { on: st.enabled, want_code: st.enabled, ..Default::default() };
    }
}

/// "New watch pairing code": for a second watch, or after the code expired.
pub fn new_code() {
    if let Ok(mut s) = STATUS.lock()
        && let Some(s) = s.as_mut()
    {
        s.want_code = true;
    }
}

pub fn menu() -> WallMenu {
    let Ok(s) = STATUS.lock() else { return Default::default() };
    let Some(s) = s.as_ref().filter(|s| s.on) else { return Default::default() };
    let mut lines = vec![];
    match &s.code {
        Some((code, made)) if made.elapsed() < CODE_LIFE => {
            let left = (CODE_LIFE - made.elapsed()).as_secs().div_ceil(60);
            lines.push(format!("Pairing code {} {} · {left} min left", &code[..4], &code[4..]));
        }
        _ if s.want_code => lines.push("Getting a pairing code…".into()),
        _ => {}
    }
    if let Some(e) = &s.error {
        lines.push(e.clone());
    } else if let Some((_, at)) = &s.sent {
        lines.push(format!("Sent {} ago", crate::format::countdown(at.elapsed().as_millis() as i64)));
    }
    WallMenu { on: true, lines, link: None }
}

/// One pass of the sync thread: make a code if one is wanted, then send the
/// readings if they changed (or the heartbeat is due).
fn tick(agent: &ureq::Agent, data: &Shared) {
    let token = load().token;
    let (want_code, last) = {
        let Ok(s) = STATUS.lock() else { return };
        let Some(s) = s.as_ref().filter(|s| s.on) else { return };
        (s.want_code, s.sent.clone())
    };
    if token.len() != 64 {
        return;
    }
    if want_code && let Some(code) = new_pair_code() {
        let res = agent.post(format!("{RELAY}/pair")).header("Authorization", format!("Bearer {token}")).send_json(serde_json::json!({ "code": code }));
        set(|s| {
            s.want_code = false;
            match res {
                Ok(_) => {
                    s.code = Some((code.clone(), Instant::now()));
                    s.error = None;
                }
                Err(e) => s.error = Some(format!("Watch sync: couldn't reach the relay ({e})")),
            }
        });
        // the menu closes on the click that asked for it, so the code also
        // comes as a notification instead of waiting for the menu to reopen
        let body = match STATUS.lock().ok().and_then(|s| s.as_ref()?.error.clone()) {
            None => format!("Type {} {} into TokenRunway on your watch, iPhone or iPad. It works for 10 minutes.", &code[..4], &code[4..]),
            Some(e) => e,
        };
        crate::alerts::send(&crate::alerts::Note { title: "Pairing code".into(), body, sound: false });
    }
    let Some(snap) = data.lock().ok().filter(|s| s.loaded).map(|s| crate::web::watch_snapshot(&s, crate::usage::now_ms())) else { return };
    if !due(last.as_ref().map(|(v, at)| (v == &snap, at.elapsed()))) {
        return;
    }
    let mut body = snap.clone();
    body["updated_at"] = crate::usage::now_ms().into();
    let res = agent.put(format!("{RELAY}/snapshot")).header("Authorization", format!("Bearer {token}")).send_json(&body);
    set(|s| match res {
        Ok(_) => {
            s.sent = Some((snap, Instant::now()));
            s.error = None;
        }
        Err(e) => s.error = Some(format!("Watch sync: couldn't send ({e})")),
    });
}

/// Whether to send now, given (unchanged since last send, time since it).
fn due(last: Option<(bool, Duration)>) -> bool {
    match last {
        None => true,
        Some((same, ago)) => ago >= HEARTBEAT || (!same && ago >= MIN_GAP),
    }
}

fn set(f: impl FnOnce(&mut Status)) {
    if let Ok(mut s) = STATUS.lock()
        && let Some(s) = s.as_mut()
    {
        f(s);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sends_changes_at_most_every_two_minutes_and_a_heartbeat() {
        assert!(due(None));
        assert!(!due(Some((false, Duration::from_secs(60)))));
        assert!(due(Some((false, MIN_GAP))));
        assert!(!due(Some((true, Duration::from_secs(600)))));
        assert!(due(Some((true, HEARTBEAT))));
    }

    #[test]
    fn codes_and_tokens_have_the_relays_shape() {
        let c = new_pair_code().unwrap();
        assert!(c.len() == 8 && c.bytes().all(|b| b.is_ascii_digit()));
        let t = random_hex(32).unwrap();
        assert!(t.len() == 64 && t.bytes().all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase()));
    }
}
