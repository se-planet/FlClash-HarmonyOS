use super::*;

const DENY: &str = "endpointScope";
const KIND: Option<&str> = option_env!("FLOW_S003_KIND");
const BATCH: Option<&str> = option_env!("FLOW_SCOPE_BATCH");
static LAST: Mutex<Option<Live>> = Mutex::new(None);

#[derive(Clone)]
pub(super) struct Live {
    epoch: String,
    kind: &'static str,
    trace: Arc<Mutex<Trace>>,
}

#[derive(Default)]
struct Trace {
    duplicate: bool,
    claimed: bool,
    attached: bool,
    submitted: bool,
    late: bool,
    entered: bool,
    left: bool,
    delay_ms: u64,
    stops: u32,
    stop_ack: bool,
    cancelled_before: bool,
    cancelled_after: bool,
    shutdowns: u32,
    empty: bool,
}

pub(super) fn known_kind(kind: &str) -> bool {
    matches!(
        kind,
        "open5" | "open10" | "pick5" | "pick10" | "attach16" | "drain20"
    )
}

fn valid_hex(token: &str, count: usize) -> bool {
    token.len() == count
        && token
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn verify<'a>(
    kind: Option<&'a str>,
    batch: Option<&str>,
    filter: &str,
    args: &Value,
) -> Res<&'a str> {
    let kind = kind.ok_or(DENY)?;
    let batch = batch.ok_or(DENY)?;
    if !known_kind(kind)
        || filter != "onlyA"
        || !valid_hex(batch, 16)
        || args["kind"] != kind
        || args["target"] != batch
    {
        return Err(DENY);
    }
    Ok(kind)
}

fn contract(args: &Value) -> Res<&'static str> {
    verify(
        KIND,
        BATCH,
        option_env!("FLOW_SCOPE_FILTER").unwrap_or("onlyA"),
        args,
    )
}

fn validate(args: &Value) -> Res<()> {
    contract(args)?;
    if args["scope"] != json!({"mode":"only", "bundles":["cn.seplanet.flclash.scopea"]}) {
        return Err(DENY);
    }
    scope_probe::validate_live(args)
}

pub(super) fn guard(op: &str, args: &Value) -> Res<()> {
    if KIND.is_some() {
        match op {
            "open" => validate(args)?,
            "pick" => {
                let kind = contract(args)?;
                let reader = LAST.try_lock().map_err(|_| "busy")?;
                let trial = reader.as_ref().ok_or(DENY)?;
                if !kind.starts_with("pick")
                    || trial.kind != kind
                    || args["epoch"] != trial.epoch
                    || args["group"] != "S06-A"
                    || args["node"] != "DIRECT"
                {
                    return Err(DENY);
                }
                let mut trace = trial.trace.try_lock().map_err(|_| "busy")?;
                if !trace.attached
                    || !trace.claimed
                    || trace.entered
                    || trace.submitted
                    || trace.stops > 0
                {
                    return Err(DENY);
                }
                trace.submitted = true;
            }
            "mode" | "delay" | "probe" | "disconnect" | "offline.open" | "offline.probe"
            | "s0.lifecycle" | "selftest" => return Err(DENY),
            _ => {}
        }
    } else if matches!(op, "open" | "pick")
        && (args.get("kind").is_some() || args.get("target").is_some())
    {
        return Err(DENY);
    }
    Ok(())
}

pub(super) fn dispatch(op: &str, args: &Value) -> Res<Value> {
    let kind = contract(args)?;
    if op == "s0.live.preflight" {
        let text = field(args, "text")?;
        if text.len() > 8192 || args.as_object().is_none_or(|v| v.len() > 20) {
            return Err(DENY);
        }
        let mut open = args.clone();
        open["op"] = json!("open");
        validate(&open)?;
        let (_, info) = profile::prepare(text, &open)?;
        if info["revision"] != args["revision"] {
            return Err("revision");
        }
        return Ok(json!(true));
    }
    let epoch = field(args, "epoch")?;
    let reader = LAST.try_lock().map_err(|_| "busy")?;
    reader.as_ref().ok_or("expired")?.read(epoch, kind)
}

pub(super) fn install(epoch: &str, args: &Value) -> Res<Option<Live>> {
    if KIND.is_none() {
        return Ok(None);
    }
    let kind = contract(args)?;
    if !valid_hex(epoch, 32) || args["epoch"] != epoch {
        return Err(DENY);
    }
    let live = Live {
        epoch: epoch.to_owned(),
        kind,
        trace: Arc::default(),
    };
    *LAST.try_lock().map_err(|_| "busy")? = Some(live.clone());
    Ok(Some(live))
}

impl Live {
    fn read(&self, epoch: &str, kind: &str) -> Res<Value> {
        if self.epoch != epoch || self.kind != kind {
            return Err("expired");
        }
        let t = self.trace.try_lock().map_err(|_| "busy")?;
        Ok(json!({
            "duplicate": t.duplicate, "claimed": t.claimed, "attached": t.attached,
            "late": t.late, "entered": t.entered, "left": t.left, "delayMs": t.delay_ms,
            "cancelledBefore": t.cancelled_before, "cancelledAfter": t.cancelled_after,
            "stopAck": t.stop_ack,
            "stops": t.stops, "shutdowns": t.shutdowns, "empty": t.empty
        }))
    }

    pub(super) fn duplicate(&self, copy: &OwnedFd) -> Res<()> {
        let flags = unsafe { libc::fcntl(copy.as_raw_fd(), libc::F_GETFD) };
        if flags < 0 || flags & libc::FD_CLOEXEC == 0 {
            return Err("descriptor");
        }
        self.trace.lock().map_err(|_| "lock")?.duplicate = true;
        Ok(())
    }

    pub(super) fn claim(&self, success: bool, cancelled: bool) {
        if let Ok(mut trace) = self.trace.lock() {
            trace.claimed = true;
            trace.late = success && cancelled;
        }
    }

    pub(super) fn attached(&self) {
        if let Ok(mut trace) = self.trace.lock() {
            trace.attached = true;
        }
    }

    fn begin(&self, method: &str) -> Option<u64> {
        let mut trace = self.trace.lock().ok()?;
        if method == "tun.stop" {
            trace.stops += 1;
        }
        if method == "shutdown" {
            trace.shutdowns += 1;
        }
        if trace.entered {
            return None;
        }
        let seconds = match (self.kind, method) {
            ("open5", "config.apply") if !trace.duplicate => 5,
            ("open10", "config.apply") if !trace.duplicate => 10,
            ("pick5", "proxy.select") if trace.attached && trace.submitted => 5,
            ("pick10", "proxy.select") if trace.attached && trace.submitted => 10,
            ("attach16", "tun.start") if trace.duplicate => 16,
            ("drain20", "shutdown") if trace.attached => 20,
            _ => return None,
        };
        trace.entered = true;
        Some(seconds)
    }

    pub(super) fn after_send(&self, method: &str, stop: &lifecycle::Stop) {
        let cancelled = stop.check().is_err();
        if let Some(seconds) = self.begin(method) {
            let start = Instant::now();
            std::thread::sleep(Duration::from_secs(seconds));
            let during = stop.check().is_err();
            if let Ok(mut trace) = self.trace.lock() {
                trace.cancelled_before = cancelled;
                trace.cancelled_after = during;
                trace.left = true;
                trace.delay_ms = start.elapsed().as_millis() as u64;
            }
        }
    }

    pub(super) fn stopped(&self, success: bool) {
        if let Ok(mut trace) = self.trace.lock() {
            trace.stop_ack = success;
        }
    }

    pub(super) fn drained(&self, empty: bool) {
        if let Ok(mut trace) = self.trace.lock() {
            trace.empty = empty;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn batch_kind_and_only_a_are_all_required_without_fallback() {
        let args = json!({"kind":"open5","target":"0123456789abcdef"});
        let kind = Some("open5");
        let batch = Some("0123456789abcdef");
        assert_eq!(verify(kind, batch, "onlyA", &args), Ok("open5"));
        for (k, b, f) in [
            (None, batch, "onlyA"),
            (kind, None, "onlyA"),
            (kind, batch, "onlyB"),
            (kind, batch, "exceptA"),
            (kind, Some("0123456789abcdee"), "onlyA"),
            (kind, Some("0123456789abcdeF"), "onlyA"),
            (Some("open10"), batch, "onlyA"),
            (Some("unknown"), batch, "onlyA"),
        ] {
            assert_eq!(verify(k, b, f, &args), Err(DENY));
        }
        if KIND.is_none() {
            assert_eq!(guard("open", &args), Err(DENY));
            assert!(guard("open", &json!({})).is_ok());
            assert_eq!(dispatch("s0.live.preflight", &args), Err(DENY));
        } else {
            for op in [
                "open",
                "mode",
                "pick",
                "delay",
                "probe",
                "disconnect",
                "offline.open",
                "offline.probe",
                "selftest",
                "s0.lifecycle",
            ] {
                assert_eq!(guard(op, &json!({})), Err(DENY));
            }
        }
    }

    #[test]
    fn delay_never_hits_initial_status_or_another_trial() {
        for (kind, method, seconds) in [
            ("open5", "config.apply", 5),
            ("open10", "config.apply", 10),
            ("pick5", "proxy.select", 5),
            ("pick10", "proxy.select", 10),
            ("attach16", "tun.start", 16),
            ("drain20", "shutdown", 20),
        ] {
            let live = Live {
                epoch: "trial".into(),
                kind,
                trace: Arc::default(),
            };
            assert_eq!(live.begin("config.general"), None);
            assert_eq!(live.begin("tun.start"), None);
            let (source, _peer) = std::os::unix::net::UnixDatagram::pair().unwrap();
            let copy = copy_fd(source.as_raw_fd()).unwrap();
            if !kind.starts_with("open") {
                live.duplicate(&copy).unwrap();
                if kind != "attach16" {
                    live.claim(true, false);
                    live.attached();
                    assert_eq!(live.begin("proxy.select"), None);
                    live.trace.lock().unwrap().submitted = true;
                }
            }
            assert_eq!(live.begin(method), Some(seconds));
            assert_eq!(live.begin("config.general"), None);
            assert_eq!(live.begin("tun.start"), None);
            assert_eq!(live.read("earlier", kind), Err("expired"));
            assert_eq!(live.read("trial", "wrong"), Err("expired"));
            let pending = live.read("trial", kind).unwrap();
            assert_eq!(pending["entered"], true);
            assert_eq!(pending["left"], false);
            if kind == "attach16" {
                live.claim(false, true);
                assert_eq!(live.read("trial", kind).unwrap()["late"], false);
                live.claim(true, true);
            }
            if !kind.starts_with("open") {
                assert_eq!(live.begin("tun.stop"), None);
            }
            if method != "shutdown" {
                assert_eq!(live.begin("shutdown"), None);
            }
            live.drained(true);
            let row = live.read("trial", kind).unwrap();
            assert_eq!(row["late"], kind == "attach16");
            assert_eq!(row["stops"], u32::from(!kind.starts_with("open")));
            assert_eq!(row["shutdowns"], 1);
            assert_eq!(row["empty"], true);
            assert!(!row.to_string().contains("trial"));
        }
    }

    #[test]
    fn staged_only_a_preflight_and_local_socket_interruption() {
        use std::os::unix::net::UnixDatagram;
        let Some(kind) = KIND else {
            assert_eq!(dispatch("s0.live.preflight", &json!({})), Err(DENY));
            return;
        };
        let epoch = "00112233445566778899aabbccddeeff";
        let text = scope_probe::test_live_fixture().unwrap();
        let mut args = json!({
            "op":"parse", "text":text, "ipv6":option_env!("FLOW_SCOPE_V6").is_some_and(|v| !v.is_empty()),
            "scope":{"mode":"only","bundles":["cn.seplanet.flclash.scopea"]},
            "custom":[], "muted":[], "fallback":"", "picks":{}, "customDns":false,
            "protected":true, "mode":"rule", "kind":kind, "target":BATCH, "epoch":epoch
        });
        args["revision"] = profile::prepare(&text, &args).unwrap().1["revision"].take();
        args["op"] = json!("s0.live.preflight");
        assert_eq!(
            super::super::dispatch("s0.live.preflight", &args),
            Ok(json!(true))
        );
        for (key, changed) in [
            ("mode", json!("global")),
            ("customDns", json!(true)),
            ("kind", json!("unknown")),
            ("target", json!("wrong")),
            ("scope", json!({"mode":"all","bundles":[]})),
            (
                "scope",
                json!({"mode":"only","bundles":["cn.seplanet.flclash.scopeb"]}),
            ),
            ("text", json!(text.replace("MATCH,REJECT", "MATCH,DIRECT"))),
            ("revision", json!("stale")),
            ("picks", json!({"S06-A":"DIRECT"})),
        ] {
            let mut bad = args.clone();
            bad[key] = changed;
            assert!(dispatch("s0.live.preflight", &bad).is_err(), "bad {key}");
        }
        args["op"] = json!("open");
        guard("open", &args).unwrap();
        let live = install(epoch, &args).unwrap().unwrap();
        let (yaml, _) = profile::prepare(&text, &args).unwrap();
        let home = std::env::temp_dir().join(format!("fl-lifecycle-local-{}", std::process::id()));
        std::fs::create_dir(&home).unwrap();
        struct Scratch(std::path::PathBuf);
        impl Drop for Scratch {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let scratch = Scratch(home);
        static SLOT: lifecycle::Gate<Session> = lifecycle::Gate::new();
        SLOT.reserve(epoch).unwrap();
        let mut lease = SLOT.lease(epoch, true, false).unwrap();
        let mut owner =
            Session::controlled(epoch, false, vec![], None, lease.stop.clone()).unwrap();
        owner.experiment.live = Some(live.clone());
        owner.ipv6 = args["ipv6"] == true;
        owner
            .call(
                "core.hello",
                json!({"protocol":{"min":1,"max":1},"client":{"name":"s003-local","version":"1"}}),
            )
            .unwrap();
        owner
            .call(
                "core.init",
                json!({"home":scratch.0.to_str().unwrap(),"sdkInt":26}),
            )
            .unwrap();
        let path = scratch.0.join("config.yaml");
        std::fs::write(&path, yaml).unwrap();
        let opening = kind.starts_with("open");
        let mut pair = None;
        let worker = if opening {
            lease.owner = Some(owner);
            std::thread::spawn(move || {
                let result = lease
                    .owner
                    .as_mut()
                    .unwrap()
                    .call("config.apply", json!({"selection":{}}));
                std::fs::remove_file(path).unwrap();
                result.map(drop)
            })
        } else {
            owner.call("config.apply", json!({"selection":{}})).unwrap();
            std::fs::remove_file(path).unwrap();
            assert_eq!(owner.snapshot().unwrap()["running"], false);
            lease.owner = Some(owner);
            lease.initialized = true;
            drop(lease);
            let (source, peer) = UnixDatagram::pair().unwrap();
            source.set_nonblocking(true).unwrap();
            SLOT.stage(epoch, || copy_fd(source.as_raw_fd())).unwrap();
            pair = Some((source, peer));
            std::thread::spawn(move || {
                let mut lease = SLOT.lease(epoch, false, true)?;
                let copy = lease.staged.take().unwrap();
                let owner = lease.owner.as_mut().unwrap();
                owner.attach(copy)?;
                if kind == "drain20" {
                    Ok(())
                } else {
                    let command = json!({"op":"pick","epoch":epoch,"kind":kind,"target":BATCH,
                                         "group":"S06-A","node":"DIRECT"});
                    for (key, value) in [
                        ("node", "edge"),
                        ("group", "S06-B"),
                        ("epoch", "old"),
                        ("target", "stale"),
                    ] {
                        let mut wrong = command.clone();
                        wrong[key] = json!(value);
                        assert!(guard("pick", &wrong).is_err());
                    }
                    guard("pick", &command)?;
                    assert!(guard("pick", &command).is_err());
                    owner.pick("S06-A", "DIRECT").map(drop)
                }
            })
        };
        let query = json!({"kind":kind, "target":BATCH, "epoch":epoch});
        let read = || dispatch("s0.live.read", &query).unwrap();
        let start = Instant::now();
        while read()[if kind == "drain20" {
            "attached"
        } else {
            "entered"
        }] != true
        {
            assert!(start.elapsed() < Duration::from_secs(3));
            std::thread::sleep(Duration::from_millis(5));
        }
        let peer = pair.map(|(source, peer)| {
            assert!(source.local_addr().is_ok());
            drop(source);
            peer
        });
        assert_eq!(SLOT.stop("old"), lifecycle::UNKNOWN);
        let stop = Instant::now();
        assert_eq!(SLOT.stop(epoch), lifecycle::DRAINING);
        let signalled = stop.elapsed();
        assert_eq!(SLOT.stop(epoch), lifecycle::DRAINING);
        assert!(SLOT.reserve("next").is_err());
        let mut pending = false;
        while SLOT.state(epoch) == lifecycle::DRAINING {
            if stop.elapsed() >= Duration::from_secs(12) && !pending {
                assert!(SLOT.reserve("next").is_err());
                pending = true;
            }
            assert!(stop.elapsed() < Duration::from_secs(35));
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(SLOT.state(epoch), lifecycle::RELEASED);
        assert_eq!(
            worker.join().unwrap(),
            if kind == "drain20" {
                Ok(())
            } else {
                Err("expired")
            }
        );
        let row = read();
        eprintln!(
            "LOCAL_CONCORD {kind} signal_us={} drained_ms={} pending_12s={pending} {row}",
            signalled.as_micros(),
            stop.elapsed().as_millis()
        );
        for key in ["entered", "left", "empty"] {
            assert_eq!(row[key], true, "{key}");
        }
        assert_eq!(row["late"], kind == "attach16");
        assert_eq!(row["duplicate"], !opening);
        assert_eq!(row["claimed"], !opening);
        assert_eq!(row["attached"], !opening && kind != "attach16");
        assert_eq!(row["stopAck"], !opening);
        assert_eq!(row["cancelledBefore"], kind == "drain20");
        assert_eq!(row["cancelledAfter"], true);
        assert_eq!(row["stops"], u32::from(!opening));
        assert_eq!(row["shutdowns"], 1);
        assert_eq!(pending, matches!(kind, "attach16" | "drain20"));
        if let Some(peer) = peer {
            assert!(matches!(
                peer.send(&[0]).unwrap_err().raw_os_error(),
                Some(libc::ECONNREFUSED | libc::ECONNRESET | libc::EPIPE | libc::ENOTCONN)
            ));
        }
        SLOT.reserve("next").unwrap();
        assert_eq!(SLOT.stop("next"), lifecycle::DRAINING);
    }
}
