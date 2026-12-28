#[path = "profile_guard.rs"]
pub(crate) mod guard;
#[path = "node_dns.rs"]
pub(crate) mod node_dns;
#[path = "snapshot.rs"]
mod snapshot;

use super::*;
use concord_config::{LoadOptions, load_str, parse_raw, raw_to_yaml};
use sha2::{Digest, Sha256};

pub(super) fn rule_lines(lines: &concord_config::RuleLines) -> Res<Value> {
    let mut bytes = 32usize;
    if lines.len() > 50_000 {
        return Err("size");
    }
    for line in lines.iter() {
        bytes += 3 + line.len();
        if bytes > 1024 * 1024 {
            return Err("size");
        }
        for b in line.bytes() {
            bytes += match b {
                0..=31 => 5,
                b'"' | b'\\' => 1,
                _ => 0,
            };
        }
        if bytes > 1024 * 1024 {
            return Err("size");
        }
    }
    Ok(Value::Array(lines.iter().map(Value::from).collect()))
}

fn is_skip_cert_key(key: &str) -> bool {
    key.replace('_', "-").eq_ignore_ascii_case("skip-cert-verify")
}

fn clean_nested(value: &mut Value) -> usize {
    match value {
        Value::Object(map) => {
            let keys: Vec<String> = map
                .keys()
                .filter(|key| is_skip_cert_key(key))
                .cloned()
                .collect();
            let mut removed = 0;
            for key in keys {
                if map.remove(&key).is_some() {
                    removed += 1;
                }
            }
            for child in map.values_mut() {
                removed += clean_nested(child);
            }
            removed
        }
        Value::Array(items) => items.iter_mut().map(clean_nested).sum(),
        _ => 0,
    }
}

fn clean_dns_fragments(value: &mut Value) -> usize {
    match value {
        Value::String(text) => {
            // DNS options are kept in the URL fragment. Remove only the
            // certificate downgrade and preserve unrelated options such as
            // `h3=true`, regardless of parameter order.
            let Some(hash) = text.find('#') else { return 0 };
            let (base, fragment) = text.split_at(hash);
            let fragment = &fragment[1..];
            let mut removed = 0;
            for part in fragment.split('&') {
                let mut fields = part.splitn(2, '=');
                let key = fields.next().unwrap_or_default();
                let val = fields.next().unwrap_or_default();
                if key.eq_ignore_ascii_case("skip-cert-verify")
                    && val.eq_ignore_ascii_case("true")
                {
                    removed += 1;
                }
            }
            if removed > 0 {
                // The native resolver intentionally accepts only a plain
                // HTTPS URL. Drop the whole fragment when it contains the
                // downgrade, including companion options such as `h3=true`.
                *text = base.to_owned();
            }
            removed
        }
        Value::Object(map) => map.values_mut().map(clean_dns_fragments).sum(),
        Value::Array(items) => items.iter_mut().map(clean_dns_fragments).sum(),
        _ => 0,
    }
}

fn clean_dns_policy(value: &mut Value) -> usize {
    let Value::Object(map) = value else { return 0 };
    let Some(Value::Object(policy)) = map.get_mut("nameserver-policy") else {
        return 0;
    };
    let keys: Vec<String> = policy.keys().cloned().collect();
    let mut removed = 0;
    for key in keys {
        let Some(original) = policy.get(&key).cloned() else { continue };
        let was_array = original.is_array();
        let values = match original {
            Value::Array(items) => items,
            item => vec![item],
        };
        let mut kept = Vec::new();
        for item in values {
            let Some(text) = item.as_str() else {
                removed += 1;
                continue;
            };
            if let Some(clean) = node_dns::doh(text) {
                kept.push(Value::String(clean));
            } else {
                // IP-based DoH endpoints generally require the very
                // downgrade being removed. Keep only hostname endpoints that
                // can pass the normal certificate verifier.
                removed += 1;
            }
        }
        if kept.is_empty() {
            policy.remove(&key);
        } else if was_array {
            policy.insert(key, Value::Array(kept));
        } else {
            policy.insert(key, kept.remove(0));
        }
    }
    removed
}

fn decode_subscription(text: &str) -> Res<concord_config::RawConfig> {
    use base64::{Engine, engine::general_purpose::{STANDARD, STANDARD_NO_PAD, URL_SAFE, URL_SAFE_NO_PAD}};
    use concord_config::{Map, RawConfig, share_link};

    if text.len() > 2 * 1024 * 1024 {
        return Err("size");
    }
    let text = text.trim_start_matches('\u{feff}').trim();
    let decoded;
    let source = if text.contains("://") {
        text
    } else {
        let encoded = text.split_ascii_whitespace().collect::<String>();
        decoded = [STANDARD, STANDARD_NO_PAD, URL_SAFE, URL_SAFE_NO_PAD]
            .iter()
            .find_map(|codec| codec.decode(&encoded).ok())
            .ok_or("yaml")?;
        std::str::from_utf8(&decoded).map_err(|_| "encoding")?
    };
    let mut links = Vec::new();
    for line in source.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')) {
        if links.len() >= 4096 {
            return Err("size");
        }
        let (scheme, _) = line.split_once("://").ok_or("yaml")?;
        if !matches!(
            scheme.to_ascii_lowercase().as_str(),
            "vmess" | "vless" | "trojan" | "ss" | "ssr" | "socks" | "socks5" | "socks5h"
                | "hysteria" | "hysteria2" | "hy2" | "hysteria2+realm" | "hy2+realm"
                | "tuic" | "anytls" | "mieru" | "mierus"
        ) {
            return Err("yaml");
        }
        links.push(line);
    }
    let proxies = share_link::decode_subscription(&links.join("\n")).map_err(|_| "share")?;
    if proxies.len() != links.len() {
        return Err("share");
    }
    let mut choices = Vec::new();
    for proxy in &proxies {
        let name = proxy.get("name").and_then(Value::as_str).ok_or("share")?;
        if name.is_empty() || matches!(name, "DIRECT" | "分享节点") {
            return Err("share");
        }
        choices.push(Value::String(name.to_owned()));
    }
    choices.push(Value::String("DIRECT".into()));
    let mut group = Map::new();
    group.insert("name".into(), Value::String("分享节点".into()));
    group.insert("type".into(), Value::String("select".into()));
    group.insert("proxies".into(), Value::Array(choices));
    let mut raw = RawConfig::default();
    raw.proxies = proxies;
    raw.proxy_groups.push(group);
    raw.rules.push("MATCH,分享节点");
    Ok(raw)
}

pub(super) fn share_yaml(text: &str) -> Res<String> {
    let yaml = raw_to_yaml(&decode_subscription(text)?);
    if yaml.len() > 2 * 1024 * 1024 {
        return Err("size");
    }
    Ok(yaml)
}

/// Retain only reviewable node TLS flags. Nested transports and DNS always
/// use the normal certificate verifier.
pub(super) fn sanitize_subscription(text: &str) -> Res<Value> {
    if text.len() > 2 * 1024 * 1024 || text.trim().is_empty() || text.contains('\0') {
        return Err("size");
    }
    let converted;
    let (mut raw, text) = match parse_raw(text.as_bytes()) {
        Ok(raw) => (raw, text),
        Err(_) => {
            converted = share_yaml(text)?;
            (parse_raw(converted.as_bytes()).map_err(|_| "yaml")?, converted.as_str())
        }
    };
    let mut removed = 0usize;
    let mut node_skip_count = 0usize;
    for proxy in &mut raw.proxies {
        if let Ok(skip) = guard::node_skip(proxy) {
            node_skip_count += usize::from(skip);
            for child in proxy.values_mut() {
                removed += clean_nested(child);
            }
            continue;
        }
        let mut value = Value::Object(proxy.clone());
        removed += clean_nested(&mut value);
        *proxy = value.as_object().cloned().ok_or("yaml")?;
    }
    let mut dns = Value::Object(raw.dns.clone());
    removed += clean_dns_fragments(&mut dns);
    removed += clean_dns_policy(&mut dns);
    raw.dns = dns.as_object().cloned().ok_or("yaml")?;
    if removed == 0 {
        return Ok(json!({"text": text, "removed": 0, "nodeSkipCount": node_skip_count}));
    }
    Ok(json!({"text": raw_to_yaml(&raw), "removed": removed, "nodeSkipCount": node_skip_count}))
}

pub fn prepare(text: &str, args: &Value) -> Res<(String, Value)> {
    if text.len() > 2 * 1024 * 1024 || text.trim().is_empty() || text.contains('\0') {
        return Err("size");
    }
    guard::scope(args.get("scope"))?;
    let mut raw = parse_raw(text.as_bytes()).map_err(|_| "yaml")?;
    if args["op"] == "parse"
        && let Some(action) = args.get("snapshot").and_then(Value::as_str)
    {
        return snapshot::request(raw, args, action).map(|meta| (String::new(), meta));
    }
    if !raw.rule_providers.is_empty() || !raw.proxy_providers.is_empty() {
        return Err("provider");
    }
    if raw.proxies.is_empty() || raw.rules.is_empty() {
        return Err("empty");
    }
    if raw.proxies.len() > 4096 || raw.proxy_groups.len() > 128 || raw.rules.len() > 50000 {
        return Err("size");
    }
    if raw.proxies.iter().any(|p| {
        !matches!(
            p.get("type").and_then(Value::as_str),
            Some(
                "ss" | "ssr"
                    | "socks5"
                    | "http"
                    | "vmess"
                    | "vless"
                    | "trojan"
                    | "hysteria2"
                    | "tuic"
                    | "anytls"
                    | "snell"
                    | "wireguard"
                    | "hysteria"
                    | "mieru"
                    | "shadowtls"
                    | "naive"
            )
        )
    }) {
        return Err("protocol");
    }
    let mut node_skip_count = 0usize;
    for proxy in &raw.proxies {
        guard::credentials(proxy)?;
        node_skip_count += usize::from(guard::node_skip(proxy)?);
    }
    if raw.proxies.iter().any(|p| {
        ["interface-name", "routing-mark", "plugin"]
            .iter()
            .any(|k| p.contains_key(*k))
    }) {
        return Err("unsupported");
    }
    guard::before_groups(&raw)?;
    let defaults = concord_config::RawConfig::default();
    let stripped = raw.general != defaults.general
        || raw.dns != defaults.dns
        || raw.extra != defaults.extra
        || raw.mitm != defaults.mitm
        || raw.tls != defaults.tls
        || raw.mesh != defaults.mesh
        || raw.tun != defaults.tun
        || raw.ntp != defaults.ntp
        || raw.hosts != defaults.hosts
        || raw.sniffer != defaults.sniffer;
    // Only the resolver for a concrete proxy endpoint can come from a subscription.
    // Never use a subscription resolver for the device's own web traffic.
    let resolution = node_dns::plan(&raw)?;
    let node_policy = resolution.policy;
    raw.general.clear();
    raw.dns.clear();
    raw.tun.clear();
    raw.extra.clear();
    raw.mitm.clear();
    raw.hosts.clear();
    raw.tls.clear();
    raw.ntp.clear();
    raw.experimental.clear();
    raw.profile.clear();
    raw.mesh.clear();
    raw.geox_url.clear();
    raw.sniffer.clear();
    for (k, v) in [
        ("mode", json!("rule")),
        ("allow-lan", json!(false)),
        ("ipv6", json!(false)),
        ("geo-auto-update", json!(false)),
        ("find-process-mode", json!("off")),
    ] {
        raw.general.insert(k.into(), v);
    }
    raw.dns.insert("enable".into(), json!(true));
    raw.dns.insert("nameserver".into(), json!(["system"]));
    let mut meta = routing::merge(&mut raw, args)?;
    meta["nodeSkipCount"] = json!(node_skip_count);
    meta["protocols"] = Value::Object(
        raw.proxies
            .iter()
            .filter_map(|node| {
                let name = node.get("name")?.as_str()?;
                let kind = node.get("type")?.as_str()?;
                let udp = match node.get("udp").and_then(Value::as_bool) {
                    Some(true) => " · UDP",
                    Some(false) => " · TCP only",
                    None => "",
                };
                Some((name.to_owned(), json!(format!("{kind}{udp}"))))
            })
            .collect(),
    );
    let mut counts = std::collections::BTreeMap::new();
    for line in raw.rules.iter() {
        let rule = concord_config::parse_rule(line).map_err(|_| "rules")?;
        *counts.entry(rule.target).or_insert(0usize) += 1;
    }
    meta["counts"] = json!(counts);
    meta["nodeDnsReport"] = resolution.counts;
    let yaml = raw_to_yaml(&raw);
    let dual = args["op"] == "open" && args["ipv6"] == true;
    if let Some(policy) = &node_policy {
        raw.dns
            .insert("proxy-server-nameserver".into(), json!(["system"]));
        raw.dns
            .insert("proxy-server-nameserver-policy".into(), policy.clone());
    }
    raw.general.insert("ipv6".into(), json!(dual));
    raw.dns.insert("ipv6".into(), json!(dual));
    raw.dns
        .insert("default-nameserver".into(), json!(["system"]));
    let runtime = raw_to_yaml(&raw);
    let p = load_str(&runtime, &LoadOptions::default()).map_err(|_| "rules")?;
    node_dns::check(&p.dns, node_policy.as_ref(), dual)?;
    if p.proxies.is_empty()
        || !p.quarantined.is_empty()
        || !p.refused_groups.is_empty()
        || p.refuse_all
        || p.rules.is_empty()
    {
        return Err("quarantined");
    }
    meta["restrictedTargets"] = json!(guard::effective(&p)?);
    let groups: Vec<_> = p
        .groups
        .iter()
        .filter(|g| !g.hidden && g.name != "GLOBAL")
        .map(|g| json!({"name":g.name,"kind":g.kind.as_str(),"nodes":g.proxies}))
        .collect();
    if let Some(g) = p.groups.iter().find(|g| g.name == "GLOBAL") {
        meta["globalGroup"] = json!({"name":g.name,"kind":g.kind.as_str(),"nodes":g.proxies});
    }
    let nodes: Vec<_> = p.proxies.iter().map(|n| &n.name).collect();
    let mut digest = Sha256::new();
    digest.update(yaml.as_bytes());
    if let Some(scope) = args.get("scope") {
        digest.update([0]);
        digest.update(scope.to_string().as_bytes());
    }
    // Old, encrypted profiles were keyed by the sanitized YAML before effective
    // node DNS was tracked. Accept that specific key only when reading one back.
    // New imports and refreshes also version changes to the node resolvers.
    let mut revision = hex::encode(digest.finalize());
    if let Some(policy) = &node_policy {
        meta["nodeDnsCount"] = json!(policy.as_object().map_or(0, |map| map.len()));
        if args["revision"].as_str() != Some(&revision) {
            let mut version = Sha256::new();
            version.update(b"node-dns-v1\0");
            version.update(revision.as_bytes());
            version.update(policy.to_string().as_bytes());
            revision = hex::encode(version.finalize());
        }
    }
    meta["revision"] = json!(revision);
    meta["nodes"] = json!(nodes);
    meta["groups"] = json!(groups);
    meta["effective"] = json!(p.rules.len());
    meta["warnings"] = json!(p.warnings().len());
    meta["stripped"] = json!(stripped);
    if args["op"] == "merged" {
        meta["lines"] = rule_lines(&p.rules)?;
    }
    if let Some(host) = args.get("host").and_then(Value::as_str) {
        let port = match args.get("port") {
            None => None,
            Some(v) => Some(
                v.as_u64()
                    .filter(|v| (1..=65535).contains(v))
                    .ok_or("port")? as u16,
            ),
        };
        meta["trace"] = routing::preview(&p.rules, host, port)?;
    }
    Ok((
        if args["op"] == "open" || args["op"] == "offline.open" {
            runtime
        } else {
            yaml
        },
        meta,
    ))
}

#[test]
fn subscription_sanitizer_preserves_node_tls_but_cleans_resolver_flags() {
    let source = "dns:
  nameserver-policy:
    '+.example.org': https://dns.example.net/query#skip-cert-verify=true
    '+.h3.example.org': https://dns.example.net/query#h3=true&skip-cert-verify=true
    '+.ordered.example.org': https://dns.example.net/query#skip-cert-verify=true&h3=true
proxies:
  - name: edge
    type: socks5
    server: edge.example.org
    port: 443
    tls: true
    skip-cert-verify: true
    client-fingerprint: chrome
rules:
  - MATCH,edge
";
    let result = sanitize_subscription(source).unwrap();
    assert_eq!(result["removed"], 3);
    assert_eq!(result["nodeSkipCount"], 1);
    let clean = result["text"].as_str().unwrap();
    assert_eq!(clean.matches("skip-cert-verify").count(), 1);
    assert!(!clean.contains("h3=true"));
    assert!(clean.contains("client-fingerprint: chrome"));
    assert!(prepare(clean, &json!({"op":"parse"})).is_ok());
}

#[test]
fn count_only_explicit_node_downgrades_before_sanitizing() {
    let input = r#"proxies:
  - {name: a, type: socks5, server: edge.example.org, port: 443, tls: true, skip_cert_verify: true}
  - {name: b, type: socks5, server: edge.example.org, port: 443, tls: true, skip-cert-verify: false}
  - {name: c, type: socks5, server: edge.example.org, port: 443, tls: true, skip-cert-verify: "true"}
  - {name: d, type: socks5, server: edge.example.org, port: 443, tls: true}
rules:
  - MATCH,a
"#;
    let result = sanitize_subscription(input).unwrap();
    assert_eq!(result["nodeSkipCount"], 1);
    assert_eq!(result["removed"], 1);
    let clean = result["text"].as_str().unwrap();
    assert_eq!(clean.matches("skip-cert-verify").count() + clean.matches("skip_cert_verify").count(), 2);
    let again = sanitize_subscription(clean).unwrap();
    assert_eq!(again["nodeSkipCount"], 1);
    assert_eq!(again["removed"], 0);
    for op in ["parse", "open", "offline.open"] {
        let (yaml, meta) = prepare(clean, &json!({"op":op})).unwrap();
        assert_eq!(meta["nodeSkipCount"], 1);
        let profile = load_str(&yaml, &LoadOptions::default()).unwrap();
        for (index, proxy) in profile.proxies.iter().enumerate() {
            let concord_config::proxy::ProxyKind::Socks5(opts) = &proxy.kind else { panic!("socks") };
            assert_eq!(opts.tls.skip_cert_verify, index == 0);
        }
    }
}

#[test]
fn network_overrides_take_effect_only_at_launch_and_preserve_the_stored_revision() {
    let source = "ipv6: true
dns: {enable: true, nameserver: [192.0.2.99]}
proxies:
  - {name: edge, type: socks5, server: 192.0.2.1, port: 1080}
rules:
  - MATCH,edge
";
    let (original, meta) = prepare(source, &json!({"op":"parse"})).unwrap();
    let defaults = load_str(&original, &LoadOptions::default()).unwrap();
    assert!(!defaults.general.ipv6);
    assert!(!original.contains("192.0.2.99"));
    for ipv6 in [false, true] {
        for custom in [false, true] {
            let args = json!({"op":"open","ipv6":ipv6,"customDns":custom});
            let (yaml, opened) = prepare(source, &args).unwrap();
            assert_eq!(meta["revision"], opened["revision"]);
            let live = load_str(&yaml, &LoadOptions::default()).unwrap();
            assert_eq!(live.general.ipv6, ipv6);
            assert_eq!(live.dns.ipv6, ipv6);
            assert_eq!(live.dns.default_nameserver, live.dns.nameserver);
        }
    }
}

#[test]
fn endpoint_dns_is_scoped_to_runtime_and_compatible_with_saved_revisions() {
    let legacy = "proxies:
  - {name: edge, type: socks5, server: n.edge.example.org, port: 1080}
rules:
  - MATCH,edge
";
    let source = format!(
        "{legacy}dns:
  nameserver: [192.0.2.99]
  nameserver-policy:
    '+.example.org': ['https://resolver.example.net:2096/private-path#skip-cert-verify=true']
    '+.unrelated.org': 'https://other.example.net/unused'
"
    );
    let parse = json!({"op":"parse"});
    let previous = prepare(legacy, &parse).unwrap().1["revision"].clone();
    let (sanitized, parsed) = prepare(&source, &parse).unwrap();
    assert_eq!(parsed["nodeDnsCount"], 1);
    assert_ne!(previous, parsed["revision"]);
    assert!(!parsed.to_string().contains("private-path"));
    assert!(!sanitized.contains("private-path"));
    assert_ne!(
        prepare(&source.replace("private-path", "changed"), &parse)
            .unwrap()
            .1["revision"],
        parsed["revision"]
    );
    for op in ["open", "offline.open", "merged", "parse"] {
        for revision in [previous.clone(), parsed["revision"].clone()] {
            let (yaml, meta) = prepare(&source, &json!({"op":op, "revision":revision})).unwrap();
            assert_eq!(meta["revision"], revision);
            let running = matches!(op, "open" | "offline.open");
            assert_eq!(yaml.contains("private-path"), running);
            assert!(
                !yaml.contains("unused")
                    && !yaml.contains("skip-cert-verify")
                    && !yaml.contains("192.0.2.99")
            );
            let profile = load_str(&yaml, &LoadOptions::default()).unwrap();
            assert_eq!(
                profile.dns.proxy_server_nameserver_policy.len(),
                usize::from(running)
            );
            assert!(profile.dns.nameserver_policy.is_empty());
            if running {
                assert_eq!(profile.dns.proxy_server_nameserver[0].text, "system");
                assert_eq!(
                    profile.dns.proxy_server_nameserver_policy[0].servers[0].port,
                    2096
                );
            }
        }
    }
    assert_eq!(
        prepare(&source, &json!({"op":"open","revision":"stale"}))
            .unwrap()
            .1["revision"],
        parsed["revision"]
    );
}
