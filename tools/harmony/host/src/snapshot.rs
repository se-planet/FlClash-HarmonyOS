use super::{Res, Value, json};
use concord_config::{Cond, Map, RawConfig, RuleLines, parse_rule, yaml};
use std::collections::{HashMap, HashSet};

const MAX_BYTES: usize = 2 * 1024 * 1024;

fn text<'a>(map: &'a Map, key: &str) -> Res<&'a str> {
    map.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
        .ok_or("sourceFormat")
}

// Reject ambiguous authorities before disclosing any provider to the downloader.
// The platform layer checks DNS answers and pins the checked IPv4 for each request.
fn valid_url(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else {
        return false;
    };
    if url.len() > 4096
        || !rest
            .bytes()
            .all(|c| c.is_ascii_graphic() && !matches!(c, b'#' | b'\\'))
    {
        return false;
    }
    let authority = rest.split(['/', '?']).next().unwrap_or_default();
    let host = authority.strip_suffix(":443").unwrap_or(authority);
    let Some((_, zone)) = host.rsplit_once('.') else {
        return false;
    };
    host.len() <= 253
        && zone.len() >= 2
        && zone.bytes().all(|c| c.is_ascii_alphabetic())
        && !matches!(
            zone.to_ascii_lowercase().as_str(),
            "local"
                | "localhost"
                | "internal"
                | "intranet"
                | "lan"
                | "test"
                | "home"
                | "arpa"
                | "invalid"
                | "onion"
                | "example"
        )
        && host.split('.').all(|part| {
            (1..=63).contains(&part.len())
                && !part.starts_with('-')
                && !part.ends_with('-')
                && part.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        })
}

fn manifest(raw: &RawConfig) -> Res<Vec<Value>> {
    let count = raw.proxy_providers.len() + raw.rule_providers.len();
    if count == 0 {
        return Err("sourceMissing");
    }
    if count > 12 {
        return Err("sourceSize");
    }
    if !raw.sub_rules.is_empty()
        || raw.proxy_groups.len() > 128
        || raw
            .extra
            .keys()
            .chain(raw.general.keys())
            .any(|k| k.to_ascii_lowercase().contains("script"))
        || raw
            .proxies
            .iter()
            .any(|p| forbidden_node(p))
    {
        return Err("sourceUnsupported");
    }
    let mut sources = Vec::new();
    for (kind, providers) in [
        ("proxy", &raw.proxy_providers),
        ("rule", &raw.rule_providers),
    ] {
        for (name, def) in providers {
            if text(def, "type")? != "http" {
                return Err("sourceUnsupported");
            }
            let url = text(def, "url")?;
            if !valid_url(url) {
                return Err("sourceHost");
            }
            if name.trim().is_empty()
                || name.len() > 160
                || name.chars().any(char::is_control)
                || def.keys().any(|key| {
                    !matches!(
                        key.as_str(),
                        "type"
                            | "url"
                            | "path"
                            | "interval"
                            | "format"
                            | "behavior"
                            | "health-check"
                    )
                })
            {
                return Err("sourceUnsupported");
            }
            let format = def.get("format").unwrap_or(&Value::Null);
            if kind == "rule" {
                if !matches!(text(def, "behavior")?, "domain" | "ipcidr" | "classical")
                    || !(format.is_null() || format == "yaml" || format == "text")
                {
                    return Err("sourceUnsupported");
                }
            } else if !format.is_null() && format != "yaml" {
                return Err("sourceUnsupported");
            }
            sources.push(json!({"name":name,"kind":kind,"url":url}));
        }
    }
    Ok(sources)
}

fn forbidden_node(node: &Map) -> bool {
    super::guard::node_skip(node).is_err()
        || forbidden(&Value::Object(node.clone()), true)
}

fn forbidden(value: &Value, node_root: bool) -> bool {
    match value {
        Value::Array(items) => items.iter().any(|item| forbidden(item, false)),
        Value::Object(map) => map.iter().any(|(k, v)| {
            let key = k.replace('_', "-").to_ascii_lowercase();
            matches!(
                key.as_str(),
                "script"
                    | "plugin"
                    | "interface-name"
                    | "routing-mark"
                    | "certificate"
                    | "client-certificate"
                    | "client-key"
                    | "private-key-path"
                    | "dialer-proxy"
                    | "url"
                    | "file"
                    | "path-in-bundle"
            ) || key.ends_with("-file")
                || key.ends_with("-script")
                || (!node_root && key == "skip-cert-verify" && v != false)
                || forbidden(v, false)
        }),
        Value::String(s) => s.to_ascii_lowercase().starts_with("file:"),
        _ => false,
    }
}

fn nodes(body: &str) -> Res<Vec<Map>> {
    let mut doc = yaml::parse_document_plain(body).map_err(|_| "sourceFormat")?;
    let Value::Array(nodes) = doc.root.remove("proxies").ok_or("sourceFormat")? else {
        return Err("sourceFormat");
    };
    if nodes.is_empty() || nodes.len() > 4096 || !doc.root.is_empty() {
        return Err("sourceFormat");
    }
    nodes
        .into_iter()
        .map(|node| {
            let Value::Object(map) = node else {
                return Err("sourceFormat");
            };
            if forbidden_node(&map) {
                return Err("sourceUnsupported");
            }
            let name = text(&map, "name")?;
            if name.len() > 256 || name.contains([',', '\r', '\n']) || name.trim() != name {
                return Err("sourceFormat");
            }
            Ok(map)
        })
        .collect()
}

fn expand_nodes(raw: &mut RawConfig, bodies: &mut impl Iterator<Item = String>) -> Res<()> {
    if raw.proxy_providers.is_empty() {
        return Ok(());
    }
    let mut groups = HashMap::new();
    let mut provider_order = Vec::new();
    let mut names: HashSet<String> = raw
        .proxies
        .iter()
        .chain(&raw.proxy_groups)
        .filter_map(|p| text(p, "name").ok().map(str::to_owned))
        .collect();
    for (id, _) in std::mem::take(&mut raw.proxy_providers) {
        let mut members = Vec::new();
        for node in nodes(&bodies.next().ok_or("sourceFormat")?)? {
            let name = text(&node, "name")?;
            if raw.proxies.len() >= 4096 {
                return Err("sourceSize");
            }
            if !names.insert(name.to_owned()) {
                return Err("sourceDuplicate");
            }
            members.push(name.to_owned());
            raw.proxies.push(node);
        }
        provider_order.push(id.clone());
        groups.insert(id, members);
    }
    let mut bytes = 0usize;
    for group in &mut raw.proxy_groups {
        if group
            .keys()
            .any(|key| key.contains('_') || key.chars().any(|c| c.is_ascii_uppercase()))
            || group.get("include-all-proxies").is_some_and(|v| v != false)
            || group.contains_key("use-position")
        {
            return Err("sourceUnsupported");
        }
        let include = group
            .remove("include-all-providers")
            .unwrap_or(Value::Bool(false));
        if !include.is_boolean() {
            return Err("sourceFormat");
        }
        let used = group.remove("use").unwrap_or_else(|| json!([]));
        let used = used.as_array().ok_or("sourceFormat")?;
        if group.get("include-all").is_some_and(|v| v != false) {
            if !used.is_empty() || include != false {
                return Err("sourceUnsupported");
            }
            continue;
        }
        if used.is_empty() && include == false {
            continue;
        }
        if ["filter", "exclude-filter", "exclude-type"]
            .iter()
            .any(|k| group.get(*k).is_some_and(|v| v != ""))
        {
            return Err("sourceUnsupported");
        }
        let proxies = group
            .entry("proxies")
            .or_insert_with(|| json!([]))
            .as_array_mut()
            .ok_or("sourceFormat")?;
        let mut seen: HashSet<String> = proxies
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect();
        let ids: Vec<&str> = if include == true {
            provider_order.iter().map(String::as_str).collect()
        } else {
            used.iter()
                .map(|v| v.as_str().ok_or("sourceFormat"))
                .collect::<Res<_>>()?
        };
        if ids.len() > 12 {
            return Err("sourceSize");
        }
        for id in ids {
            for name in groups.get(id).ok_or("sourceMissing")? {
                if seen.insert(name.clone()) {
                    bytes += name.len() + 4;
                    if bytes > MAX_BYTES {
                        return Err("sourceSize");
                    }
                    proxies.push(json!(name));
                }
            }
        }
    }
    Ok(())
}

fn rule_body(def: &Map, body: &str) -> Res<Vec<String>> {
    let entries: Vec<String> = if def.get("format").is_some_and(|v| v == "text") {
        body.lines()
            .map(str::trim)
            .filter(|v| !v.is_empty() && !v.starts_with('#') && !v.starts_with("//"))
            .map(str::to_owned)
            .collect()
    } else {
        let mut doc = yaml::parse_document_plain(body).map_err(|_| "sourceFormat")?;
        let payload = doc.root.remove("payload").ok_or("sourceFormat")?;
        if !doc.root.is_empty() {
            return Err("sourceFormat");
        }
        serde_json::from_value(payload).map_err(|_| "sourceFormat")?
    };
    if entries.is_empty() || entries.len() > 50000 {
        return Err("sourceSize");
    }
    let behavior = text(def, "behavior")?;
    entries
        .into_iter()
        .map(|line| {
            let v = line.trim();
            if v.is_empty() || v.len() > 1024 || v.chars().any(char::is_control) {
                return Err("sourceFormat");
            }
            match behavior {
                "domain" => {
                    let (kind, host) = v
                        .strip_prefix("+.")
                        .map_or(("DOMAIN", v), |s| ("DOMAIN-SUFFIX", s));
                    if host.split('.').any(|part| {
                        part.is_empty()
                            || !part
                                .bytes()
                                .all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'_')
                    }) {
                        return Err("sourceUnsupported");
                    }
                    Ok(format!("{kind},{host}"))
                }
                "ipcidr" if !v.contains(',') => {
                    let kind = if v.contains(':') {
                        "IP-CIDR6"
                    } else {
                        "IP-CIDR"
                    };
                    Ok(format!("{kind},{v}"))
                }
                "classical"
                    if v.matches(',').count() == 1
                        && matches!(
                            v.split(',').next(),
                            Some(
                                "DOMAIN"
                                    | "DOMAIN-SUFFIX"
                                    | "DOMAIN-KEYWORD"
                                    | "IP-CIDR"
                                    | "IP-CIDR6"
                                    | "DST-PORT"
                            )
                        ) =>
                {
                    Ok(v.to_owned())
                }
                _ => Err("sourceUnsupported"),
            }
        })
        .collect()
}

fn expand_rules(raw: &mut RawConfig, bodies: &mut impl Iterator<Item = String>) -> Res<()> {
    let mut sets = HashMap::new();
    for (id, def) in std::mem::take(&mut raw.rule_providers) {
        sets.insert(id, rule_body(&def, &bodies.next().ok_or("sourceFormat")?)?);
    }
    let mut rules = RuleLines::default();
    let mut bytes = 0usize;
    let mut push = |line: &str| -> Res<()> {
        bytes += line.len() + 1;
        if bytes > MAX_BYTES || rules.len() >= 50000 {
            return Err("sourceSize");
        }
        rules.push(line);
        Ok(())
    };
    for line in raw.rules.iter() {
        let def = parse_rule(line).map_err(|_| "rules")?;
        if let Cond::RuleSet(id) = def.cond {
            if def.src || def.extended {
                return Err("sourceUnsupported");
            }
            let extra = if def.no_resolve { ",no-resolve" } else { "" };
            for entry in sets.get(&id).ok_or("sourceMissing")? {
                let rule = format!("{entry},{}{extra}", def.target);
                parse_rule(&rule).map_err(|_| "sourceFormat")?;
                push(&rule)?;
            }
        } else {
            let mut unsupported = false;
            def.cond.walk(&mut |c| {
                unsupported |=
                    matches!(c, Cond::Script { .. } | Cond::RuleSet(_) | Cond::SubRule(_));
            });
            if unsupported {
                return Err("sourceUnsupported");
            }
            push(line)?;
        }
    }
    raw.rules = rules;
    Ok(())
}

fn edge_key(k: &str) -> bool {
    k.replace('_', "-").eq_ignore_ascii_case("dialer-proxy")
}

fn links(raw: &RawConfig) -> Res<Vec<Value>> {
    let mut edges = Vec::new();
    for node in &raw.proxies {
        for (key, via) in node {
            if edge_key(key) && via != "" {
                edges.push(
                    json!({"via":via.as_str().ok_or("chainTarget")?,"node":text(node,"name")?}),
                );
            }
        }
    }
    Ok(edges)
}

fn chain(raw: &mut RawConfig, args: &Value) -> Res<()> {
    let path: Vec<String> =
        serde_json::from_value(args["names"].clone()).map_err(|_| "chainTarget")?;
    if !(2..=5).contains(&path.len()) || path.iter().collect::<HashSet<_>>().len() != path.len() {
        return Err("chainCycle");
    }
    if raw.proxies.is_empty() || !links(raw)?.is_empty() {
        return Err("chainExisting");
    }
    for (i, name) in path.iter().enumerate() {
        let node = raw
            .proxies
            .iter_mut()
            .find(|p| text(p, "name") == Ok(name.as_str()))
            .ok_or("chainTarget")?;
        if !matches!(
            text(node, "type")?,
            "http"
                | "socks5"
                | "ss"
                | "ssr"
                | "vmess"
                | "vless"
                | "trojan"
                | "anytls"
                | "snell"
                | "naive"
        ) {
            return Err("chainProtocol");
        }
        node.retain(|k, _| !edge_key(k));
        if i > 0 {
            node.insert("dialer-proxy".into(), json!(path[i - 1]));
        }
    }
    Ok(())
}

pub fn request(mut raw: RawConfig, args: &Value, action: &str) -> Res<Value> {
    match action {
        "sources" => return Ok(json!({"sources":manifest(&raw)?})),
        "links" => return Ok(json!({"links":links(&raw)?})),
        "chain" => chain(&mut raw, args)?,
        "unlink" => {
            for node in &mut raw.proxies {
                node.retain(|k, _| !edge_key(k));
            }
        }
        "expand" => {
            let n = manifest(&raw)?.len();
            let bodies: Vec<String> =
                serde_json::from_value(args["bodies"].clone()).map_err(|_| "sourceFormat")?;
            if bodies.len() != n
                || bodies.iter().any(|v| v.is_empty() || v.len() > 524288)
                || bodies.iter().map(String::len).sum::<usize>() > 1572864
            {
                return Err("sourceSize");
            }
            let mut iter = bodies.into_iter();
            expand_nodes(&mut raw, &mut iter)?;
            expand_rules(&mut raw, &mut iter)?;
        }
        _ => return Err("input"),
    }
    if !raw.proxy_providers.is_empty()
        || !raw.rule_providers.is_empty()
        || !raw.sub_rules.is_empty()
    {
        return Err("sourceUnsupported");
    }
    // Only export the sections used by the app. Keep provider credentials,
    // template extensions, device settings and built-in download URLs out.
    let mut yaml = String::new();
    yaml::write_map_list(&mut yaml, "proxies", &raw.proxies);
    yaml::write_map_list(&mut yaml, "proxy-groups", &raw.proxy_groups);
    yaml::write_rules(&mut yaml, "rules", &raw.rules);
    if yaml.len() > MAX_BYTES {
        return Err("sourceSize");
    }
    let (_, meta) = super::prepare(&yaml, &json!({"op":"parse"}))?;
    Ok(
        json!({"text":yaml,"nodes":meta["nodes"].as_array().map(Vec::len),"rules":meta["effective"]}),
    )
}
