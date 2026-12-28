mod backup;
mod bridge_budget;
mod endpoints;
mod inflate;
mod lifecycle;
#[cfg(test)]
mod lifecycle_faults;
#[cfg(any(test, feature = "s0-probes"))]
mod lifecycle_probe;
#[cfg(any(test, feature = "s0-probes"))]
mod live_lifecycle;
#[cfg(all(test, target_os = "macos"))]
mod mac_probe;
mod network;
mod observe;
mod offline;
mod page_io;
mod parameters;
mod profile;
mod routing;
#[cfg(any(test, feature = "s0-probes"))]
mod scope_probe;
mod script;
mod usage;
#[cfg(any(test, feature = "s0-probes"))]
mod transport_probe;
use aes_gcm::{Aes256Gcm, KeyInit, Nonce, aead::Aead};
use concord_api::{Control, ControlOptions, EventBus};
use concord_common::{FlowKey, ProcessInfo, RawSocket};
use concord_engine::{Engine, EngineConfig};
use concord_ffi::{Hub, Receiver};
use concord_platform::{FdPressure, InterfaceInfo, Platform};
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};
use std::net::SocketAddr;
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant};
use tokio::runtime::Runtime;

type Res<T> = Result<T, &'static str>;
static LIVE: lifecycle::Gate<Session> = lifecycle::Gate::new();

struct Network {
    access: std::sync::OnceLock<network::Access>,
    protected: bool,
    physical: Option<offline::Physical>,
    pressure: FdPressure,
    dns: Vec<SocketAddr>,
}
#[async_trait::async_trait]
impl Platform for Network {
    fn permits_endpoint(
        &self,
        role: concord_common::outbound::EndpointRole,
        original: &concord_common::Address,
        peer: SocketAddr,
    ) -> bool {
        self.access
            .get()
            .is_some_and(|policy| policy.permits(role, original, peer, &self.dns))
    }

    fn protect(&self, fd: RawSocket) -> bool {
        i32::try_from(fd.0).is_ok_and(|f| {
            (unsafe { libc::fcntl(f, libc::F_GETFD) >= 0 })
                && self
                    .physical
                    .as_ref()
                    .map_or(self.protected, |net| net.bind(f))
        })
    }
    async fn find_owner(&self, _: &FlowKey) -> Option<ProcessInfo> {
        None
    }
    fn default_interface(&self) -> Option<InterfaceInfo> {
        None
    }
    fn system_dns(&self) -> Vec<SocketAddr> {
        self.dns.clone()
    }
    fn fd_pressure(&self) -> bool {
        self.pressure.should_block()
    }
}

struct Inbox(mpsc::SyncSender<Vec<u8>>);
impl Receiver for Inbox {
    fn deliver(&mut self, v: Vec<u8>) -> bool {
        self.0.try_send(v).is_ok()
    }
}

struct Session {
    network: Arc<Network>,
    runtime: Runtime,
    hub: Arc<Hub>,
    control: Arc<Control>,
    engine: Arc<Engine>,
    session: u64,
    id: u64,
    inbox: mpsc::Receiver<Vec<u8>>,
    epoch: String,
    tun_sent: bool,
    shutdown: bool,
    stop: Arc<lifecycle::Stop>,
    #[cfg(any(test, feature = "s0-probes"))]
    experiment: lifecycle_probe::Experiment,
    ipv6: bool,
    events: Arc<observe::Events>,
    batch: Option<observe::Batch>,
}

// Concord resolves GEO rules during config.apply, before the VPN can carry downloads.
#[cfg(feature = "bundled-geo")]
fn seed_geo(home: &std::path::Path, yaml: &str) -> Res<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let path = home.join("geoip.metadb");
    if !yaml.contains("GEOIP") || path.is_file() {
        return Ok(());
    }
    let temp = home.join(".geoip.seed");
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(true)
        .write(true)
        .mode(0o600)
        .open(&temp)
        .map_err(|_| "write")?;
    file.write_all(include_bytes!("../GEOIP.metadb"))
        .map_err(|_| "write")?;
    drop(file);
    std::fs::rename(temp, path).map_err(|_| "write")?;
    Ok(())
}

impl Session {
    fn open(epoch: &str, protected: bool, dns: Vec<SocketAddr>) -> Res<Self> {
        Self::on_network(epoch, protected, dns, None)
    }
    fn on_network(
        epoch: &str,
        protected: bool,
        dns: Vec<SocketAddr>,
        physical: Option<offline::Physical>,
    ) -> Res<Self> {
        Self::controlled(epoch, protected, dns, physical, Arc::default())
    }
    fn controlled(
        epoch: &str,
        protected: bool,
        dns: Vec<SocketAddr>,
        physical: Option<offline::Physical>,
        stop: Arc<lifecycle::Stop>,
    ) -> Res<Self> {
        stop.check()?;
        let runtime = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(3)
            .thread_stack_size(4 * 1024 * 1024)
            .enable_all()
            .build()
            .map_err(|_| "runtime")?;
        let entered = runtime.enter();
        let bus = EventBus::new();
        let platform = Arc::new(Network {
            access: std::sync::OnceLock::new(),
            protected,
            physical,
            pressure: FdPressure::new(),
            dns,
        });
        let events = observe::Events::new(bus.clone());
        let engine = Engine::new(EngineConfig {
            sink: events.clone(),
            android: false,
            platform: platform.clone(),
        });
        let control = Control::new(
            engine.clone(),
            bus,
            ControlOptions {
                privileged: false,
                capabilities: vec!["tun.inherited".into()],
                build: "ohos7".into(),
                profile_controller: false,
            },
        );
        let hub = Hub::new(
            runtime.handle().clone(),
            Arc::new(concord_rpc::Server::new(control.clone())),
        );
        drop(entered);
        let (tx, inbox) = mpsc::sync_channel(64);
        stop.bind(tx.clone())?;
        let session = hub.open(Box::new(Inbox(tx)));
        Ok(Self {
            network: platform,
            runtime,
            hub,
            control,
            engine,
            session,
            id: 0,
            inbox,
            epoch: epoch.to_owned(),
            tun_sent: false,
            shutdown: false,
            stop,
            #[cfg(any(test, feature = "s0-probes"))]
            experiment: lifecycle_probe::Experiment::default(),
            ipv6: false,
            events,
            batch: None,
        })
    }
    fn call(&mut self, method: &'static str, params: Value) -> Res<Value> {
        if method != "tun.stop" {
            self.stop.check()?;
        }
        self.id += 1;
        let req = json!({"id":self.id,"method":method,"params":params});
        if !self.hub.send(self.session, req.to_string().as_bytes()) {
            return Err("send");
        }
        let start = Instant::now();
        #[cfg(any(test, feature = "s0-probes"))]
        self.experiment.after_send(method, &self.stop);
        let timeout = Duration::from_secs(if method == "dns.query" { 6 } else { 15 });
        loop {
            let raw = self
                .inbox
                .recv_timeout(timeout.saturating_sub(start.elapsed()))
                .map_err(|_| "timeout")?;
            if !matches!(method, "tun.start" | "tun.stop") {
                self.stop.check()?;
            }
            if raw.is_empty() {
                continue;
            }
            let mut reply: Value = serde_json::from_slice(&raw).map_err(|_| "reply")?;
            if reply["id"] != self.id {
                continue;
            }
            if reply.get("error").is_some() {
                return Err(method);
            }
            return Ok(reply["result"].take());
        }
    }
    fn init(&mut self, home: &str, yaml: &str, params: &Value, dns: &[SocketAddr]) -> Res<Value> {
        self.ipv6 = params["ipv6"] == true;
        #[cfg(any(test, feature = "s0-probes"))]
        if self.network.protected {
            scope_probe::install(&self.epoch, params, &self.events)?;
            self.experiment.live = live_lifecycle::install(&self.epoch, params)?;
        }
        if self.network.protected || self.network.physical.is_some() {
            let access = network::Access::checked(params, yaml)?;
            self.network.access.set(access).map_err(|_| "guard")?;
        }
        std::fs::create_dir_all(home).map_err(|_| "home")?;
        #[cfg(feature = "bundled-geo")]
        seed_geo(std::path::Path::new(home), yaml)?;
        let hello = self.call(
            "core.hello",
            json!({"protocol":{"min":1,"max":1},"client":{"name":"flclash-openharmony","version":"1"}}),
        )?;
        let expected_os = if cfg!(all(test, target_os = "macos")) && self.epoch == "mac-probe" {
            "macos"
        } else {
            "ohos"
        };
        if hello["platform"]["os"] != expected_os {
            return Err("os");
        }
        self.call("core.init", json!({"home":home,"sdkInt":26}))?;
        self.call(
            "network.update",
            json!({"dnsServers":dns,"interfaceChanged":false}),
        )?;
        let path = std::path::Path::new(home).join("config.yaml");
        use std::io::Write;
        use std::os::unix::fs::OpenOptionsExt;
        if path.exists() {
            std::fs::remove_file(&path).map_err(|_| "cleanup")?;
        }
        let mut file = std::fs::OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .open(&path)
            .map_err(|_| "write")?;
        if file.write_all(yaml.as_bytes()).is_err() {
            let _ = std::fs::remove_file(&path);
            return Err("write");
        }
        drop(file);
        let result = self.call(
            "config.apply",
            json!({"selection":params.get("picks").cloned().unwrap_or(json!({}))}),
        );
        std::fs::remove_file(&path).map_err(|_| "cleanup")?;
        result?;
        if let Some(mode) = params.get("mode") {
            self.call("config.patch", json!({"mode":mode}))?;
        }
        self.snapshot()
    }
    fn attach(&mut self, copy: OwnedFd) -> Res<Value> {
        self.stop.check()?;
        #[cfg(any(test, feature = "s0-probes"))]
        if let Some(live) = &self.experiment.live {
            live.duplicate(&copy)?;
        }
        let handle = self.hub.adopt_fd(copy);
        let tun = network::tunnel(self.ipv6);
        self.tun_sent = true;
        let result = self.call(
            "tun.start",
            json!({"source":{"kind":"inherited","handle":handle},"mtu":1400,
                   "address":tun.addresses,"dns":tun.dns}),
        );
        if let Some(unclaimed) = self.control.adopted_fds().take(handle) {
            drop(unclaimed);
            self.tun_sent = false;
            return Err(result.err().unwrap_or("descriptor"));
        }
        #[cfg(any(test, feature = "s0-probes"))]
        if let Some(live) = &self.experiment.live {
            live.claim(
                result.is_ok() && self.engine.is_running() && self.engine.tun_fault().is_none(),
                self.stop.check().is_err(),
            );
        }
        result?;
        self.stop.check()?;
        let snapshot = self.snapshot()?;
        #[cfg(any(test, feature = "s0-probes"))]
        if let Some(live) = &self.experiment.live
            && snapshot["running"] == true
            && snapshot["faults"] == 0
        {
            live.attached();
        }
        Ok(snapshot)
    }
    fn pick(&mut self, group: &str, node: &str) -> Res<Value> {
        self.call("proxy.select", json!({"group":group,"proxy":node}))?;
        self.snapshot()
    }
    fn snapshot(&mut self) -> Res<Value> {
        let general = self.call("config.general", json!({}))?;
        if general.get("fellBack").is_some_and(|v| v != false) || !general["seq"].is_u64() {
            return Err("fallback");
        }
        if ["port", "socksPort", "mixedPort", "redirPort", "tproxyPort"]
            .iter()
            .any(|k| general[*k].as_u64().unwrap_or_default() != 0)
            || general["allowLan"] == true
        {
            return Err("listener");
        }
        if general["ipv6"] != self.ipv6 {
            return Err("ipv6");
        }
        if self.engine.tun_fault().is_some() {
            return Err("tunFault");
        }
        let g = self.call("proxy.groups", json!({}))?;
        let picks: serde_json::Map<_, _> = g["groups"]
            .as_array()
            .ok_or("groups")?
            .iter()
            .filter_map(|s| Some((s["name"].as_str()?.to_owned(), s["now"].clone())))
            .collect();
        #[cfg(any(test, feature = "s0-probes"))]
        if let Some(trial) = self.events.scope.get() {
            trial.snapshot(
                self.tun_sent && self.engine.is_running(),
                general["mode"] == "rule"
                    && trial.policy(&self.engine)
                    && picks.get("S06-A").is_some_and(|p| p == "DIRECT")
                    && picks.get("S06-B").is_some_and(|p| p == "DIRECT")
                    && self.engine.faults().is_empty(),
            );
        }
        Ok(
            json!({"seq":general["seq"],"mode":general["mode"],"picks":picks,"running":self.engine.is_running(),"faults":self.engine.faults().len()}),
        )
    }
}
impl lifecycle::Owner for Session {
    fn drain(&mut self) -> bool {
        if self.shutdown {
            return false;
        }
        self.shutdown = true;
        #[cfg(any(test, feature = "s0-probes"))]
        if let Some(trial) = self.events.scope.get() {
            trial.stop();
        }
        self.batch.take();
        self.engine.close_all_connections();
        self.engine.usage_stop();
        if self.tun_sent {
            self.tun_sent = false;
            let _reply = self.call("tun.stop", json!({}));
            #[cfg(any(test, feature = "s0-probes"))]
            self.experiment.stopped(_reply.is_ok());
        }
        self.hub.close(self.session);
        #[cfg(any(test, feature = "s0-probes"))]
        self.experiment.before_shutdown(&self.stop);
        self.runtime.block_on(self.control.shutdown());
        let empty = !self.engine.is_running()
            && !self.engine.is_initialized()
            && self.control.adopted_fds().is_empty();
        #[cfg(any(test, feature = "s0-probes"))]
        self.experiment.after_shutdown(empty);
        empty
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        if !self.shutdown {
            lifecycle::Owner::drain(self);
        }
    }
}

fn copy_fd(fd: i32) -> Res<OwnedFd> {
    let copy = unsafe { libc::fcntl(fd, libc::F_DUPFD_CLOEXEC, 3) };
    if copy < 0 {
        return Err("descriptor");
    }
    Ok(unsafe { OwnedFd::from_raw_fd(copy) })
}

fn field<'a>(args: &'a Value, name: &str) -> Res<&'a str> {
    args[name].as_str().ok_or("input")
}
fn crypt(op: &str, args: &Value) -> Res<Value> {
    let key = hex::decode(field(args, "key")?).map_err(|_| "key")?;
    let cipher = Aes256Gcm::new_from_slice(&key).map_err(|_| "key")?;
    let text = field(args, "text")?;
    if op == "seal" {
        use std::io::Read;
        let mut iv = [0u8; 12];
        std::fs::File::open("/dev/urandom")
            .and_then(|mut f| f.read_exact(&mut iv))
            .map_err(|_| "rng")?;
        let data = cipher
            .encrypt(&Nonce::from(iv), text.as_bytes())
            .map_err(|_| "store")?;
        return Ok(json!(format!("{}{}", hex::encode(iv), hex::encode(data))));
    }
    let buf = hex::decode(text).map_err(|_| "store")?;
    let (iv, data) = buf.split_first_chunk::<12>().ok_or("store")?;
    let plain = cipher
        .decrypt(&Nonce::from(*iv), data)
        .map_err(|_| "store")?;
    Ok(Value::String(
        String::from_utf8(plain).map_err(|_| "store")?,
    ))
}

fn dispatch(op: &str, args: &Value) -> Res<Value> {
    #[cfg(any(test, feature = "s0-probes"))]
    live_lifecycle::guard(op, args)?;
    match op {
        #[cfg(test)]
        "s0.test.panic" => return lifecycle_faults::panic_with_owner(args),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.live.preflight" | "s0.live.read" => return live_lifecycle::dispatch(op, args),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.transport" => return transport_probe::run(),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.ingress" => return scope_probe::ingress::run(args),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.budget" => return bridge_budget::probe(),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.scope" => return scope_probe::read(args),
        "backup.seal" | "backup.open" => return backup::run(op, args),
        "script" => return script::run(args),
        "offline.open" | "offline.probe" | "offline.poll" | "offline.close" => {
            return offline::dispatch(op, args);
        }
        "page.listen" | "page.renew" | "page.take" | "page.exchange" => {
            return page_io::dispatch(op, args);
        }
        "seal" | "unseal" => return crypt(op, args),
        "endpoints" => return endpoints::sample(field(args, "text")?, args),
        "endpoint" => return endpoints::selected(field(args, "text")?, field(args, "node")?),
        "parameter-diff" => return parameters::compare(field(args, "text")?, field(args, "data")?),
        "lines" => {
            let text = field(args, "text")?;
            if text.len() > 2 * 1024 * 1024 {
                return Err("size");
            }
            let raw = concord_config::parse_raw(text.as_bytes()).map_err(|_| "yaml")?;
            return profile::rule_lines(&raw.rules);
        }
        "merged" => {
            let (_, mut meta) = profile::prepare(field(args, "text")?, args)?;
            if meta["revision"] != args["revision"] {
                return Err("revision");
            }
            return Ok(meta["lines"].take());
        }
        "sanitize" => return profile::sanitize_subscription(field(args, "text")?),
        "inflate" => return inflate::run(args),
        "share-links" => return profile::share_yaml(field(args, "text")?).map(Value::String),
        "parse" => return profile::prepare(field(args, "text")?, args).map(|v| v.1),
        #[cfg(any(test, feature = "s0-probes"))]
        "s0.lifecycle" | "s0.ready" => return lifecycle_probe::dispatch(op, args),
        "selftest" => {
            let (left, _right) = std::os::unix::net::UnixDatagram::pair().map_err(|_| "pair")?;
            left.set_nonblocking(true).map_err(|_| "pair")?;
            let (yaml, _) = profile::prepare(field(args, "text")?, args)?;
            let mut demo = Session::open("test", false, vec![])?;
            let home = field(args, "home")?;
            demo.init(home, &yaml, args, &[])?;
            let rules = demo.call("rule.list", json!({}))?;
            if rules["rules"][0]["target"] != "REJECT"
                || rules["rules"][1]["target"] != "媒体"
                || rules["rules"][2]["target"] != "DIRECT"
            {
                return Err("ruleCheck");
            }
            demo.call("config.patch", json!({"mode":"global"}))?;
            if demo.snapshot()?["mode"] != "global" {
                return Err("mode");
            }
            demo.call("config.patch", json!({"mode":"rule"}))?;
            demo.call(
                "proxy.select",
                json!({"group":"默认出口","proxy":"海岸 02"}),
            )?;
            let before = demo.snapshot()?;
            if before["picks"]["默认出口"] != "海岸 02" {
                return Err("pick");
            }
            let blocked = Network {
                access: std::sync::OnceLock::new(),
                protected: false,
                physical: None,
                pressure: FdPressure::new(),
                dns: vec![],
            };
            if blocked.protect(RawSocket(left.as_raw_fd() as _)) {
                return Err("guard");
            }
            let after = demo.attach(copy_fd(left.as_raw_fd())?)?;
            if after["running"] != true {
                return Err("inactive");
            }
            let stats = demo.observe(&json!({"details":true, "memory":true}))?;
            if stats["count"] != 0
                || stats["tx"] != 0
                || demo.disconnect(&json!({"target":"999999"})) != Err("expired")
            {
                return Err("observe");
            }
            let path = std::path::Path::new(home).join("config.yaml");
            std::fs::write(&path, "proxies: [broken").map_err(|_| "write")?;
            let rejected = demo.call("config.apply", json!({}));
            let _ = std::fs::remove_file(&path);
            if rejected != Err("config.apply") || demo.snapshot()?["picks"] != before["picks"] {
                return Err("retention");
            }
            demo.call("tun.stop", json!({}))?;
            demo.tun_sent = false;
            if demo.engine.is_running()
                || !lifecycle::Owner::drain(&mut demo)
                || left.local_addr().is_err()
            {
                return Err("stop");
            }
            return Ok(after);
        }
        _ => {}
    }
    let epoch = field(args, "epoch")?;
    let mut lease = LIVE.lease(epoch, op == "open", op == "attach")?;
    if op == "open" {
        if args["protected"] != true {
            return Err("guard");
        }
        offline::stop();
        let (yaml, meta) = profile::prepare(field(args, "text")?, args)?;
        if meta["revision"] != args["revision"] {
            return Err("revision");
        }
        let dns: Vec<SocketAddr> =
            serde_json::from_value(args["dns"].clone()).map_err(|_| "dns")?;
        let ipv6 = args["ipv6"] == true;
        let custom = args["customDns"] == true;
        if dns.is_empty()
            || (custom && dns.len() > 4)
            || !dns.iter().all(|d| network::valid_resolver(d, ipv6))
        {
            return Err(if custom { "dnsInput" } else { "dns" });
        }
        lease.owner = Some(Session::controlled(
            epoch,
            true,
            dns.clone(),
            None,
            lease.stop.clone(),
        )?);
        let live = lease.owner.as_mut().ok_or("expired")?;
        let result = live.init(field(args, "home")?, &yaml, args, &dns)?;
        if custom {
            // Reject an unreachable override before asking the OS to change any routes.
            let reply = live
                .call("dns.query", json!({"name":"example.org","qtype":"A"}))
                .map_err(|_| "dnsCheck")?;
            if reply["rcode"] != 0
                || !reply["answers"].as_array().is_some_and(|records| {
                    records.iter().any(|row| {
                        row["rtype"] == 1
                            && row["data"]
                                .as_str()
                                .is_some_and(|s| s.parse::<std::net::Ipv4Addr>().is_ok())
                    })
                })
            {
                return Err("dnsCheck");
            }
        }
        lease.stop.check()?;
        lease.initialized = true;
        return Ok(result);
    }
    let live = lease.owner.as_mut().ok_or("expired")?;
    lease.stop.check()?;
    let result = match op {
        "attach" => live.attach(lease.staged.take().ok_or("descriptor")?),
        "status" => live.snapshot(),
        "handover" => {
            if !live.tun_sent || !live.engine.is_running() || live.engine.tun_fault().is_some() {
                return Err("tun");
            }
            // The ArkTS owner validated the same resolver policy and tunnel.
            // Drop obsolete pools, probes and cache entries without retiring the TUN.
            live.batch.take();
            live.call("network.update", json!({"interfaceChanged":true}))?;
            live.snapshot()
        }
        "usage.take" => usage::take(&live.engine),
        "usage.ack" => {
            let id = field(args, "target")?.parse::<u64>().map_err(|_| "input")?;
            live.engine.usage_ack(id);
            Ok(json!(true))
        }
        "usage.stop" => {
            live.engine.usage_stop();
            Ok(json!(true))
        }
        "observe" => live.observe(args),
        "disconnect" => live.disconnect(args),
        "probe" => {
            live.batch = Some(observe::Batch::start(live.hub.clone(), args)?);
            Ok(json!(true))
        }
        "cancel" => {
            live.batch.take();
            Ok(json!(true))
        }
        "poll" => {
            let result = live.batch.as_mut().ok_or("expired")?.poll();
            if result.as_ref().map_or(true, |r| r["done"] == true) {
                live.batch.take();
            }
            result
        }
        "mode" => {
            live.call("config.patch", json!({"mode":field(args,"mode")?}))?;
            live.snapshot()
        }
        "pick" => live.pick(field(args, "group")?, field(args, "node")?),
        "delay" => {
            let resp=live.call("delay.test",json!({"proxy":field(args,"node")?,"url":"https://www.gstatic.com/generate_204","timeout":5000}))?;
            Ok(resp["value"].clone())
        }
        _ => Err("command"),
    };
    lease.stop.check()?;
    result
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn flow_control(command: i32, token: *const c_char, fd: i32) -> i32 {
    std::panic::catch_unwind(|| {
        if token.is_null() {
            return lifecycle::UNKNOWN;
        }
        let Ok(epoch) = unsafe { CStr::from_ptr(token) }.to_str() else {
            return lifecycle::UNKNOWN;
        };
        if epoch.len() != 32
            || !epoch
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            return lifecycle::UNKNOWN;
        }
        match command {
            1 => i32::from(LIVE.reserve(epoch).is_ok()),
            2 => i32::from(LIVE.stage(epoch, || copy_fd(fd)).is_ok()),
            3 => LIVE.stop(epoch),
            4 => LIVE.state(epoch),
            5 => page_io::release(epoch),
            _ => lifecycle::UNKNOWN,
        }
    })
    .unwrap_or(lifecycle::FAILED)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn flow_invoke(input: *const c_char) -> *mut c_char {
    unsafe { bridge_budget::invoke(input) }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn flow_free(p: *mut c_char) {
    unsafe { bridge_budget::free(p) }
}
