// Presses "Try again" on chats in the Claude desktop app that a usage limit
// stopped, once the account is back under its limits. It goes through the
// macOS Accessibility API: the button is found by its label next to the
// "usage limit" notice and pressed in place, without moving the mouse,
// bringing Claude forward or typing. Needs Accessibility permission.
//
// The app only loads the open chat, so after a limit ran out it also sweeps
// the recent chats in the sidebar, once you've been away for a few minutes:
// it opens each, retries it if it stopped, then goes back to your chat.
//
// shortcut: matches the app's English labels ("Try again", "usage limit");
// a renamed button or another UI language needs new labels here.

use std::sync::Mutex;
use std::time::{Duration, Instant};

/// Labels of the button and of the notice it must sit next to.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
const BUTTON: &str = "try again";
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
const NOTICE: &str = "usage limit";
/// Don't press more often than this, so a retry that hits the limit again
/// can't loop.
const GAP: Duration = Duration::from_secs(5 * 60);
/// The sweep switches chats, so it waits for this long without input.
const IDLE_SECS: f64 = 180.0;
/// How many recent chats in the sidebar the sweep opens.
const SWEEP_CHATS: usize = 15;

#[derive(Clone, Default)]
pub struct Status {
    pub needs_permission: bool,
    /// when it last pressed, and how many
    pub pressed: Option<(Instant, usize)>,
}

static STATUS: Mutex<Option<Status>> = Mutex::new(None);
static LAST_TRY: Mutex<Option<Instant>> = Mutex::new(None);
/// A Claude limit ran out since the last sweep, so stopped chats may be
/// waiting in the sidebar.
static SWEEP_OWED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Called with each Claude reading: true when a limit is at 100%.
pub fn observe_out(out: bool) {
    if out {
        SWEEP_OWED.store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

pub fn status() -> Status {
    STATUS.lock().ok().and_then(|s| s.clone()).unwrap_or_default()
}

fn set(f: impl FnOnce(&mut Status)) {
    if let Ok(mut s) = STATUS.lock() {
        f(s.get_or_insert_with(Default::default));
    }
}

/// Whether a notice's text is the usage-limit stop (not some other error).
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn is_limit_notice(text: &str) -> bool {
    text.to_lowercase().contains(NOTICE)
}

#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub fn is_retry_button(label: &str) -> bool {
    label.trim().eq_ignore_ascii_case(BUTTON)
}

/// Asks macOS for Accessibility permission (shows its prompt the first time).
pub fn ask_permission() {
    let trusted = mac::trusted(true);
    set(|s| s.needs_permission = !trusted);
}

/// One pass, called once the account reads below every limit: press each
/// limit-stopped chat's "Try again". Returns how many were pressed.
pub fn retry_now() -> usize {
    if let Ok(mut last) = LAST_TRY.lock() {
        if last.is_some_and(|t| t.elapsed() < GAP) {
            return 0;
        }
        *last = Some(Instant::now());
    }
    if !mac::trusted(false) {
        set(|s| s.needs_permission = true);
        return 0;
    }
    set(|s| s.needs_permission = false);
    let mut n = mac::press_retries();
    // the other chats, only after a limit ran out and while you're away
    if SWEEP_OWED.load(std::sync::atomic::Ordering::Relaxed)
        && mac::idle_secs() >= IDLE_SECS
        && let Some(swept) = mac::sweep(SWEEP_CHATS, || mac::idle_secs() >= IDLE_SECS)
    {
        n += swept;
        SWEEP_OWED.store(false, std::sync::atomic::Ordering::Relaxed);
    }
    if n > 0 {
        set(|s| s.pressed = Some((Instant::now(), n)));
    }
    n
}

#[cfg(target_os = "macos")]
mod mac {
    use std::ffi::c_void;
    use std::ptr;

    type CFTypeRef = *const c_void;
    type CFStringRef = *const c_void;
    type AXUIElementRef = *const c_void;

    #[link(name = "ApplicationServices", kind = "framework")]
    unsafe extern "C" {
        fn AXUIElementCreateApplication(pid: i32) -> AXUIElementRef;
        fn AXUIElementCopyAttributeValue(el: AXUIElementRef, attr: CFStringRef, value: *mut CFTypeRef) -> i32;
        fn AXUIElementSetAttributeValue(el: AXUIElementRef, attr: CFStringRef, value: CFTypeRef) -> i32;
        fn AXUIElementPerformAction(el: AXUIElementRef, action: CFStringRef) -> i32;
        fn AXIsProcessTrustedWithOptions(options: CFTypeRef) -> bool;
        static kAXTrustedCheckOptionPrompt: CFStringRef;
    }

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFRelease(cf: CFTypeRef);
        fn CFRetain(cf: CFTypeRef) -> CFTypeRef;
        fn CFGetTypeID(cf: CFTypeRef) -> usize;
        fn CFStringGetTypeID() -> usize;
        fn CFArrayGetTypeID() -> usize;
        fn CFArrayGetCount(a: CFTypeRef) -> isize;
        fn CFArrayGetValueAtIndex(a: CFTypeRef, i: isize) -> CFTypeRef;
        fn CFStringCreateWithBytes(alloc: CFTypeRef, bytes: *const u8, len: isize, encoding: u32, external: bool) -> CFStringRef;
        fn CFStringGetCString(s: CFStringRef, buf: *mut u8, size: isize, encoding: u32) -> bool;
        fn CFURLGetTypeID() -> usize;
        fn CFURLGetString(url: CFTypeRef) -> CFStringRef;
        fn CFDictionaryCreate(
            alloc: CFTypeRef,
            keys: *const CFTypeRef,
            values: *const CFTypeRef,
            n: isize,
            kcb: *const c_void,
            vcb: *const c_void,
        ) -> CFTypeRef;
        static kCFBooleanTrue: CFTypeRef;
        static kCFTypeDictionaryKeyCallBacks: c_void;
        static kCFTypeDictionaryValueCallBacks: c_void;
    }

    #[link(name = "CoreGraphics", kind = "framework")]
    unsafe extern "C" {
        fn CGEventSourceSecondsSinceLastEventType(state: i32, event: u32) -> f64;
    }

    const UTF8: u32 = 0x0800_0100;
    /// bounds on the walk, so a huge chat can't stall the thread
    const MAX_NODES: usize = 40_000;
    const MAX_DEPTH: usize = 90;

    /// An owned (+1) CF object, released on drop.
    struct Owned(CFTypeRef);
    impl Drop for Owned {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe { CFRelease(self.0) }
            }
        }
    }

    fn cfstr(s: &str) -> Owned {
        Owned(unsafe { CFStringCreateWithBytes(ptr::null(), s.as_ptr(), s.len() as isize, UTF8, false) })
    }

    fn to_string(v: CFTypeRef) -> Option<String> {
        if v.is_null() {
            return None;
        }
        // links and web areas give a URL, not a string
        if unsafe { CFGetTypeID(v) == CFURLGetTypeID() } {
            return to_string(unsafe { CFURLGetString(v) });
        }
        if unsafe { CFGetTypeID(v) != CFStringGetTypeID() } {
            return None;
        }
        let mut buf = vec![0u8; 8192];
        unsafe { CFStringGetCString(v, buf.as_mut_ptr(), buf.len() as isize, UTF8) }.then(|| {
            let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
            String::from_utf8_lossy(&buf[..end]).into_owned()
        })
    }

    fn attr(el: AXUIElementRef, name: &str) -> Owned {
        let key = cfstr(name);
        let mut out: CFTypeRef = ptr::null();
        unsafe { AXUIElementCopyAttributeValue(el, key.0, &mut out) };
        Owned(out)
    }

    fn text(el: AXUIElementRef, name: &str) -> Option<String> {
        to_string(attr(el, name).0)
    }

    /// The element's children, each retained.
    fn children(el: AXUIElementRef) -> Vec<Owned> {
        let arr = attr(el, "AXChildren");
        if arr.0.is_null() || unsafe { CFGetTypeID(arr.0) != CFArrayGetTypeID() } {
            return vec![];
        }
        let n = unsafe { CFArrayGetCount(arr.0) };
        (0..n).map(|i| Owned(unsafe { CFRetain(CFArrayGetValueAtIndex(arr.0, i)) })).collect()
    }

    pub fn trusted(prompt: bool) -> bool {
        unsafe {
            if !prompt {
                return AXIsProcessTrustedWithOptions(ptr::null());
            }
            let keys = [kAXTrustedCheckOptionPrompt];
            let values = [kCFBooleanTrue];
            let opts = Owned(CFDictionaryCreate(
                ptr::null(),
                keys.as_ptr(),
                values.as_ptr(),
                1,
                &kCFTypeDictionaryKeyCallBacks as *const _,
                &kCFTypeDictionaryValueCallBacks as *const _,
            ));
            AXIsProcessTrustedWithOptions(opts.0)
        }
    }

    /// The Claude desktop app's process, if it's running.
    fn claude_pid() -> Option<i32> {
        let out = std::process::Command::new("/usr/bin/pgrep").args(["-x", "Claude"]).output().ok()?;
        String::from_utf8_lossy(&out.stdout).lines().next()?.trim().parse().ok()
    }

    /// The text in an element's subtree (a few hundred nodes at most).
    fn subtree_text(el: AXUIElementRef) -> String {
        let mut out = String::new();
        let mut stack = vec![Owned(unsafe { CFRetain(el) })];
        let mut seen = 0;
        while let Some(e) = stack.pop() {
            seen += 1;
            if seen > 400 {
                break;
            }
            for name in ["AXValue", "AXTitle", "AXDescription"] {
                if let Some(t) = text(e.0, name) {
                    out.push_str(&t);
                    out.push(' ');
                }
            }
            stack.extend(children(e.0));
        }
        out
    }

    /// Whether the notice sits close to the button: in the subtree of its
    /// parent or one of the next few ancestors.
    fn next_to_limit_notice(button: AXUIElementRef) -> bool {
        let mut el = Owned(unsafe { CFRetain(button) });
        for _ in 0..4 {
            let parent = attr(el.0, "AXParent");
            if parent.0.is_null() {
                return false;
            }
            if super::is_limit_notice(&subtree_text(parent.0)) {
                return true;
            }
            el = parent;
        }
        false
    }

    /// Seconds since the last keyboard or mouse input.
    pub fn idle_secs() -> f64 {
        // HID system state, any input event type
        unsafe { CGEventSourceSecondsSinceLastEventType(1, u32::MAX) }
    }

    /// The Claude app, with its accessibility tree switched on.
    fn claude_app() -> Option<Owned> {
        let pid = claude_pid()?;
        let app = Owned(unsafe { AXUIElementCreateApplication(pid) });
        // Electron only builds its accessibility tree when asked to.
        let key = cfstr("AXManualAccessibility");
        unsafe { AXUIElementSetAttributeValue(app.0, key.0, kCFBooleanTrue) };
        Some(app)
    }

    /// Elements under `root` that `want` picks, in document order. A picked
    /// element's own children aren't searched.
    fn find(root: AXUIElementRef, want: &dyn Fn(AXUIElementRef) -> bool) -> Vec<Owned> {
        let mut stack: Vec<(Owned, usize)> = children(root).into_iter().rev().map(|c| (c, 0)).collect();
        let mut found = vec![];
        let mut seen = 0;
        while let Some((el, depth)) = stack.pop() {
            seen += 1;
            if seen > MAX_NODES {
                break;
            }
            if want(el.0) {
                found.push(el);
                continue;
            }
            if depth < MAX_DEPTH {
                stack.extend(children(el.0).into_iter().rev().map(|c| (c, depth + 1)));
            }
        }
        found
    }

    fn role(el: AXUIElementRef) -> Option<String> {
        text(el, "AXRole")
    }

    fn retry_buttons(root: AXUIElementRef) -> Vec<Owned> {
        find(root, &|el| {
            role(el).as_deref() == Some("AXButton")
                && super::is_retry_button(&text(el, "AXTitle").filter(|t| !t.is_empty()).or_else(|| text(el, "AXDescription")).unwrap_or_default())
        })
    }

    /// Presses the limit-stopped "Try again" buttons under `root`.
    fn press_in(root: AXUIElementRef) -> usize {
        let press = cfstr("AXPress");
        retry_buttons(root).iter().filter(|b| next_to_limit_notice(b.0)).filter(|b| unsafe { AXUIElementPerformAction(b.0, press.0) } == 0).count()
    }

    pub fn press_retries() -> usize {
        claude_app().map(|app| press_in(app.0)).unwrap_or(0)
    }

    /// The chat links in the window's sidebar, top first, by URL.
    fn chat_links(window: AXUIElementRef) -> Vec<(String, Owned)> {
        find(window, &|el| role(el).as_deref() == Some("AXLink") && text(el, "AXURL").is_some_and(|u| u.contains("/chat/")))
            .into_iter()
            .filter_map(|l| Some((text(l.0, "AXURL")?, l)))
            .collect()
    }

    /// The URL of the chat the window shows.
    fn open_url(window: AXUIElementRef) -> Option<String> {
        let area = find(window, &|el| role(el).as_deref() == Some("AXWebArea")).into_iter().next()?;
        text(area.0, "AXURL")
    }

    fn open(window: AXUIElementRef, url: &str) -> bool {
        let press = cfstr("AXPress");
        chat_links(window).into_iter().find(|(u, _)| u == url).is_some_and(|(_, l)| unsafe { AXUIElementPerformAction(l.0, press.0) } == 0)
    }

    /// Opens each of the first `max` chats in the sidebar, retries it if a
    /// limit stopped it, and goes back to the chat that was open. Stops early
    /// when `still_away` turns false. None if there was nothing to sweep.
    pub fn sweep(max: usize, still_away: impl Fn() -> bool) -> Option<usize> {
        let app = claude_app()?;
        let window = attr(app.0, "AXMainWindow");
        if window.0.is_null() {
            return None;
        }
        let home = open_url(window.0);
        let urls: Vec<String> = chat_links(window.0).into_iter().map(|(u, _)| u).take(max).collect();
        if urls.is_empty() {
            return None;
        }
        let mut pressed = 0;
        for url in urls.iter().filter(|u| Some(*u) != home.as_ref()) {
            if !still_away() {
                break;
            }
            if open(window.0, url) {
                // give the chat time to load its messages
                std::thread::sleep(std::time::Duration::from_millis(3000));
                pressed += press_in(window.0);
            }
        }
        if let Some(home) = home {
            open(window.0, &home);
        }
        Some(pressed)
    }
}

#[cfg(not(target_os = "macos"))]
mod mac {
    pub fn trusted(_prompt: bool) -> bool {
        false
    }
    pub fn press_retries() -> usize {
        0
    }
    pub fn idle_secs() -> f64 {
        0.0
    }
    pub fn sweep(_max: usize, _still_away: impl Fn() -> bool) -> Option<usize> {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_try_again_button_beside_a_usage_limit_notice() {
        assert!(is_retry_button("Try again"));
        assert!(is_retry_button(" try again "));
        assert!(!is_retry_button("Try again later"));
        assert!(is_limit_notice("Stopped by a usage limit. You can try again now."));
        assert!(!is_limit_notice("Something went wrong. Try again."));
    }
}
