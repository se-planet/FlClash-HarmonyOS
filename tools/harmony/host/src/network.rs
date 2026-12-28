// The OS and the inherited TUN must agree on prefixes and DNS interception addresses.
use std::net::SocketAddr;

pub struct Tunnel {
    pub addresses: &'static [&'static str],
    pub dns: &'static [&'static str],
}

pub fn tunnel(ipv6: bool) -> Tunnel {
    if ipv6 {
        Tunnel {
            addresses: &["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
            dns: &["172.19.0.2", "fdfe:dcba:9876::2"],
        }
    } else {
        Tunnel {
            addresses: &["172.19.0.1/30"],
            dns: &["172.19.0.2"],
        }
    }
}

pub fn valid_resolver(server: &SocketAddr, ipv6: bool) -> bool {
    if server.port() != 53 {
        return false;
    }
    match server {
        SocketAddr::V4(v4) => {
            let [a, b, c, d] = v4.ip().octets();
            !matches!(a, 0 | 127 | 224..)
                && !v4.ip().is_link_local()
                && !([a, b, c] == [172, 19, 0] && d <= 3)
        }
        SocketAddr::V6(v6) => {
            let ip = v6.ip();
            ipv6 && v6.scope_id() == 0
                && !ip.is_multicast()
                && !ip.is_unicast_link_local()
                && ip.to_ipv4().is_none()
                && !matches!(ip.segments(), [0xfdfe, 0xdcba, 0x9876, 0, 0, 0, 0, 0..=3])
        }
    }
}

use concord_common::{Address, outbound::EndpointRole};
use serde_json::Value;
use std::net::IpAddr;

use super::{Res, field};

#[derive(Default)]
pub(super) struct Access {
    probe_doh: bool,
    local: std::collections::HashMap<(String, u16), IpAddr>,
}

use super::profile::guard::{literal, local, public, targets};
impl Access {
    fn grants(params: &Value) -> Res<Self> {
        let mut access = Self {
            probe_doh: params["op"] == "offline.open" && params["probeDoh"] == true,
            ..Self::default()
        };
        let Some(encoded) = params.get("lanGrants") else {
            return Ok(access);
        };
        let grants = encoded
            .as_array()
            .filter(|v| v.len() <= 4096)
            .ok_or("endpointDenied")?;
        for grant in grants {
            let ip: IpAddr = field(grant, "ip")?.parse().map_err(|_| "endpointDenied")?;
            let port = grant["port"]
                .as_u64()
                .filter(|p| (1..=65535).contains(p))
                .ok_or("endpointDenied")? as u16;
            let host = field(grant, "host")?;
            if params["op"] != "open"
                || grant["purpose"] != "proxy"
                || params["revision"].as_str().is_none_or(|rev| {
                    rev.len() != 64 || !rev.bytes().all(|c| c.is_ascii_hexdigit())
                })
                || params["sourceVersion"]
                    .as_str()
                    .is_none_or(|s| s.is_empty() || s.len() > 128)
                || grant["sourceVersion"] != params["sourceVersion"]
                || grant["revision"] != params["revision"]
                || !local(ip)
                || (ip.is_ipv6() && params["ipv6"] != true)
                || grant["family"] != if ip.is_ipv6() { 6 } else { 4 }
                || host.is_empty()
                || host.len() > 253
                || host != host.to_ascii_lowercase()
                || literal(host).is_some_and(|raw| raw != ip || ip.to_string() != host)
                || access.local.insert((host.to_owned(), port), ip).is_some()
            {
                return Err("endpointDenied");
            }
        }
        Ok(access)
    }

    pub(super) fn checked(params: &Value, yaml: &str) -> Res<Self> {
        let access = Self::grants(params)?;
        let profile = concord_config::load_str(yaml, &concord_config::LoadOptions::default())
            .map_err(|_| "rules")?;
        let mut unused = access
            .local
            .keys()
            .collect::<std::collections::HashSet<_>>();
        for node in &profile.proxies {
            targets(node, |host, port| {
                let key = (host.to_ascii_lowercase(), port);
                unused.remove(&key);
                if let Some(ip) = literal(host)
                    && !public(ip)
                    && access.local.get(&key) != Some(&ip)
                {
                    return Err("endpointDenied");
                }
                Ok(())
            })?;
        }
        if !unused.is_empty() {
            return Err("endpointDenied");
        }
        Ok(access)
    }

    pub(super) fn permits(
        &self,
        role: EndpointRole,
        original: &Address,
        peer: SocketAddr,
        dns: &[SocketAddr],
    ) -> bool {
        if peer.port() == 0 || matches!(peer,SocketAddr::V6(v6) if v6.scope_id()!=0) {
            return false;
        }
        if role == EndpointRole::Resolver && original.ip().is_some() {
            if self.probe_doh && peer == SocketAddr::from(([1, 1, 1, 1], 443)) {
                return matches!(original, Address::Socket(addr) if *addr == peer);
            }
            return matches!(original,Address::Socket(addr) if *addr == peer)
                && dns.contains(&peer)
                && valid_resolver(&peer, true);
        }
        if role == EndpointRole::Proxy
            && !self.local.is_empty()
            && let Some(ip) = self
                .local
                .get(&(original.host_string().to_ascii_lowercase(), original.port()))
        {
            return *ip == peer.ip() && peer.port() == original.port();
        }
        public(peer.ip())
    }
}

#[cfg(test)]
mod policy_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn encrypted_probe_resolver_is_limited_to_the_selected_offline_endpoint() {
        let peer = SocketAddr::from(([1, 1, 1, 1], 443));
        let original = Address::Socket(peer);
        for (op, enabled) in [
            ("offline.open", true),
            ("offline.open", false),
            ("open", true),
        ] {
            let access = Access::grants(&json!({"op":op, "probeDoh":enabled})).unwrap();
            assert_eq!(
                access.permits(EndpointRole::Resolver, &original, peer, &[]),
                op == "offline.open" && enabled
            );
            assert!(!access.permits(
                EndpointRole::Resolver,
                &original,
                SocketAddr::from(([1, 1, 1, 1], 53)),
                &[]
            ));
            assert!(!access.permits(
                EndpointRole::Proxy,
                &original,
                SocketAddr::from(([198, 18, 0, 1], 443)),
                &[]
            ));
        }
    }

    #[test]
    fn special_addresses_never_become_automatic_proxy_or_doh_targets() {
        let scope = Access::default();
        let host = Address::new("edge.example.org", 443);
        for text in [
            "0.0.0.0",
            "127.0.0.1",
            "10.0.1.7",
            "172.19.0.2",
            "192.168.1.55",
            "100.64.12.2",
            "169.254.0.1",
            "192.0.0.11",
            "192.88.99.1",
            "172.19.0.3",
            "203.0.113.1",
            "224.0.0.1",
            "240.0.0.1",
            "255.255.255.255",
            "::1",
            "::",
            "fe80::1",
            "fdfe:dcba:9876::2",
            "fc00::1",
            "2001:db8::1",
            "2002:7f00:1::1",
            "3fff:1::1",
            "ff02::1",
            "::ffff:127.0.0.1",
            "64:ff9b::7f00:1",
        ] {
            let peer = SocketAddr::new(text.parse().unwrap(), 443);
            for role in [
                EndpointRole::Proxy,
                EndpointRole::Relay,
                EndpointRole::Probe,
                EndpointRole::Resolver,
            ] {
                assert!(!scope.permits(role, &host, peer, &[]), "{text} {role:?}");
            }
        }
        for address in [
            "1.1.1.1:443",
            "[2606:4700:4700::1111]:443",
            "[64:ff9b::101:101]:443",
        ] {
            let peer = address.parse().unwrap();
            assert!(scope.permits(EndpointRole::Proxy, &host, peer, &[]));
            assert!(scope.permits(EndpointRole::Resolver, &host, peer, &[]));
        }
    }

    #[test]
    fn physical_resolver_exception_does_not_extend_to_other_roles_or_addresses() {
        let scope = Access::default();
        for address in ["192.168.8.1:53", "[fd00:1::53]:53"] {
            let server = address.parse().unwrap();
            let host = Address::Socket(server);
            assert!(scope.permits(EndpointRole::Resolver, &host, server, &[server]));
            assert!(!scope.permits(EndpointRole::Resolver, &host, server, &[]));
            assert!(!scope.permits(
                EndpointRole::Resolver,
                &Address::new("dns.example.net", 53),
                server,
                &[server]
            ));
            for role in [
                EndpointRole::Proxy,
                EndpointRole::Relay,
                EndpointRole::Probe,
            ] {
                assert!(!scope.permits(role, &host, server, &[server]));
            }
            let mut moved = server;
            moved.set_port(443);
            assert!(!scope.permits(EndpointRole::Resolver, &host, moved, &[server]));
        }
        for address in ["127.0.0.1:53", "[fdfe:dcba:9876::2]:53", "[fe80::1]:53"] {
            let server = address.parse().unwrap();
            assert!(!scope.permits(
                EndpointRole::Resolver,
                &Address::Socket(server),
                server,
                &[server]
            ));
        }
    }

    #[test]
    fn grants_are_bound_to_a_single_source_revision_purpose_port_ip_and_family() {
        let revision = "a".repeat(64);
        for (ip, family) in [("192.168.8.20", 4), ("fd00:8::20", 6)] {
            let grant = json!({"purpose":"proxy","sourceVersion":"s0-a","revision":revision,"ip":ip,
                "host":"node.example.org","port":1080,"family":family});
            let args = json!({"op":"open","sourceVersion":"s0-a","revision":revision,
                "ipv6":true,"lanGrants":[grant]});
            let source = "proxies:\n  - {name: edge, type: socks5, server: node.example.org, port: 1080}\nrules:\n  - MATCH,edge\n";
            let scope = Access::checked(&args, source).unwrap();
            let host = Address::new("node.example.org", 1080);
            let peer = SocketAddr::new(ip.parse().unwrap(), 1080);
            assert!(scope.permits(EndpointRole::Proxy, &host, peer, &[]));
            for role in [
                EndpointRole::Resolver,
                EndpointRole::Probe,
                EndpointRole::Relay,
            ] {
                assert!(!scope.permits(role, &host, peer, &[]));
            }
            for moved in [
                "192.168.8.21:1080",
                "192.168.8.20:1081",
                "[fd00:8::21]:1080",
                "1.1.1.1:1080",
            ] {
                assert!(!scope.permits(EndpointRole::Proxy, &host, moved.parse().unwrap(), &[]));
            }
            let alt = Address::new("alt.example.org", 1080);
            assert!(!scope.permits(EndpointRole::Proxy, &alt, peer, &[]));
            for (key, value) in [
                ("sourceVersion", json!("s0-b")),
                ("revision", json!("b".repeat(64))),
                ("op", json!("offline.open")),
            ] {
                let mut changed = args.clone();
                changed[key] = value;
                assert!(Access::checked(&changed, source).is_err());
            }
            let mut changed = args.clone();
            changed["lanGrants"][0]["family"] = json!(10 - family);
            assert!(Access::checked(&changed, source).is_err());
            assert!(
                Access::checked(
                    &args,
                    &source.replace("node.example.org", "alt.example.org")
                )
                .is_err()
            );
            let mut forge = args.clone();
            forge["lanGrants"][0]["ip"] = json!("172.19.0.2");
            forge["lanGrants"][0]["family"] = json!(4);
            assert!(Access::checked(&forge, source).is_err());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn upstreams_never_reenter_the_tun_or_resolve_through_the_local_host() {
        for ipv6 in [false, true] {
            for ip in tunnel(ipv6).dns {
                assert!(!valid_resolver(
                    &SocketAddr::new(ip.parse().unwrap(), 53),
                    ipv6
                ));
            }
            for addr in [
                "0.0.0.0:53",
                "127.0.0.1:53",
                "169.254.2.1:53",
                "224.0.0.1:53",
                "172.19.0.1:53",
                "192.0.2.1:5353",
                "[::]:53",
                "[::1]:53",
                "[::ffff:7f00:1]:53",
                "[fe80::1]:53",
                "[ff02::1]:53",
                "[fdfe:dcba:9876::1]:53",
            ] {
                assert!(!valid_resolver(&addr.parse().unwrap(), ipv6), "{addr}");
            }
            assert!(valid_resolver(&"192.0.2.1:53".parse().unwrap(), ipv6));
            assert_eq!(
                valid_resolver(&"[2001:db8::53]:53".parse().unwrap(), ipv6),
                ipv6
            );
            assert_eq!(tunnel(ipv6).addresses.len(), if ipv6 { 2 } else { 1 });
        }
    }
}
