use super::*;
use concord_common::{ConnRecord, InboundKind, Network as Protocol};
use sha2::{Digest, Sha256};
use std::net::IpAddr;
use std::sync::Weak;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};

const SCOPE: &str = "endpointScope";
const LIFETIME: Duration = Duration::from_secs(240);
const PORTS: [u16; 8] = [41604, 41605, 41606, 41607, 41624, 41625, 41626, 41627];
static READER: Mutex<Weak<Trial>> = Mutex::new(Weak::new());

struct Plan {
    batch: String,
    hosts: [Option<IpAddr>; 2],
    first: u16,
}

impl Plan {
    fn new(batch: &str, hosts: [&str; 2]) -> Res<Self> {
        if batch.len() != 16
            || !batch
                .bytes()
                .all(|v| v.is_ascii_digit() || (b'a'..=b'f').contains(&v))
        {
            return Err(SCOPE);
        }
        let mut ips = [None; 2];
        for (i, value) in hosts.iter().enumerate() {
            if value.is_empty() {
                continue;
            }
            let ip: IpAddr = value.parse().map_err(|_| SCOPE)?;
            if ip.is_ipv6() != (i == 1) || !profile::guard::local(ip) || ip.to_string() != *value {
                return Err(SCOPE);
            }
            ips[i] = Some(ip);
        }
        if ips.iter().all(Option::is_none) {
            return Err(SCOPE);
        }
        let first = 44000 + (u16::from_str_radix(&batch[..4], 16).map_err(|_| SCOPE)? % 100) * 128;
        Ok(Self {
            batch: batch.into(),
            hosts: ips,
            first,
        })
    }

    fn fixture(&self) -> (String, [Option<u32>; 8]) {
        let mut text = format!(
            "proxies:\n  - {{name: scope-{}, type: socks5, server: unused.example.org, port: 1}}\nproxy-groups:\n  - {{name: S06-A, type: select, proxies: [DIRECT]}}\n  - {{name: S06-B, type: select, proxies: [DIRECT]}}\nrules:\n",
            self.batch
        );
        let mut rules = [None; 8];
        let mut row = 0;
        for (i, port) in PORTS.iter().enumerate() {
            let Some(ip) = self.hosts[(i / 2) % 2] else {
                continue;
            };
            let actor = if i < 4 { "A" } else { "B" };
            let net = if i % 2 == 0 { "TCP" } else { "UDP" };
            let (cidr, bits) = if ip.is_ipv4() {
                ("IP-CIDR", 32)
            } else {
                ("IP-CIDR6", 128)
            };
            let src = self.first + 16 * i as u16;
            text.push_str(&format!("  - AND,((NETWORK,{net}),(SRC-PORT,{src}-{}),(DST-PORT,{port}),({cidr},{ip}/{bits},no-resolve)),S06-{actor}\n",src+15));
            rules[i] = Some(row);
            row += 1;
        }
        text.push_str("  - MATCH,REJECT\n");
        (text, rules)
    }
}

pub(super) struct Trial {
    plan: Plan,
    epoch: String,
    label: String,
    filter: String,
    rules: [Option<u32>; 8],
    started: Instant,
    active: AtomicBool,
    ended: AtomicBool,
    tick: AtomicU32,
    slots: [AtomicU64; 8],
}

impl Trial {
    fn new(plan: Plan, epoch: &str, args: &Value) -> Res<Self> {
        let (source, rules) = plan.fixture();
        let mode = field(&args["scope"], "mode")?;
        let names = args["scope"]["bundles"]
            .as_array()
            .filter(|v| v.len() == 1)
            .ok_or(SCOPE)?;
        let actor = match names[0].as_str() {
            Some("cn.seplanet.flclash.scopea") => "A",
            Some("cn.seplanet.flclash.scopeb") => "B",
            _ => return Err(SCOPE),
        };
        if !matches!(mode, "only" | "except")
            || args["op"] != "open"
            || args["protected"] != true
            || args["mode"] != "rule"
            || args["customDns"] == true
            || field(args, "text")?.trim() != source.trim()
            || (plan.hosts[1].is_some() && args["ipv6"] != true)
            || !args["fallback"].as_str().unwrap_or_default().is_empty()
            || ["custom", "muted", "lanGrants"].iter().any(|k| {
                args.get(k)
                    .is_some_and(|v| v.as_array().is_none_or(|list| !list.is_empty()))
            })
        {
            return Err(SCOPE);
        }
        Ok(Self {
            plan,
            epoch: epoch.into(),
            label: hex::encode(&Sha256::digest(epoch.as_bytes())[..8]),
            filter: format!("{mode}{actor}"),
            rules,
            started: Instant::now(),
            active: AtomicBool::new(false),
            ended: AtomicBool::new(false),
            tick: AtomicU32::new(0),
            slots: std::array::from_fn(|_| AtomicU64::new(0)),
        })
    }

    pub(super) fn policy(&self, engine: &Engine) -> bool {
        let expected = self.rules.iter().flatten().count();
        let rules = engine.rules();
        if rules.len() != expected + 1
            || rules[expected].kind != "Match"
            || rules[expected].target != "REJECT"
            || rules[expected].disabled
        {
            return false;
        }
        self.rules.iter().enumerate().all(|(i, index)| {
            index.is_none_or(|n| {
                let rule = &rules[n as usize];
                rule.kind == "AND"
                    && !rule.disabled
                    && rule.target == if i < 4 { "S06-A" } else { "S06-B" }
            })
        })
    }

    pub(super) fn snapshot(&self, running: bool, valid: bool) {
        if !valid || (!running && self.active.load(Ordering::Acquire)) {
            self.stop();
        } else if running {
            self.active.store(true, Ordering::Release);
        }
    }

    pub(super) fn stop(&self) {
        self.ended.store(true, Ordering::Release);
    }

    pub(super) fn enabled(&self) -> bool {
        self.active.load(Ordering::Acquire)
            && !self.ended.load(Ordering::Acquire)
            && self.started.elapsed() < LIFETIME
    }

    pub(super) fn request(&self, record: &ConnRecord) {
        let meta = &record.meta;
        if !self.enabled() || meta.inbound.kind != InboundKind::Tun || meta.inbound.host {
            return;
        }
        let Some(i) = PORTS.iter().position(|p| *p == meta.dst_port) else {
            return;
        };
        let Some(ip) = self.plan.hosts[(i / 2) % 2] else {
            return;
        };
        if meta.dst_ip != Some(ip)
            || !meta.host.is_empty()
            || meta.network
                != if i % 2 == 0 {
                    Protocol::Tcp
                } else {
                    Protocol::Udp
                }
        {
            return;
        }
        let Some(bit) = meta
            .src
            .port()
            .checked_sub(self.plan.first + 16 * i as u16)
            .filter(|slot| *slot < 16)
        else {
            return;
        };
        let expected = if i < 4 { "S06-A" } else { "S06-B" };
        let matched = record.rule_index == self.rules[i]
            && record.rule.as_ref() == "AND"
            && record.direct
            && record.chains.len() == 2
            && record.chains[0].as_ref() == "DIRECT"
            && record.chains[1].as_ref() == expected;
        // One bit per controlled source slot. No address, packet or connection metadata survives.
        let seen = 1u64 << bit;
        let value = seen
            | (seen << 16) * u64::from(matched)
            | (seen << 32) * u64::from(record.failure.get().is_some());
        if self.slots[i].fetch_or(value, Ordering::AcqRel) & seen != 0 {
            self.slots[i].fetch_or(seen << 48, Ordering::AcqRel);
        }
    }

    fn report(&self) -> String {
        let rows: Vec<_> = self
            .slots
            .iter()
            .map(|bits| {
                let value = bits.load(Ordering::Acquire);
                [
                    value as u16,
                    (value >> 16) as u16,
                    (value >> 32) as u16,
                    (value >> 48) as u16,
                ]
            })
            .collect();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as u64;
        json!({"batch":self.plan.batch,"time":now,"session":self.label,"filter":self.filter,
            "tick":self.tick.fetch_add(1,Ordering::Relaxed)+1,"live":self.enabled(),
            "ms":self.started.elapsed().as_millis() as u64, "rows":rows})
        .to_string()
    }
}

fn live_trial(
    plan: Plan,
    epoch: &str,
    args: &Value,
    expected: &str,
    scenario: Option<&str>,
) -> Res<Trial> {
    if args["customDns"] != false
        || args["ipv6"] != plan.hosts[1].is_some()
        || args["picks"].as_object().is_none_or(|v| !v.is_empty())
        || args["scope"].as_object().is_none_or(|v| v.len() != 2)
        || args["fallback"] != ""
        || ["custom", "muted"]
            .iter()
            .any(|k| args[*k].as_array().is_none_or(|v| !v.is_empty()))
        || scenario.is_some_and(|name| expected != "onlyA" || !live_lifecycle::known_kind(name))
    {
        return Err(SCOPE);
    }
    let trial = Trial::new(plan, epoch, args)?;
    if trial.filter != expected {
        return Err(SCOPE);
    }
    Ok(trial)
}

fn compiled_plan() -> Res<Plan> {
    Plan::new(
        option_env!("FLOW_SCOPE_BATCH").ok_or(SCOPE)?,
        [
            option_env!("FLOW_SCOPE_V4").unwrap_or(""),
            option_env!("FLOW_SCOPE_V6").unwrap_or(""),
        ],
    )
}

#[cfg(test)]
pub(super) fn test_live_fixture() -> Res<String> {
    Ok(compiled_plan()?.fixture().0)
}

fn compiled_trial(epoch: &str, args: &Value) -> Res<Trial> {
    live_trial(
        compiled_plan()?,
        epoch,
        args,
        option_env!("FLOW_SCOPE_FILTER").unwrap_or("onlyA"),
        option_env!("FLOW_S003_KIND"),
    )
}

// Authorisation-time validation must not install an observation or start a session.
pub(super) fn validate_live(args: &Value) -> Res<()> {
    compiled_trial("validation", args).map(drop)
}

pub(super) fn install(epoch: &str, args: &Value, events: &observe::Events) -> Res<()> {
    if option_env!("FLOW_SCOPE_BATCH").is_none() && option_env!("FLOW_S003_KIND").is_none() {
        return Ok(());
    }
    let trial = Arc::new(compiled_trial(epoch, args)?);
    let mut reader = READER.try_lock().map_err(|_| "busy")?;
    events.scope.set(trial.clone()).map_err(|_| SCOPE)?;
    *reader = Arc::downgrade(&trial);
    Ok(())
}

pub(super) fn read(args: &Value) -> Res<Value> {
    let epoch = field(args, "epoch")?;
    let trial = READER.try_lock().map_err(|_| "busy")?.upgrade();
    Ok(Value::String(
        trial
            .filter(|t| t.epoch == epoch)
            .map_or_else(String::new, |t| t.report()),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use concord_common::{CoreEvent, EventSink};
    use std::io;

    fn plan() -> Plan {
        Plan::new("0123456789abcdef", ["192.168.9.14", "fd12:2::4"]).unwrap()
    }

    fn fixture() -> Value {
        json!({"op":"open","protected":true,"mode":"rule","text":plan().fixture().0,
            "ipv6":true, "scope":{"mode":"only","bundles":["cn.seplanet.flclash.scopea"]}})
    }

    #[test]
    fn manual_setup_profile_shape_is_stable_for_empty_and_paired_labs() {
        for hosts in [
            ["", ""],
            ["192.168.9.14", ""],
            ["", "fd12:2::4"],
            ["192.168.9.14", "fd12:2::4"],
        ] {
            let offline = hosts == ["", ""];
            let setup = if offline {
                let mut p = plan();
                p.hosts = [None, None];
                p.batch = "none".to_string();
                p
            } else {
                Plan::new("0123456789abcdef", hosts).unwrap()
            };
            let args = json!({"op":"parse", "scope":{"mode":"only","bundles":["cn.seplanet.flclash.scopea"]},
                "custom":[], "muted":[], "fallback":""});
            let source = setup.fixture().0;
            let (_, details) = profile::prepare(&source, &args).unwrap();
            assert_eq!(
                details["effective"],
                1 + 4 * setup.hosts.iter().flatten().count()
            );
            assert_eq!(details["counts"]["REJECT"], 1);
            assert_eq!(details["nodes"], json!([format!("scope-{}", setup.batch)]));
            assert_eq!(details["groups"].as_array().unwrap().len(), 2);
            for i in 0..2 {
                assert_eq!(details["groups"][i]["nodes"], json!(["DIRECT"]));
            }
            let mut live = args;
            live["op"] = json!("open");
            live["ipv6"] = json!(setup.hosts[1].is_some());
            let (_, applied) = profile::prepare(&source, &live).unwrap();
            assert_eq!(applied["revision"], details["revision"]);
        }
    }

    #[test]
    fn compiled_profile_is_the_only_allowed_live_fixture() {
        let (Some(batch), selection) = (
            option_env!("FLOW_SCOPE_BATCH"),
            option_env!("FLOW_SCOPE_FILTER").unwrap_or("onlyA"),
        ) else {
            assert_eq!(validate_live(&fixture()), Err(SCOPE));
            return;
        };
        let host_v6 = option_env!("FLOW_SCOPE_V6").is_some_and(|v| !v.is_empty());
        let mode = if selection.starts_with("only") {
            "only"
        } else {
            "except"
        };
        let bundle = if selection.ends_with('A') {
            "cn.seplanet.flclash.scopea"
        } else {
            "cn.seplanet.flclash.scopeb"
        };
        let text = test_live_fixture().unwrap();
        let mut request = json!({"op":"open","protected":true,"mode":"rule","text":text,
            "ipv6":host_v6,"customDns":false,"picks":{},"fallback":"","custom":[],"muted":[],
            "scope":{"mode":mode,"bundles":[bundle]}});
        validate_live(&request).unwrap();
        request["text"] = json!(text.replace(batch, "different"));
        assert_eq!(validate_live(&request), Err(SCOPE));
    }

    #[test]
    fn paired_preflight_rejects_mixed_builds_and_lifecycle_outside_only_a() {
        let mut args = fixture();
        args["customDns"] = json!(false);
        args["picks"] = json!({});
        args["fallback"] = json!("");
        args["custom"] = json!([]);
        args["muted"] = json!([]);
        for kind in ["open5", "open10", "pick5", "pick10", "attach16", "drain20"] {
            live_trial(plan(), "e", &args, "onlyA", Some(kind)).unwrap();
        }
        assert!(live_trial(plan(), "e", &args, "onlyA", Some("other")).is_err());
        for (name, value) in [
            ("picks", json!({"S06-A":"DIRECT"})),
            ("customDns", json!(true)),
            ("ipv6", json!(false)),
            ("fallback", json!(null)),
            ("custom", json!(null)),
            ("muted", json!([0])),
            ("lanGrants", json!([{}])),
            (
                "scope",
                json!({"mode":"only","bundles":["cn.seplanet.flclash.scopea"],"extra":true}),
            ),
        ] {
            let mut changed = args.clone();
            changed[name] = value;
            assert!(
                live_trial(plan(), "e", &changed, "onlyA", None).is_err(),
                "{name}"
            );
        }
        for mode in ["only", "except"] {
            for actor in ["A", "B"] {
                let filter = format!("{mode}{actor}");
                let package = format!("cn.seplanet.flclash.scope{}", actor.to_ascii_lowercase());
                args["scope"] = json!({"mode":mode,"bundles":[package]});
                live_trial(plan(), "e", &args, &filter, None).unwrap();
                if filter != "onlyA" {
                    assert!(live_trial(plan(), "e", &args, "onlyA", None).is_err());
                    assert!(live_trial(plan(), "e", &args, &filter, Some("attach16")).is_err());
                }
            }
        }
        if option_env!("FLOW_SCOPE_BATCH").is_none() {
            assert_eq!(validate_live(&args), Err(SCOPE));
        }
    }

    fn row(i: usize) -> ConnRecord {
        let mut item = observe::sample();
        item.meta.network = if i % 2 == 0 {
            Protocol::Tcp
        } else {
            Protocol::Udp
        };
        item.meta.inbound.kind = InboundKind::Tun;
        item.meta.dst_port = PORTS[i];
        item.meta.host = Default::default();
        item.meta.dst_ip = plan().hosts[(i / 2) % 2];
        item.meta.src.set_port(plan().first + 16 * i as u16);
        item.meta.process = "private app label".into();
        item.meta.sniff_host = "personal.example.com".into();
        item.rule_index = Some(i as u32);
        item.rule = "AND".into();
        item.chains = Box::new([
            Arc::from("DIRECT"),
            Arc::from(if i < 4 { "S06-A" } else { "S06-B" }),
        ]);
        item.direct = true;
        item
    }

    #[test]
    fn plan_requires_the_exact_controlled_profile_and_app_filter() {
        for (a, b) in [
            ("", ""),
            ("127.0.0.1", ""),
            ("8.8.8.8", ""),
            ("172.19.0.2", ""),
            ("", "fdfe:dcba:9876::2"),
            ("", "::1"),
            ("fd01::1", ""),
            ("", "2001:db8::1"),
        ] {
            assert!(Plan::new("1234567890abcdef", [a, b]).is_err());
        }
        assert!(Plan::new("0123456789abcdef", ["", "fd00:12::1"]).is_ok());
        let args = fixture();
        let (yaml, summary) = profile::prepare(field(&args, "text").unwrap(), &args).unwrap();
        assert_eq!(summary["effective"], 9);
        assert_eq!(summary["restrictedTargets"], 0);
        network::Access::checked(&args, &yaml).unwrap();
        Trial::new(plan(), "epoch", &args).unwrap();
        for (key, v) in [
            ("scope", json!({"mode":"all","bundles":[]})),
            ("scope", json!({"mode":"only","bundles":["org.other.app"]})),
            ("op", json!("offline.open")),
            ("protected", json!(false)),
            ("mode", json!("direct")),
            (
                "text",
                json!(plan().fixture().0.replace("MATCH,REJECT", "MATCH,DIRECT")),
            ),
            ("custom", json!(["DOMAIN,example.org,DIRECT"])),
            ("fallback", json!("DIRECT")),
            ("muted", json!(["MATCH,REJECT"])),
            ("ipv6", json!(false)),
        ] {
            let mut changed = args.clone();
            changed[key] = v;
            assert!(Trial::new(plan(), "epoch", &changed).is_err(), "{key}");
        }
    }

    #[test]
    fn counters_require_tun_ip_family_protocol_ports_rule_and_real_exit() {
        let trial = Arc::new(Trial::new(plan(), "sensitive epoch", &fixture()).unwrap());
        let events = observe::Events::new(EventBus::new());
        events.scope.set(trial.clone()).ok().unwrap();
        let read = || serde_json::from_str::<Value>(&trial.report()).unwrap();
        let emit = |r| events.publish(CoreEvent::Request(Arc::new(r)));
        emit(row(0));
        assert_eq!(read()["rows"][0], json!([0, 0, 0, 0]));
        trial.snapshot(true, true);
        assert!(events.enabled());
        for index in 0..7 {
            let mut ignored = row(0);
            match index {
                0 => ignored.meta.inbound.kind = InboundKind::Http,
                1 => ignored.meta.inbound.host = true,
                2 => ignored.meta.dst_ip = Some("192.168.9.15".parse().unwrap()),
                3 => ignored.meta.src.set_port(9999),
                4 => ignored.meta.network = Protocol::Udp,
                5 => ignored.meta.dst_port = 443,
                _ => ignored.meta.host = "private.example.com".into(),
            }
            emit(ignored);
        }
        assert_eq!(read()["rows"][0], json!([0, 0, 0, 0]));
        for i in 0..8 {
            emit(row(i));
        }
        for i in 0..8 {
            assert_eq!(read()["rows"][i], json!([1, 1, 0, 0]));
        }
        let mut wrong = row(0);
        wrong.meta.src.set_port(plan().first + 1);
        wrong.rule_index = Some(2);
        emit(wrong);
        let mut wrong = row(0);
        wrong.meta.src.set_port(plan().first + 2);
        wrong.direct = false;
        emit(wrong);
        let mut wrong = row(0);
        wrong.meta.src.set_port(plan().first + 3);
        wrong.chains[1] = Arc::from("other");
        emit(wrong);
        let failed = row(0);
        failed
            .failure
            .set(concord_common::ConnFailure::of(&io::Error::other(
                "private error",
            )))
            .unwrap();
        emit(failed);
        assert_eq!(read()["rows"][0], json!([15, 1, 1, 1]));
        let raw = trial.report();
        for hidden in [
            "sensitive",
            "private",
            "personal",
            "192.168.",
            "fd12:",
            "example",
            "DIRECT",
            "S06-A",
            "source",
        ] {
            assert!(!raw.contains(hidden));
        }
        trial.stop();
        trial.snapshot(true, true);
        assert!(!trial.enabled());
        let before = read()["rows"].clone();
        emit(row(2));
        assert_eq!(read()["rows"], before);
    }

    #[test]
    fn ambiguous_loss_of_mode_or_expiry_never_rearms_a_reader() {
        let mut trial = Trial::new(plan(), "epoch", &fixture()).unwrap();
        trial.snapshot(true, true);
        trial.started = Instant::now() - LIFETIME;
        assert!(!trial.enabled());
        let trial = Trial::new(plan(), "epoch", &fixture()).unwrap();
        trial.snapshot(true, true);
        trial.snapshot(true, false);
        trial.snapshot(true, true);
        assert!(!trial.enabled());
    }

    #[test]
    fn dedicated_rules_and_selectors_survive_a_real_isolated_engine_apply() {
        struct Scratch(std::path::PathBuf);
        impl Drop for Scratch {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let home = std::env::temp_dir().join(format!("fl-scope-host-{}", std::process::id()));
        std::fs::create_dir(&home).unwrap();
        let scratch = Scratch(home);
        let args = fixture();
        let (yaml, _) = profile::prepare(field(&args, "text").unwrap(), &args).unwrap();
        let trial = Trial::new(plan(), "test", &args).unwrap();
        let mut session = Session::open("test", false, vec![]).unwrap();
        session
            .call(
                "core.hello",
                json!({"protocol":{"min":1,"max":1},"client":{"name":"local-scope","version":"1"}}),
            )
            .unwrap();
        session
            .call(
                "core.init",
                json!({"home":scratch.0.to_str().unwrap(),"sdkInt":26}),
            )
            .unwrap();
        let path = scratch.0.join("config.yaml");
        std::fs::write(&path, yaml).unwrap();
        session
            .call("config.apply", json!({"selection":{}}))
            .unwrap();
        std::fs::remove_file(path).unwrap();
        session.ipv6 = true;
        let state = session.snapshot().unwrap();
        assert_eq!(state["picks"]["S06-A"], "DIRECT");
        assert_eq!(state["picks"]["S06-B"], "DIRECT");
        assert_eq!(state["mode"], "rule");
        assert!(!session.engine.is_running());
        assert!(trial.policy(&session.engine));
        assert!(lifecycle::Owner::drain(&mut session));
    }
}

#[path = "scope_ingress.rs"]
pub(super) mod ingress;
