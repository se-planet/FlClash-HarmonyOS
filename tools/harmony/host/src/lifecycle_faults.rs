//! Host test binary only. Neither debug HAPs nor s0-probes export fault commands.
use super::*;
use std::io::{Read, Write};

pub(super) fn panic_with_owner(args: &Value) -> Res<Value> {
    let epoch = field(args, "epoch")?;
    let mut lease = LIVE.lease(epoch, true, false)?;
    lease.owner = Some(Session::controlled(
        epoch,
        false,
        vec![],
        None,
        lease.stop.clone(),
    )?);
    panic!("NC06 synthetic failure with live owner")
}

struct Reply(*mut c_char);

impl Reply {
    fn read(input: &CStr) -> Self {
        let ptr = unsafe { flow_invoke(input.as_ptr()) };
        assert!(!ptr.is_null());
        Self(ptr)
    }

    fn check(&self, code: &str) {
        let raw = unsafe { CStr::from_ptr(self.0) }.to_bytes();
        assert_eq!(
            serde_json::from_slice::<Value>(raw).unwrap(),
            json!({"ok":false,"code":code})
        );
    }
}

impl Drop for Reply {
    fn drop(&mut self) {
        unsafe { flow_free(self.0) }
    }
}

#[test]
fn nc06_invalid_utf8_or_oversize_cannot_dispatch_and_panic_keeps_owner_until_stop() {
    let _exclusive = bridge_budget::FFI.lock().unwrap();
    let epoch = c"c39ca5e326c2414fb3ac1d5048243444";
    let token = epoch.to_str().unwrap();
    let control = |command| unsafe { flow_control(command, epoch.as_ptr(), -1) };
    assert_eq!(control(1), 1);
    for bytes in [
        &b"\xff"[..],
        &b"\xc0\x80"[..],
        &b"\xed\xa0\x80"[..],
        &b"\xe4\xb8"[..],
    ] {
        let mut json = format!(r#"{{"op":"close","epoch":"{token}","text":""#).into_bytes();
        json.extend_from_slice(bytes);
        json.extend_from_slice(b"\"}");
        Reply::read(&CString::new(json).unwrap()).check("json");
        assert_eq!(control(4), lifecycle::RESERVED);
    }
    Reply::read(&CString::new(vec![b' '; 20 * 1024 * 1024 + 1]).unwrap()).check("size");
    assert_eq!(control(4), lifecycle::RESERVED);
    let request = |op: &str| CString::new(json!({"op":op,"epoch":token}).to_string()).unwrap();
    Reply::read(&request("s0.test.panic")).check("panic");
    assert_ne!(control(4), lifecycle::READY);
    assert_ne!(control(4), lifecycle::RELEASED);
    assert!(LIVE.reserve("different").is_err());
    let checked = request("status");
    Reply::read(&checked).check("expired");
    let probe = request("missing");
    let held = (0..16)
        .map(|_| {
            let reply = Reply::read(&probe);
            reply.check("expired");
            reply
        })
        .collect::<Vec<_>>();
    Reply::read(&probe).check("busy");
    assert_eq!(control(3), lifecycle::DRAINING);
    let start = Instant::now();
    while control(4) == lifecycle::DRAINING {
        assert!(start.elapsed() < Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(control(3), lifecycle::RELEASED);
    assert_eq!(control(1), 0);
    drop(held);
    Reply::read(&probe).check("expired");
}

// Only the isolated host driver can request abrupt termination, after it
// observes the actual Concord snapshot over a private child-process pipe.
pub(super) fn external_probe(status: &Value) {
    let Ok(challenge) = std::env::var("FL_NC06_CHILD") else {
        return;
    };
    assert!(std::env::args().any(|word| word == "--exact"));
    assert!(valid_challenge(&challenge));
    let row = json!({"running":status["running"],"seq":status["seq"],
        "faults":status["faults"],"mode":status["mode"]});
    println!("NC06_ATTACHED {row}");
    std::io::stdout().flush().unwrap();
    let mut input = [0u8; 32];
    std::io::stdin().read_exact(&mut input).unwrap();
    assert_eq!(&input, challenge.as_bytes());
    // No panic cleanup, final receipt or user process signal.
    std::process::exit(73)
}

fn valid_challenge(s: &str) -> bool {
    s.len() == 32 && s.bytes().all(|b| b.is_ascii_hexdigit())
}
