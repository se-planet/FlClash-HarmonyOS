use super::*;
use std::io::{IsTerminal, Read};
use std::os::unix::fs::DirBuilderExt;
use std::path::PathBuf;

struct PrivateHome(PathBuf);

impl Drop for PrivateHome {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn setting(key: &str, default: usize, max: usize) -> Res<usize> {
    match std::env::var(key) {
        Err(std::env::VarError::NotPresent) => Ok(default),
        Ok(s) => s
            .parse::<usize>()
            .ok()
            .filter(|n| *n <= max)
            .ok_or("setting"),
        _ => Err("setting"),
    }
}

fn resolvers() -> Res<Vec<SocketAddr>> {
    let config = std::fs::read_to_string("/etc/resolv.conf").map_err(|_| "dns")?;
    let servers: Vec<_> = config
        .lines()
        .filter_map(|line| {
            let mut parts = line.split_ascii_whitespace();
            if parts.next()? != "nameserver" {
                return None;
            }
            let addr = SocketAddr::new(parts.next()?.parse().ok()?, 53);
            network::valid_resolver(&addr, false).then_some(addr)
        })
        .take(3)
        .collect();
    if servers.is_empty() {
        return Err("dns");
    }
    Ok(servers)
}

fn check(s: &mut Session, name: &str, url: &'static str) -> Option<u64> {
    let response = s
        .call(
            "delay.test",
            json!({
                "proxy":name, "url":url, "expected":"200-399", "timeout":5000
            }),
        )
        .ok()?;
    if response["name"] != name || response["url"] != url {
        return None;
    }
    if let Some(value) = response["value"].as_i64().filter(|d| *d < 0) {
        println!("MAC failure={value}");
        return None;
    }
    let states = s.call("proxy.states", json!({"names":[name]})).ok()?;
    let delay = response["value"].as_u64().filter(|d| *d > 0)?;
    let proxy = states["proxies"]
        .as_array()?
        .iter()
        .find(|p| p["name"] == name)?;
    let row = proxy["extra"]
        .as_array()?
        .iter()
        .find(|entry| entry["url"] == url)?;
    let last = row["history"].as_array()?.last()?;
    (row["alive"] == true && last["delay"] == delay).then_some(delay)
}

fn run() -> Res<()> {
    let doh = setting("FLOW_PROBE_DOH", 0, 1)? == 1;
    let limit = setting("FLOW_PROBE_LIMIT", 5, 128)?;
    let offset = setting("FLOW_PROBE_OFFSET", 0, 4095)?;
    if std::io::stdin().is_terminal() {
        return Err("pipeRequired");
    }
    let mut input = String::new();
    std::io::stdin()
        .take(2097153)
        .read_to_string(&mut input)
        .map_err(|_| "encoding")?;
    let cleaned = profile::sanitize_subscription(&input)?;
    drop(input);
    let text = field(&cleaned, "text")?;
    let (_, meta) = profile::prepare(text, &json!({"op":"parse"}))?;
    let nodes = meta["nodes"].as_array().ok_or("nodes")?;
    let skips = cleaned["nodeSkipCount"].as_u64().ok_or("policy")?;
    if meta["nodeSkipCount"].as_u64() != Some(skips) {
        return Err("policy");
    }
    println!(
        "MAC total={} removed={} nodeSkipCount={}",
        nodes.len(),
        cleaned["removed"].as_u64().unwrap_or_default(),
        skips
    );
    let selected: Vec<_> = nodes.iter().skip(offset).take(limit).collect();
    if selected.is_empty() {
        return Err("selection");
    }
    let args = json!({"op":"offline.open","probeDoh":doh,"text":text,"revision":meta["revision"],"names":selected});
    let (yaml, accepted) = offline::minimal(&args)?;
    if accepted.is_empty() {
        return Err("target");
    }
    let (_home, mut s) = open_probe(&yaml, doh)?;
    let mut both = 0;
    for (i, name) in selected.iter().enumerate() {
        let name = name.as_str().ok_or("name")?;
        if !accepted.iter().any(|n| n == name) {
            continue;
        }
        let protocol = match meta["protocols"][name].as_str().and_then(|s| s.split_whitespace().next()) {
            Some("anytls") => "anytls",
            Some("hysteria2") => "hysteria2",
            _ => "other",
        };
        let google = check(&mut s, name, "https://www.google.com/");
        let github = check(&mut s, name, "https://github.com/");
        both += usize::from(google.is_some() && github.is_some());
        println!(
            "MAC {}",
            json!({"index":offset+i,"protocol":protocol,"googleMs":google,"githubMs":github})
        );
    }
    println!("MAC tested={} both={}", accepted.len(), both);
    if both == 0 {
        return Err("noPairedSuccess");
    }
    Ok(())
}

#[test]
#[ignore = "manual offline Concord probe with private stdin and no TUN"]
fn probe() -> Res<()> {
    run()
}

fn open_probe(yaml: &str, doh: bool) -> Res<(PrivateHome, Session)> {
    let path = std::env::temp_dir().join(format!("flclash-private-probe-{}", std::process::id()));
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&path)
        .map_err(|_| "home")?;
    let home = PrivateHome(path);
    let dns = resolvers()?;
    let mut s = Session::open("mac-probe", true, dns.clone())?;
    let result = s.init(
        home.0.to_str().ok_or("home")?,
        yaml,
        &json!({"op":"offline.open","probeDoh":doh}),
        &dns,
    )?;
    if result["running"] != false || result["faults"] != 0 {
        return Err("listener");
    }
    Ok((home, s))
}

#[test]
#[ignore = "manual, direct public HTTPS only, independent of user profiles"]
fn direct_control() -> Res<()> {
    let yaml = "log-level: silent\nipv6: false\ndns:\n  enable: true\n  default-nameserver: [system]\n  nameserver: [system]\nrules:\n  - MATCH,REJECT\n";
    let doh = setting("FLOW_PROBE_DOH", 0, 1)? == 1;
    let yaml = if doh {
        yaml.replace("[system]", "[https://1.1.1.1/dns-query]")
    } else {
        yaml.to_owned()
    };
    let (_home, mut s) = open_probe(&yaml, doh)?;
    let google = check(&mut s, "DIRECT", "https://www.google.com/");
    let github = check(&mut s, "DIRECT", "https://github.com/");
    println!("CONTROL googleMs={google:?} githubMs={github:?}");
    if google.is_none() || github.is_none() {
        return Err("controlIncomplete");
    }
    Ok(())
}

#[cfg(feature = "bundled-geo")]
#[test]
fn cold_geo_rules_start_without_remote_database() -> Res<()> {
    let yaml = "log-level: silent\nipv6: false\nrules:\n  - GEOIP,CN,DIRECT\n  - MATCH,REJECT\n";
    let (home, _session) = open_probe(yaml, false)?;
    assert!(home.0.join("geoip.metadb").is_file());
    Ok(())
}

#[test]
fn offline_runtime_reopens_after_rejected_apply_and_releases_tun() {
    let path = std::env::temp_dir().join(format!("flclash-cycle-{}", std::process::id()));
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&path)
        .unwrap();
    let home = PrivateHome(path);
    let source = "proxies:\n  - {name: a, type: socks5, server: 192.0.2.1, port: 1080}\n\
        proxy-groups:\n  - {name: G, type: select, proxies: [a, DIRECT]}\nrules:\n  - MATCH,G\n";
    let args = json!({"mode":"rule","picks":{"G":"DIRECT"}});
    let (yaml, _) = profile::prepare(source, &args).unwrap();
    let file = home.0.join("config.yaml");
    for _ in 0..3 {
        std::fs::write(&file, "stale").unwrap();
        let mut session = Session::open("mac-probe", false, vec![]).unwrap();
        let state = session
            .init(home.0.to_str().unwrap(), &yaml, &args, &[])
            .unwrap();
        assert!(!file.exists());
        assert_eq!(state["picks"]["G"], "DIRECT");
        assert_eq!(state["running"], false);
        let (left, _peer) = std::os::unix::net::UnixDatagram::pair().unwrap();
        left.set_nonblocking(true).unwrap();
        let status = session.attach(copy_fd(left.as_raw_fd()).unwrap()).unwrap();
        assert_eq!(status["running"], true);
        session
            .call("config.patch", json!({"mode":"global"}))
            .unwrap();
        session
            .call("proxy.select", json!({"group":"G","proxy":"a"}))
            .unwrap();
        std::fs::write(&file, "proxies: [broken").unwrap();
        assert_eq!(session.call("config.apply", json!({})), Err("config.apply"));
        let hello = session
            .call(
                "core.hello",
                json!({"protocol":{"min":1,"max":1},"client":{"name":"flclash-openharmony","version":"1"}}),
            )
            .unwrap();
        match hello["platform"]["os"].as_str() {
            Some("ohos") => {
                let live = session.snapshot().unwrap();
                assert_eq!(live["mode"], "global");
                assert_eq!(live["picks"]["G"], "a");
                assert_eq!(live["faults"], 0);
            }
            Some("macos") => assert_eq!(session.snapshot(), Err("fallback")),
            other => panic!("unexpected host: {other:?}"),
        }
        assert!(lifecycle::Owner::drain(&mut session));
        assert!(left.local_addr().is_ok());
    }
}
