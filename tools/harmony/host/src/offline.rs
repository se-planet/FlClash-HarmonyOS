// User-triggered latency checks while the VPN is disconnected. A private core has
// no TUN, listeners, subscriptions, automatic groups or access to the live session.
use super::*;
use std::collections::{HashMap, HashSet};
use std::os::unix::fs::DirBuilderExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU8, Ordering};

#[derive(Clone)]
pub(super) struct Physical {
    id: i32,
    failed: Arc<AtomicU8>,
}

// NetConn_NetHandle in net_connection_type.h consists of a single int32_t netId.
#[cfg(target_env = "ohos")]
#[link(name = "net_connection")]
unsafe extern "C" {
    fn OH_NetConn_GetDefaultNet(net: *mut i32) -> i32;
    fn OH_NetConn_BindSocket(fd: i32, net: *mut i32) -> i32;
}

impl Physical {
    pub(super) fn bind(&self, fd: i32) -> bool {
        #[cfg(target_env = "ohos")]
        let error = unsafe {
            let mut net = 0i32;
            if OH_NetConn_GetDefaultNet(&mut net) != 0 {
                1
            } else if net != self.id {
                2
            } else if OH_NetConn_BindSocket(fd, &mut net) != 0 {
                3
            } else {
                0
            }
        };
        #[cfg(not(target_env = "ohos"))]
        let error = {
            let _ = (self.id, fd);
            3
        };
        if error != 0 {
            let _ = self
                .failed
                .compare_exchange(0, error, Ordering::Relaxed, Ordering::Relaxed);
        }
        error == 0
    }
}

struct Scratch(PathBuf);

impl Scratch {
    fn new(cache: &str, epoch: &str) -> Res<Self> {
        if !Path::new(cache).is_absolute() || !valid_token(epoch) {
            return Err("home");
        }
        let dir = Path::new(cache).join(format!("latency-{epoch}"));
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&dir)
            .map_err(|_| "home")?;
        Ok(Self(dir))
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

struct Job {
    session: Session,
    _home: Scratch,
    net: Physical,
    remaining: HashSet<String>,
    url: String,
    token: String,
    last: Instant,
    opened: Instant,
}

static OFFLINE: Mutex<Option<Job>> = Mutex::new(None);

fn valid_token(token: &str) -> bool {
    token.len() == 32 && token.bytes().all(|c| c.is_ascii_hexdigit())
}

pub(super) fn valid_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    let (host, path) = rest.split_once('/').unwrap_or((rest, ""));
    let Some((_, zone)) = host.rsplit_once('.') else {
        return false;
    };
    url.len() <= 512
        && host.len() <= 253
        && zone.len() >= 2
        && zone.bytes().all(|b| b.is_ascii_lowercase())
        && !matches!(
            zone,
            "localhost"
                | "local"
                | "internal"
                | "intranet"
                | "corp"
                | "private"
                | "localdomain"
                | "lan"
                | "home"
                | "arpa"
                | "onion"
                | "example"
                | "invalid"
                | "test"
        )
        && host.split('.').all(|part| {
            (1..=63).contains(&part.len())
                && !part.starts_with('-')
                && !part.ends_with('-')
                && part
                    .bytes()
                    .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        })
        && path.bytes().enumerate().all(|(i, b)| {
            b.is_ascii_alphanumeric()
                || b"_./~-".contains(&b)
                || (b == b'%'
                    && path
                        .as_bytes()
                        .get(i + 1..i + 3)
                        .is_some_and(|hex| hex.iter().all(u8::is_ascii_hexdigit)))
        })
}

fn names(args: &Value, limit: usize) -> Res<Vec<String>> {
    let list: Vec<String> = serde_json::from_value(args["names"].clone()).map_err(|_| "input")?;
    if list.is_empty()
        || list.len() > limit
        || list.iter().any(|s| s.is_empty() || s.len() > 1024)
        || list.iter().collect::<HashSet<_>>().len() != list.len()
    {
        return Err("input");
    }
    Ok(list)
}

// Use only the saved concrete proxies and any concrete upstreams they require.
// An unresolved chain must never become a silent direct connection.
pub(super) fn minimal(args: &Value) -> Res<(String, Vec<String>)> {
    let requested = names(args, 128)?;
    let (yaml, meta) = profile::prepare(field(args, "text")?, args)?;
    if meta["revision"] != args["revision"] {
        return Err("revision");
    }
    let mut raw = concord_config::parse_raw(yaml.as_bytes()).map_err(|_| "yaml")?;
    let mut edges = HashMap::new();
    for node in &raw.proxies {
        let name = node.get("name").and_then(Value::as_str).ok_or("target")?;
        if matches!(
            name,
            "DIRECT" | "REJECT" | "REJECT-DROP" | "GLOBAL" | "PASS" | "COMPATIBLE"
        ) {
            continue;
        }
        let mut via = node
            .iter()
            .filter(|(key, _)| key.replace('_', "-").eq_ignore_ascii_case("dialer-proxy"));
        let next = match via.next() {
            None => "",
            Some((_, val)) => val.as_str().ok_or("target")?,
        };
        if via.next().is_none() {
            edges.insert(name.to_owned(), next.to_owned());
        }
    }
    let mut keep = HashSet::new();
    let mut accepted = Vec::new();
    for name in requested {
        let mut path = HashSet::new();
        let mut current = name.as_str();
        while !current.is_empty() && path.len() < 32 && path.insert(current.to_owned()) {
            let Some(next) = edges.get(current) else {
                break;
            };
            current = next;
        }
        if current.is_empty() {
            keep.extend(path);
            accepted.push(name);
        }
    }
    raw.proxies.retain(|node| {
        node.get("name")
            .and_then(Value::as_str)
            .is_some_and(|n| keep.contains(n))
    });
    profile::node_dns::retain_for_probe(&mut raw)?;
    raw.proxy_groups.clear();
    raw.sub_rules.clear();
    raw.rules = concord_config::RuleLines::default();
    raw.rules.push("MATCH,REJECT");
    raw.general.insert("log-level".into(), json!("silent"));
    raw.dns
        .insert("default-nameserver".into(), json!(["system"]));
    if args["probeDoh"] == true {
        for key in ["default-nameserver", "nameserver", "proxy-server-nameserver"] {
            raw.dns.insert(key.into(), json!(["https://1.1.1.1/dns-query"]));
        }
    }
    Ok((concord_config::raw_to_yaml(&raw), accepted))
}

fn open(epoch: &str, args: &Value) -> Res<Value> {
    let mut slot = OFFLINE.lock().map_err(|_| "lock")?;
    if LIVE.occupied()? || slot.is_some() {
        return Err("conflict");
    }
    let id = field(args, "target")?
        .parse::<i32>()
        .ok()
        .filter(|id| *id > 0)
        .ok_or("network")?;
    let url = field(args, "url")?;
    if !valid_url(url) {
        return Err("probeUrl");
    }
    let dns: Vec<SocketAddr> = serde_json::from_value(args["dns"].clone()).map_err(|_| "dns")?;
    if dns.is_empty() || !dns.iter().all(|d| network::valid_resolver(d, false)) {
        return Err("dns");
    }
    let (yaml, accepted) = minimal(args)?;
    if accepted.is_empty() {
        return Ok(json!([]));
    }
    let home = Scratch::new(field(args, "home")?, epoch)?;
    let net = Physical {
        id,
        failed: Arc::new(AtomicU8::new(0)),
    };
    let mut session = Session::on_network(epoch, false, dns.clone(), Some(net.clone()))?;
    // Concord writes even its ProfileSource::Text to disk. init's 0600 working
    // file is removed as soon as config.apply returns. Scratch also guards errors.
    let status = session.init(
        home.0.to_str().ok_or("home")?,
        &yaml,
        &json!({"op":"offline.open", "probeDoh":args["probeDoh"] == true}),
        &dns,
    )?;
    if status["running"] != false || status["faults"] != 0 {
        return Err("listener");
    }
    let key = epoch.to_owned();
    // A suspended or killed ArkTS caller must not retain the worker indefinitely.
    std::thread::Builder::new()
        .spawn(move || {
            loop {
                std::thread::sleep(Duration::from_secs(2));
                let Ok(mut slot) = OFFLINE.lock() else { return };
                let Some(job) = slot.as_ref().filter(|j| j.session.epoch == key) else {
                    return;
                };
                if job.expired() {
                    slot.take();
                    return;
                }
            }
        })
        .map_err(|_| "runtime")?;
    *slot = Some(Job {
        session,
        _home: home,
        net,
        remaining: accepted.iter().cloned().collect(),
        url: url.to_string(),
        token: String::new(),
        last: Instant::now(),
        opened: Instant::now(),
    });
    Ok(json!(accepted))
}

impl Job {
    fn expired(&self) -> bool {
        self.last.elapsed() > Duration::from_secs(15)
            || self.opened.elapsed() > Duration::from_secs(360)
    }

    fn run(&mut self, op: &str, args: &Value) -> Res<Value> {
        if self.expired() {
            return Err("timeout");
        }
        match self.net.failed.load(Ordering::Relaxed) {
            0 => {}
            1 => return Err("networkCheck"),
            2 => return Err("network"),
            _ => return Err("socketBind"),
        }
        self.last = Instant::now();
        let token = field(args, "target")?;
        if op == "offline.probe" {
            let list = names(args, observe::DELAY_BATCH_LIMIT)?;
            if self.session.batch.is_some()
                || !valid_token(token)
                || token == self.token
                || !list.iter().all(|n| self.remaining.contains(n))
            {
                return Err("target");
            }
            let mut req = json!({"kind":"delay","node":"","names":list,"url":self.url});
            if let Some(timeout) = args.get("nodeTimeoutMs") {
                req["nodeTimeoutMs"] = timeout.clone();
            }
            self.session.batch = Some(observe::Batch::start(self.session.hub.clone(), &req)?);
            self.token = token.to_owned();
            for name in list {
                self.remaining.remove(&name);
            }
            return Ok(json!(true));
        }
        if op != "offline.poll" || token != self.token {
            return Err("expired");
        }
        let result = self.session.batch.as_mut().ok_or("expired")?.poll()?;
        if result["done"] == true {
            self.session.batch.take();
        }
        Ok(result)
    }
}

pub(super) fn stop() {
    if let Ok(mut slot) = OFFLINE.lock() {
        slot.take();
    }
}

pub(super) fn dispatch(op: &str, args: &Value) -> Res<Value> {
    let epoch = field(args, "epoch")?;
    if !valid_token(epoch) {
        return Err("expired");
    }
    if op == "offline.open" {
        return open(epoch, args);
    }
    let mut slot = OFFLINE.lock().map_err(|_| "lock")?;
    let Some(job) = slot.as_mut().filter(|job| job.session.epoch == epoch) else {
        return if op == "offline.close" {
            Ok(json!(true))
        } else {
            Err("expired")
        };
    };
    if op == "offline.close" {
        slot.take();
        return Ok(json!(true));
    }
    let result = job.run(op, args);
    if result.is_err() {
        slot.take();
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn accepts_only_clean_https_names_and_bounded_requests() {
        assert!(valid_url("https://www.gstatic.com/generate_204"));
        assert!(valid_url("https://www.example.org/a%20b"));
        for url in [
            "http://www.example.org",
            "https://www.example.org?token=secret",
            "https://u:p@host.org",
            "https://127.0.0.1/",
            "https://router.local/",
            "https://www.example.org/#fragment",
            "https://www.example.org:444/",
            "https://www.example.org/%rr",
            "https://a.b.org/\n",
        ] {
            assert!(!valid_url(url));
        }
        assert!(names(&json!({"names":["a","b","c","d"]}), 4).is_ok());
        for list in [
            json!([]),
            json!(["a", "b", "c", "d", "e"]),
            json!(["a", "a"]),
            json!([4]),
        ] {
            assert!(names(&json!({"names":list}), 4).is_err());
        }
    }

    #[test]
    fn prepared_profile_keeps_only_requested_nodes_and_required_hops() {
        let source = "mixed-port: 9999
external-controller: 127.0.0.1:9090
proxies:
  - {name: entry, type: socks5, server: 192.0.2.1, port: 1080}
  - {name: end, type: socks5, server: 192.0.2.2, port: 1080, dialer-proxy: entry}
  - {name: other, type: socks5, server: 192.0.2.3, port: 1080, password: not-for-probe}
proxy-groups:
  - {name: auto, type: url-test, proxies: [end, other], url: https://remove.example.org/, interval: 60}
rules:
  - MATCH,auto
";
        let revision =
            profile::prepare(source, &json!({"op":"parse"})).unwrap().1["revision"].clone();
        let mut args = json!({"op":"offline.open", "text":source, "revision":revision, "names":["DIRECT","auto","end","missing"]});
        let (text, accepted) = minimal(&args).unwrap();
        assert_eq!(accepted, ["end"]);
        assert!(!text.contains("not-for-probe") && !text.contains("remove.example.org"));
        let config =
            concord_config::load_str(&text, &concord_config::LoadOptions::default()).unwrap();
        assert_eq!(config.proxies.len(), 2);
        assert!(config.quarantined.is_empty());
        assert!(text.contains("entry") && text.contains("dialer-proxy"));
        assert!(!text.contains("9999") && !text.contains("9090"));
        args["revision"] = json!("stale");
        assert_eq!(minimal(&args), Err("revision"));
    }

    #[test]
    fn dedicated_probe_keeps_dns_for_the_second_leg_and_drops_unselected_hosts() {
        let source = "proxies:
  - name: edge
    type: vless
    port: 443
    server: origin.example.org
    tls: true
    uuid: 00000000-0000-4000-8000-000000000000
    network: xhttp
    xhttp-opts:
      download-settings:
        server: second.example.org
        port: 8443
        tls: true
  - {name: unrelated, type: socks5, server: other.example.org, port: 1080}
dns:
  proxy-server-nameserver-policy:
    second.example.org: https://dns.example.net/selected
    other.example.org: https://dns.example.net/unrelated
rules:
  - MATCH,edge
";
        let revision =
            profile::prepare(source, &json!({"op":"parse"})).unwrap().1["revision"].clone();
        let args = json!({"op":"offline.open","text":source,"revision":revision,"names":["edge"]});
        let (yaml, nodes) = minimal(&args).unwrap();
        assert_eq!(nodes, ["edge"]);
        assert!(!yaml.contains("unrelated") && !yaml.contains("other.example.org"));
        let profile = concord_config::load_str(&yaml, &Default::default()).unwrap();
        assert_eq!(profile.dns.proxy_server_nameserver_policy.len(), 1);
        let rule = &profile.dns.proxy_server_nameserver_policy[0];
        assert!(
            matches!(&rule.key,concord_config::dns::PolicyKey::Domain(host) if host=="second.example.org")
        );
        assert_eq!(rule.servers[0].text, "https://dns.example.net/selected");
        assert!(profile.dns.nameserver_policy.is_empty());
        assert_eq!(profile.dns.nameserver[0].text, "system");
        let mut encrypted = args;
        encrypted["probeDoh"] = json!(true);
        let (yaml, _) = minimal(&encrypted).unwrap();
        let config = concord_config::load_str(&yaml, &Default::default()).unwrap();
        assert_eq!(config.dns.proxy_server_nameserver_policy.len(), 1);
        assert_eq!(config.dns.default_nameserver[0].text, "https://1.1.1.1/dns-query");
        assert_eq!(config.dns.nameserver[0].text, "https://1.1.1.1/dns-query");
    }

    #[test]
    fn scratch_is_private_and_cannot_delete_an_existing_directory() {
        let root = std::env::temp_dir();
        let root = root.to_str().unwrap();
        let key = format!("{:032x}", std::process::id());
        assert!(Scratch::new(root, "../unsafe").is_err());
        let dir = Scratch::new(root, &key).unwrap();
        let path = dir.0.clone();
        assert_eq!(path.metadata().unwrap().permissions().mode() & 0o777, 0o700);
        assert!(Scratch::new(root, &key).is_err());
        std::fs::write(path.join("config.yaml"), b"test").unwrap();
        drop(dir);
        assert!(!path.exists());
    }
}
