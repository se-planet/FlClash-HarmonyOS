//! Feed only synthetic test packets through an AF_UNIX pair adopted as a TUN.
//! The platform rejects all outbound sockets before allocation. A failed dial
//! here is expected, and must never count as a successful scope receipt.
use super::*;
use concord_engine::{EngineConfig, InheritedTun, ProfileSource, SetupRequest};
use std::os::unix::net::UnixDatagram;

#[derive(Default)]
struct NoNetwork {
    denied: AtomicU32,
    reached_socket: AtomicU32,
}

#[async_trait::async_trait]
impl Platform for NoNetwork {
    fn fd_pressure(&self) -> bool {
        self.denied.fetch_add(1, Ordering::Relaxed);
        true
    }
    fn protect(&self, _: RawSocket) -> bool {
        self.reached_socket.fetch_add(1, Ordering::Relaxed);
        // HarmonyOS rejects an unprotected socket. The desktop registry may
        // otherwise defer protection, so abort the test task before connecting.
        #[cfg(not(target_env = "ohos"))]
        panic!("forbidden outbound test socket");
        #[cfg(target_env = "ohos")]
        false
    }
    fn permits_endpoint(
        &self,
        _: concord_common::outbound::EndpointRole,
        _: &concord_common::Address,
        _: SocketAddr,
    ) -> bool {
        false
    }
    async fn find_owner(&self, _: &FlowKey) -> Option<ProcessInfo> {
        None
    }
    fn default_interface(&self) -> Option<InterfaceInfo> {
        None
    }
    fn system_dns(&self) -> Vec<SocketAddr> {
        vec![]
    }
}

struct Scratch(std::path::PathBuf);
impl Drop for Scratch {
    fn drop(&mut self) {
        if !self.0.as_os_str().is_empty() {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }
}

fn checksum(bytes: &[u8]) -> [u8; 2] {
    let mut total: u32 = bytes
        .chunks(2)
        .map(|p| u16::from_be_bytes([p[0], p.get(1).copied().unwrap_or_default()]) as u32)
        .sum();
    while total > 0xffff {
        total = (total >> 16) + (total & 0xffff);
    }
    (!(total as u16)).to_be_bytes()
}

fn frame(plan: &Plan, lane: usize, ack: Option<u32>) -> Res<Vec<u8>> {
    let v6 = lane % 4 >= 2;
    let tcp = lane % 2 == 0;
    let from: &[u8] = if v6 {
        &[
            0xfd, 0xfe, 0xdc, 0xba, 0x98, 0x76, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
        ]
    } else {
        &[172, 19, 0, 1]
    };
    let mut addresses = from.to_vec();
    match plan.hosts[usize::from(v6)].ok_or("s0Family")? {
        IpAddr::V4(v) => addresses.extend(v.octets()),
        IpAddr::V6(v) => addresses.extend(v.octets()),
    }
    let mut payload = vec![0u8; if tcp { 20 } else { 8 }];
    payload[..2].copy_from_slice(&(plan.first + lane as u16 * 16).to_be_bytes());
    payload[2..4].copy_from_slice(&PORTS[lane].to_be_bytes());
    let (proto, index) = if tcp {
        payload[12] = 0x50;
        payload[14..16].copy_from_slice(&32768u16.to_be_bytes());
        if let Some(number) = ack {
            payload[4..8].copy_from_slice(&2u32.to_be_bytes());
            payload[8..12].copy_from_slice(&number.to_be_bytes());
            payload[13] = 0x18;
            payload.extend(b"S06");
        } else {
            payload[4..8].copy_from_slice(&1u32.to_be_bytes());
            payload[13] = 2;
        }
        (6, 16)
    } else {
        payload.extend(b"S06");
        payload[4..6].copy_from_slice(&11u16.to_be_bytes());
        (17, 6)
    };
    let len = payload.len() as u16;
    let mut pseudo = addresses.clone();
    pseudo.extend([0, proto]);
    pseudo.extend(len.to_be_bytes());
    pseudo.extend(&payload);
    payload[index..index + 2].copy_from_slice(&checksum(&pseudo));
    let mut frame = if v6 {
        let mut frame = vec![0x60, 0, 0, 0];
        frame.extend(len.to_be_bytes());
        frame.extend([proto, 64]);
        frame.extend(addresses);
        frame
    } else {
        let mut frame = vec![0x45, 0];
        frame.extend((len + 20).to_be_bytes());
        frame.extend([0, 0, 0, 0, 64, proto, 0, 0]);
        frame.extend(addresses);
        let check = checksum(&frame);
        frame[10..12].copy_from_slice(&check);
        frame
    };
    frame.extend(payload);
    // Apple utun adds a network-order family header to each datagram.
    #[cfg(target_os = "macos")]
    {
        let family = if v6 { libc::AF_INET6 } else { libc::AF_INET };
        Ok([family.to_be_bytes().as_slice(), frame.as_slice()].concat())
    }
    #[cfg(not(target_os = "macos"))]
    Ok(frame)
}

fn inject(peer: &UnixDatagram, plan: &Plan, lane: usize, ack: Option<u32>) -> Res<()> {
    let data = frame(plan, lane, ack)?;
    if peer.send(&data).map_err(|_| "s0Inject")? != data.len() {
        return Err("s0Inject");
    }
    Ok(())
}

fn packets(trial: &Trial, peer: &UnixDatagram) -> Res<()> {
    let until = Instant::now() + Duration::from_secs(3);
    for lane in [1, 3, 5, 7, 0, 2, 4, 6] {
        inject(peer, &trial.plan, lane, None)?;
        if lane % 2 == 0 {
            let mut reply = [0u8; 1504];
            let offset =
                if lane % 4 == 0 { 20 } else { 40 } + if cfg!(target_os = "macos") { 4 } else { 0 };
            loop {
                if Instant::now() >= until {
                    return Err("s0Handshake");
                }
                let n = peer.recv(&mut reply).map_err(|_| "s0Handshake")?;
                if n >= offset + 20
                    && reply[offset..offset + 2] == PORTS[lane].to_be_bytes()
                    && reply[offset + 2..offset + 4]
                        == (trial.plan.first + lane as u16 * 16).to_be_bytes()
                    && reply[offset + 13] & 0x12 == 0x12
                {
                    let seq = reply[offset + 4..offset + 8]
                        .try_into()
                        .map_err(|_| "s0Handshake")?;
                    inject(
                        peer,
                        &trial.plan,
                        lane,
                        Some(u32::from_be_bytes(seq).wrapping_add(1)),
                    )?;
                    break;
                }
            }
        }
    }
    while trial.slots.iter().any(|s| s.load(Ordering::Acquire) == 0) && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(5));
    }
    if trial
        .slots
        .iter()
        .any(|s| s.load(Ordering::Acquire) != 0x0000_0001_0001_0001)
    {
        return Err("s0TunRule");
    }
    Ok(())
}

async fn start(
    engine: &Arc<Engine>,
    home: &str,
    yaml: String,
    device: OwnedFd,
    trial: &Trial,
) -> Res<()> {
    engine.init_async(home, 26).await.map_err(|_| "s0Init")?;
    engine
        .setup(SetupRequest {
            source: ProfileSource::Text(yaml.into_bytes()),
            selected: Default::default(),
            options: Default::default(),
        })
        .await
        .map_err(|_| "s0Apply")?;
    if !trial.policy(engine) {
        return Err("s0Policy");
    }
    engine
        .start_inherited_tun(
            device,
            InheritedTun {
                mtu: Some(1400),
                address: vec!["172.19.0.1/30".into(), "fdfe:dcba:9876::1/126".into()],
                dns: vec![],
                congestion_controller: None,
            },
        )
        .await
        .map_err(|_| "s0Start")?;
    trial.snapshot(engine.is_running(), engine.tun_fault().is_none());
    if !trial.enabled() {
        return Err("s0Tun");
    }
    Ok(())
}

fn simulate(folder: std::path::PathBuf) -> Res<Value> {
    use std::os::unix::fs::DirBuilderExt;
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&folder)
        .map_err(|_| "s0Scratch")?;
    let scratch = Scratch(folder);
    let home = scratch.0.to_str().ok_or("s0Scratch")?;
    let platform = Arc::new(NoNetwork::default());
    let plan = Plan::new("1234567890abcdef", ["192.168.9.14", "fd12:2::4"])?;
    let args = json!({"op":"open","protected":true,"mode":"rule","text":plan.fixture().0,
        "ipv6":true,"scope":{"mode":"only","bundles":["cn.seplanet.flclash.scopea"]}});
    let (yaml, _) = profile::prepare(field(&args, "text")?, &args)?;
    let trial = Arc::new(Trial::new(plan, "local", &args)?);
    let events = observe::Events::new(EventBus::new());
    events.scope.set(trial.clone()).map_err(|_| "s0Scope")?;
    let rt = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_stack_size(4 * 1024 * 1024)
        .enable_all()
        .build()
        .map_err(|_| "runtime")?;
    let (device, peer) = UnixDatagram::pair().map_err(|_| "pair")?;
    device.set_nonblocking(true).map_err(|_| "pair")?;
    peer.set_read_timeout(Some(Duration::from_millis(750)))
        .map_err(|_| "pair")?;
    peer.set_write_timeout(Some(Duration::from_millis(750)))
        .map_err(|_| "pair")?;
    let engine = {
        let _runtime = rt.enter();
        Engine::new(EngineConfig {
            sink: events.clone(),
            // Only the Mac host test needs the mobile "keep inherited fd" mode.
            // The OHOS adapter keeps the fd natively, exactly as in Session.
            android: cfg!(target_os = "macos"),
            platform: platform.clone(),
        })
    };
    let started = rt.block_on(async {
        tokio::time::timeout(
            Duration::from_secs(6),
            start(&engine, home, yaml, device.into(), &trial),
        )
        .await
        .unwrap_or(Err("timeout"))
    });
    let packets = started.and_then(|()| packets(&trial, &peer));
    let fault = engine.tun_fault().is_some();
    trial.stop();
    rt.block_on(async {
        engine.stop_vpn_tun().await;
        engine.shutdown().await;
    });
    if engine.is_running() || fault || !engine.faults().is_empty() {
        return Err("s0Tun");
    }
    packets?;
    let denied = platform.denied.load(Ordering::Acquire);
    let protected = platform.reached_socket.load(Ordering::Acquire);
    if denied != 8 || protected != 0 {
        return Err("s0Dial");
    }
    let rows =
        serde_json::from_str::<Value>(&trial.report()).map_err(|_| "s0Report")?["rows"].clone();
    drop(engine);
    drop(rt);
    let mut scratch = scratch;
    std::fs::remove_dir_all(&scratch.0).map_err(|_| "cleanup")?;
    scratch.0.clear();
    Ok(
        json!({"virtualTun":true,"denied":denied,"reachedSocket":protected,"rows":rows,
        "osOwnershipVerified":false}),
    )
}

fn private_folder(home: &str, epoch: &str) -> Res<std::path::PathBuf> {
    if !matches!(
        home,
        "/data/storage/el2/base/cache"
            | "/data/storage/el2/base/haps/entry/cache"
            | "/data/storage/el2/base/haps/entry_test/cache"
    ) || epoch.len() != 32
        || !epoch
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err("s0Scratch");
    }
    Ok(std::path::Path::new(home).join(format!("s006-{epoch}")))
}

pub(crate) fn run(args: &Value) -> Res<Value> {
    static SINGLE: Mutex<()> = Mutex::new(());
    let _single = SINGLE.try_lock().map_err(|_| "busy")?;
    let folder = private_folder(field(args, "home")?, field(args, "epoch")?)?;
    simulate(folder)
}

#[cfg(all(test, target_os = "macos"))]
#[test]
fn inherited_tun_applies_all_controlled_rules_and_records_the_denied_dial() {
    let dir = std::env::temp_dir().join(format!("fl-scope-pair-{}", std::process::id()));
    let data = simulate(dir.clone()).unwrap();
    assert_eq!(data["rows"], json!(vec![[1, 1, 1, 0]; 8]));
    assert_eq!(data["denied"], 8);
    assert_eq!(data["reachedSocket"], 0);
    assert_eq!(data["osOwnershipVerified"], false);
    assert!(!dir.exists());
    println!("S006_DENIED {data}");
}

#[cfg(test)]
#[test]
fn ingress_never_reuses_an_existing_directory_or_accepts_an_arbitrary_root() {
    let epoch = "a".repeat(32);
    let root = "/data/storage/el2/base/haps/entry/cache";
    assert!(private_folder(root, &epoch).is_ok());
    for home in [
        "",
        "/tmp",
        "/data/storage/el2/base/haps/entry/cache/../files",
    ] {
        assert!(private_folder(home, &epoch).is_err());
    }
    assert!(private_folder(root, "../test").is_err());
    let dir = std::env::temp_dir().join(format!("fl-scope-preserve-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let scratch = Scratch(dir.clone());
    let file = scratch.0.join("fixture");
    std::fs::write(&file, "untouched").unwrap();
    assert_eq!(simulate(dir), Err("s0Scratch"));
    assert_eq!(std::fs::read_to_string(file).unwrap(), "untouched");
}
