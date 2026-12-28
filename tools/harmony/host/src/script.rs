use super::{Res, Value, field, json};
use concord_config::{RuleLines, parse_raw, yaml};
use rquickjs::{Context, Runtime};
use std::time::{Duration, Instant};

const LIMIT: usize = 2 * 1024 * 1024;

// Each invocation has a fresh VM without host callbacks or a module loader.
// Neither the original YAML nor proxy credentials are exposed to the JS VM.
fn evaluate(source: &str, rules: &[&str]) -> Res<Vec<String>> {
    if source.trim().is_empty() || source.len() > 32768 || source.contains('\0') {
        return Err("script");
    }
    let input = serde_json::to_string(&json!({"rules":rules})).map_err(|_| "script")?;
    let rt = Runtime::new().map_err(|_| "script")?;
    rt.set_memory_limit(16 * 1024 * 1024);
    rt.set_max_stack_size(256 * 1024);
    let deadline = Instant::now() + Duration::from_millis(250);
    rt.set_interrupt_handler(Some(Box::new(move || Instant::now() >= deadline)));
    let context = Context::full(&rt).map_err(|_| "script")?;
    let result = context.with(|ctx| {
        ctx.eval::<(), _>(source)?;
        let call = format!("JSON.stringify(main({input}))");
        ctx.eval::<String, _>(call)
    });
    if Instant::now() >= deadline {
        return Err("scriptTimeout");
    }
    let result = result.map_err(|_| "script")?;
    if result.len() > LIMIT {
        return Err("size");
    }
    let mut config: Value = serde_json::from_str(&result).map_err(|_| "scriptResult")?;
    if config.as_object().map(|v| v.len()) != Some(1) {
        return Err("scriptResult");
    }
    let rows: Vec<String> =
        serde_json::from_value(config["rules"].take()).map_err(|_| "scriptResult")?;
    if !(1..=50000).contains(&rows.len())
        || rows
            .iter()
            .any(|s| s.trim().is_empty() || s.len() > 8192 || s.chars().any(char::is_control))
    {
        return Err("scriptResult");
    }
    Ok(rows)
}

pub fn run(args: &Value) -> Res<Value> {
    let text = field(args, "text")?;
    if text.len() > LIMIT {
        return Err("size");
    }
    let raw = parse_raw(text.as_bytes()).map_err(|_| "yaml")?;
    if !raw.sub_rules.is_empty() {
        return Err("scriptSubRules");
    }
    if !raw.rule_providers.is_empty() || !raw.proxy_providers.is_empty() {
        return Err("provider");
    }
    let before = raw.rules.len();
    let result = evaluate(
        field(args, "script")?,
        &raw.rules.iter().collect::<Vec<_>>(),
    )?;
    let mut rules = RuleLines::default();
    for line in &result {
        rules.push(line);
    }
    let mut yaml = String::new();
    yaml::write_map_list(&mut yaml, "proxies", &raw.proxies);
    yaml::write_map_list(&mut yaml, "proxy-groups", &raw.proxy_groups);
    yaml::write_rules(&mut yaml, "rules", &rules);
    if yaml.len() > LIMIT {
        return Err("size");
    }
    super::profile::prepare(&yaml, &json!({"op":"parse"})).map_err(|_| "scriptResult")?;
    Ok(json!({"text":yaml,"before":before,"after":result.len()}))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn vm_is_fresh_and_exposes_only_rules() {
        let items = ["MATCH,DIRECT"];
        let rule = "function main(c){if(typeof require!=='undefined'||typeof fetch!=='undefined'||typeof process!=='undefined'||c.proxies||globalThis.seen)throw 1;globalThis.seen=true;c.rules.unshift('DOMAIN,example.org,DIRECT');return c}";
        for _ in 0..2 {
            assert_eq!(
                evaluate(rule, &items).unwrap(),
                ["DOMAIN,example.org,DIRECT", "MATCH,DIRECT"]
            );
        }
        for bad in [
            "function main(c){return {...c,dns:{}}}",
            "function main(c){return {rules:[42]}}",
            "function main(c){return {rules:[]}}",
            "function main(c){return {rules:['MATCH,DIRECT\\nsub-rules:']}}",
        ] {
            assert_eq!(evaluate(bad, &items), Err("scriptResult"));
        }
        assert!(evaluate("main = () => require('fs')", &items).is_err());
        assert_eq!(
            evaluate("function main(c){while(true){}}", &items),
            Err("scriptTimeout")
        );
    }
    #[test]
    fn runs_only_on_a_copy_and_revalidates() {
        let original = "proxies:\n  - { name: first, type: socks5, server: 192.0.2.1, port: 1080, password: original }\nrules: [ 'MATCH,first' ]\n";
        let call = |code: &str| run(&json!({"text":original,"script":code}));
        let reply=call("function main(c){if(JSON.stringify(c).includes('original'))throw 1;c.rules.unshift('DOMAIN,example.org,DIRECT');return c}").unwrap();
        assert_eq!(reply["before"], 1);
        assert_eq!(reply["after"], 2);
        assert!(reply["text"].as_str().unwrap().contains("original"));
        assert!(call("function main(c){c.rules=['INVALID'];return c}").is_err());
    }
}
