use super::*;
use concord_engine::{UsageEntry, UsageMeasure};
use std::collections::HashMap;

struct Wire;

impl UsageMeasure for Wire {
    fn empty_batch(&self, _: u64) -> usize {
        128
    }
    fn entry(&self, entry: &UsageEntry) -> usize {
        480 + 6 * (entry.domain.len() + entry.node.len() + entry.app.len())
    }
}

fn row(entry: &UsageEntry, live: &HashMap<u64, Arc<concord_common::ConnRecord>>) -> Value {
    let mut item = json!({
        "at":entry.slot.saturating_mul(1000), "up":entry.up, "down":entry.down,
        "domain":entry.domain, "node":entry.node, "direct":entry.direct
    });
    if let Some(uid) = entry
        .app
        .strip_prefix("uid:")
        .and_then(|v| v.parse::<u32>().ok())
    {
        item["uid"] = json!(uid);
    } else if let Some(seq) = entry
        .app
        .strip_prefix("flow:")
        .and_then(|v| v.parse::<u64>().ok())
        && let Some(record) = live.get(&seq)
        && record.end().is_none()
    {
        let meta = &record.meta;
        item["flow"] = json!(seq.to_string());
        // Match the application's socket before DNS rewriting or proxy routing.
        let Some(peer) = record.tun_peer else {
            item["reason"] = json!("endpoint");
            return item;
        };
        item["local"] = json!(meta.src.ip().to_string());
        item["port"] = json!(meta.src.port());
        item["remote"] = json!(peer.ip().to_string());
        item["peer"] = json!(peer.port());
        item["protocol"] = json!(format!("{:?}", meta.network).to_uppercase());
    } else if entry.app.starts_with("flow:") {
        item["flow"] = json!(entry.app.trim_start_matches("flow:"));
        item["reason"] = json!("inactive");
    }
    item
}

pub(super) fn take(engine: &Engine) -> Res<Value> {
    let batch = engine.usage_take(48 * 1024, &Wire).ok_or("size")?;
    let mut live = HashMap::new();
    if batch.entries.iter().any(|e| e.app.starts_with("flow:")) {
        for conn in engine.connections() {
            live.insert(conn.seq, conn);
        }
    }
    let entries: Vec<_> = batch.entries.iter().map(|e| row(e, &live)).collect();
    Ok(json!({"id":batch.id.to_string(),"entries":entries}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn projected_history_keeps_totals_and_drops_raw_hosts_and_unresolved_identifiers() {
        let mut entry = UsageEntry {
            app: "flow:42".into(),
            domain: "example.org".into(),
            host: "private.example.org".into(),
            node: "Exit".into(),
            slot: 900,
            direct: false,
            up: 40,
            down: 50,
        };
        let none = HashMap::new();
        let data = row(&entry, &none);
        assert_eq!(data["at"], 900000);
        assert_eq!(data["flow"], "42");
        assert_eq!(data["reason"], "inactive");
        assert!(data.get("uid").is_none() && data.get("remote").is_none());
        assert!(!data.to_string().contains("private"));
        let mut record = crate::observe::sample();
        record.meta.dst_ip = Some("192.0.2.1".parse().unwrap());
        entry.app = format!("flow:{}", record.seq);
        let mut live = HashMap::from([(record.seq, Arc::new(record))]);
        let item = row(&entry, &live);
        assert_eq!(item["reason"], "endpoint");
        assert!(item.get("remote").is_none());
        let rec = Arc::get_mut(live.values_mut().next().unwrap()).unwrap();
        rec.tun_peer = Some("[2001:db8::12]:8443".parse().unwrap());
        let item = row(&entry, &live);
        assert_eq!(item["remote"], "2001:db8::12");
        assert_eq!(item["peer"], 8443);
        assert!(!item.to_string().contains("192.0.2.1"));
        live.values().next().unwrap().settle_end();
        assert_eq!(row(&entry, &live)["reason"], "inactive");
        entry.app = "uid:12345".into();
        assert_eq!(row(&entry, &none)["uid"], 12345);
        entry.node = "\0".repeat(2048);
        assert!(row(&entry, &none).to_string().len() < Wire.entry(&entry));
    }
}
