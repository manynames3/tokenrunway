// Presses "Try again" on chats in the Claude desktop app that a usage limit
// stopped, once the account is back under its limits. It goes through the
// macOS Accessibility API: the button is found by its label next to the
// "usage limit" notice and pressed in place, without moving the mouse,
// bringing Claude forward or typing. Needs Accessibility permission.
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

#[derive(Clone, Default)]
pub struct Status {
    pub needs_permission: bool,
    /// when it last pressed, and how many
    pub pressed: Option<(Instant, usize)>,
}

static STATUS: Mutex<Option<Status>> = Mutex::new(None);
static LAST_TRY: Mutex<Option<Instant>> = Mutex::new(None);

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
    let n = mac::press_retries();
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
        if v.is_null() || unsafe { CFGetTypeID(v) != CFStringGetTypeID() } {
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

    pub fn press_retries() -> usize {
        let Some(pid) = claude_pid() else { return 0 };
        let app = Owned(unsafe { AXUIElementCreateApplication(pid) });
        // Electron only builds its accessibility tree when asked to.
        let key = cfstr("AXManualAccessibility");
        unsafe { AXUIElementSetAttributeValue(app.0, key.0, kCFBooleanTrue) };
        let mut stack: Vec<(Owned, usize)> = children(app.0).into_iter().map(|c| (c, 0)).collect();
        let mut found = vec![];
        let mut seen = 0;
        while let Some((el, depth)) = stack.pop() {
            seen += 1;
            if seen > MAX_NODES {
                break;
            }
            if text(el.0, "AXRole").as_deref() == Some("AXButton") {
                let label = text(el.0, "AXTitle").filter(|t| !t.is_empty()).or_else(|| text(el.0, "AXDescription")).unwrap_or_default();
                if super::is_retry_button(&label) {
                    found.push(el);
                    continue;
                }
            }
            if depth < MAX_DEPTH {
                stack.extend(children(el.0).into_iter().map(|c| (c, depth + 1)));
            }
        }
        let press = cfstr("AXPress");
        found.iter().filter(|b| next_to_limit_notice(b.0)).filter(|b| unsafe { AXUIElementPerformAction(b.0, press.0) } == 0).count()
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
