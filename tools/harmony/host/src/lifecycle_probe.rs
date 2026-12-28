use super::*;
use std::os::unix::net::UnixDatagram;

const SAMPLE: &str = "proxies:
  - {name: edge, type: socks5, server: 192.0.2.1, port: 1080}
proxy-groups:
  - {name: Route, type: select, proxies: [edge, DIRECT]}
rules:
  - MATCH,REJECT
";

#[derive(Default)]
struct Record {
    epoch: String,
    entered: bool,
    boundary: &'static str,
    cancelled_before: bool,
    cancelled_after: bool,
    delay_ms: u64,
    copied: bool,
    original_ok: bool,
    handle_claimed: bool,
    late_attach: bool,
    tunnel_stops: u32,
    stop_ack: bool,
    reject_only: bool,
    peer_released: bool,
    shutdowns: u32,
    empty: bool,
}

static RECORD: Mutex<Option<Record>> = Mutex::new(None);

#[derive(Default)]
pub(super) struct Experiment {
    kind: String,
    peer: Option<UnixDatagram>,
    pub(super) live: Option<live_lifecycle::Live>,
}

fn peer_released(peer: &UnixDatagram) -> bool {
    peer.set_nonblocking(true).is_ok()
        && peer.send(&[0]).is_err_and(|err| {
            matches!(
                err.raw_os_error(),
                Some(libc::ECONNREFUSED | libc::ECONNRESET | libc::EPIPE | libc::ENOTCONN)
            )
        })
}

impl Drop for Experiment {
    fn drop(&mut self) {
        if let Some(peer) = self.peer.take() {
            let closed = peer_released(&peer);
            note(|record| record.peer_released = closed);
        }
    }
}

impl Experiment {
    pub(super) fn after_send(&self, method: &'static str, stop: &lifecycle::Stop) {
        if let Some(live) = &self.live {
            return live.after_send(method, stop);
        }
        let seconds = match (self.kind.as_str(), method) {
            ("open5", "config.apply") | ("pick5", "proxy.select") => 5,
            ("open10", "config.apply") | ("pick10", "proxy.select") => 10,
            ("attach16", "tun.start") => 16,
            ("attach16" | "cycle", "tun.stop") => return note(|record| record.tunnel_stops += 1),
            _ => return,
        };
        delay(seconds, method, stop);
    }

    pub(super) fn stopped(&self, ok: bool) {
        if let Some(live) = &self.live {
            live.stopped(ok);
        } else if !self.kind.is_empty() {
            note(|record| record.stop_ack = ok);
        }
    }

    pub(super) fn before_shutdown(&self, stop: &lifecycle::Stop) {
        if let Some(live) = &self.live {
            return live.after_send("shutdown", stop);
        }
        if self.kind.is_empty() {
            return;
        }
        note(|record| record.shutdowns += 1);
        if self.kind == "drain20" {
            delay(20, "shutdown", stop);
        }
    }

    pub(super) fn after_shutdown(&self, empty: bool) {
        if let Some(live) = &self.live {
            return live.drained(empty);
        }
        if !self.kind.is_empty() {
            note(|record| record.empty = empty);
        }
    }
}

fn note(update: impl FnOnce(&mut Record)) {
    if let Ok(mut record) = RECORD.lock()
        && let Some(row) = record.as_mut()
    {
        update(row);
    }
}

fn delay(seconds: u64, method: &'static str, stop: &lifecycle::Stop) {
    note(|row| {
        row.boundary = method;
        row.cancelled_before = stop.check().is_err();
        row.entered = true;
    });
    let start = Instant::now();
    std::thread::sleep(Duration::from_secs(seconds));
    note(|row| {
        row.cancelled_after = stop.check().is_err();
        row.delay_ms = start.elapsed().as_millis() as u64;
    });
}

pub(super) fn dispatch(op: &str, args: &Value) -> Res<Value> {
    let epoch = field(args, "epoch")?;
    if op == "s0.ready" {
        let guard = RECORD.lock().map_err(|_| "lock")?;
        let Some(r) = guard.as_ref().filter(|r| r.epoch == epoch) else {
            return Ok(json!({"entered":false}));
        };
        return Ok(json!({
            "boundary":r.boundary, "delayMs":r.delay_ms,
            "cancelledBefore":r.cancelled_before,"cancelledAfter":r.cancelled_after,
            "entered": r.entered, "copied": r.copied, "originalOk": r.original_ok,
            "shutdowns": r.shutdowns, "empty": r.empty, "handleClaimed": r.handle_claimed,
            "lateAttach": r.late_attach, "tunnelStops": r.tunnel_stops, "peerReleased": r.peer_released,
            "stopAck": r.stop_ack, "rejectOnly": r.reject_only
        }));
    }
    let kind = field(args, "kind")?;
    let cycle = kind == "cycle" && option_env!("FLOW_SCOPE_BATCH").is_none();
    if (!cycle && !live_lifecycle::known_kind(kind))
        || args.as_object().is_none_or(|obj| obj.len() != 4)
        || !field(args, "home")?.ends_with(&format!("/s0-{epoch}"))
    {
        return Err("input");
    }
    let mut lease = LIVE.lease(epoch, true, false)?;
    *RECORD.lock().map_err(|_| "lock")? = Some(Record {
        epoch: epoch.to_owned(),
        ..Record::default()
    });
    let (yaml, _) = profile::prepare(SAMPLE, args)?;
    lease.owner = Some(Session::controlled(
        epoch,
        false,
        vec![],
        None,
        lease.stop.clone(),
    )?);
    let session = lease.owner.as_mut().ok_or("expired")?;
    session.experiment.kind = kind.to_string();
    session.init(field(args, "home")?, &yaml, args, &[])?;
    if cycle {
        reject_only(session)?;
    }
    if kind.starts_with("open") {
        return Err("late");
    }
    lease.initialized = true;
    drop(lease);
    if kind == "drain20" {
        return Ok(json!(true));
    }
    if kind.starts_with("pick") {
        let mut lease = LIVE.lease(epoch, false, false)?;
        let result = lease
            .owner
            .as_mut()
            .ok_or("expired")?
            .pick("Route", "DIRECT");
        lease.stop.check()?;
        return result;
    }
    let (original, peer) = UnixDatagram::pair().map_err(|_| "pair")?;
    original.set_nonblocking(true).map_err(|_| "pair")?;
    LIVE.stage(epoch, || copy_fd(original.as_raw_fd()))?;
    note(|row| row.copied = true);
    let mut lease = LIVE.lease(epoch, false, true)?;
    let owner = lease.owner.as_mut().ok_or("expired")?;
    let result = if let Some(copy) = lease.staged.take() {
        owner.experiment.peer = Some(peer);
        let reply = owner.attach(copy);
        let claimed = owner.tun_sent && owner.control.adopted_fds().is_empty();
        let late = claimed
            && matches!(reply, Err("expired"))
            && owner.engine.is_running()
            && owner.engine.tun_fault().is_none();
        note(|record| {
            record.handle_claimed = claimed;
            record.late_attach = late;
        });
        reply
    } else {
        Err("descriptor")
    };
    note(|row| row.original_ok = original.local_addr().is_ok());
    drop(original);
    lease.stop.check()?;
    result
}

fn reject_only(session: &Session) -> Res<()> {
    let rules = session.engine.rules();
    if rules.len() != 1
        || rules[0].disabled
        || rules[0].kind != "Match"
        || rules[0].target != "REJECT"
        || session.network.protected
        || session.network.physical.is_some()
        || !session.network.dns.is_empty()
        || session.network.access.get().is_some()
    {
        return Err("guard");
    }
    note(|row| row.reject_only = true);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn peer_is_disconnected_only_after_the_last_duplicated_handle_is_closed() {
        let (source, peer) = UnixDatagram::pair().unwrap();
        let copy = copy_fd(source.as_raw_fd()).unwrap();
        drop(source);
        assert!(!peer_released(&peer));
        drop(copy);
        assert!(peer_released(&peer));
    }

    #[test]
    fn a_failed_send_recovers_the_unclaimed_concord_handle() {
        let (source, _peer) = UnixDatagram::pair().unwrap();
        let mut session = Session::open("synthetic", false, vec![]).unwrap();
        session.hub.close(session.session);
        assert_eq!(
            session.attach(copy_fd(source.as_raw_fd()).unwrap()),
            Err("send")
        );
        assert!(session.control.adopted_fds().is_empty());
        assert!(!session.tun_sent);
        assert!(source.local_addr().is_ok());
        assert!(lifecycle::Owner::drain(&mut session));
    }

    #[test]
    fn rejecting_the_rpc_before_hello_leaves_the_handle_for_the_host() {
        let (source, _peer) = UnixDatagram::pair().unwrap();
        let mut session = Session::open("synthetic", false, vec![]).unwrap();
        assert_eq!(
            session.attach(copy_fd(source.as_raw_fd()).unwrap()),
            Err("tun.start")
        );
        assert!(session.control.adopted_fds().is_empty());
        assert!(!session.tun_sent);
        assert!(lifecycle::Owner::drain(&mut session));
        assert!(source.local_addr().is_ok());
    }

    #[test]
    fn a_claimed_handle_must_be_drained_even_if_tun_start_rejects_before_init() {
        let (source, _peer) = UnixDatagram::pair().unwrap();
        let mut session = Session::open("synthetic", false, vec![]).unwrap();
        session
            .call(
                "core.hello",
                json!({"protocol":{"min":1,"max":1},"client":{"name":"slot-test","version":"1"}}),
            )
            .unwrap();
        assert!(copy_fd(-1).is_err());
        assert_eq!(
            session.attach(copy_fd(source.as_raw_fd()).unwrap()),
            Err("tun.start")
        );
        assert!(session.control.adopted_fds().is_empty());
        assert!(session.tun_sent);
        assert!(lifecycle::Owner::drain(&mut session));
        assert!(source.local_addr().is_ok());
    }

    #[test]
    fn repeated_local_cycles_reclaim_every_accepted_duplicate_without_a_physical_network() {
        struct Scratch(std::path::PathBuf);
        impl Drop for Scratch {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        static SLOT: lifecycle::Gate<Session> = lifecycle::Gate::new();
        let parent = std::env::temp_dir().join(format!("fl-retention-{}", std::process::id()));
        std::fs::create_dir(&parent).unwrap();
        let root = Scratch(parent);
        let start = Instant::now();
        for index in 0..105 {
            let epoch = format!("{index:032x}");
            let home = root.0.join(format!("s0-{epoch}"));
            std::fs::create_dir(&home).unwrap();
            let scratch = Scratch(home);
            SLOT.reserve(&epoch).unwrap();
            let mut lease = SLOT.lease(&epoch, true, false).unwrap();
            *RECORD.lock().unwrap() = Some(Record {
                epoch: epoch.clone(),
                ..Record::default()
            });
            let (yaml, _) = profile::prepare(SAMPLE, &json!({"op":"s0.lifecycle"})).unwrap();
            let mut owner =
                Session::controlled(&epoch, false, vec![], None, lease.stop.clone()).unwrap();
            owner.experiment.kind = "cycle".into();
            owner.call("core.hello",json!({"protocol":{"min":1,"max":1},"client":{"name":"local-retention","version":"1"}})).unwrap();
            owner
                .call(
                    "core.init",
                    json!({"home":scratch.0.to_str().unwrap(),"sdkInt":26}),
                )
                .unwrap();
            owner
                .call(
                    "network.update",
                    json!({"dnsServers":[],"interfaceChanged":false}),
                )
                .unwrap();
            let path = scratch.0.join("config.yaml");
            std::fs::write(&path, yaml).unwrap();
            owner.call("config.apply", json!({"selection":{}})).unwrap();
            std::fs::remove_file(path).unwrap();
            assert_eq!(owner.snapshot().unwrap()["running"], false);
            reject_only(&owner).unwrap();
            lease.owner = Some(owner);
            lease.initialized = true;
            drop(lease);
            let (original, peer) = UnixDatagram::pair().unwrap();
            original.set_nonblocking(true).unwrap();
            SLOT.stage(&epoch, || copy_fd(original.as_raw_fd()))
                .unwrap();
            let mut lease = SLOT.lease(&epoch, false, true).unwrap();
            let copy = lease.staged.take().unwrap();
            let owner = lease.owner.as_mut().unwrap();
            owner.experiment.peer = Some(peer);
            let status = owner.attach(copy).unwrap();
            assert!(owner.tun_sent && owner.control.adopted_fds().is_empty());
            assert!(original.local_addr().is_ok());
            assert_eq!(status["running"], true);
            assert_eq!(status["mode"], "rule");
            assert_eq!(status["faults"], 0);
            drop(original);
            drop(lease);
            assert_eq!(SLOT.state(&epoch), lifecycle::READY);
            if index == 0 {
                lifecycle_faults::external_probe(&status);
            }
            assert_eq!(SLOT.stop(&epoch), lifecycle::DRAINING);
            let wait = Instant::now();
            while SLOT.state(&epoch) == lifecycle::DRAINING {
                assert!(wait.elapsed() < Duration::from_secs(5));
                std::thread::sleep(Duration::from_millis(2));
            }
            assert_eq!(SLOT.stop(&epoch), lifecycle::RELEASED);
            assert!(SLOT.reserve(&epoch).is_err());
            let row = dispatch("s0.ready", &json!({"epoch":epoch})).unwrap();
            assert_eq!(row["tunnelStops"], 1);
            assert_eq!(row["shutdowns"], 1);
            for key in ["stopAck", "rejectOnly", "empty", "peerReleased"] {
                assert_eq!(row[key], true, "{key}");
            }
        }
        eprintln!(
            "LOCAL_ONLY_CYCLES warm=5 rounds=100 elapsed_ms={} physical=false",
            start.elapsed().as_millis()
        );
    }
}
