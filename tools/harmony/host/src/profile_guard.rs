use super::{Res, Value, node_dns};
use concord_config::proxy::{ProxyDef, ProxyKind, TlsOpts, Transport};
use concord_config::{Profile, RawConfig};
use std::net::IpAddr;

const METADATA: usize = 1024 * 1024;
const CONTROL: usize = 64 * 1024;

pub(super) fn scope(scope: Option<&Value>) -> Res<()> {
    let Some(scope) = scope else { return Ok(()) };
    let names = scope["bundles"].as_array().ok_or("endpointScope")?;
    if scope.as_object().is_none_or(|fields| fields.len() != 2) {
        return Err("endpointScope");
    }
    match scope["mode"].as_str() {
        Some("all") if names.is_empty() => return Ok(()),
        Some("only" | "except") if (1..=256).contains(&names.len()) => (),
        _ => return Err("endpointScope"),
    }
    let mut unique = std::collections::HashSet::new();
    for value in names {
        let name = value.as_str().ok_or("endpointScope")?;
        if name.len() > 128
            || name
                .as_bytes()
                .first()
                .is_none_or(|b| !b.is_ascii_alphabetic())
            || !name.contains('.')
            || name.split('.').any(|part| {
                part.is_empty() || !part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'_')
            })
            || name == "cn.seplanet.flclash"
            || name == "cn.seplanet.flclash.lab"
            || !unique.insert(name)
        {
            return Err("endpointScope");
        }
    }
    Ok(())
}

fn name_bytes(name: &str) -> Res<usize> {
    if name.is_empty() || name.len() > 1024 || name.chars().any(char::is_control) {
        return Err("size");
    }
    Ok(name.len() + name.bytes().filter(|&b| matches!(b, b'"' | b'\\')).count() + 3)
}

pub(super) fn before_groups(raw: &RawConfig) -> Res<()> {
    let mut proxies = 0;
    for node in &raw.proxies {
        proxies += name_bytes(node.get("name").and_then(Value::as_str).ok_or("target")?)?;
    }
    let mut bytes = 4096 + proxies * 3 + raw.proxies.len() * 32;
    for group in &raw.proxy_groups {
        let name = group.get("name").and_then(Value::as_str).ok_or("target")?;
        bytes += 64 + name_bytes(name)? * 2;
        if group.iter().any(|(key, value)| {
            matches!(
                key.replace('_', "-").to_ascii_lowercase().as_str(),
                "include-all" | "include-all-proxies"
            ) && value != false
                && value != 0
                && value != "false"
        }) {
            bytes += proxies;
        }
        if let Some(nodes) = group.get("proxies").and_then(Value::as_array) {
            for node in nodes {
                bytes += name_bytes(node.as_str().ok_or("target")?)?;
            }
        }
        if bytes > METADATA {
            return Err("size");
        }
    }
    if bytes > METADATA {
        return Err("size");
    }
    Ok(())
}

// Only a single explicit boolean on the concrete TLS node is a user-reviewable
// exception. Never infer it from a truthy string, nested field or resolver.
pub(crate) fn node_skip(node: &concord_config::Map) -> Res<bool> {
    let mut flags = node.iter().filter(|(key, _)| super::is_skip_cert_key(key));
    let Some((key, value)) = flags.next() else { return Ok(false) };
    if flags.next().is_some() || !matches!(key.as_str(), "skip-cert-verify" | "skip_cert_verify") {
        return Err("transportTrust");
    }
    let skip = value.as_bool().ok_or("transportTrust")?;
    match node.get("type").and_then(Value::as_str) {
        Some("socks5" | "http" | "vmess" | "vless") if node.get("tls") == Some(&Value::Bool(true)) => (),
        Some("trojan" | "hysteria" | "hysteria2" | "tuic" | "anytls" | "naive") => (),
        _ => return Err("transportTrust"),
    }
    Ok(skip)
}

pub(crate) fn credentials(node: &concord_config::Map) -> Res<()> {
    node_skip(node)?;
    if node.keys().any(|key| {
        matches!(
            key.replace('_', "-").to_ascii_lowercase().as_str(),
            "certificate"
                | "private-key-path"
                | "ca-file"
                | "client-fingerprint-file"
                | "client-certificate"
        )
    }) {
        return Err("transportIdentity");
    }
    Ok(())
}

fn trust(skip: bool, pin: &str, name: &str, cert: &str, key: &str) -> Res<()> {
    if skip {
        return Err("transportTrust");
    }
    if !pin.is_empty() {
        return Err("transportPin");
    }
    if !name.is_empty() || !cert.is_empty() || !key.is_empty() {
        return Err("transportIdentity");
    }
    Ok(())
}

fn transport(
    tls: &TlsOpts,
    method: &Transport,
    host: &str,
    port: u16,
    visit: &mut impl FnMut(&str, u16) -> Res<()>,
) -> Res<()> {
    if let Transport::Xhttp(x) = method
        && let Some(download) = x.download.as_deref()
    {
        trust(
            download.skip_cert_verify.unwrap_or(tls.skip_cert_verify)
                || (tls.enabled && download.tls == Some(false)),
            download.fingerprint.as_deref().unwrap_or_default(),
            download.name_cert_verify.as_deref().unwrap_or_default(),
            download.certificate.as_deref().unwrap_or_default(),
            download.private_key.as_deref().unwrap_or_default(),
        )?;
        if download.server.is_some() || download.port.is_some() {
            visit(
                download.server.as_deref().unwrap_or(host),
                download.port.unwrap_or(port),
            )?;
        }
    }
    Ok(())
}

pub(crate) fn targets(node: &ProxyDef, mut visit: impl FnMut(&str, u16) -> Res<()>) -> Res<()> {
    if !node.common.interface_name.is_empty() || node.common.routing_mark != 0 {
        return Err("unsupported");
    }
    if let Some((host, port)) = node.kind.server() {
        visit(host, port)?;
    }
    let tls = match &node.kind {
        ProxyKind::Ss(o) if o.plugin.is_some() => return Err("unsupported"),
        ProxyKind::Ss(_) | ProxyKind::Ssr(_) | ProxyKind::Mieru(_) => None,
        ProxyKind::Snell(o) => {
            if let Some(layer) = &o.shadow_tls {
                trust(
                    layer.skip_cert_verify,
                    &layer.fingerprint,
                    &layer.name_cert_verify,
                    &layer.certificate,
                    &layer.private_key,
                )?;
            }
            None
        }
        ProxyKind::Socks5(o) => Some(&o.tls),
        ProxyKind::Http(o) => Some(&o.tls),
        ProxyKind::Naive(o) => Some(&o.tls),
        ProxyKind::AnyTls(o) => Some(&o.tls),
        ProxyKind::Hysteria(o) => Some(&o.tls),
        ProxyKind::Hysteria2(o) => {
            if let Some(realm) = &o.realm
                && realm.enable
            {
                trust(
                    realm.skip_cert_verify,
                    &realm.fingerprint,
                    &realm.name_cert_verify,
                    &realm.certificate,
                    &realm.private_key,
                )?;
                return Err("unsupported");
            }
            Some(&o.tls)
        }
        ProxyKind::Tuic(o) => {
            if !o.ip.is_empty() {
                visit(&o.ip, o.port)?;
            }
            Some(&o.tls)
        }
        ProxyKind::Vmess(o) => {
            transport(&o.tls, &o.transport, &o.server, o.port, &mut visit)?;
            Some(&o.tls)
        }
        ProxyKind::Vless(o) => {
            transport(&o.tls, &o.transport, &o.server, o.port, &mut visit)?;
            Some(&o.tls)
        }
        ProxyKind::Trojan(o) => {
            transport(&o.tls, &o.transport, &o.server, o.port, &mut visit)?;
            Some(&o.tls)
        }
        ProxyKind::WireGuard(o) => {
            for peer in &o.peers {
                visit(&peer.server, peer.port)?;
            }
            None
        }
        _ => return Err("protocol"),
    };
    if let Some(tls) = tls {
        trust(
            tls.skip_cert_verify && !tls.enabled,
            &tls.fingerprint,
            &tls.name_cert_verify,
            &tls.certificate,
            &tls.private_key,
        )?;
    }
    Ok(())
}

pub(super) fn effective(profile: &Profile) -> Res<usize> {
    let general = &profile.general;
    if general.allow_lan
        || !general.external_controller.is_empty()
        || [
            general.port,
            general.socks_port,
            general.redir_port,
            general.tproxy_port,
            general.mixed_port,
        ]
        .iter()
        .any(|&port| port != 0)
        || !profile.dns.listen.is_empty()
        || !profile.inbounds.listeners.is_empty()
        || !profile.inbounds.tunnels.is_empty()
        || profile.tun.enable
    {
        return Err("listener");
    }
    let mut restricted = 0usize;
    for node in &profile.proxies {
        targets(node, |host, _| {
            if let Some(ip) = literal(host) {
                restricted += usize::from(!public(ip));
            } else if node_dns::domain(host).is_none() {
                return Err("endpointDenied");
            }
            Ok(())
        })?;
    }
    let mut picks = 2048usize;
    let mut names = std::collections::HashSet::new();
    let mut metadata = 4096usize;
    for node in &profile.proxies {
        if !names.insert(node.name.as_str()) {
            return Err("target");
        }
        metadata += 32 + name_bytes(&node.name)? * 2;
    }
    for group in &profile.groups {
        if !names.insert(group.name.as_str()) {
            return Err("target");
        }
        let header = name_bytes(&group.name)?;
        let mut longest = 0usize;
        metadata += header + 64;
        for member in &group.proxies {
            let size = name_bytes(member)?;
            metadata += size;
            longest = longest.max(size);
        }
        picks += header + longest + 4;
        if metadata > METADATA || picks > CONTROL {
            return Err("size");
        }
    }
    Ok(restricted)
}

pub(crate) fn literal(host: &str) -> Option<IpAddr> {
    host.strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(host)
        .parse()
        .ok()
}

pub(crate) fn public(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            !ip.is_private()
                && !ip.is_loopback()
                && !ip.is_link_local()
                && !ip.is_documentation()
                && !matches!(
                    ip.octets(),
                    [0 | 224.., ..]
                        | [100, 64..=127, ..]
                        | [192, 0, 0, _]
                        | [192, 88, 99, _]
                        | [198, 18..=19, ..]
                )
        }
        IpAddr::V6(ip) => match ip.segments() {
            [0x64, 0xff9b, 0, 0, 0, 0, high, low] => public(IpAddr::V4(std::net::Ipv4Addr::from(
                (u32::from(high) << 16) | u32::from(low),
            ))),
            [0x2001, 0..=0x1ff | 0xdb8, ..] | [0x2002, ..] | [0x3fff, 0..=0x0fff, ..] => false,
            [0x2000..=0x3fff, ..] => true,
            _ => false,
        },
    }
}

pub(crate) fn local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => ip.is_private() && !matches!(ip.octets(), [172, 19, 0, 0..=3]),
        IpAddr::V6(ip) => {
            ip.is_unique_local()
                && !matches!(ip.segments(), [0xfdfe, 0xdcba, 0x9876, 0, 0, 0, 0, 0..=3])
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SAMPLE: &str = "proxies:\n  - {name: edge, type: socks5, server: node.example.org, port: 1080}\nproxy-groups:\n  - {name: Route, type: select, proxies: [edge, DIRECT]}\nrules:\n  - DOMAIN-SUFFIX,example.org,Route\n  - MATCH,REJECT\n";

    #[test]
    fn only_explicit_node_boolean_is_allowed_at_parse_time() {
        for flag in ["skip-cert-verify", "skip_cert_verify"] {
            let source = SAMPLE.replace(
                "port: 1080",
                &format!("port: 1080, tls: true, {flag}: true"),
            );
            assert!(super::super::prepare(&source, &json!({"op":"parse"})).is_ok());
            let ambiguous = source.replace(&format!("{flag}: true"), &format!("{flag}: 'true'"));
            assert_eq!(
                super::super::prepare(&ambiguous, &json!({"op":"parse"})).err(),
                Some("transportTrust"),
                "{flag}"
            );
        }
        let dns = format!(
            "{SAMPLE}dns:\n  nameserver-policy:\n    '+.example.org': 'http://dns.example.net/unsafe'\n"
        );
        assert_eq!(
            super::super::prepare(&dns, &json!({"op":"parse"})).err(),
            Some("nodeDnsPolicy")
        );
    }

    #[test]
    fn xhttp_second_leg_cannot_bypass_endpoint_dns_or_certificate_checks() {
        let input = "proxies:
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
dns:
  proxy-server-nameserver-policy:
    second.example.org: https://dns.example.net/download
rules:
  - MATCH,edge
";
        let run = |source: &str| super::super::prepare(source, &json!({"op":"open"}));
        let (yaml, report) = run(input).unwrap();
        assert_eq!(report["nodeDnsCount"], 1);
        assert!(!report.to_string().contains("dns.example.net"));
        let profile = concord_config::load_str(&yaml, &Default::default()).unwrap();
        assert_eq!(profile.dns.proxy_server_nameserver_policy.len(), 1);
        assert_eq!(
            profile.dns.proxy_server_nameserver_policy[0].servers[0].text,
            "https://dns.example.net/download"
        );
        for (setting, error) in [
            ("tls: false", "transportTrust"),
            ("skip-cert-verify: true", "transportTrust"),
            ("skip_cert_verify: true", "transportTrust"),
            ("private-key: client.key", "transportIdentity"),
            ("certificate: client.pem", "transportIdentity"),
            ("name-cert-verify: alt.example.org", "transportIdentity"),
            ("fingerprint: aabbcc", "transportPin"),
        ] {
            let changed = input.replace("        tls: true", &format!("        {setting}"));
            assert_eq!(run(&changed).err(), Some(error), "{setting}");
        }
        for (field, error) in [
            ("fingerprint: aabbcc", "transportPin"),
            ("name-cert-verify: alt.example.org", "transportIdentity"),
        ] {
            let changed = input.replace(
                "    network: xhttp",
                &format!("    {field}\n    network: xhttp"),
            );
            assert_eq!(run(&changed).err(), Some(error));
        }
        let client = input.replace(
            "    network: xhttp",
            "    client-fingerprint: chrome\n    network: xhttp",
        );
        assert!(run(&client).is_ok());
        let private = input.replacen("second.example.org", "127.0.0.1", 1);
        assert_eq!(run(&private).unwrap().1["restrictedTargets"], 1);
        assert_eq!(
            run(&input.replace("https://", "http://")).err(),
            Some("nodeDnsPolicy")
        );
    }

    #[test]
    fn app_filter_and_tunnel_exclusions_cannot_be_widened_by_input() {
        assert!(scope(None).is_ok());
        let names: Vec<_> = (0..256).map(|i| format!("org.example.app{i}")).collect();
        for mode in ["only", "except"] {
            assert!(scope(Some(&json!({"mode":mode,"bundles":names}))).is_ok());
        }
        for bad in [
            json!(null),
            json!({"mode":"only","bundles":[]}),
            json!({"mode":"all","bundles":["org.example"]}),
            json!({"mode":"unknown","bundles":["org.example"]}),
            json!({"mode":"only","bundles":["org.example","org.example"]}),
            json!({"mode":"except","bundles":["org..example"]}),
            json!({"mode":"except","bundles":["cn.seplanet.flclash"]}),
            json!({"mode":"except","bundles":["org.example"],"trustedApplications":[]}),
            json!({"mode":"except","bundles":(0..257).map(|i|format!("org.example.app{i}")).collect::<Vec<_>>()}),
        ] {
            assert_eq!(scope(Some(&bad)), Err("endpointScope"));
        }
        for (text, expected) in [
            ("172.19.0.0", false),
            ("172.19.0.1", false),
            ("172.19.0.2", false),
            ("172.19.0.3", false),
            ("172.19.0.4", true),
            ("198.18.0.2", false),
            // Both TUN subnets are excluded even with an explicit LAN grant.
            ("fdfe:dcba:9876::2", false),
            // Link-local IPv6 is rejected by `public`, but is not part of the
            // selected endpoint-local set used for ownership checks.
            ("fe80::1", false),
            // Loopback is rejected separately by `public` and is not marked
            // as a private endpoint by this helper.
            ("127.0.0.1", false),
        ] {
            assert_eq!(local(text.parse().unwrap()), expected, "{text}");
        }
    }

    #[test]
    fn unwanted_listeners_are_absent_from_loaded_runtime_configuration() {
        let source = format!(
            "port: 8080\nsocks-port: 1080\nredir-port: 1081\nmixed-port: 8888\nallow-lan: true\nexternal-controller: 127.0.0.1:9090\ntun: {{enable: true}}\ndns: {{enable: true, listen: '0.0.0.0:5353'}}\n{SAMPLE}"
        );
        let (yaml, meta) = super::super::prepare(&source, &json!({"op":"open"})).unwrap();
        assert_eq!(meta["stripped"], true);
        let mut profile = concord_config::load_str(&yaml, &Default::default()).unwrap();
        assert_eq!(effective(&profile), Ok(0));
        profile.dns.listen = "127.0.0.1:5353".into();
        assert_eq!(effective(&profile), Err("listener"));
        profile.dns.listen.clear();
        profile.general.allow_lan = true;
        assert_eq!(effective(&profile), Err("listener"));
    }

    #[test]
    fn large_rule_lists_and_group_fanout_are_rejected_before_materialization() {
        let mut lines = concord_config::RuleLines::default();
        lines.push(&"a".repeat(1024 * 1024 - 35));
        assert!(super::super::rule_lines(&lines).is_ok());
        lines.push("b");
        assert_eq!(super::super::rule_lines(&lines), Err("size"));
        let mut lines = concord_config::RuleLines::default();
        lines.push(&"\\".repeat(600000));
        assert_eq!(super::super::rule_lines(&lines), Err("size"));
        let mut raw = RawConfig::default();
        raw.proxies = (0..4096)
            .map(|i| concord_config::Map::from_iter([("name".into(), json!(format!("node{i}")))]))
            .collect();
        assert_eq!(before_groups(&raw), Ok(()));
        raw.proxy_groups = (0..128)
            .map(|i| {
                concord_config::Map::from_iter([
                    ("name".into(), json!(format!("group{i}"))),
                    ("include-all".into(), json!(true)),
                ])
            })
            .collect();
        assert_eq!(before_groups(&raw), Err("size"));
    }
}
