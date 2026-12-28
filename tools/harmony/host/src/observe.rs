use super::*;
use concord_common::{ConnRecord, CoreEvent, EventSink, FailureKind};
use std::collections::{BTreeMap, VecDeque};
use std::sync::Weak;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

fn stamp(time: SystemTime) -> u64 {
    time.duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

/// Expose only a stable failure category to the UI. The underlying error text
/// can contain a node hostname, address or authentication material, so it must
/// never cross the observation bridge.
fn failure_kind(record: &ConnRecord) -> &'static str {
    match record.failure.get().map(|failure| failure.kind) {
        Some(FailureKind::Timeout) => "timeout",
        Some(FailureKind::Refused) => "refused",
        Some(FailureKind::Unreachable) => "unreachable",
        Some(FailureKind::Dns) => "dns",
        Some(FailureKind::Handshake) => "handshake",
        Some(FailureKind::Other) => "other",
        None => "",
    }
}

fn flow(r: &ConnRecord) -> Value {
    let meta = &r.meta;
    let host = if meta.host.is_empty() {
        &meta.sniff_host
    } else {
        &meta.host
    };
    json!({
        "id":r.seq.to_string(), "start":stamp(r.start),
        "end":r.end().map_or(0, |e| stamp(e.at)),
        "network":format!("{:?}",meta.network).to_uppercase(),
        "host":host.to_string(), "source":meta.src.to_string(),
        "ip":meta.dst_ip.map(|v| v.to_string()).unwrap_or_default(), "port":meta.dst_port,
        "chain":r.chains.iter().rev().map(|v| v.as_ref()).collect::<Vec<_>>().join(" → "),
        "exit":r.chains.first().map_or("", |v| v.as_ref()),
        "rule":r.rule.as_ref(), "payload":r.rule_payload.as_ref(),
        "line":r.rule_index.map_or(0, |n| u64::from(n)+1), "failed":r.failure.get().is_some(),
        "failureKind":failure_kind(r),
        "upload":r.upload.load(Ordering::Relaxed), "download":r.download.load(Ordering::Relaxed)
    })
}

const HISTORY: usize = 120;
const MAX_TRACKED: usize = 1000;
const ACTIVE_BYTES: usize = 1024 * 1024;
const ROW_BYTES: usize = 16 * 1024;
const HISTORY_BYTES: usize = bridge_budget::PAGE / 3;
const PAGE_BYTES: usize = bridge_budget::PAGE - 1024;
const LEASE: Duration = Duration::from_secs(4);

#[derive(Clone)]
enum Item {
    Current(Weak<ConnRecord>),
    Limited(u64),
    Closed(Arc<Value>),
}

impl Item {
    fn materialize(&self) -> Option<Value> {
        match self {
            Self::Current(record) => record.upgrade().map(|record| flow(&record)),
            Self::Limited(slot) => Some(masked(*slot)),
            Self::Closed(value) => Some((**value).clone()),
        }
    }
}

fn masked(slot: u64) -> Value {
    json!({"limited":true,"id":format!("limited-{slot}"),"start":0,"end":0,
        "network":"","host":"","source":"","ip":"","port":0,
        "chain":"","exit":"","rule":"","payload":"","line":0,"failed":false,
        "failureKind":"","upload":0,"download":0})
}

fn version() -> u64 {
    static VERSION: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    1 + (VERSION.fetch_add(1, Ordering::Relaxed) & ((1 << 52) - 1))
}

struct Tracked {
    item: Item,
    bytes: usize,
}

#[derive(Default)]
struct Baseline {
    version: u64,
    highest: u64,
    tracked: usize,
    omitted: usize,
    history: Vec<(usize, Arc<Value>)>,
    closed: Vec<u64>,
    closed_bytes: usize,
}

#[derive(Default)]
struct Capture {
    token: String,
    until: Option<Instant>,
    active: BTreeMap<u64, Tracked>,
    active_bytes: usize,
    history: VecDeque<(usize, Arc<Value>)>,
    history_bytes: usize,
    omitted: usize,
    limited: u64,
    revision: u64,
    baseline: Baseline,
}

fn charge(record: &ConnRecord) -> Option<usize> {
    let mut bytes = 512usize;
    let mut include = |text: &str| {
        if text.len() > ROW_BYTES - bytes {
            return None;
        }
        for ch in text.bytes() {
            bytes += match ch {
                0..=31 => 6,
                b'"' | b'\\' => 2,
                _ => 1,
            };
            if bytes > ROW_BYTES {
                return None;
            }
        }
        Some(())
    };
    include(if record.meta.host.is_empty() {
        &record.meta.sniff_host
    } else {
        &record.meta.host
    })?;
    include(&record.rule)?;
    include(&record.rule_payload)?;
    if let Some(exit) = record.chains.first() {
        include(exit)?;
    }
    for item in &record.chains {
        include(item)?;
        include(" → ")?;
    }
    Some(bytes)
}

impl Capture {
    fn invalidate(&mut self) {
        for seq in self.baseline.closed.drain(..) {
            self.active.remove(&seq);
        }
        self.baseline = Baseline::default();
    }

    fn tracked(&self) -> usize {
        self.active.len() - self.baseline.closed.len()
    }

    fn opened(&mut self, record: &Arc<ConnRecord>) {
        if self.active.contains_key(&record.seq) {
            return;
        }
        self.revision = version();
        if record.seq <= self.baseline.highest {
            self.invalidate();
        }
        if self.tracked() >= MAX_TRACKED {
            self.omitted = self.omitted.saturating_add(1);
            return;
        }
        let row = match charge(record) {
            Some(bytes) => Tracked {
                item: Item::Current(Arc::downgrade(record)),
                bytes,
            },
            None => {
                self.omitted = self.omitted.saturating_add(1);
                self.limited += 1;
                Tracked {
                    item: Item::Limited(self.limited),
                    bytes: 512,
                }
            }
        };
        if self.active_bytes + row.bytes > ACTIVE_BYTES {
            self.omitted = self.omitted.saturating_add(1);
            return;
        }
        self.active_bytes += row.bytes;
        self.active.insert(record.seq, row);
    }

    fn closed(&mut self, record: &ConnRecord) {
        let Some(row) = self.active.remove(&record.seq) else {
            return;
        };
        let value = match &row.item {
            Item::Closed(_) => {
                self.active.insert(record.seq, row);
                return;
            }
            Item::Limited(slot) => masked(*slot),
            Item::Current(_) => flow(record),
        };
        let shared = Arc::new(value);
        self.revision = version();
        self.active_bytes -= row.bytes;
        if self.baseline.version > 0 && record.seq <= self.baseline.highest {
            if self.baseline.closed.len() >= HISTORY
                || self.baseline.closed_bytes + row.bytes > HISTORY_BYTES
            {
                self.invalidate();
            } else {
                self.baseline.closed.push(record.seq);
                self.baseline.closed_bytes += row.bytes;
                self.active.insert(
                    record.seq,
                    Tracked {
                        item: Item::Closed(shared.clone()),
                        bytes: row.bytes,
                    },
                );
            }
        }
        while self.history.len() >= HISTORY || self.history_bytes + row.bytes > HISTORY_BYTES {
            if let Some((bytes, _)) = self.history.pop_back() {
                self.history_bytes -= bytes;
                self.omitted = self.omitted.saturating_add(1);
            } else {
                return;
            }
        }
        self.history.push_front((row.bytes, shared));
        self.history_bytes += row.bytes;
    }

    fn can_disconnect(&self, seq: u64) -> bool {
        self.until.is_some_and(|until| Instant::now() < until)
            && self
                .active
                .get(&seq)
                .is_some_and(|r| matches!(r.item, Item::Current(_)))
    }

    fn continuation(&self, offset: usize, requested: Option<u64>) -> bool {
        self.baseline.version != 0
            && requested == Some(self.baseline.version)
            && offset < self.baseline.tracked + self.baseline.history.len()
    }

    fn window(&mut self, offset: usize, requested: Option<u64>) -> Option<Window> {
        if offset == 0 {
            if self.baseline.version == 0 || self.baseline.version != self.revision {
                self.invalidate();
                self.revision = version();
                self.baseline = Baseline {
                    version: self.revision,
                    highest: self.active.keys().next_back().copied().unwrap_or_default(),
                    tracked: self.active.len(),
                    omitted: self.omitted,
                    history: self.history.iter().cloned().collect(),
                    ..Default::default()
                };
            }
        } else if !self.continuation(offset, requested) {
            return None;
        }
        let base = &self.baseline;
        let mut left = PAGE_BYTES;
        let mut rows = Vec::new();
        if offset < base.tracked {
            for item in self
                .active
                .range(..=base.highest)
                .rev()
                .skip(offset)
                .take(100)
                .map(|(_, v)| v)
            {
                let Some(rest) = left.checked_sub(item.bytes) else {
                    break;
                };
                rows.push(item.item.clone());
                left = rest;
            }
        }
        let mut history = Vec::new();
        if offset + rows.len() >= base.tracked {
            for (bytes, value) in base
                .history
                .iter()
                .skip(offset.saturating_sub(base.tracked))
                .take(100 - rows.len())
            {
                let Some(rest) = left.checked_sub(*bytes) else {
                    break;
                };
                history.push(value.clone());
                left = rest;
            }
        }
        Some(Window {
            rows,
            history,
            tracked: base.tracked,
            history_count: base.history.len(),
            omitted: base.omitted,
            version: base.version,
            current: self.tracked(),
        })
    }

    #[cfg(test)]
    fn visit(&mut self, offset: usize) -> Window {
        self.window(offset, Some(self.baseline.version)).unwrap()
    }
}

struct Window {
    rows: Vec<Item>,
    history: Vec<Arc<Value>>,
    tracked: usize,
    history_count: usize,
    omitted: usize,
    version: u64,
    current: usize,
}

fn reset(view: &mut Value, details: bool, gap: &str) {
    view["flows"] = json!([]);
    view["history"] = json!([]);
    view["details"] = json!(details);
    view["tracked"] = json!(0);
    view["historyCount"] = json!(0);
    view["omitted"] = json!(0);
    view["gap"] = json!(gap);
    view["nextOffset"] = json!(-1);
    view["pageVersion"] = json!(0);
}

impl Window {
    fn append(self, view: &mut Value, offset: usize) {
        let count = view["count"].as_u64().unwrap_or(0) as usize;
        let next = offset + self.rows.len() + self.history.len();
        let total = self.tracked + self.history_count;
        let Some(rows): Option<Vec<_>> = self.rows.iter().map(Item::materialize).collect() else {
            reset(view, true, "resync");
            return;
        };
        let gap = if self.omitted > 0 {
            "size"
        } else if count != self.current {
            "resync"
        } else {
            ""
        };
        view["details"] = json!(true);
        view["gap"] = json!(gap);
        view["omitted"] = json!(self.omitted);
        view["tracked"] = json!(self.tracked);
        view["historyCount"] = json!(self.history_count);
        view["pageVersion"] = json!(self.version);
        view["nextOffset"] = if next < total && next > offset {
            json!(next)
        } else {
            json!(-1)
        };
        view["flows"] = Value::Array(rows);
        view["history"] = Value::Array(self.history.into_iter().map(|v| (*v).clone()).collect());
    }
}

fn page_offset(args: &Value) -> Res<usize> {
    match args.get("offset") {
        None => Ok(0),
        Some(value) => value
            .as_u64()
            .filter(|n| *n < (MAX_TRACKED + HISTORY) as u64)
            .map(|n| n as usize)
            .ok_or("input"),
    }
}

pub struct Events {
    #[cfg(any(test, feature = "s0-probes"))]
    pub(super) scope: std::sync::OnceLock<Arc<scope_probe::Trial>>,
    bus: Arc<EventBus>,
    capture: Mutex<Capture>,
    collecting: AtomicU64,
    timer: AtomicBool,
}

impl Events {
    pub fn new(bus: Arc<EventBus>) -> Arc<Self> {
        Arc::new(Self {
            #[cfg(any(test, feature = "s0-probes"))]
            scope: std::sync::OnceLock::new(),
            bus,
            capture: Mutex::new(Capture::default()),
            collecting: AtomicU64::new(0),
            timer: AtomicBool::new(false),
        })
    }

    fn retire(&self, capture: &mut Capture) {
        self.collecting.store(0, Ordering::Release);
        *capture = Capture::default();
    }

    fn update(&self, generation: u64, action: impl FnOnce(&mut Capture)) {
        // An event that waited for a previous lease's lock cannot enter its successor.
        if generation != 0
            && let Ok(mut capture) = self.capture.lock()
            && self.collecting.load(Ordering::Acquire) == generation
        {
            if capture.until.is_some_and(|until| Instant::now() < until) {
                action(&mut capture);
            } else {
                self.retire(&mut capture);
            }
        }
    }

    fn authorize(self: &Arc<Self>, args: &Value, runtime: &Runtime) -> Res<()> {
        #[cfg(any(test, feature = "s0-probes"))]
        if self.scope.get().is_some() {
            return Ok(());
        }
        let token = args["detailToken"].as_str().filter(|token| {
            args["details"] == true
                && (16..=64).contains(&token.len())
                && token
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
        });
        let mut capture = self.capture.lock().map_err(|_| "lock")?;
        let Some(token) = token else {
            self.retire(&mut capture);
            return Ok(());
        };
        let offset = page_offset(args)?;
        if offset == 0 && args.get("pageVersion").is_some_and(|v| v.as_u64() != Some(0)) {
            return Err("input");
        }
        let now = Instant::now();
        if capture.until.is_some_and(|until| now >= until) {
            self.retire(&mut capture);
        }
        if offset > 0 {
            // A continuation may renew a matching live baseline, never create or replace one.
            if capture.token != token || !capture.continuation(offset, args["pageVersion"].as_u64()) {
                return Ok(());
            }
        } else {
            if capture.token != token {
                self.retire(&mut capture);
                capture.token = token.to_string();
                self.collecting.store(version(), Ordering::Release);
            }
        }
        capture.until = Some(now + LEASE);
        if !self.timer.swap(true, Ordering::AcqRel) {
            runtime.spawn(expire(Arc::downgrade(self)));
        }
        Ok(())
    }

    fn page(&self, args: &Value, view: &mut Value) -> Res<()> {
        reset(view, false, "");
        if args["details"] != true {
            return Ok(());
        }
        let offset = page_offset(args)?;
        let mut capture = self.capture.lock().map_err(|_| "lock")?;
        if capture.until.is_none_or(|until| Instant::now() >= until) {
            self.retire(&mut capture);
        }
        if capture.token.is_empty() || args["detailToken"].as_str() != Some(capture.token.as_str())
        {
            view["gap"] = json!("privacy");
            return Ok(());
        }
        let Some(page) = capture.window(offset, args["pageVersion"].as_u64()) else {
            reset(view, true, "resync");
            return Ok(());
        };
        let generation = page.version;
        drop(capture);
        page.append(view, offset);
        let capture = self.capture.lock().map_err(|_| "lock")?;
        if capture.token.is_empty()
            || args["detailToken"].as_str() != Some(capture.token.as_str())
            || capture.until.is_none_or(|until| Instant::now() >= until)
        {
            reset(view, false, "privacy");
        } else if capture.baseline.version != generation {
            reset(view, true, "resync");
        }
        Ok(())
    }

    #[cfg(test)]
    fn observe(self: &Arc<Self>, args: &Value, view: &mut Value, runtime: &Runtime) -> Res<()> {
        self.authorize(args, runtime)?;
        self.page(args, view)
    }
}

async fn expire(source: Weak<Events>) {
    loop {
        let until = {
            let Some(events) = source.upgrade() else {
                return;
            };
            let Ok(mut capture) = events.capture.lock() else {
                return;
            };
            let Some(until) = capture.until.filter(|&until| Instant::now() < until) else {
                events.retire(&mut capture);
                events.timer.store(false, Ordering::Release);
                return;
            };
            until
        };
        tokio::time::sleep_until(until.into()).await;
    }
}

impl EventSink for Events {
    fn enabled(&self) -> bool {
        #[cfg(any(test, feature = "s0-probes"))]
        if self.scope.get().is_some_and(|t| t.enabled()) {
            return true;
        }
        self.bus.enabled() || self.collecting.load(Ordering::Acquire) != 0
    }
    fn wants_connection_counters(&self) -> bool {
        self.bus.wants_connection_counters()
    }
    fn wants_dns(&self) -> bool {
        self.bus.wants_dns()
    }
    fn publish(&self, event: CoreEvent) {
        if let CoreEvent::Request(record) = &event {
            let generation = self.collecting.load(Ordering::Acquire);
            #[cfg(any(test, feature = "s0-probes"))]
            if let Some(trial) = self.scope.get() {
                trial.request(record);
            }
            self.update(generation, |capture| capture.opened(record));
        }
        self.bus.publish(event)
    }
    fn closed(&self, record: &ConnRecord) {
        let generation = self.collecting.load(Ordering::Acquire);
        self.bus.closed(record);
        self.update(generation, |capture| capture.closed(record));
    }
}

impl Session {
    pub fn observe(&mut self, args: &Value) -> Res<Value> {
        self.events.authorize(args, &self.runtime)?;
        let (up, down) = self.engine.traffic_now(false);
        let (proxy_tx, proxy_rx) = self.engine.traffic_total(true);
        let (tx, rx) = self.engine.traffic_total(false);
        let mut view = json!({"version":1,"up":up,"down":down,"tx":tx,"rx":rx,
            "proxyTx":proxy_tx,"proxyRx":proxy_rx,"count":0,"rss":0});
        if args["memory"] == true
            && let Ok(stats) = self.call("core.stats", json!({}))
        {
            view["rss"] = json!(stats["rss"].as_u64().unwrap_or(0));
        }
        view["count"] = json!(self.engine.connection_count());
        self.events.page(args, &mut view)?;
        Ok(view)
    }

    pub fn disconnect(&mut self, args: &Value) -> Res<Value> {
        let target = field(args, "target")?;
        if target == "history" {
            let mut capture = self.events.capture.lock().map_err(|_| "lock")?;
            capture.invalidate();
            capture.history.clear();
            capture.history_bytes = 0;
            capture.omitted = 0;
        } else if target == "all" {
            self.engine.close_all_connections();
        } else {
            let seq = target.parse::<u64>().map_err(|_| "input")?;
            if !self
                .events
                .capture
                .lock()
                .map_err(|_| "lock")?
                .can_disconnect(seq)
            {
                return Err("expired");
            }
            self.engine.connection_id(seq).ok_or("expired")?;
            self.engine.close_connections_by_seq(&[seq]);
        }
        Ok(json!(true))
    }
}

// A cold website probe may need two TLS handshakes.
const SITE_TIMEOUT_MS: u64 = 8_000;

// A missing value is a legacy request. Do not let an untrusted command
// enlarge the probe window or alter the separate website/service policies.
fn probe_timeout(kind: &str, args: &Value) -> Res<u64> {
    match kind {
        "site" => Ok(SITE_TIMEOUT_MS),
        "service" => Ok(4_500),
        "delay" => match args.get("nodeTimeoutMs") {
            None => Ok(5_000),
            Some(value) => match value.as_u64() {
                Some(ms @ (500 | 1_000 | 2_000 | 5_000 | 8_000)) => Ok(ms),
                _ => Err("input"),
            },
        },
        _ => Err("input"),
    }
}

fn valid_probe_url(url: &str) -> bool {
    offline::valid_url(url)
}

pub(super) const DELAY_BATCH_LIMIT: usize = 50;

// Each batch owns an RPC session. Dropping it cancels outstanding probes without blocking VPN control.
pub struct Batch {
    hub: Arc<Hub>,
    session: u64,
    inbox: mpsc::Receiver<Vec<u8>>,
    started: Instant,
    deadline: Duration,
    names: Vec<String>,
    results: Vec<Value>,
    service: bool,
    site: bool,
    ready: bool,
}

impl Drop for Batch {
    fn drop(&mut self) {
        self.hub.close(self.session)
    }
}

impl Batch {
    pub fn start(hub: Arc<Hub>, args: &Value) -> Res<Self> {
        let names: Vec<String> =
            serde_json::from_value(args["names"].clone()).map_err(|_| "input")?;
        let kind = field(args, "kind")?;
        let limit = if kind == "delay" {
            DELAY_BATCH_LIMIT
        } else {
            4
        };
        if names.is_empty()
            || names.len() > limit
            || names.iter().any(|v| v.is_empty() || v.len() > 1024)
        {
            return Err("input");
        }
        let timeout = probe_timeout(kind, args)?;
        if kind == "site" && names.iter().any(|name| !valid_probe_url(name)) {
            return Err("input");
        }
        let proxy = field(args, "node")?;
        // Inbox uses try_send. Allow hello plus every reply before the first UI poll.
        let (tx, inbox) = mpsc::sync_channel(names.len() + 1);
        let session = hub.open(Box::new(Inbox(tx)));
        let batch = Self {
            hub,
            session,
            inbox,
            started: Instant::now(),
            deadline: if kind == "service" {
                Duration::from_secs(30)
            } else {
                Duration::from_millis(timeout + 3_000)
            },
            results: vec![Value::Null; names.len()],
            names,
            service: kind == "service",
            site: kind == "site",
            ready: false,
        };
        batch.send(
            0,
            "core.hello",
            json!({"protocol":{"min":1,"max":1},"client":{"name":"flclash-probes","version":"1"}}),
        )?;
        for (i, name) in batch.names.iter().enumerate() {
            if batch.service {
                batch.send(
                    i + 1,
                    "probe.services",
                    json!({"names":[name],"proxy":proxy,"timeout":timeout}),
                )?;
            } else {
                let (url, via) = if kind == "delay" {
                    (field(args, "url")?, name.as_str())
                } else {
                    (name.as_str(), proxy)
                };
                if !valid_probe_url(url) {
                    return Err("input");
                }
                batch.send(
                    i + 1,
                    "delay.test",
                    json!({"url":url,"proxy":via,"timeout":timeout}),
                )?;
            }
        }
        Ok(batch)
    }
    fn send(&self, id: usize, method: &str, params: Value) -> Res<()> {
        let req = json!({"id":id,"method":method,"params":params});
        if !self.hub.send(self.session, req.to_string().as_bytes()) {
            return Err("send");
        }
        Ok(())
    }
    pub fn poll(&mut self) -> Res<Value> {
        while let Ok(raw) = self.inbox.try_recv() {
            let message: Value = serde_json::from_slice(&raw).map_err(|_| "reply")?;
            let id = message["id"].as_u64().ok_or("reply")? as usize;
            if id == 0 {
                if self.ready || message.get("error").is_some() || !message["result"].is_object() {
                    return Err("reply");
                }
                self.ready = true;
                continue;
            }
            let name = self.names.get(id - 1).ok_or("reply")?;
            let slot = &mut self.results[id - 1];
            if !slot.is_null() {
                return Err("reply");
            }
            *slot = probe_item(name, self.service, self.site, &message)
                .unwrap_or_else(|| missing(name, "reply"));
        }
        let expired = self.started.elapsed() >= self.deadline;
        if !self.ready {
            if expired {
                return Err("timeout");
            }
            return Ok(json!({"done":false,"items":[]}));
        }
        Ok(probe_items(&self.names, &self.results, expired))
    }
}

fn missing(name: &str, status: &str) -> Value {
    let delay = if status == "deadline" { -1 } else { -2 };
    json!({"name":name,"delay":delay,"status":status,"region":""})
}

// An individual RPC failure is local to its request ID. Never copy an unexpected name or error text.
fn probe_item(name: &str, service: bool, site: bool, message: &Value) -> Option<Value> {
    if let Some(error) = message.get("error") {
        return Some(missing(
            name,
            if error["data"]["kind"] == "timeout" {
                "deadline"
            } else {
                "reply"
            },
        ));
    }
    let result = &message["result"];
    if service {
        let [item] = result["items"].as_array()?.as_slice() else {
            return None;
        };
        if item["name"] != name {
            return None;
        }
        let status = item["status"].as_str().filter(|s| !s.is_empty())?;
        let region = item["region"].as_str().unwrap_or_default();
        let delay = item["delay"].as_i64().unwrap_or(-2);
        Some(json!({"name":name,"delay":delay,"status":status,"region":region}))
    } else {
        let key = if site { "url" } else { "name" };
        if result[key] != name {
            return None;
        }
        let delay = result["value"].as_i64()?;
        // Private diagnostic codes from the pinned Concord adapter.
        let failure = match delay {
            -21 => "siteTlsName",
            -22 => "siteTlsTrust",
            -25 => "siteTlsHandshake",
            -11 => "tlsName",
            -12 => "tlsTrust",
            -13 => "dnsFailure",
            -14 => "dialDenied",
            -15 => "tlsHandshake",
            ..=-3 => return None,
            _ => "",
        };
        if !failure.is_empty() {
            return Some(missing(name, failure));
        }
        Some(json!({"name":name,"delay":delay,"status":"","region":""}))
    }
}

// Re-publish completed rows until the client sees the final frame, even if it missed an earlier tick.
fn probe_items(names: &[String], results: &[Value], expired: bool) -> Value {
    let items: Vec<_> = names
        .iter()
        .zip(results)
        .filter_map(|(name, item)| {
            if item.is_object() {
                Some(item.clone())
            } else {
                expired.then(|| missing(name, "deadline"))
            }
        })
        .collect();
    json!({"done":items.len() == names.len(),"items":items})
}

#[cfg(any(test, feature = "s0-probes"))]
pub(crate) fn sample() -> ConnRecord {
    use concord_common::{ConnMeta, Host, InboundInfo, InboundKind};
    let meta = ConnMeta {
        network: concord_common::Network::Tcp,
        inbound: InboundInfo::new(InboundKind::Socks5),
        src: "127.0.0.1:1000".parse().unwrap(),
        dst_ip: None,
        dst_port: 443,
        host: Host::from("example.org"),
        sniff_host: Host::default(),
        dns_mode: None,
        uid: None,
        process: String::new(),
        process_path: String::new(),
        remote_destination: String::new(),
        src_geoip: None,
        dst_geoip: None,
        src_asn: String::new(),
        dst_asn: String::new(),
        rematch_name: String::new(),
        special_rules: String::new(),
        special_proxy: String::new(),
    };
    let mut r = ConnRecord::new(
        meta,
        Box::new([Arc::from("A → B"), Arc::from("group")]),
        Box::new([]),
        Arc::from("DOMAIN"),
        Arc::from("example.org"),
        false,
        0,
    );
    r.rule_index = Some(2);
    r
}

#[cfg(any(test, feature = "s0-probes"))]
pub(super) fn page_probe() -> Res<Value> {
    let mut capture = Capture {
        until: Some(Instant::now() + LEASE),
        ..Default::default()
    };
    let mut alive = Vec::new();
    let payload: Arc<str> = Arc::from("汉".repeat(1400));
    for _ in 0..200 {
        let mut record = sample();
        record.rule_payload = payload.clone();
        let row = Arc::new(record);
        capture.opened(&row);
        alive.push(row);
    }
    for row in &alive[..12] {
        capture.closed(row);
    }
    let mut huge = sample();
    huge.rule_payload = Arc::from("hidden".repeat(ROW_BYTES));
    let huge = Arc::new(huge);
    capture.opened(&huge);
    if capture.tracked() != 189
        || capture.history.len() != 12
        || capture.can_disconnect(huge.seq)
        || !capture.can_disconnect(alive[12].seq)
    {
        return Err("s0Row");
    }
    let mut seen = std::collections::HashSet::new();
    let mut expected = None;
    let mut offset = 0;
    let mut peak = 0;
    let mut count = 0;
    let mut limited = 0;
    let mut pages = 0;
    loop {
        let window = capture.window(offset, expected).ok_or("s0Cursor")?;
        let mut view =
            json!({"version":1,"count":capture.tracked(),"rss":0,"tx":0,"rx":0,"up":0,"down":0});
        window.append(&mut view, offset);
        let current = view["pageVersion"]
            .as_u64()
            .filter(|v| *v > 0)
            .ok_or("s0Cursor")?;
        if expected.is_some_and(|v| v != current) || view["gap"] != "size" {
            return Err("s0Cursor");
        }
        expected = Some(current);
        let mut entries = 0;
        for field in ["flows", "history"] {
            for row in view[field].as_array().ok_or("s0Page")? {
                entries += 1;
                if !seen.insert(row["id"].as_str().ok_or("s0Row")?.to_owned()) {
                    return Err("s0Duplicate");
                }
                if row["limited"] == true {
                    limited += 1;
                    if row != &masked(1) {
                        return Err("s0Row");
                    }
                }
            }
        }
        let next = view["nextOffset"].as_u64().map(|v| v as usize);
        if !(1..=100).contains(&entries) || next.is_some_and(|n| n != offset + entries) {
            return Err("s0Cursor");
        }
        count = count.max(entries);
        peak = peak.max(bridge_budget::page_size(view)?);
        pages += 1;
        let Some(next) = next else { break };
        if pages == 1 {
            capture.closed(&alive[12]);
            let transient = Arc::new(sample());
            capture.opened(&transient);
            capture.closed(&transient);
        }
        offset = next;
    }
    if limited != 1 || pages < 4 || seen.len() != 201 || capture.window(offset, None).is_some() {
        return Err("s0Page");
    }
    capture.window(0, None).ok_or("s0Cursor")?;
    if capture.window(offset, expected).is_some() {
        return Err("s0Stale");
    }
    Ok(
        json!({"pages":pages,"peakBytes":peak,"peakRows":count,"limited":limited,"rows":seen.len(),
        "staleRejected":true}),
    )
}

#[cfg(test)]
mod probe_tests {
    use super::*;
    use concord_common::{ConnEnd, EndReason, Host};

    #[test]
    fn active_and_closed_requests_keep_the_full_exit_name() {
        let mut r = sample();
        let active = flow(&r);
        assert_eq!(active["chain"], "group → A → B");
        assert_eq!(active["exit"], "A → B");
        assert_eq!(active["line"], 3);
        assert_eq!(active["end"], 0);
        let mut capture = Capture::default();
        let shared = Arc::new(r);
        capture.opened(&shared);
        shared.set_end(ConnEnd::new(EndReason::Finished));
        capture.closed(&shared);
        let closed = capture.history.pop_front().unwrap().1;
        r = Arc::try_unwrap(shared).unwrap();
        assert_eq!(closed["exit"], active["exit"]);
        assert_eq!(closed["id"], active["id"]);
        assert_ne!(closed["end"], 0);
        r.chains = Box::new([]);
        assert_eq!(flow(&r)["exit"], "");
    }

    #[test]
    fn lost_reader_expires_without_further_events_and_late_stats_cannot_expose_a_stale_page() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let events = Events::new(EventBus::new());
        let mut args = json!({"details":true,"detailToken":"local-transport-01"});
        let mut view = json!({"count":0});
        events.authorize(&args, &runtime).unwrap();
        let row = Arc::new(sample());
        events.publish(CoreEvent::Request(row.clone()));
        events.closed(&row);
        events.page(&args, &mut view).unwrap();
        assert_eq!(view["history"][0]["id"], row.seq.to_string());
        let now = Instant::now();
        {
            let mut book = events.capture.lock().unwrap();
            assert!(book.until.unwrap() <= now + LEASE);
            book.until = Some(now + Duration::from_millis(5));
        }
        runtime.block_on(async {
            tokio::time::timeout(Duration::from_secs(2), async {
                while events.timer.load(Ordering::Acquire) {
                    tokio::time::sleep(Duration::from_millis(1)).await;
                }
            })
            .await
            .unwrap()
        });
        assert!(!events.enabled());
        assert!(events.capture.lock().unwrap().history.is_empty());
        events.page(&args, &mut view).unwrap();
        assert_eq!(view["history"], json!([]));
        assert_eq!(view["details"], false);
        assert_eq!(view["gap"], "privacy");
        events.authorize(&args, &runtime).unwrap();
        args["offset"] = json!(-1);
        assert_eq!(events.page(&args, &mut view), Err("input"));
        args["offset"] = json!(1120);
        assert_eq!(events.page(&args, &mut view), Err("input"));
        args["details"] = json!(false);
        events.authorize(&args, &runtime).unwrap();
        assert!(!events.enabled());
        assert_eq!(events.page(&args, &mut view), Ok(()));
    }

    #[test]
    fn absent_expired_or_changed_authority_never_exposes_history() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let events = Events::new(EventBus::new());
        let mut view = json!({"count":0,"flows":[],"history":[],"details":false});
        let stale = Arc::new(sample());
        events.publish(CoreEvent::Request(stale.clone()));
        events.closed(&stale);
        assert!(!events.enabled());
        events
            .observe(&json!({"details":true}), &mut view, &runtime)
            .unwrap();
        assert_eq!(view["gap"], "privacy");
        let mut args = json!({"details":true, "detailToken":"synthetic-token-001"});
        events.observe(&args, &mut view, &runtime).unwrap();
        assert!(events.enabled());
        assert_eq!(view["history"], json!([]));
        let row = Arc::new(sample());
        events.publish(CoreEvent::Request(row.clone()));
        events.closed(&row);
        events.observe(&args, &mut view, &runtime).unwrap();
        assert_eq!(view["history"][0]["id"], row.seq.to_string());
        args["detailToken"] = json!("synthetic-token-002");
        events.observe(&args, &mut view, &runtime).unwrap();
        assert_eq!(view["history"], json!([]));
        events.publish(CoreEvent::Request(row.clone()));
        events.capture.lock().unwrap().until = Some(Instant::now());
        events.closed(&row);
        assert!(!events.enabled());
        assert!(events.capture.lock().unwrap().history.is_empty());
        events.observe(&args, &mut view, &runtime).unwrap();
        events.publish(CoreEvent::Request(row.clone()));
        events
            .observe(&json!({"details":false}), &mut view, &runtime)
            .unwrap();
        assert!(!events.enabled());
        let book = events.capture.lock().unwrap();
        assert!(book.active.is_empty() && book.history.is_empty() && book.token.is_empty());
    }

    #[test]
    fn partial_or_oversize_pages_never_aggregate_all_active_connections() {
        let mut book = Capture::default();
        let mut huge = sample();
        huge.rule_payload = Arc::from("\u{0}".repeat(ROW_BYTES));
        book.opened(&Arc::new(huge));
        assert_eq!(book.omitted, 1);
        assert_eq!(book.tracked(), 1);
        let mut limited = json!({"count":1});
        book.visit(0).append(&mut limited, 0);
        assert_eq!(limited["flows"][0]["limited"], true);
        assert_eq!(limited["flows"][0]["host"], "");
        assert_eq!(limited["flows"][0]["payload"], "");
        assert_eq!(limited["flows"][0]["id"], "limited-1");
        assert_eq!(limited["gap"], "size");
        let mut alive = Vec::new();
        for _ in 0..200 {
            let mut r = sample();
            r.rule_payload = Arc::from("\u{0}".repeat(1800));
            let shared = Arc::new(r);
            book.opened(&shared);
            alive.push(shared);
        }
        assert!(book.active.len() < 100);
        assert!(book.active_bytes <= ACTIVE_BYTES);
        assert_eq!(book.tracked() + book.omitted, 202);
        for r in &alive[..20] {
            book.closed(r);
        }
        assert!(book.history_bytes <= HISTORY_BYTES);
        let mut offset = 0;
        let mut ids = std::collections::HashSet::new();
        loop {
            let mut view = json!({"count":book.tracked(),"details":false,"tx":0,"rx":0,"rss":0});
            book.visit(offset).append(&mut view, offset);
            assert_eq!(view["gap"], "size");
            let rows = view["flows"].as_array().unwrap();
            let total = rows.len() + view["history"].as_array().unwrap().len();
            assert!(total > 0 && total <= 100);
            for row in rows {
                assert!(ids.insert(row["id"].as_str().unwrap().to_owned()));
            }
            let encoded = serde_json::to_vec(&json!({"ok":true,"data":&view})).unwrap();
            assert!(encoded.len() <= bridge_budget::PAGE);
            let Some(next) = view["nextOffset"].as_u64() else {
                break;
            };
            assert!(next > offset as u64);
            offset = next as usize;
        }
        assert_eq!(ids.len(), book.active.len());
        drop(alive);
        let mut view = json!({"count":0});
        book.visit(0).append(&mut view, 0);
        assert_eq!(view["flows"], json!([]));
    }

    #[test]
    fn charge_covers_escaped_payloads_counters_and_identity() {
        let mut row = sample();
        row.seq = u64::MAX;
        row.rule_index = Some(u32::MAX);
        row.upload.store(u64::MAX, Ordering::Relaxed);
        row.download.store(u64::MAX, Ordering::Relaxed);
        row.settle_end();
        row.meta.src = "[2001:db8:1111:2222:3333:4444:5555:6666]:65535"
            .parse()
            .unwrap();
        row.meta.dst_ip = Some("2001:db8:1111:2222:3333:4444:5555:6666".parse().unwrap());
        row.meta.host = Host::from("\u{1}\n\t".repeat(80));
        row.chains = Box::new([Arc::from("✳︎\n\\\"")]);
        assert!(serde_json::to_vec(&flow(&row)).unwrap().len() <= charge(&row).unwrap());
    }

    #[test]
    fn event_rows_are_count_bounded_and_closing_before_consent_does_not_backfill() {
        let mut book = Capture::default();
        let mut alive = Vec::new();
        for _ in 0..(MAX_TRACKED + 20) {
            let shared = Arc::new(sample());
            book.opened(&shared);
            alive.push(shared);
        }
        assert_eq!(book.active.len(), MAX_TRACKED);
        assert_eq!(book.omitted, 20);
        assert_eq!(book.visit(0).rows.len(), 100);
        for row in &alive {
            book.closed(row);
        }
        assert_eq!(book.tracked(), 0);
        assert_eq!(book.active_bytes, 0);
        assert_eq!(book.history.len(), HISTORY);
        assert_eq!(
            book.history.front().unwrap().1["id"],
            alive[MAX_TRACKED - 1].seq.to_string()
        );
    }

    #[test]
    fn one_baseline_spans_1000_active_and_120_closed_while_new_events_arrive() {
        let mut book = Capture::default();
        let alive = (0..MAX_TRACKED + HISTORY)
            .map(|_| Arc::new(sample()))
            .collect::<Vec<_>>();
        for (index, record) in alive.iter().enumerate() {
            book.opened(record);
            if index < HISTORY {
                record.set_end(ConnEnd::new(EndReason::Finished));
                book.closed(record);
            }
        }
        let ids = alive
            .iter()
            .rev()
            .map(|r| r.seq.to_string())
            .collect::<Vec<_>>();
        let mut seen = Vec::new();
        let mut offset = 0;
        let mut version = None;
        let mut pages = 0;
        loop {
            let window = book.window(offset, version).unwrap();
            if let Some(previous) = version {
                assert_eq!(window.version, previous);
            }
            assert!((1..=9_007_199_254_740_991).contains(&window.version));
            version = Some(window.version);
            let mut view = json!({"count":book.tracked()});
            window.append(&mut view, offset);
            assert_eq!(view["tracked"], MAX_TRACKED);
            assert_eq!(view["historyCount"], HISTORY);
            assert_eq!(view["gap"], "");
            let before = seen.len();
            for field in ["flows", "history"] {
                for row in view[field].as_array().unwrap() {
                    seen.push(row["id"].as_str().unwrap().to_owned());
                }
            }
            assert_eq!(seen.len() - before, (ids.len() - before).min(100));
            let next = view["nextOffset"].as_u64();
            assert!(bridge_budget::page_size(view).unwrap() <= bridge_budget::PAGE);
            pages += 1;
            if pages == 1 {
                let late = &alive[HISTORY];
                late.set_end(ConnEnd::new(EndReason::Finished));
                book.closed(late);
                let transient = Arc::new(sample());
                book.opened(&transient);
                book.closed(&transient);
                // The ring can evict previously pinned history; the old page stays readable.
                assert_eq!(book.omitted, 2);
                assert_eq!(book.tracked(), MAX_TRACKED - 1);
            }
            let Some(next) = next else { break };
            assert_eq!(next as usize, seen.len());
            offset = next as usize;
        }
        assert_eq!(pages, 12);
        assert_eq!(seen, ids);
        assert_eq!(book.visit(MAX_TRACKED).history.len(), 100);
        assert_eq!(book.visit(MAX_TRACKED + HISTORY - 1).history.len(), 1);
        assert!(book.window(MAX_TRACKED + HISTORY, version).is_none());
        let fresh = book.window(0, None).unwrap();
        assert_ne!(Some(fresh.version), version);
        assert_eq!(
            (fresh.tracked, fresh.history_count, fresh.omitted),
            (MAX_TRACKED - 1, HISTORY, 2)
        );
        assert!(book.window(100, version).is_none());
        assert!(book.window(100, None).is_none());
    }

    #[test]
    fn pinned_rows_are_bounded_and_invalid_cursors_clear_both_arrays() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let events = Events::new(EventBus::new());
        let mut args = json!({"details":true,"detailToken":"a".repeat(32)});
        events.authorize(&args, &runtime).unwrap();
        let records = (0..241).map(|_| Arc::new(sample())).collect::<Vec<_>>();
        for record in &records {
            events.publish(CoreEvent::Request(record.clone()));
        }
        let mut view = json!({"count":records.len()});
        events.page(&args, &mut view).unwrap();
        let version = view["pageVersion"].clone();
        args["offset"] = json!(100);
        let empty = |page: &Value| {
            assert_eq!(page["gap"], "resync");
            assert_eq!(page["flows"], json!([]));
            assert_eq!(page["history"], json!([]));
            assert_eq!(page["tracked"], 0);
            assert_eq!(page["historyCount"], 0);
            assert_eq!(page["nextOffset"], -1);
            assert_eq!(page["pageVersion"], 0);
        };
        events.page(&args, &mut view).unwrap();
        empty(&view);
        args["pageVersion"] = version.clone();
        for row in &records[..HISTORY] {
            events.closed(row);
        }
        view["count"] = json!(records.len() - HISTORY);
        events.page(&args, &mut view).unwrap();
        assert_eq!(view["pageVersion"], version);
        assert_eq!(view["flows"].as_array().unwrap().len(), 100);
        events.closed(&records[HISTORY]);
        events.page(&args, &mut view).unwrap();
        empty(&view);
        {
            let lock = events.capture.lock().unwrap();
            assert!(lock.baseline.closed.is_empty());
            assert_eq!(lock.active.len(), 120);
            assert_eq!(lock.history.len(), HISTORY);
        }
        args["offset"] = json!(0);
        events.page(&args, &mut view).unwrap();
        assert_ne!(view["pageVersion"], version);
        args["pageVersion"] = view["pageVersion"].clone();
        args["offset"] = json!(100);
        args["detailToken"] = json!("b".repeat(32));
        events.page(&args, &mut view).unwrap();
        assert_eq!(view["gap"], "privacy");
        assert_eq!(view["details"], false);
        events.observe(&args, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "privacy");
        assert_eq!(view["details"], false);
        assert_eq!(view["flows"], json!([]));
        assert_eq!(view["history"], json!([]));
        let lock = events.capture.lock().unwrap();
        assert_eq!(lock.token, "a".repeat(32));
        assert_eq!(lock.active.len(), 120);
        assert_eq!(lock.history.len(), HISTORY);
    }

    #[test]
    fn continuation_cannot_start_replace_or_resurrect_a_detail_lease() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let events = Events::new(EventBus::new());
        let first = json!({"details":true,"detailToken":"a".repeat(32),"offset":0,"pageVersion":0});
        let mut next = first.clone();
        next["offset"] = json!(1);
        next["pageVersion"] = json!(1);
        let mut view = json!({"count":2});
        events.observe(&next, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "privacy");
        assert!(!events.enabled());
        assert!(!events.timer.load(Ordering::Acquire));

        events.authorize(&first, &runtime).unwrap();
        let generation = events.collecting.load(Ordering::Acquire);
        let rows = [Arc::new(sample()), Arc::new(sample())];
        for row in &rows {
            events.publish(CoreEvent::Request(row.clone()));
        }
        events.page(&first, &mut view).unwrap();
        next["pageVersion"] = view["pageVersion"].clone();
        events.observe(&next, &mut view, &runtime).unwrap();
        assert_eq!(view["flows"].as_array().unwrap().len(), 1);
        let until = events.capture.lock().unwrap().until;
        let mut wrong = next.clone();
        wrong["pageVersion"] = json!(0);
        events.observe(&wrong, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "resync");
        assert_eq!(view["flows"], json!([]));
        wrong["offset"] = json!(2);
        wrong["pageVersion"] = next["pageVersion"].clone();
        events.observe(&wrong, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "resync");
        for offset in [0, -1, 1120] {
            wrong["offset"] = json!(offset);
            assert_eq!(events.authorize(&wrong, &runtime), Err("input"));
        }
        assert_eq!(events.capture.lock().unwrap().until, until);

        events.capture.lock().unwrap().until = Some(Instant::now());
        events.observe(&next, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "privacy");
        assert!(!events.enabled());
        let mut replacement = first.clone();
        replacement["detailToken"] = json!("b".repeat(32));
        events.authorize(&replacement, &runtime).unwrap();
        events.update(generation, |capture| capture.opened(&rows[0]));
        events.observe(&next, &mut view, &runtime).unwrap();
        assert_eq!(view["gap"], "privacy");
        let capture = events.capture.lock().unwrap();
        assert_eq!(capture.token, "b".repeat(32));
        assert!(capture.active.is_empty());
        drop(capture);
        events.authorize(&json!({"details":false}), &runtime).unwrap();
        events.observe(&next, &mut view, &runtime).unwrap();
        assert!(!events.enabled());
        assert_eq!(view["details"], false);
        assert_eq!(view["gap"], "privacy");
    }

    #[test]
    fn oversized_rows_are_anonymous_and_inoperable_during_and_after_closure() {
        let mut book = Capture {
            until: Some(Instant::now() + LEASE),
            ..Default::default()
        };
        let mut huge = sample();
        huge.rule_payload = Arc::from("private".repeat(ROW_BYTES));
        let huge = Arc::new(huge);
        let normal = Arc::new(sample());
        book.opened(&huge);
        book.opened(&normal);
        assert!(!book.can_disconnect(huge.seq));
        assert!(book.can_disconnect(normal.seq));
        let mut view = json!({"count":2});
        book.visit(0).append(&mut view, 0);
        let placeholder = masked(1);
        assert_eq!(view["flows"][1], placeholder);
        assert!(placeholder["id"].as_str().unwrap().parse::<u64>().is_err());
        book.closed(&huge);
        assert!(!book.can_disconnect(huge.seq));
        book.visit(1).append(&mut view, 1);
        assert_eq!(view["flows"][0], placeholder);
        book.visit(0).append(&mut view, 0);
        assert_eq!(view["history"][0], placeholder);
        assert_eq!(view["flows"].as_array().unwrap().len(), 1);
        book.until = Some(Instant::now());
        assert!(!book.can_disconnect(normal.seq));
    }

    #[test]
    fn out_of_order_request_and_pinned_byte_overflow_require_a_fresh_baseline() {
        let mut book = Capture::default();
        let older = Arc::new(sample());
        let mut active = Vec::new();
        for _ in 0..12 {
            let mut record = sample();
            record.rule_payload = Arc::from("a".repeat(15000));
            let row = Arc::new(record);
            book.opened(&row);
            active.push(row);
        }
        let old = book.visit(0).version;
        book.opened(&older);
        assert!(book.window(1, Some(old)).is_none());
        let current = book.visit(0).version;
        let mut reset = false;
        for row in &active {
            book.closed(row);
            assert!(book.baseline.closed_bytes <= HISTORY_BYTES);
            assert!(book.history_bytes <= HISTORY_BYTES);
            if book.window(1, Some(current)).is_none() {
                reset = true;
                break;
            }
        }
        assert!(reset);
        assert_eq!(book.baseline.closed_bytes, 0);
        assert_eq!(book.baseline.version, 0);
        assert_eq!(book.active.len(), book.tracked());
    }

    #[test]
    fn full_delay_batch_keeps_every_reply_before_first_poll() {
        let session = Session::open("test", false, vec![]).unwrap();
        let args = |kind: &str, count: usize| {
            let names: Vec<_> = (0..count).map(|i| format!("mock-{i}")).collect();
            json!({"kind":kind,"node":"","url":"https://example.org/","names":names})
        };
        for (kind, count) in [("service", 5), ("site", 5), ("delay", 51)] {
            assert!(matches!(
                Batch::start(session.hub.clone(), &args(kind, count)),
                Err("input")
            ));
        }
        let mut batch = Batch::start(session.hub.clone(), &args("delay", 50)).unwrap();
        let started = Instant::now();
        loop {
            std::thread::sleep(Duration::from_millis(50));
            let frame = batch.poll().unwrap();
            if frame["done"] == true {
                let rows = frame["items"].as_array().unwrap();
                assert_eq!(rows.len(), 50);
                for (i, row) in rows.iter().enumerate() {
                    assert_eq!(row["name"], format!("mock-{i}"));
                    assert_ne!(row["status"], "deadline");
                }
                break;
            }
            assert!(started.elapsed() < Duration::from_secs(3));
        }
    }

    #[test]
    fn node_timeouts_are_bounded_and_cannot_change_other_probe_types() {
        assert_eq!(probe_timeout("delay", &json!({})), Ok(5_000));
        for ms in [500, 1_000, 2_000, 5_000, 8_000] {
            let args = json!({"nodeTimeoutMs":ms});
            assert_eq!(probe_timeout("delay", &args), Ok(ms));
            assert_eq!(probe_timeout("site", &args), Ok(8_000));
            assert_eq!(probe_timeout("service", &args), Ok(4_500));
        }
        for bad in [
            json!(0),
            json!(8010),
            json!(-1),
            json!(1.5),
            json!("500"),
            Value::Null,
        ] {
            let args = json!({"nodeTimeoutMs":bad});
            assert_eq!(probe_timeout("delay", &args), Err("input"));
        }
    }

    #[test]
    fn a_slow_target_does_not_hide_completed_rows_or_overwrite_network_errors() {
        let names = vec!["a".to_owned(), "b".to_owned(), "c".to_owned()];
        let row = |name: &str, delay: i64| {
            probe_item(
                name,
                false,
                true,
                &json!({"result":{"url":name,"value":delay}}),
            )
            .unwrap()
        };
        let results = vec![row("a", 18), Value::Null, row("c", -2)];
        let live = probe_items(&names, &results, false);
        assert_eq!(live["done"], false);
        assert_eq!(live["items"], json!([results[0], results[2]]));
        let final_frame = probe_items(&names, &results, true);
        assert_eq!(final_frame["done"], true);
        assert_eq!(
            final_frame["items"],
            json!([results[0], missing("b", "deadline"), results[2]])
        );
    }

    #[test]
    fn website_replies_match_the_exact_url_and_cannot_echo_a_different_path() {
        let url = "https://www.google.com/";
        assert!(valid_probe_url(url));
        for blocked in [
            "http://example.org/",
            "https://user@example.org/",
            "https://example.org:443/",
            "https://192.168.0.1",
            "https://router.local/",
            "https://router.private/",
            "https://[::1]/",
            "https://dns.example.org/%zz",
            "https://.example.org/",
            "https://example.org:/",
            "https://example.org/?secret",
            "https://example.org/#section",
            "https://example.org/\n",
        ] {
            assert!(!valid_probe_url(blocked));
        }
        let sample = |value: &str| {
            probe_item(
                url,
                false,
                true,
                &json!({"result":{"url":value,"value":42}}),
            )
        };
        assert_eq!(sample(url).unwrap()["delay"], 42);
        assert!(sample("https://www.google.com/other").is_none());
    }

    #[test]
    fn rpc_errors_and_mismatched_results_never_become_positive_delays() {
        let row = |reply: Value| probe_item("a", false, false, &reply);
        assert_eq!(
            row(json!({"result":{"name":"a","value":-11,"error":"untrusted.invalid"}})),
            Some(missing("a", "tlsName"))
        );
        for (value, status) in [(-21,"siteTlsName"),(-22,"siteTlsTrust"),(-25,"siteTlsHandshake")] {
            assert_eq!(row(json!({"result":{"name":"a","value":value}})), Some(missing("a", status)));
        }
        assert!(row(json!({"result":{"name":"a","value":-16}})).is_none());
        assert!(row(json!({"result":{"name":"b","value":14}})).is_none());
        assert!(row(json!({"result":{"name":"a","value":1.5}})).is_none());
        assert_eq!(
            row(json!({"error":{"data":{"kind":"timeout"}}})),
            Some(missing("a", "deadline"))
        );
        assert_eq!(
            row(json!({"error":{"data":{"kind":"internal"}},"result":{"name":"a","value":4}})),
            Some(missing("a", "reply"))
        );
        let service = json!({"result":{"items":[{"name":"a","status":"available"}]}});
        assert_eq!(
            probe_item("a", true, false, &service).unwrap()["status"],
            "available"
        );
        assert!(probe_item("b", true, false, &service).is_none());
    }
}

#[cfg(test)]
#[path = "observation_load.rs"]
mod load;

#[cfg(test)]
#[path = "observation_replay.rs"]
mod replay;
