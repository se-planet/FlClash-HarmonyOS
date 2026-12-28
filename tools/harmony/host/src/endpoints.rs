// Extract only TCP destinations from the already saved profile.
// The UI never accepts a free-form destination, host list or port range.
use serde_json::{Value, json};
use std::collections::{HashMap, HashSet};
use std::net::Ipv4Addr;

use super::{
    Res,
    profile::{guard, node_dns},
};
use concord_config::proxy::{Capabilities, ProxyParse, parse_proxy};

fn host_key(input: &str, selected: bool) -> Res<String> {
    if let Ok(ip) = input.parse::<Ipv4Addr>() {
        let ip = std::net::IpAddr::V4(ip);
        if guard::public(ip) {
            return Ok(ip.to_string());
        }
        return Err(if selected && guard::local(ip) {
            "endpointDenied"
        } else {
            "host"
        });
    }
    node_dns::domain(input).ok_or("host")
}

fn parse(text: &str) -> Result<concord_config::RawConfig, &'static str> {
    if text.len() > 2 * 1024 * 1024 || text.trim().is_empty() {
        return Err("size");
    }
    let raw = concord_config::parse_raw(text.as_bytes()).map_err(|_| "yaml")?;
    if raw.proxies.len() > 4096 || !raw.proxy_providers.is_empty() {
        return Err("size");
    }
    Ok(raw)
}

fn destination(
    node: &concord_config::Map,
    selected: bool,
    caps: &Capabilities,
) -> Res<(String, u16)> {
    let string = |k: &str| node.get(k).and_then(Value::as_str).unwrap_or("");
    let tcp = match string("type") {
        "naive" => node.get("quic").is_none_or(|v| v == false || v == "false"),
        "mieru" => string("transport").eq_ignore_ascii_case("tcp"),
        "anytls" | "ss" | "ssr" | "socks5" | "vmess" | "vless" | "http" | "trojan" | "snell" => {
            true
        }
        _ => false,
    };
    // Underscores alias hyphens in Concord. Do not silently bypass a chain or probe a range.
    if !tcp
        || !matches!(
            string("network").to_ascii_lowercase().as_str(),
            "" | "tcp" | "ws" | "http" | "h2" | "grpc" | "httpupgrade"
        )
        || string("name").is_empty()
        || node.iter().any(
            |(k, v)| match k.replace('_', "-").to_ascii_lowercase().as_str() {
                "dialer-proxy" | "ports" | "port-range" => v != "",
                "ip-version" => v.as_str().is_none_or(|s| s.eq_ignore_ascii_case("ipv6")),
                "quic" => v != false && v != "false",
                _ => false,
            },
        )
    {
        return Err("protocol");
    }
    let port = node
        .get("port")
        .and_then(|n| n.as_u64().or_else(|| n.as_str()?.parse().ok()))
        .filter(|v| (1..=65535).contains(v))
        .ok_or("port")?;
    let host = host_key(string("server"), selected)?;
    guard::credentials(node)?;
    let ProxyParse::Ok(parsed) = parse_proxy(node, caps).map_err(|_| "protocol")? else {
        return Err("protocol");
    };
    guard::targets(&parsed, |endpoint, number| {
        if host_key(endpoint, selected)? != host || number != port as u16 {
            return Err("protocol");
        }
        Ok(())
    })?;
    Ok((host, port as u16))
}

pub fn selected(text: &str, name: &str) -> Result<Value, &'static str> {
    let raw = parse(text)?;
    let mut matches = raw
        .proxies
        .iter()
        .filter(|node| node.get("name").and_then(Value::as_str) == Some(name));
    let node = matches.next().ok_or("target")?;
    if matches.next().is_some() {
        return Err("target");
    }
    let (host, port) = destination(node, true, &Capabilities::default())?;
    Ok(json!({"host":host, "port":port}))
}

pub fn sample(text: &str, args: &Value) -> Result<Value, &'static str> {
    let raw = parse(text)?;
    let offset = match args.get("offset") {
        None => 0,
        Some(v) => v
            .as_u64()
            .filter(|i| *i <= 4096 && *i % 5 == 0)
            .ok_or("size")? as usize,
    };
    let protocol = args["kind"].as_str().unwrap_or("");
    let target = args["node"].as_str().unwrap_or("");
    let mut seen = HashSet::new();
    let mut ranks = HashMap::new();
    let mut choices = Vec::new();
    let caps = Capabilities::default();
    for (index, node) in raw.proxies.iter().enumerate() {
        let Some(name) = node.get("name").and_then(Value::as_str) else {
            continue;
        };
        let Some(kind) = node.get("type").and_then(Value::as_str) else {
            continue;
        };
        if (!protocol.is_empty() && protocol != kind) || (!target.is_empty() && target != name) {
            continue;
        }
        let Ok((host, port)) = destination(node, false, &caps) else {
            continue;
        };
        if !seen.insert(host.clone()) {
            continue;
        }
        let rank = ranks.entry(kind).or_insert(0usize);
        choices.push((*rank, index, name, kind, host, port));
        *rank += 1;
    }
    // First host of each protocol before its second, stable in profile order across pages.
    choices.sort_by_key(|choice| choice.0);
    let total = choices.len();
    let mut items = Vec::new();
    for (_, index, name, kind, host, port) in choices.into_iter().skip(offset).take(5) {
        let label = if name.contains(['.', ':', '/', '@', '。', '．', '?', '='])
            || name.chars().any(char::is_control)
            || name.chars().count() > 64
        {
            format!("节点 #{}", index + 1)
        } else {
            name.to_string()
        };
        items.push(json!({"host": host, "port": port, "label": label, "kind":kind}));
    }
    // Previous clients expect the unwrapped first page.
    if args.get("offset").is_none() {
        Ok(Value::Array(items))
    } else {
        Ok(json!({"items":items,"total":total}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sample_only_saved_tcp_destinations_deduplicates_domains_and_redacts_labels() {
        let yaml = "proxies:
  - {name: 密钥, type: tuic, server: x.example.org, port: 444}
  - {name: C, type: vmess, network: quic, server: quic.example.org, port: 443}
  - {name: internal, type: http, server: 127.0.0.1, port: 8000}
  - {name: entry, type: anytls, server: Edge.example.org, port: 443, password: placeholder}
  - {name: shared, type: anytls, server: edge.example.org., port: 8443}
  - {name: via, type: ss, dialer-proxy: entry, server: next.example.org, port: 1234}
  - {name: 'hi.alt.example.org', type: http, server: alt.example.org, port: '443'}
  - {name: invalid, type: socks5, server: good.example.org, port: 65536}
";
        assert_eq!(
            sample(yaml, &json!({})).unwrap(),
            json!([
                {"host":"edge.example.org","port":443,"label":"entry","kind":"anytls"},
                {"host":"alt.example.org","port":443,"label":"节点 #7","kind":"http"}
            ])
        );
    }

    #[test]
    fn sample_is_bounded_to_five_distinct_hosts_and_empty_is_valid() {
        let mut yaml = "proxies:\n".to_owned();
        for n in 0..12 {
            yaml.push_str(&format!(
                "  - {{name: p{n}, type: socks5, server: edge{n}.example.org, port: 1080}}\n"
            ));
        }
        assert_eq!(
            sample(&yaml, &json!({})).unwrap().as_array().unwrap().len(),
            5
        );
        assert_eq!(sample("proxies: []", &json!({})).unwrap(), json!([]));
    }

    #[test]
    fn pages_mix_protocols_and_only_return_explicit_profile_targets() {
        let mut yaml = "proxies:\n".to_owned();
        for n in 0..8 {
            yaml.push_str(&format!(
                "  - {{name: p{n}, type: anytls, server: edge{n}.example.org, port: 443, password: fixture}}\n"
            ));
        }
        yaml.push_str("  - {name: http, type: http, server: h.example.org, port: 443}\n  - {name: alternate, type: trojan, server: edge0.example.org, port: 443, password: fixture}\n");
        let page = |args: Value| sample(&yaml, &args).unwrap();
        let first = page(json!({"offset":0}));
        assert_eq!(first["total"], 9);
        assert_eq!(first["items"][1]["label"], "http");
        let next = page(json!({"offset":5}));
        assert_eq!(next["items"].as_array().unwrap().len(), 4);
        assert_eq!(next["items"][0]["label"], "p4");
        assert_eq!(
            page(json!({"offset":0,"kind":"trojan"}))["items"][0]["label"],
            "alternate"
        );
        assert_eq!(
            page(json!({"offset":0,"node":"p7"}))["items"][0]["label"],
            "p7"
        );
        assert_eq!(
            page(json!({"offset":0,"node":"https://other.example.org/","port":1234}))["total"],
            0
        );
        for bad in [json!(-5), json!(1), json!(5000)] {
            assert_eq!(sample(&yaml, &json!({"offset":bad})), Err("size"));
        }
    }

    #[test]
    fn selecting_a_private_literal_does_not_grant_an_unreviewed_probe() {
        let yaml = "proxies:
  - {name: own, type: http, server: 192.168.0.2, port: 8080}
  - {name: bad, type: http, server: 'https://other.example.org/path', port: 443}
  - {name: loop, type: http, server: 127.0.0.1, port: 80}
  - {name: metadata, type: ss, server: 169.254.169.254, port: 80}
  - {name: local, type: http, server: home.local, port: 80}
  - {name: cgnat, type: http, server: 100.64.0.1, port: 80}
  - {name: tun, type: http, server: 172.19.0.2, port: 80}
";
        assert_eq!(sample(yaml, &json!({})).unwrap(), json!([]));
        assert_eq!(selected(yaml, "own"), Err("endpointDenied"));
        for name in ["bad", "loop", "metadata", "local", "cgnat", "tun"] {
            assert_eq!(selected(yaml, name), Err("host"));
        }
        assert_eq!(selected(yaml, "unknown"), Err("target"));
    }

    #[test]
    fn raw_diagnostic_endpoints_cannot_skip_the_effective_trust_and_host_policy() {
        let yaml = |extra: &str| {
            format!(
                "proxies:\n  - {{name: edge, type: socks5, server: n.example.org, port: 443, tls: true, {extra}}}\n"
            )
        };
        for flag in ["skip-cert-verify", "skip_cert_verify"] {
            assert!(selected(&yaml(&format!("{flag}: true")), "edge").is_ok());
        }
        for (entry, error) in [
            ("skip-cert-verify: 'true'", "transportTrust"),
            ("skip_cert_verify: 1", "transportTrust"),
            ("fingerprint: abcd", "transportPin"),
            ("name-cert-verify: second.example.org", "transportIdentity"),
            ("ca-file: custom.crt", "transportIdentity"),
            ("client-certificate: custom.crt", "transportIdentity"),
        ] {
            let config = yaml(entry);
            assert_eq!(selected(&config, "edge"), Err(error), "{entry}");
            assert_eq!(sample(&config, &json!({})).unwrap(), json!([]));
        }
        let invalid =
            "proxies:\n  - {name: incomplete, type: anytls, server: edge.example.org, port: 443}\n";
        assert_eq!(selected(invalid, "incomplete"), Err("protocol"));
        let clear = yaml("client-fingerprint: chrome");
        assert_eq!(
            selected(&clear, "edge").unwrap(),
            json!({"host":"n.example.org","port":443})
        );
        let ambiguous = format!(
            "{clear}  - {{name: edge, type: socks5, server: alt.example.org, port: 443}}\n"
        );
        assert_eq!(selected(&ambiguous, "edge"), Err("target"));
        for suffix in ["private", "localdomain", "corp"] {
            assert_eq!(
                selected(&clear.replace("example.org", suffix), "edge"),
                Err("host")
            );
        }
    }

    #[test]
    fn no_udp_quic_chains_ranges_or_ipv6_only_for_either_diagnostic() {
        let yaml = "proxies:
  - {name: a, type: naive, quic: true, server: a.example.org, port: 443}
  - {name: b, type: mieru, transport: UDP, server: b.example.org, port: 443}
  - {name: c, type: mieru, transport: TCP, port-range: 400-410, server: c.example.org, port: 443}
  - {name: d, type: anytls, ip_version: ipv6, server: d.example.org, port: 443}
  - {name: e, type: ss, dialer_proxy: first, server: e.example.org, port: 443}
  - {name: f, type: hysteria2, server: f.example.org, port: 443}
  - {name: g, type: ss, server: g.example.org, port: 443, cipher: aes-128-gcm, password: fixture}
  - {name: h, type: naive, server: h.example.org, port: 443}
  - {name: i, type: mieru, transport: TCP, server: i.example.org, port: 443, username: fixture, password: fixture}
";
        for name in ["a", "b", "c", "d", "e", "f"] {
            assert_eq!(selected(yaml, name), Err("protocol"));
        }
        let rows = sample(yaml, &json!({})).unwrap();
        assert_eq!(rows.as_array().unwrap().len(), 3);
        for name in ["g", "h", "i"] {
            assert!(selected(yaml, name).is_ok());
        }
    }
}
