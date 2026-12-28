// Compare the parsed input locally. No values, names, hashes or unknown key
// strings cross the bridge, even when a provider puts secrets in custom fields.
use super::{Res, Value, json};
use std::collections::HashMap;

// 75f4014f makes these RawConfig maps private and exposes read-only accessors.
macro_rules! section_changed {
    ($a:ident, $b:ident, $name:ident) => {{
        #[cfg(feature = "config-accessors")]
        let changed = $a.$name() != $b.$name();
        #[cfg(not(feature = "config-accessors"))]
        let changed = $a.$name != $b.$name;
        changed
    }};
}

fn category(key: &str) -> usize {
    match key.replace('_', "-").to_ascii_lowercase().as_str() {
        "server" | "port" | "ports" | "port-range" => 0,
        "type" | "cipher" | "alterid" | "flow" | "encryption" | "security" => 1,
        "password" | "username" | "uuid" | "auth" | "auth-str" | "token" | "private-key"
        | "public-key" | "pre-shared-key" | "psk" | "key" | "obfs-password" | "auth-password"
        | "client-id" | "client-key" | "client-cert" => 2,
        "tls" | "sni" | "servername" | "server-name" | "skip-cert-verify" | "alpn"
        | "fingerprint" | "client-fingerprint" | "reality-opts" | "ech-opts" => 3,
        "network" | "udp" | "ws-opts" | "grpc-opts" | "h2-opts" | "http-opts" | "smux"
        | "plugin" | "plugin-opts" | "tfo" | "mptcp" | "obfs" => 4,
        "dialer-proxy" | "ip-version" | "interface-name" | "routing-mark" | "dns" => 5,
        _ => 6,
    }
}

fn index(text: &str) -> Res<concord_config::RawConfig> {
    if text.is_empty() || text.len() > 2 * 1024 * 1024 {
        return Err("size");
    }
    let config = concord_config::parse_raw(text.as_bytes()).map_err(|_| "yaml")?;
    if config.proxies.len() > 4096
        || !config.proxy_providers.is_empty()
        || !config.rule_providers.is_empty()
    {
        return Err("size");
    }
    Ok(config)
}

pub(super) fn compare(before: &str, after: &str) -> Res<Value> {
    let a = index(before)?;
    let b = index(after)?;
    let mut by_name = HashMap::new();
    let mut seen = std::collections::HashSet::new();
    for item in &a.proxies {
        let name = item.get("name").and_then(Value::as_str).ok_or("input")?;
        if name.is_empty() || by_name.insert(name, item).is_some() {
            return Err("input");
        }
    }
    let mut counts = [0usize; 7];
    let mut changed = 0;
    let mut matched = 0;
    let mut positions = Vec::new();
    for (i, item) in b.proxies.iter().enumerate() {
        let name = item.get("name").and_then(Value::as_str).ok_or("input")?;
        if name.is_empty() || !seen.insert(name) {
            return Err("input");
        }
        let Some(old) = by_name.get(name) else {
            continue;
        };
        matched += 1;
        let mut flags = [false; 7];
        for key in old.keys().chain(item.keys()) {
            if old.get(key) != item.get(key) {
                flags[category(key)] = true;
            }
        }
        if flags.contains(&true) {
            changed += 1;
            if positions.len() < 8 {
                positions.push(i + 1);
            }
        }
        for (count, flag) in counts.iter_mut().zip(flags) {
            *count += usize::from(flag);
        }
    }
    let rules_changed = !a.rules.iter().eq(b.rules.iter()) || a.sub_rules != b.sub_rules;
    let policy_changed = section_changed!(a, b, dns)
        || a.hosts != b.hosts
        || a.tls != b.tls
        || section_changed!(a, b, tun)
        || a.mitm != b.mitm
        || section_changed!(a, b, sniffer);
    let other_changed = section_changed!(a, b, general)
        || a.extra != b.extra
        || section_changed!(a, b, ntp)
        || a.mesh != b.mesh
        || a.geox_url != b.geox_url
        || a.profile != b.profile
        || a.experimental != b.experimental;
    let groups_changed = a.proxy_groups != b.proxy_groups;
    let fallback_changed = a.rules.iter().last() != b.rules.iter().last();
    Ok(
        json!({"counts":counts,"positions":positions,"matched":matched,"changed":changed,
        "policyChanged":policy_changed,"otherChanged":other_changed,"groupsChanged":groups_changed,
        "rulesChanged":rules_changed,"lastRuleChanged":fallback_changed}),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fields_are_grouped_per_node_and_values_never_leave() {
        let a = "proxies: [{name: secret, type: ss, password: alpha, server: a.example.org, port: 1, tls: true, ws-opts: {path: /a}, dns: foo}]\nrules: [one,two]";
        let b = "proxies: [{name: new}, {name: secret, type: http, password: beta, server: b.example.org, port: 2, tls: false, ws-opts: {path: /b}, extra: abc}]\nrules: [two,one]";
        let result = compare(a, b).unwrap();
        assert_eq!(
            result,
            json!({"counts":[1,1,1,1,1,1,1],"matched":1,"changed":1,
            "positions":[2],"policyChanged":false,"otherChanged":false,"groupsChanged":false,"rulesChanged":true,"lastRuleChanged":true})
        );
        assert_eq!(compare(a, a).unwrap()["changed"], 0);
    }

    #[test]
    fn reject_ambiguous_names_or_partial_sources() {
        let valid = "proxies: []";
        let twice = "proxies: [{name: a},{name: a}]";
        for bad in [
            twice,
            "proxies: [",
            "proxies: [{}]",
            "proxy-providers: {p: {type: http}}",
        ] {
            assert!(compare(valid, bad).is_err());
            assert!(compare(bad, valid).is_err());
        }
    }

    #[test]
    fn flags_non_node_changes_without_returning_values() {
        let a = "proxies: []";
        let b = "proxies: []\ndns: {enable: true}\nproxy-groups: [{name: example, type: select, proxies: [DIRECT]}]\nmode: direct";
        let result = compare(a, b).unwrap();
        for key in ["policyChanged", "otherChanged", "groupsChanged"] {
            assert_eq!(result[key], true);
        }
        assert!(!result.to_string().contains("example"));
        assert!(compare(a, "rule-providers: {a: {type: http}}").is_err());
    }

    #[test]
    fn bounded_positions_cover_all_nodes() {
        let inputs = |port: u16| {
            let mut text = String::from("proxies:\n");
            for i in 0..75 {
                text.push_str(&format!("  - {{name: n{i}, port: {port}}}\n"));
            }
            text
        };
        let result = compare(&inputs(443), &inputs(8443)).unwrap();
        assert_eq!(result["positions"], json!([1, 2, 3, 4, 5, 6, 7, 8]));
        assert_eq!(result["changed"], 75);
        assert_eq!(result["counts"][0], 75);
    }
}
