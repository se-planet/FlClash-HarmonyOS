use super::*;
use concord_config::{Cond, RawConfig, RuleLines, parse_rule};
use std::collections::HashSet;
use std::net::IpAddr;

fn list<'a>(args: &'a Value, key: &str) -> Res<Vec<&'a str>> {
    let Some(value) = args.get(key) else {
        return Ok(vec![]);
    };
    value
        .as_array()
        .ok_or("rules")?
        .iter()
        .map(|v| v.as_str().ok_or("rules"))
        .collect()
}

pub fn merge(raw: &mut RawConfig, args: &Value) -> Res<Value> {
    let custom = list(args, "custom")?;
    let muted: HashSet<_> = list(args, "muted")?.into_iter().collect();
    let exit = args.get("fallback").and_then(Value::as_str).unwrap_or("");
    let known: HashSet<_> = raw
        .proxies
        .iter()
        .chain(&raw.proxy_groups)
        .filter_map(|map| map.get("name")?.as_str())
        .chain(["DIRECT", "REJECT"])
        .collect();
    if custom.len() > 1024 || muted.len() > 1024 {
        return Err("limit");
    }
    if !exit.is_empty() && (!known.contains(exit) || exit.contains([',', '\n', '\r'])) {
        return Err("target");
    }
    let mut rules = RuleLines::default();
    let priority = custom.len();
    for line in custom {
        let rule = parse_rule(line).map_err(|_| "format")?;
        if !matches!(
            rule.cond,
            Cond::Domain(_)
                | Cond::DomainSuffix(_)
                | Cond::DomainKeyword(_)
                | Cond::IpCidr(_)
                | Cond::DstPort(_)
        ) || line.contains(['\n', '\r'])
        {
            return Err("format");
        }
        if !known.contains(rule.target.as_str()) {
            return Err("target");
        }
        rules.push(line);
    }
    let mut base_exit = String::new();
    let mut index = None;
    let mut suppressed = 0;
    for (i, line) in raw.rules.iter().enumerate() {
        let rule = parse_rule(line).map_err(|_| "rules")?;
        if rule.cond == Cond::Match && index.is_none() {
            index = Some(i);
            base_exit = rule.target;
            if !exit.is_empty() {
                rules.push(&format!("MATCH,{exit}"));
                continue;
            }
        } else if muted.contains(line) {
            suppressed += 1;
            continue;
        }
        rules.push(line);
    }
    if index.is_none() && !exit.is_empty() {
        rules.push(&format!("MATCH,{exit}"));
    }
    if rules.is_empty() {
        return Err("empty");
    }
    if rules.len() > 50000 {
        return Err("size");
    }
    let info = json!({"priority":priority,"rules":raw.rules.len(), "originalExit":base_exit,
        "exitIndex":index.map_or(-1, |i|i as i32), "suppressed":suppressed});
    raw.rules = rules;
    Ok(info)
}

fn matches_host(cond: &Cond, host: &str, ip: Option<IpAddr>, port: Option<u16>) -> Option<bool> {
    match cond {
        Cond::Match => Some(true),
        Cond::DstPort(ranges) => port.map(|p| ranges.iter().any(|range| range.contains(p))),
        Cond::Domain(name) => Some(ip.is_none() && name == host),
        Cond::DomainSuffix(suffix) => Some(
            ip.is_none()
                && (suffix == host
                    || host
                        .strip_suffix(suffix.as_str())
                        .is_some_and(|prefix| prefix.ends_with('.'))),
        ),
        Cond::DomainKeyword(word) => Some(ip.is_none() && host.contains(word)),
        Cond::DomainRegex(pattern) => concord_config::filter::compile_pattern(pattern, true)
            .ok()
            .map(|re| ip.is_none() && re.is_match(host)),
        Cond::IpCidr(range) | Cond::IpCidr6(range) => ip.map(|address| range.contains(address)),
        Cond::Not(inner) => matches_host(inner, host, ip, port).map(|v| !v),
        Cond::And(children) | Cond::Or(children) => {
            let all = matches!(cond, Cond::And(_));
            let mut result = Some(all);
            for child in children {
                match matches_host(child, host, ip, port) {
                    Some(value) if value != all => return Some(!all),
                    None => result = None,
                    _ => {}
                }
            }
            result
        }
        _ => None,
    }
}

pub fn preview(lines: &RuleLines, host: &str, port: Option<u16>) -> Res<Value> {
    let ip = host.parse::<IpAddr>().ok();
    let mut uncertain = 0;
    for (index, line) in lines.iter().enumerate() {
        let rule = parse_rule(line).map_err(|_| "rules")?;
        let decision = if rule.src || rule.extended {
            None
        } else {
            matches_host(&rule.cond, host, ip, port)
        };
        match decision {
            Some(true) => {
                return Ok(
                    json!({"line":line,"target":rule.target,"number":index+1,"uncertain":uncertain}),
                );
            }
            Some(false) => {}
            None => uncertain += 1,
        }
    }
    Ok(json!({"line":"","target":"","number":0,"uncertain":uncertain}))
}
