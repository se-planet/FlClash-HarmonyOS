use concord_config::RawConfig;
use serde_json::{Map, Value};
use std::collections::{BTreeSet, HashMap, HashSet};

const MAX_BYTES: usize = 256 * 1024;
const MAX_RULES: usize = 4096;
const MAX_ENDPOINTS: usize = 16;
const MAX_PER_NODE: usize = 4;

pub(crate) fn domain(input: &str) -> Option<String> {
    let input = input.strip_suffix('.').unwrap_or(input);
    if input.len() > 253 || !input.is_ascii() {
        return None;
    }
    let name = input.to_ascii_lowercase();
    let (_, zone) = name.rsplit_once('.')?;
    if zone.len() < 2
        || !zone.bytes().all(|c| c.is_ascii_lowercase())
        || matches!(
            zone,
            "local"
                | "localhost"
                | "localdomain"
                | "internal"
                | "intranet"
                | "corp"
                | "lan"
                | "home"
                | "private"
                | "arpa"
                | "onion"
                | "invalid"
                | "test"
                | "example"
        )
        || name.split('.').any(|part| {
            part.is_empty()
                || part.len() > 63
                || part.starts_with('-')
                || part.ends_with('-')
                || !part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
    {
        return None;
    }
    Some(name)
}

pub(super) fn doh(input: &str) -> Option<String> {
    if input.len() > 512 {
        return None;
    }
    let url = input
        .strip_suffix("#skip-cert-verify=true")
        .unwrap_or(input);
    let body = url.strip_prefix("https://")?;
    let (authority, path) = body.split_at(body.find('/').unwrap_or(body.len()));
    let host = if let Some((host, port)) = authority.split_once(':') {
        if port.len() > 5
            || !port.bytes().all(|c| c.is_ascii_digit())
            || port.parse::<u16>().ok()? == 0
        {
            return None;
        }
        host
    } else {
        authority
    };
    if host.ends_with('.')
        || !path
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"/-._~=".contains(&c))
        || path.contains("//")
        || path.split('/').any(|part| matches!(part, "." | ".."))
    {
        return None;
    }
    domain(host)?;
    Some(url.to_owned())
}

const POLICY: &str = "nodeDnsPolicy";

type Rules = HashMap<String, Vec<String>>;

#[derive(Default)]
struct Outcome {
    ignored: usize,
    repaired: usize,
    duplicate: usize,
}

pub(super) struct Plan {
    pub(super) policy: Option<Value>,
    pub(super) counts: Value,
}

fn rules(value: Option<&Value>, explicit: bool, outcome: &mut Outcome) -> super::Res<Rules> {
    let mut rules = Rules::new();
    let Some(value) = value.filter(|v| !v.is_null()) else {
        return Ok(rules);
    };
    let table = value
        .as_object()
        .filter(|v| v.len() <= MAX_RULES)
        .ok_or(POLICY)?;
    for (key, value) in table {
        let suffix = key.strip_prefix("+.");
        let Some(name) = domain(suffix.unwrap_or(key)) else {
            if explicit {
                return Err(POLICY);
            }
            outcome.ignored += 1;
            continue;
        };
        let key = if suffix.is_some() {
            format!("+.{name}")
        } else {
            name
        };
        let entries = value
            .as_array()
            .map_or_else(|| std::slice::from_ref(value), Vec::as_slice);
        let mut urls = Vec::new();
        for item in entries {
            let Some(url) = item.as_str().and_then(doh) else {
                urls.clear();
                break;
            };
            if Some(url.as_str()) != item.as_str() {
                outcome.repaired += 1;
            }
            if urls.contains(&url) {
                outcome.duplicate += 1;
                continue;
            }
            if urls.len() == MAX_PER_NODE {
                urls.clear();
                break;
            }
            urls.push(url);
        }
        if rules.insert(key, urls).is_some() {
            return Err(POLICY);
        }
    }
    Ok(rules)
}

fn lookup<'a>(rules: &'a Rules, host: &str) -> Option<(&'a String, &'a Vec<String>)> {
    if let Some(found) = rules.get_key_value(host) {
        return Some(found);
    }
    let mut suffix = host;
    while let Some((_, parent)) = suffix.split_once('.') {
        if let Some(found) = rules.get_key_value(&format!("+.{suffix}")) {
            return Some(found);
        }
        suffix = parent;
    }
    None
}

pub(super) fn plan(raw: &RawConfig) -> super::Res<Plan> {
    let mut outcome = Outcome::default();
    let proxy = rules(
        raw.dns.get("proxy-server-nameserver-policy"),
        true,
        &mut outcome,
    )?;
    let main = rules(raw.dns.get("nameserver-policy"), false, &mut outcome)?;
    let mut result = Map::new();
    let mut endpoints = HashSet::new();
    let mut taken = HashSet::new();
    let mut bytes = 2;
    let fallback = raw
        .dns
        .get("proxy-server-nameserver")
        .filter(|v| !v.is_null());
    let fallback_safe = fallback.is_none_or(|v| {
        v == "system"
            || v.as_array()
                .is_some_and(|list| list.is_empty() || list.iter().all(|s| s == "system"))
    });
    let mut hosts = BTreeSet::new();
    if !proxy.is_empty() || !main.is_empty() || !fallback_safe {
        use concord_config::proxy::{Capabilities, ProxyParse, parse_proxy};
        let caps = Capabilities::default();
        for raw_node in &raw.proxies {
            let ProxyParse::Ok(node) = parse_proxy(raw_node, &caps).map_err(|_| "rules")? else {
                return Err("quarantined");
            };
            super::guard::targets(&node, |host, _| {
                if let Some(name) = domain(host) {
                    hosts.insert(name);
                    if hosts.len() > MAX_RULES {
                        return Err(POLICY);
                    }
                }
                Ok(())
            })?;
        }
    }
    for host in hosts {
        let entry = lookup(&proxy, &host)
            .map(|(key, urls)| (true, key, urls))
            .or_else(|| lookup(&main, &host).map(|(key, urls)| (false, key, urls)));
        let Some((explicit, key, urls)) = entry else {
            if !fallback_safe {
                return Err(POLICY);
            }
            continue;
        };
        if urls.is_empty() {
            return Err(POLICY);
        }
        taken.insert((explicit, key));
        bytes += host.len() + 4 + usize::from(!result.is_empty());
        for url in urls {
            endpoints.insert(url);
            bytes += url.len() + 3;
        }
        if bytes > MAX_BYTES || endpoints.len() > MAX_ENDPOINTS {
            return Err(POLICY);
        }
        result.insert(
            host,
            Value::Array(urls.iter().cloned().map(Value::String).collect()),
        );
    }
    let skipped = proxy.len() + main.len() - taken.len() + outcome.ignored;
    let counts = serde_json::json!({"nodes": result.len(),"endpoints":endpoints.len(),
        "ignored":skipped,"duplicates":outcome.duplicate,"forcedValidation":outcome.repaired});
    Ok(Plan {
        policy: (!result.is_empty()).then_some(Value::Object(result)),
        counts,
    })
}

pub(crate) fn retain_for_probe(raw: &mut RawConfig) -> super::Res<()> {
    let key = "proxy-server-nameserver-policy";
    if raw.dns.contains_key(key) {
        if let Some(policy) = plan(raw)?.policy {
            raw.dns.insert(key.into(), policy);
        } else {
            raw.dns.remove(key);
            raw.dns.remove("proxy-server-nameserver");
        }
    }
    Ok(())
}

pub(super) fn check(
    dns: &concord_config::dns::DnsConfig,
    expected: Option<&Value>,
    dual: bool,
) -> super::Res<()> {
    use concord_config::dns::{PolicyKey, Upstream, UpstreamScheme};
    let system = |servers: &[Upstream]| {
        matches!(servers,[v] if v.scheme==UpstreamScheme::System
        && v.params.is_empty() && v.proxy.is_none())
    };
    let entries = &dns.proxy_server_nameserver_policy;
    let expected = expected.and_then(Value::as_object);
    if !dns.enable
        || dns.ipv6 != dual
        || !dns.listen.is_empty()
        || !system(&dns.nameserver)
        || !system(&dns.default_nameserver)
        || !dns.nameserver_policy.is_empty()
        || !dns.fallback.is_empty()
        || !dns.direct_nameserver.is_empty()
        || entries.len() != expected.map_or(0, Map::len)
        || (!entries.is_empty() && !system(&dns.proxy_server_nameserver))
        || (entries.is_empty() && !dns.proxy_server_nameserver.is_empty())
    {
        return Err(POLICY);
    }
    let mut seen = HashSet::new();
    for entry in entries {
        let PolicyKey::Domain(host) = &entry.key else {
            return Err(POLICY);
        };
        let urls = expected
            .and_then(|m| m.get(host))
            .and_then(Value::as_array)
            .ok_or(POLICY)?;
        if !seen.insert(host) || urls.is_empty() || urls.len() != entry.servers.len() {
            return Err(POLICY);
        }
        for (parsed, url) in entry.servers.iter().zip(urls) {
            if parsed.scheme != UpstreamScheme::Https
                || !parsed.params.is_empty()
                || !parsed.userinfo.is_empty()
                || parsed.proxy.is_some()
                || parsed.port == 0
                || domain(&parsed.host).is_none()
                || url.as_str() != Some(parsed.text.as_str())
            {
                return Err(POLICY);
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn node(host: &str) -> Map<String, Value> {
        Map::from_iter([
            ("server".into(), Value::String(host.into())),
            ("name".into(), json!("edge")),
            ("type".into(), json!("socks5")),
            ("port".into(), json!(1080)),
        ])
    }

    #[test]
    fn proxy_rules_take_priority_and_expand_only_to_saved_servers() {
        let raw = concord_config::parse_raw(
            br#"
dns:
  nameserver-policy:
    "+.example.org": "https://dns.example.net/base"
    "+.edge.example.org": "https://dns.example.net/closer"
    one.edge.example.org: "https://dns.example.net/exact"
    a.proxy.example.org: "https://dns.example.net/ordinary"
    unrelated.example.net: "https://dns.example.net/unrelated"
  proxy-server-nameserver-policy:
    "+.proxy.example.org": "https://dns.example.net/proxy"
    b.proxy.example.org: "https://dns.example.net/single"
proxies:
  - {name: edge, type: socks5, port: 1080, server: ONE.Edge.Example.Org.}
  - {name: edge, type: socks5, port: 1080, server: one.edge.example.org}
  - {name: edge, type: socks5, port: 1080, server: two.edge.example.org}
  - {name: edge, type: socks5, port: 1080, server: a.proxy.example.org}
  - {name: edge, type: socks5, port: 1080, server: b.proxy.example.org}
  - {name: edge, type: socks5, port: 1080, server: example.org}
  - {name: edge, type: socks5, port: 1080, server: notexample.org}
  - {name: edge, type: socks5, port: 1080, server: 192.0.2.4}
"#,
        )
        .unwrap();
        assert_eq!(
            plan(&raw).unwrap().policy,
            Some(json!({
                "one.edge.example.org": ["https://dns.example.net/exact"],
                "two.edge.example.org": ["https://dns.example.net/closer"],
                "a.proxy.example.org": ["https://dns.example.net/proxy"],
                "b.proxy.example.org": ["https://dns.example.net/single"],
                "example.org": ["https://dns.example.net/base"]
            }))
        );
    }

    #[test]
    fn custom_https_paths_keep_their_port_and_always_verify_the_certificate() {
        let mut raw = RawConfig::default();
        raw.proxies.push(node("edge.example.org"));
        let endpoint =
            "https://dns.example.net:2096/long_token-1234567890.ABCDEFGHIJKLMNOPQRSTU/dns";
        raw.dns.insert(
            "nameserver-policy".into(),
            json!({
                "+.example.org": [
                    "https://192.0.2.3/dns-query", "https://[2001:db8::3]/dns-query",
                    format!("{endpoint}#skip-cert-verify=true"), endpoint,
                    "https://other.example.net:2096/custom-path"
                ]
            }),
        );
        assert_eq!(plan(&raw).err(), Some(POLICY));
        raw.dns["nameserver-policy"]["+.example.org"] = json!([
            format!("{endpoint}#skip-cert-verify=true"),
            endpoint,
            "https://other.example.net:2096/custom-path"
        ]);
        let summary = plan(&raw).unwrap();
        assert_eq!(summary.counts["duplicates"], 1);
        assert_eq!(summary.counts["forcedValidation"], 1);
        let result = summary.policy.unwrap();
        assert_eq!(
            result,
            json!({"edge.example.org": [endpoint, "https://other.example.net:2096/custom-path"]})
        );
        raw.dns.clear();
        raw.dns.insert("enable".into(), json!(true));
        raw.dns.insert("nameserver".into(), json!(["system"]));
        raw.dns
            .insert("proxy-server-nameserver".into(), json!(["system"]));
        raw.dns
            .insert("proxy-server-nameserver-policy".into(), result);
        raw.proxies.clear();
        let parsed =
            concord_config::load_str(&concord_config::raw_to_yaml(&raw), &Default::default())
                .unwrap();
        let entries = parsed.dns.proxy_server_nameserver_policy;
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].servers.len(), 2);
        assert_eq!(entries[0].servers[0].port, 2096);
        assert!(
            entries[0]
                .servers
                .iter()
                .all(|server| server.params.is_empty() && server.proxy.is_none())
        );
    }

    #[test]
    fn unsafe_upstreams_and_unsupported_matchers_never_broaden_resolution() {
        let mut raw = RawConfig::default();
        raw.proxies = vec![
            node("edge.example.org"),
            node("dns.local"),
            node("127.0.0.1"),
        ];
        raw.dns.insert("nameserver-policy".into(), json!({
            "*": "https://dns.example.net/all",
            "*.example.org": "https://dns.example.net/glob",
            "geosite:example.org": "https://dns.example.net/geo",
            "+.org": "https://dns.example.net/tld",
            "dns.local": "https://dns.example.net/private",
            "127.0.0.1": "https://dns.example.net/ip",
            "edge.example.org": [
                "http://dns.example.net/x", "system", "https://localhost/x", "https://a.home.arpa/x",
                "https://a.internal/x", "https://user@dns.example.net/x", "https://dns.example.net:0/x",
                "https://dns.example.net:65536/x", "https://dns.example.net:+80/x", "https://dns.example.net/x?q",
                "https://dns.example.net/x#DIRECT", "https://dns.example.net/x#skip-cert-verify=true&h3=true",
                "https://dns.example.net/x#p#skip-cert-verify=true", "https://dns.example.net/x%23other",
                "https://dns.example.net/../x", "https://dns.example.net/x\ny", "https://bad..net/x",
                "https://dns.example.net//evil", format!("https://dns.example.net/{}", "x".repeat(512))
            ]
        }));
        assert_eq!(plan(&raw).err(), Some(POLICY));
        raw.dns["nameserver-policy"]
            .as_object_mut()
            .unwrap()
            .remove("edge.example.org");
        assert_eq!(plan(&raw).unwrap().policy, None);
    }

    #[test]
    fn normalized_conflicts_and_unsupported_explicit_fallbacks_are_never_silent() {
        let mut raw = RawConfig::default();
        raw.proxies.push(node("edge.example.org"));
        raw.dns.insert(
            "proxy-server-nameserver-policy".into(),
            json!({
                "EdGe.example.org.":"https://dns.example.org/q",
                "edge.example.org":"https://other.example.org/q",
            }),
        );
        assert_eq!(plan(&raw).err(), Some(POLICY));
        raw.dns.clear();
        raw.dns.insert(
            "proxy-server-nameserver".into(),
            json!(["https://other.example.org/q"]),
        );
        assert_eq!(plan(&raw).err(), Some(POLICY));
        raw.dns
            .insert("proxy-server-nameserver".into(), json!(["system"]));
        assert!(plan(&raw).unwrap().policy.is_none());
    }

    #[test]
    fn a_suffix_cannot_amplify_a_small_policy_beyond_the_output_budget() {
        let mut raw = RawConfig::default();
        let urls: Vec<_> = (0..6)
            .map(|n| format!("https://dns.example.net/{n}/{}", "a".repeat(300)))
            .collect();
        raw.dns
            .insert("nameserver-policy".into(), json!({"+.example.org": urls}));
        raw.proxies.push(node("one.example.org"));
        assert_eq!(plan(&raw).err(), Some(POLICY));
        raw.dns["nameserver-policy"]["+.example.org"]
            .as_array_mut()
            .unwrap()
            .truncate(MAX_PER_NODE);
        let small = plan(&raw).unwrap().policy.unwrap();
        assert_eq!(
            small["one.example.org"].as_array().unwrap().len(),
            MAX_PER_NODE
        );
        raw.proxies = (0..256)
            .map(|n| node(&format!("n{n}.example.org")))
            .collect();
        assert_eq!(plan(&raw).err(), Some(POLICY));
        let mut entries = Map::new();
        for n in 0..=MAX_ENDPOINTS {
            entries.insert(
                format!("n{n}.example.org"),
                json!(format!("https://dns{n}.example.net/r")),
            );
        }
        raw.dns
            .insert("nameserver-policy".into(), Value::Object(entries));
        assert_eq!(plan(&raw).err(), Some(POLICY));
    }
}
