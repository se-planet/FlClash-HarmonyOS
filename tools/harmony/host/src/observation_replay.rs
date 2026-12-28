//! NC04 uses a private Concord Hub and an AF_UNIX tunnel with no injected packets or network grant.
use super::*;
use crate::lifecycle::Owner;
use concord_common::{LogLevel, LogRecord};
use std::os::unix::net::UnixDatagram;
use std::sync::atomic::AtomicUsize;

struct Scratch(std::path::PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn hello() -> Value {
    json!({"protocol":{"min":1,"max":1},"client":{"name":"nc04","version":"1"}})
}

fn start() -> (Scratch, Session, UnixDatagram) {
    let dir = std::env::temp_dir().join(format!("fl-nc04-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let home = Scratch(dir);
    let mut owner = Session::open("nc04", false, vec![]).unwrap();
    let text = "proxies:
  - {name: unused, type: socks5, server: 192.0.2.1, port: 1080}
proxy-groups:
  - {name: NC04, type: select, proxies: [REJECT, DIRECT]}
rules:
  - MATCH,REJECT
";
    let (config, _) = profile::prepare(text, &json!({"op":"s0.lifecycle"})).unwrap();
    owner.call("core.hello", hello()).unwrap();
    owner
        .call("core.init", json!({"home":home.0,"sdkInt":26}))
        .unwrap();
    owner
        .call(
            "network.update",
            json!({"dnsServers":[],"interfaceChanged":false}),
        )
        .unwrap();
    let file = home.0.join("config.yaml");
    std::fs::write(&file, config).unwrap();
    owner.call("config.apply", json!({"selection":{}})).unwrap();
    std::fs::remove_file(file).unwrap();
    assert!(!owner.network.protected && owner.network.physical.is_none());
    assert!(owner.network.access.get().is_none() && owner.network.dns.is_empty());
    let rules = owner.engine.rules();
    assert_eq!(rules.len(), 1);
    assert_eq!(
        (rules[0].kind.as_str(), rules[0].target.as_str()),
        ("Match", "REJECT")
    );
    assert!(!rules[0].disabled);
    let (tun, peer) = UnixDatagram::pair().unwrap();
    tun.set_nonblocking(true).unwrap();
    let state = owner.attach(tun.into()).unwrap();
    assert_eq!(state["running"], true);
    assert_eq!(state["faults"], 0);
    assert_eq!(state["picks"]["NC04"], "REJECT");
    (home, owner, peer)
}

#[derive(Default)]
struct Tally {
    accepted: AtomicUsize,
    refused: AtomicUsize,
}

struct Measured(Inbox, Arc<Tally>);
impl Receiver for Measured {
    fn deliver(&mut self, bytes: Vec<u8>) -> bool {
        let accepted = self.0.deliver(bytes);
        let counter = if accepted {
            &self.1.accepted
        } else {
            &self.1.refused
        };
        counter.fetch_add(1, Ordering::Release);
        accepted
    }
}

struct Observer {
    hub: Arc<Hub>,
    id: u64,
    queue: mpsc::Receiver<Vec<u8>>,
    tally: Arc<Tally>,
    seq: u64,
}

impl Drop for Observer {
    fn drop(&mut self) {
        self.hub.close(self.id);
    }
}

#[track_caller]
fn until(mut done: impl FnMut() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(4);
    while !done() {
        assert!(Instant::now() < deadline, "observer timeout");
        std::thread::sleep(Duration::from_millis(1));
    }
}

impl Observer {
    fn open(owner: &Session, capacity: usize) -> Self {
        let hub = owner.hub.clone();
        let (tx, queue) = mpsc::sync_channel(capacity);
        let tally = Arc::new(Tally::default());
        let id = hub.open(Box::new(Measured(Inbox(tx), tally.clone())));
        assert_ne!(id, owner.session);
        let mut view = Self {
            hub,
            id,
            queue,
            tally,
            seq: 0,
        };
        view.call("core.hello", hello());
        view
    }

    fn send(&self, args: Value) {
        assert!(self.hub.send(self.id, args.to_string().as_bytes()));
    }

    fn receive(&self) -> Value {
        let raw = self.queue.recv_timeout(Duration::from_secs(4)).unwrap();
        assert!(raw.len() <= bridge_budget::PAGE);
        serde_json::from_slice(&raw).unwrap()
    }

    fn call(&mut self, method: &str, params: Value) -> Value {
        self.seq += 1;
        self.send(json!({"id":self.seq,"method":method,"params":params}));
        let frame = self.receive();
        assert_eq!(frame["id"], self.seq);
        assert!(
            frame.get("error").is_none(),
            "failed {method} {:?}",
            frame.get("error")
        );
        frame["result"].clone()
    }

    fn watch(&mut self, method: &str) -> Value {
        let mut options = json!({"credit":0,"maxBatchMs":0,"maxBatchBytes":131072});
        if method == "connection.watch" {
            options["counters"] = json!(false)
        }
        if method == "log.watch" {
            options["ignoreLogLevel"] = json!(true);
            options["level"] = json!("error")
        }
        self.call(method, options)
    }

    fn credit(&self, sub: &Value) {
        self.send(json!({"method":"$/credit","params":{"sub":sub,"n":1}}));
    }

    fn event(&self, sub: &Value) -> Value {
        self.credit(sub);
        let mut frame = self.receive();
        assert_eq!(frame["method"], "$/event");
        assert_eq!(frame["params"]["sub"], *sub);
        frame["params"].take()
    }
}

fn message(events: &Events, i: usize) {
    events.publish(CoreEvent::Log(LogRecord {
        level: LogLevel::Error,
        payload: format!("fixture-{i}"),
    }));
}

fn assert_selected(card: &Value, expected: &str) {
    let groups = card["snapshot"]["groups"].as_array().unwrap();
    let selected = groups.iter().find(|g| g["name"] == "NC04").unwrap();
    assert_eq!(selected["now"], expected);
}

fn fill(observer: &mut Observer, bus: &Events) -> Value {
    let channel = observer.watch("log.watch");
    until(|| observer.tally.accepted.load(Ordering::Acquire) == 3);
    for index in 0..2 {
        message(bus, index);
        observer.credit(&channel["sub"]);
        until(|| observer.tally.accepted.load(Ordering::Acquire) == index + 4);
    }
    channel
}

fn follows(session: u64, source: u64, sub: &Value, previous: u64, event: &Value) -> bool {
    session == source
        && event["sub"] == *sub
        && event["seq"] == previous + 1
        && event.get("resync").is_none()
        && event.get("dropped").is_none()
}

#[test]
fn nc04_observation_replay() {
    let (_home, mut owner, _peer) = start();
    let bus = owner.events.clone();
    let baseline = owner.snapshot().unwrap();
    let mut logs = Observer::open(&owner, 2);
    let log = logs.watch("log.watch");
    assert!(log.get("snapshot").is_none());
    for i in 0..1040 {
        message(&bus, i)
    }
    let batch = logs.event(&log["sub"]);
    assert_eq!(batch["seq"], 1);
    assert_eq!(batch["dropped"], 16);
    assert_eq!(batch["data"][0]["text"], "fixture-16");
    let mut received = batch["data"].as_array().unwrap().len();
    while received < 1024 {
        let part = logs.event(&log["sub"]);
        assert!(part.get("dropped").is_none());
        received += part["data"].as_array().unwrap().len();
    }
    assert_eq!(received, 1024);
    assert_eq!(owner.snapshot().unwrap(), baseline);
    drop(logs);
    until(|| bus.bus.subscribers() == 0);

    let mut stream = Observer::open(&owner, 2);
    let watch = stream.watch("connection.watch");
    assert_eq!(watch["snapshot"]["connections"], json!([]));
    let stale = Arc::new(sample());
    bus.publish(CoreEvent::Request(stale.clone()));
    let delta = stream.event(&watch["sub"]);
    assert_eq!(delta["seq"], 1);
    assert_eq!(delta["data"][0]["opened"][0]["id"], stale.seq);
    for _ in 0..8193 {
        bus.publish(CoreEvent::Request(Arc::new(sample())))
    }
    let gap = stream.event(&watch["sub"]);
    assert_eq!(gap["seq"], 2);
    assert_eq!(gap["resync"], true);
    assert!(gap.get("data").is_none());
    assert_eq!(owner.snapshot().unwrap(), baseline);
    drop(stream);
    until(|| bus.bus.subscribers() == 0);
    let mut fresh = Observer::open(&owner, 2);
    let head = fresh.watch("connection.watch");
    assert_eq!(head["snapshot"]["connections"], json!([]));
    let new_row = Arc::new(sample());
    bus.publish(CoreEvent::Request(new_row.clone()));
    let next = fresh.event(&head["sub"]);
    assert_eq!(next["seq"], 1);
    assert_eq!(next["data"][0]["opened"][0]["id"], new_row.seq);
    assert_ne!(stale.seq, new_row.seq);
    bus.publish(CoreEvent::Request(Arc::new(sample())));
    let missing = fresh.event(&head["sub"]);
    bus.publish(CoreEvent::Request(Arc::new(sample())));
    let third = fresh.event(&head["sub"]);
    assert_eq!(missing["seq"], 2);
    assert_eq!(third["seq"], 3);
    let old_session = fresh.id;
    assert!(!follows(fresh.id, old_session, &head["sub"], 1, &third));
    drop(fresh);
    until(|| bus.bus.subscribers() == 0);
    let mut replacement = Observer::open(&owner, 2);
    let rebuilt = replacement.watch("connection.watch");
    assert_eq!(rebuilt["snapshot"]["connections"], json!([]));
    assert!(!follows(
        replacement.id,
        old_session,
        &rebuilt["sub"],
        0,
        &next
    ));
    bus.publish(CoreEvent::Request(Arc::new(sample())));
    let after_gap = replacement.event(&rebuilt["sub"]);
    assert!(follows(
        replacement.id,
        replacement.id,
        &rebuilt["sub"],
        0,
        &after_gap
    ));
    drop(replacement);
    until(|| bus.bus.subscribers() == 0);

    let mut slow = Observer::open(&owner, 2);
    assert_selected(&slow.watch("proxy.watch"), "REJECT");
    let channel = fill(&mut slow, &bus);
    let chosen = owner.pick("NC04", "DIRECT").unwrap();
    assert_eq!(chosen["picks"]["NC04"], "DIRECT");
    assert_eq!(chosen["running"], true);
    message(&bus, 2);
    slow.credit(&channel["sub"]);
    until(|| slow.tally.refused.load(Ordering::Acquire) == 1);
    until(|| bus.bus.subscribers() == 0);
    assert_eq!(slow.queue.try_iter().count(), 2);
    assert_eq!(owner.snapshot().unwrap(), chosen);
    let mut recovered = Observer::open(&owner, 2);
    assert_ne!(recovered.id, slow.id);
    assert_selected(&recovered.watch("proxy.watch"), "DIRECT");
    fill(&mut recovered, &bus);
    assert_eq!(owner.snapshot().unwrap(), chosen);
    assert!(owner.drain());
    assert_eq!(recovered.queue.try_iter().count(), 2);
    assert!(!owner.engine.is_running() && !owner.engine.is_initialized());
    drop(recovered);
    until(|| bus.bus.subscribers() == 0);
    println!(
        "NC04_HUB {}",
        json!({"logOffered":1040,"logReceived":received,"logDropped":batch["dropped"],
        "connectionBurst":8193,"resync":gap["resync"],"newSnapshot":true,"newFirstSeq":next["seq"],
        "observedSeq":[next["seq"],third["seq"]],"discardedSeq":missing["seq"],"wrongSessionRejected":true,
        "recoveredSequence":after_gap["seq"],"connectionSnapshotRows":0,
        "inbox":2,"refused":slow.tally.refused.load(Ordering::Acquire),"independentControl":true,
        "proxyBefore":"REJECT","proxyAfter":"DIRECT","remainedRunning":true,"stopWhileFull":true,"stopDrained":true})
    );
}

#[test]
fn nc04_authorized_page_recovers_only_retained_rows() {
    let mut owner = Session::open("nc04-window", false, vec![]).unwrap();
    let opts = json!({"details":true,"detailToken":"fixture-nc04-token1"});
    let initial = owner.observe(&opts).unwrap();
    assert_eq!(initial["historyCount"], 0);
    let close = |events: &Events| {
        let row = Arc::new(sample());
        events.publish(CoreEvent::Request(row.clone()));
        events.closed(&row);
        row.seq.to_string()
    };
    let mut offered = Vec::new();
    for _ in 0..124 {
        offered.push(close(&owner.events));
    }
    let first = owner.observe(&opts).unwrap();
    assert_eq!(first["historyCount"], 120);
    assert_eq!(first["omitted"], 4);
    assert_eq!(first["gap"], "size");
    let mut old = opts.clone();
    old["offset"] = first["nextOffset"].clone();
    old["pageVersion"] = first["pageVersion"].clone();
    offered.push(close(&owner.events));
    let restart = owner.observe(&opts).unwrap();
    assert_ne!(restart["pageVersion"], old["pageVersion"]);
    let wrong = owner.observe(&old).unwrap();
    assert_eq!(wrong["gap"], "resync");
    assert_eq!(wrong["flows"], json!([]));
    assert_eq!(wrong["history"], json!([]));
    let mut next = old.clone();
    next["offset"] = restart["nextOffset"].clone();
    next["pageVersion"] = restart["pageVersion"].clone();
    let tail = owner.observe(&next).unwrap();
    assert_eq!(tail["pageVersion"], restart["pageVersion"]);
    assert_eq!(tail["nextOffset"], -1);
    assert_eq!(tail["gap"], "size");
    let ids: Vec<_> = [&restart, &tail]
        .iter()
        .flat_map(|page| page["history"].as_array().unwrap())
        .map(|row| row["id"].as_str().unwrap())
        .collect();
    assert_eq!(
        ids,
        offered
            .iter()
            .rev()
            .take(120)
            .map(String::as_str)
            .collect::<Vec<_>>()
    );
    owner.observe(&json!({"details":false})).unwrap();
    let mut late = json!({});
    owner.events.page(&opts, &mut late).unwrap();
    assert_eq!(late["gap"], "privacy");
    assert_eq!(late["history"], json!([]));
    let new = json!({"details":true,"detailToken":"fixture-nc04-token2"});
    let fresh = owner.observe(&new).unwrap();
    assert_eq!(fresh["historyCount"], 0);
    let newest = close(&owner.events);
    let only = owner.observe(&new).unwrap();
    assert_eq!(only["historyCount"], 1);
    assert_eq!(only["history"][0]["id"], newest);
    assert!(owner.drain());
    println!(
        "NC04_PAGE {}",
        json!({"offered":offered.len(),"recovered":ids.len(),"omitted":tail["omitted"],
        "oldPage":wrong["gap"],"retainedGap":tail["gap"],"lateAfterRevoke":late["gap"],
        "priorHistoryOnNewLease":fresh["historyCount"],"afterOneNewClose":only["historyCount"]})
    );
}
