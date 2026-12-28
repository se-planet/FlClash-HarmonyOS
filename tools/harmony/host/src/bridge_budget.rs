use super::*;
use std::io::{self, Write};

const KIB: usize = 1024;
const MIB: usize = 1024 * KIB;
const CONTROL: usize = 64 * KIB;
const INPUT: usize = 20 * MIB;
const EXCHANGE_REQUEST: usize = 2 * PAGE + KIB;
const EXCHANGE_REPLY: usize = 24 * KIB;
const VAULT: usize = 18 * MIB;
pub(super) const PAGE: usize = 256 * KIB;

#[derive(Debug, PartialEq, Eq)]
enum Lane {
    Ordinary(usize),
    Event(String),
    Exchange { large: bool },
    Large(usize),
    Check,
    Stop,
}

impl Lane {
    fn choose(op: &str, request: &Value, bytes: usize) -> Res<Self> {
        if bytes > INPUT {
            return Err("size");
        }
        // A small compressed input may expand to 2 MiB plus base64 or JSON escaping.
        match op {
            "inflate" => return Ok(Self::Large(3 * MIB)),
            "sanitize" | "share-links" => return Ok(Self::Large(12 * MIB + KIB)),
            _ => {}
        }
        if op == "page.exchange" {
            if bytes > EXCHANGE_REQUEST || !(1..=PAGE).contains(&field(request, "text")?.len()) {
                return Err("size");
            }
            return Ok(Self::Exchange {
                large: bytes > CONTROL,
            });
        }
        if op == "seal" && field(request, "text")?.len() > (VAULT - 56) / 2
            || op == "unseal" && field(request, "text")?.len() > VAULT
        {
            return Err("size");
        }
        if bytes > CONTROL {
            return match op {
                #[cfg(any(test, feature = "s0-probes"))]
                "s0.live.preflight" => Ok(Self::Large(CONTROL)),
                "seal" => Ok(Self::Large(VAULT + KIB)),
                "unseal" => Ok(Self::Large(INPUT)),
                "backup.seal" if request["mode"] == "catalog" => Ok(Self::Large(12 * MIB)),
                "backup.open" if request["mode"] == "catalog" => Ok(Self::Large(INPUT)),
                "backup.seal" => Ok(Self::Large(3 * MIB)),
                "backup.open" => Ok(Self::Large(12 * MIB + KIB)),
                "parse" | "lines" | "merged" | "open" | "offline.open" | "script" | "endpoints"
                | "endpoint" | "selftest" => Ok(Self::Large(MIB)),
                _ => Err("size"),
            };
        }
        match op {
            #[cfg(any(test, feature = "s0-probes"))]
            "s0.ready" => Ok(Self::Check),
            #[cfg(any(test, feature = "s0-probes"))]
            "s0.lifecycle" | "s0.live.preflight" | "s0.live.read" => Ok(Self::Ordinary(CONTROL)),
            "close" => Ok(Self::Stop),
            "status" => Ok(Self::Check),
            "page.take" => {
                let token = field(request, "detailToken")?;
                if token.len() != 32 {
                    return Err("input");
                }
                Ok(Self::Event(format!("page:{token}")))
            }
            "observe" => {
                let epoch = field(request, "epoch")?;
                if epoch.len() > 128 {
                    return Err("input");
                }
                Ok(Self::Event(epoch.to_owned()))
            }
            "seal" | "backup.seal" => Ok(Self::Ordinary(bytes * 2 + KIB)),
            "unseal" => Ok(Self::Ordinary(bytes * 3 + KIB)),
            "backup.open" => Ok(Self::Ordinary(bytes * 6 + KIB)),
            "parse" | "lines" | "merged" | "script" => Ok(Self::Ordinary(MIB)),
            _ => Ok(Self::Ordinary(CONTROL)),
        }
    }

    fn reply(&self, result: Res<Value>) -> Res<Value> {
        if matches!(self, Self::Exchange { .. }) {
            let value = result?;
            let text = value.as_str().ok_or("reply")?;
            if !(1..=EXCHANGE_REPLY).contains(&text.len()) {
                return Err("size");
            }
            Ok(value)
        } else {
            result
        }
    }

    fn bytes(&self) -> usize {
        match self {
            Self::Large(n) | Self::Ordinary(n) => *n,
            Self::Event(_) => PAGE,
            Self::Check | Self::Stop | Self::Exchange { .. } => CONTROL,
        }
    }
}

#[derive(Default)]
struct Budget {
    ordinary: usize,
    bytes: usize,
    events: Vec<String>,
    large: bool,
    exchange: bool,
    check: bool,
    stop: bool,
}

impl Budget {
    const fn empty() -> Self {
        Self {
            ordinary: 0,
            bytes: 0,
            events: Vec::new(),
            large: false,
            exchange: false,
            check: false,
            stop: false,
        }
    }

    fn acquire(&mut self, lane: &Lane) -> Res<()> {
        match lane {
            Lane::Ordinary(n) if self.ordinary < 16 && self.bytes + n <= 2 * MIB => {
                self.ordinary += 1;
                self.bytes += n;
            }
            Lane::Event(key) if self.events.len() < 2 && !self.events.contains(key) => {
                self.events.push(key.clone());
            }
            Lane::Large(_) if !self.large => self.large = true,
            Lane::Exchange { large } if !self.exchange => {
                self.acquire(&exchange_budget(*large))?;
                self.exchange = true;
            }
            Lane::Stop if !self.stop => self.stop = true,
            Lane::Check if !self.check => self.check = true,
            _ => return Err("busy"),
        }
        Ok(())
    }

    fn release(&mut self, lane: &Lane) {
        match lane {
            Lane::Ordinary(n) => {
                self.ordinary -= 1;
                self.bytes -= n;
            }
            Lane::Event(key) => self.events.retain(|v| v != key),
            Lane::Large(_) => self.large = false,
            Lane::Exchange { large } => {
                self.release(&exchange_budget(*large));
                self.exchange = false;
            }
            Lane::Stop => self.stop = false,
            Lane::Check => self.check = false,
        }
    }
}

fn exchange_budget(large: bool) -> Lane {
    if large {
        Lane::Large(CONTROL)
    } else {
        Lane::Ordinary(CONTROL)
    }
}

static BUDGET: Mutex<Budget> = Mutex::new(Budget::empty());
static REPLIES: Mutex<Vec<(CString, Permit)>> = Mutex::new(Vec::new());

struct Permit(Lane);

impl Permit {
    fn reserve(lane: Lane) -> Res<Self> {
        BUDGET.lock().map_err(|_| "busy")?.acquire(&lane)?;
        Ok(Self(lane))
    }
}

impl Drop for Permit {
    fn drop(&mut self) {
        BUDGET
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .release(&self.0)
    }
}

struct Bounded {
    buf: Vec<u8>,
    limit: usize,
}

impl Write for Bounded {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let next = self.buf.len().saturating_add(data.len());
        if next > self.limit {
            return Err(io::ErrorKind::InvalidData.into());
        }
        if next + 1 > self.buf.capacity() {
            let capacity = (next + 1)
                .max(self.buf.capacity().saturating_mul(2))
                .max(256)
                .min(self.limit + 1);
            self.buf
                .try_reserve_exact(capacity - self.buf.len())
                .map_err(|_| io::Error::from(io::ErrorKind::OutOfMemory))?;
        }
        self.buf.extend_from_slice(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn encode(result: Res<Value>, limit: usize) -> Res<CString> {
    let mut output = Bounded {
        buf: Vec::new(),
        limit,
    };
    let (prefix, value) = match result {
        Ok(value) => (b"{\"ok\":true,\"data\":" as &[u8], value),
        Err(code) => (b"{\"ok\":false,\"code\":" as &[u8], Value::from(code)),
    };
    output.write_all(prefix).map_err(|_| "size")?;
    serde_json::to_writer(&mut output, &value).map_err(|_| "size")?;
    output.write_all(b"}").map_err(|_| "size")?;
    output.buf.push(0);
    CString::from_vec_with_nul(output.buf).map_err(|_| "json")
}

fn run(bytes: &[u8]) -> Res<*mut c_char> {
    if bytes.len() > INPUT {
        return Err("size");
    }
    let request: Value = serde_json::from_slice(bytes).map_err(|_| "json")?;
    let op = field(&request, "op")?;
    let permit = Permit::reserve(Lane::choose(op, &request, bytes.len())?)?;
    let result = permit.0.reply(dispatch(op, &request));
    let reply = encode(result, permit.0.bytes())?;
    let ptr = reply.as_ptr().cast_mut();
    REPLIES.lock().map_err(|_| "busy")?.push((reply, permit));
    Ok(ptr)
}

pub(super) unsafe fn invoke(input: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if input.is_null() {
            return Err("input");
        }
        // The N-API job owns a NUL-terminated buffer for the entire call.
        run(unsafe { CStr::from_ptr(input) }.to_bytes())
    });
    match result {
        Ok(Ok(ptr)) => return ptr,
        Ok(Err("size")) => c"{\"ok\":false,\"code\":\"size\"}",
        Ok(Err("busy")) => c"{\"ok\":false,\"code\":\"busy\"}",
        Ok(Err("json")) => c"{\"ok\":false,\"code\":\"json\"}",
        Ok(Err(_)) => c"{\"ok\":false,\"code\":\"input\"}",
        Err(_) => c"{\"ok\":false,\"code\":\"panic\"}",
    }
    .as_ptr()
    .cast_mut()
}

pub(super) unsafe fn free(ptr: *mut c_char) {
    let mut replies = REPLIES.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(index) = replies.iter().position(|(text, _)| text.as_ptr() == ptr) {
        let owned = replies.swap_remove(index);
        drop(replies);
        drop(owned);
    }
}

#[cfg(any(test, feature = "s0-probes"))]
pub(super) fn page_size(value: Value) -> Res<usize> {
    Ok(encode(Ok(value), PAGE)?.as_bytes().len())
}

#[cfg(any(test, feature = "s0-probes"))]
pub(super) fn probe() -> Res<Value> {
    static SINGLE: Mutex<()> = Mutex::new(());
    let _single = SINGLE.try_lock().map_err(|_| "busy")?;
    let mut budget = Budget::empty();
    for _ in 0..16 {
        budget.acquire(&Lane::Ordinary(CONTROL))?;
    }
    if budget.acquire(&Lane::Ordinary(1)) != Err("busy") {
        return Err("s0Slots");
    }
    for _ in 0..16 {
        budget.release(&Lane::Ordinary(CONTROL));
    }
    for _ in 0..2 {
        budget.acquire(&Lane::Ordinary(MIB))?;
    }
    budget.acquire(&Lane::Large(INPUT))?;
    let a = Lane::Event("first".into());
    let b = Lane::Event("second".into());
    budget.acquire(&a)?;
    budget.acquire(&b)?;
    for lane in [
        Lane::Ordinary(1),
        Lane::Large(1),
        Lane::Event("first".into()),
        Lane::Event("third".into()),
    ] {
        if budget.acquire(&lane) != Err("busy") {
            return Err("s0Slots");
        }
    }
    budget.acquire(&Lane::Stop)?;
    budget.acquire(&Lane::Check)?;
    let mut reply = observe::page_probe()?;
    let extra = encode(Ok(json!("")), CONTROL)?.as_bytes().len();
    for bound in [CONTROL, PAGE, MIB] {
        let fit = encode(Ok(Value::String("x".repeat(bound - extra))), bound)?;
        if fit.as_bytes().len() != bound
            || encode(Ok(Value::String("x".repeat(bound + 1 - extra))), bound) != Err("size")
        {
            return Err("s0Boundary");
        }
    }
    reply["reservedBytes"] = json!(budget.bytes);
    reply["eventPages"] = json!(budget.events.len());
    reply["stopAndCheck"] = json!(budget.stop && budget.check);
    reply["large"] = json!(budget.large);
    reply["exactBounds"] = json!(true);
    Ok(reply)
}

#[cfg(test)]
pub(super) static FFI: Mutex<()> = Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paired_read_while_status_is_delayed_never_takes_stop_capacity() {
        let input = json!({});
        let operation = "s0.live.preflight";
        assert_eq!(
            Lane::choose(operation, &input, CONTROL),
            Ok(Lane::Ordinary(CONTROL))
        );
        assert_eq!(
            Lane::choose(operation, &input, INPUT),
            Ok(Lane::Large(CONTROL))
        );
        assert_eq!(Lane::choose(operation, &input, INPUT + 1), Err("size"));
        assert_eq!(
            Lane::choose("s0.live.read", &input, CONTROL + 1),
            Err("size")
        );
        let mut budget = Budget::default();
        budget
            .acquire(&Lane::choose(operation, &input, INPUT).unwrap())
            .unwrap();
        budget
            .acquire(&Lane::choose("status", &input, CONTROL).unwrap())
            .unwrap();
        budget
            .acquire(&Lane::choose("s0.live.read", &input, CONTROL).unwrap())
            .unwrap();
        assert_eq!(budget.bytes, CONTROL);
        assert_eq!(budget.acquire(&Lane::Check), Err("busy"));
        budget.acquire(&Lane::Stop).unwrap();
        budget.release(&Lane::Check);
        budget.acquire(&Lane::Check).unwrap();
    }

    struct Reply(*mut c_char);

    impl Reply {
        fn new(value: Value) -> Self {
            let request = CString::new(value.to_string()).unwrap();
            Self(unsafe { flow_invoke(request.as_ptr()) })
        }

        fn code(&self) -> String {
            let text = unsafe { CStr::from_ptr(self.0) }.to_bytes();
            let value: Value = serde_json::from_slice(text).unwrap();
            value["code"].as_str().unwrap_or("").to_owned()
        }
    }

    impl Drop for Reply {
        fn drop(&mut self) {
            unsafe { flow_free(self.0) }
        }
    }

    #[test]
    fn escaped_utf8_request_distinguishes_bridge_limit_from_profile_limit() {
        use sha2::{Digest, Sha256};
        let _lock = FFI.lock().unwrap();
        for (bytes, digest) in [
            (
                INPUT - 1,
                "d84c5fadb4b117c6a285ea55ac97542ae6a765348592298e553c4c42062ea933",
            ),
            (
                INPUT,
                "6abe92810a63f5e916b75765fe79c9785315b0a16deb5bbbe7c8ee3146d97cfe",
            ),
            (
                INPUT + 1,
                "4a23acde46b9c24003f8d18f7b1c805f81473df1b2fcc9c0883dfd261a653302",
            ),
        ] {
            let mut wire =
                serde_json::to_vec(&json!({"op":"parse","text":"# 合成\"\\\n"})).unwrap();
            wire.truncate(wire.len() - 2);
            wire.resize(bytes - 2, b'x');
            wire.extend_from_slice(b"\"}");
            assert_eq!(hex::encode(Sha256::digest(&wire)), digest);
            let result = run(&wire);
            if bytes > INPUT {
                assert_eq!(result, Err("size"));
            } else {
                let reply = Reply(result.unwrap());
                assert_eq!(reply.code(), "size");
            }
            assert!(REPLIES.lock().unwrap().is_empty());
            assert!(!BUDGET.lock().unwrap().large);
        }
    }

    #[test]
    fn unread_ffi_replies_cannot_block_stop_or_resource_verification() {
        let _lock = FFI.lock().unwrap();
        const EPOCH: &CStr = c"82d5140a35b0423ca0037268c608d34c";
        let epoch = EPOCH.to_str().unwrap();
        let control = |cmd| unsafe { flow_control(cmd, EPOCH.as_ptr(), -1) };
        assert_eq!(control(1), 1);
        let plain = || Reply::new(json!({"op":"pick","epoch":epoch}));
        let page = |key: &str| {
            Reply::new(json!({"op":"observe","epoch":key,"details":true,
            "detailToken":"s0-transport-001","offset":100,"pageVersion":1}))
        };
        let bulk = || Reply::new(json!({"op":"parse","text":" ".repeat(CONTROL)}));
        let reserved = |op: &str| Reply::new(json!({"op":op,"epoch":epoch}));
        let mut held = Vec::new();
        for _ in 0..16 {
            let reply = plain();
            assert_eq!(reply.code(), "expired");
            held.push(reply);
        }
        assert_eq!(plain().code(), "busy");
        held.push(bulk());
        assert_eq!(bulk().code(), "busy");
        held.push(page(epoch));
        assert_eq!(page(epoch).code(), "busy");
        held.push(page("other"));
        assert_eq!(page("third").code(), "busy");
        for op in ["status", "close"] {
            let reply = reserved(op);
            assert_eq!(reply.code(), "expired");
            held.push(reply);
            assert_eq!(reserved(op).code(), "busy");
        }
        assert_eq!(REPLIES.lock().unwrap().len(), 21);
        let (tx, rx) = mpsc::channel();
        let stop = std::thread::spawn(move || {
            let signal = control(3);
            let state = control(4);
            tx.send((signal, state)).unwrap();
        });
        let (signal, state) = rx.recv_timeout(Duration::from_secs(1)).unwrap();
        assert_eq!(signal, lifecycle::DRAINING);
        assert!(matches!(state, lifecycle::DRAINING | lifecycle::RELEASED));
        stop.join().unwrap();
        let until = Instant::now() + Duration::from_secs(2);
        while control(4) == lifecycle::DRAINING && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(1));
        }
        assert_eq!(control(4), lifecycle::RELEASED);
        assert_eq!(plain().code(), "busy");
        drop(held);
        assert_eq!(plain().code(), "expired");
        assert_eq!(page(epoch).code(), "expired");
        assert_ne!(bulk().code(), "busy");
        assert!(REPLIES.lock().unwrap().is_empty());
        let budget = BUDGET.lock().unwrap();
        assert_eq!(
            (budget.bytes, budget.ordinary, budget.events.len()),
            (0, 0, 0)
        );
        assert!(!budget.check && !budget.stop && !budget.large);
    }

    #[test]
    fn probe_exercises_actual_envelopes_page_limits_and_resync() {
        let result = probe().unwrap();
        println!("S007_BUDGET {result}");
        assert_eq!(result["rows"], 201);
        assert_eq!(result["limited"], 1);
        assert_eq!(result["reservedBytes"], 2 * MIB);
        assert_eq!(result["eventPages"], 2);
        assert_eq!(result["exactBounds"], true);
        assert_eq!(result["large"], true);
        assert!(result["peakBytes"].as_u64().unwrap() <= (PAGE as u64));
        assert_eq!(result["stopAndCheck"], true);
    }

    #[test]
    fn bounded_encoding_counts_json_escaping_utf8_and_the_complete_envelope() {
        let value = json!({"msg":"汉字\0\n\t\\\"".repeat(4096)});
        let bytes = serde_json::to_vec(&json!({"ok":true,"data":&value})).unwrap();
        assert_eq!(
            encode(Ok(value.clone()), bytes.len()).unwrap().as_bytes(),
            bytes
        );
        assert_eq!(encode(Ok(value), bytes.len() - 1), Err("size"));
        assert_eq!(encode(Ok(json!("x".repeat(PAGE))), PAGE), Err("size"));
        let many = Value::Array((0..100).map(|_| Value::String("中".repeat(900))).collect());
        assert_eq!(encode(Ok(many), PAGE), Err("size"));
    }

    #[test]
    fn event_resync_and_large_transfers_never_take_stop_or_status_capacity() {
        let mut budget = Budget::empty();
        for _ in 0..2 {
            budget.acquire(&Lane::Ordinary(MIB)).unwrap();
        }
        assert_eq!(budget.acquire(&Lane::Ordinary(1)), Err("busy"));
        budget.acquire(&Lane::Large(INPUT)).unwrap();
        assert_eq!(budget.acquire(&Lane::Large(MIB)), Err("busy"));
        for key in ["a", "b"] {
            budget.acquire(&Lane::Event(key.into())).unwrap();
            assert_eq!(budget.acquire(&Lane::Event(key.into())), Err("busy"));
        }
        assert_eq!(budget.acquire(&Lane::Event("c".into())), Err("busy"));
        for lane in [Lane::Stop, Lane::Check] {
            budget.acquire(&lane).unwrap();
            assert_eq!(budget.acquire(&lane), Err("busy"));
            budget.release(&lane);
        }
        for key in ["a", "b"] {
            budget.release(&Lane::Event(key.into()))
        }
        budget.release(&Lane::Large(INPUT));
        for _ in 0..2 {
            budget.release(&Lane::Ordinary(MIB));
        }
        for _ in 0..16 {
            budget.acquire(&Lane::Ordinary(CONTROL)).unwrap();
        }
        assert_eq!(budget.acquire(&Lane::Ordinary(CONTROL)), Err("busy"));
        for _ in 0..16 {
            budget.release(&Lane::Ordinary(CONTROL));
        }
        assert_eq!(
            (budget.ordinary, budget.bytes, budget.events.len()),
            (0, 0, 0)
        );
        assert!(!budget.large && !budget.stop && !budget.check);
    }

    #[test]
    fn pending_lifecycle_calls_leave_probe_and_business_control_available() {
        let mut budget = Budget::empty();
        let args = json!({"text":"sample","epoch":"e1"});
        for op in [
            "s0.lifecycle",
            "s0.lifecycle",
            "s0.ready",
            "pick",
            "seal",
            "unseal",
            "observe",
            "close",
        ] {
            let lane = Lane::choose(op, &args, 1024).unwrap();
            budget.acquire(&lane).unwrap();
            if op == "s0.ready" {
                assert_eq!(lane, Lane::Check);
            }
        }
        assert_eq!(budget.ordinary, 5);
        assert!(budget.bytes < 4 * CONTROL);
    }

    #[test]
    fn page_exchange_counts_utf8_bytes_and_preserves_one_shared_transfer_slot() {
        let request = |text: String| json!({"op":"page.exchange","text":text,"detailToken":"a".repeat(32),"dir":"fixture"});
        let tiny = request("x".to_owned());
        let tiny_lane = Lane::choose("page.exchange", &tiny, CONTROL).unwrap();
        assert_eq!(tiny_lane, Lane::Exchange { large: false });
        let mut exact = request("\"".repeat(PAGE));
        let payload = serde_json::to_vec(&exact).unwrap();
        assert!(payload.len() > CONTROL && payload.len() <= EXCHANGE_REQUEST);
        let large_lane = Lane::choose("page.exchange", &exact, payload.len()).unwrap();
        assert_eq!(large_lane, Lane::Exchange { large: true });
        assert_eq!(
            Lane::choose("page.exchange", &exact, EXCHANGE_REQUEST),
            Ok(Lane::Exchange { large: true })
        );
        assert_eq!(
            Lane::choose("page.exchange", &exact, EXCHANGE_REQUEST + 1),
            Err("size")
        );
        for text in [
            "".to_string(),
            "x".repeat(PAGE + 1),
            "测".repeat(PAGE / 3 + 1),
        ] {
            exact["text"] = json!(text);
            assert_eq!(
                Lane::choose("page.exchange", &exact, EXCHANGE_REQUEST),
                Err("size")
            );
        }
        for lane in [&tiny_lane, &large_lane] {
            let mut budget = Budget::default();
            budget.acquire(lane).unwrap();
            assert_eq!(budget.acquire(&tiny_lane), Err("busy"));
            assert_eq!(budget.acquire(&large_lane), Err("busy"));
            if lane == &large_lane {
                assert_eq!(budget.acquire(&Lane::Large(INPUT)), Err("busy"));
            } else {
                assert_eq!((budget.ordinary, budget.bytes), (1, CONTROL));
            }
            budget.acquire(&Lane::Stop).unwrap();
            budget.acquire(&Lane::Check).unwrap();
            budget.release(lane);
            assert!(!budget.exchange && !budget.large && budget.bytes == 0);
            budget.acquire(&Lane::Large(INPUT)).unwrap();
            assert_eq!(budget.acquire(&large_lane), Err("busy"));
            budget.acquire(&tiny_lane).unwrap();
            assert_eq!(lane.bytes(), CONTROL);
            assert_eq!(lane.reply(Ok(json!("ok"))), Ok(json!("ok")));
            assert!(
                lane.reply(Ok(json!("测".repeat(EXCHANGE_REPLY / 3))))
                    .is_ok()
            );
            assert_eq!(
                lane.reply(Ok(json!("测".repeat(EXCHANGE_REPLY / 3 + 1)))),
                Err("size")
            );
            assert_eq!(lane.reply(Ok(json!(""))), Err("size"));
            assert_eq!(lane.reply(Ok(json!({}))), Err("reply"));
            assert_eq!(lane.reply(Err("privacy")), Err("privacy"));
            assert_eq!(
                encode(
                    lane.reply(Ok(json!("\u{1}".repeat(EXCHANGE_REPLY)))),
                    lane.bytes()
                ),
                Err("size")
            );
        }
    }

    #[test]
    fn control_cannot_borrow_the_large_payload_lane() {
        let args = json!({"epoch":"a"});
        for op in ["close", "observe", "status", "pick", "probe"] {
            assert_eq!(Lane::choose(op, &args, CONTROL + 1), Err("size"));
        }
        assert_eq!(Lane::choose("parse", &args, INPUT), Ok(Lane::Large(MIB)));
        for op in ["inflate", "sanitize", "share-links"] {
            for bytes in [32, CONTROL + 1, 2 * MIB] {
                let lane = Lane::choose(op, &args, bytes).unwrap();
                assert!(matches!(lane, Lane::Large(_)));
                assert!(lane.bytes() >= 3 * MIB);
            }
            assert_eq!(Lane::choose(op, &args, INPUT + 1), Err("size"));
        }
        assert_eq!(Lane::choose("parse", &args, INPUT + 1), Err("size"));
    }

    #[test]
    fn outstanding_result_holds_its_slot_until_c_releases_the_reply() {
        let _lock = FFI.lock().unwrap();
        let args = c"{\"op\":\"observe\",\"epoch\":\"s0-in-flight\"}";
        unsafe {
            let first = invoke(args.as_ptr());
            let blocked = invoke(args.as_ptr());
            assert_eq!(
                CStr::from_ptr(blocked).to_bytes(),
                br#"{"ok":false,"code":"busy"}"#
            );
            free(blocked);
            free(first);
            let retry = invoke(args.as_ptr());
            assert_ne!(retry, blocked);
            free(retry);
            let invalid = invoke(c"\xff".as_ptr());
            assert_eq!(
                CStr::from_ptr(invalid).to_bytes(),
                br#"{"ok":false,"code":"json"}"#
            );
            free(invalid);
        }
    }
}
