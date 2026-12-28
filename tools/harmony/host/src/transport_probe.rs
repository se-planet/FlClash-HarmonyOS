use super::*;
use concord_common::{
    Address, BoxStream, DialCx, DialEnv, HostResolver, Initiator, IpVersion, LookupIps, NodeDialer,
    NullSink, PacketSession, SockOpts, outbound::EndpointRole,
};
use concord_net::{Sockets, dial_found, dial_tcp};
use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};
use std::sync::atomic::{AtomicUsize, Ordering};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

const HOST: &str = "edge.example.org";
const NO_DIAL: &str = "s0Endpoint";

#[derive(Default)]
struct Local {
    sockets: AtomicUsize,
    policy: network::Access,
}

#[async_trait::async_trait]
impl Platform for Local {
    fn permits_endpoint(&self, role: EndpointRole, original: &Address, peer: SocketAddr) -> bool {
        self.policy.permits(role, original, peer, &[])
    }
    fn protect(&self, _: RawSocket) -> bool {
        self.sockets.fetch_add(1, Ordering::Relaxed);
        true
    }
    async fn find_owner(&self, _: &FlowKey) -> Option<ProcessInfo> {
        None
    }
    fn default_interface(&self) -> Option<InterfaceInfo> {
        None
    }
    fn system_dns(&self) -> Vec<SocketAddr> {
        Vec::new()
    }
}

struct Resolver {
    ip: IpAddr,
    lookups: AtomicUsize,
}

#[async_trait::async_trait]
impl HostResolver for Resolver {
    async fn lookup(&self, host: &str, _: IpVersion, _: Initiator) -> io::Result<LookupIps> {
        self.lookups.fetch_add(1, Ordering::Relaxed);
        if host != HOST || !self.ip.is_loopback() {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        let mut ips = LookupIps::default();
        if self.ip.is_ipv4() {
            ips.v4.push(self.ip)
        } else {
            ips.v6.push(self.ip)
        }
        Ok(ips)
    }
}

#[async_trait::async_trait]
impl NodeDialer for Local {
    async fn dial_via(&self, _: &str, _: &DialCx<'_>, _: &Address) -> io::Result<BoxStream> {
        Err(io::ErrorKind::PermissionDenied.into())
    }
    async fn associate_via(
        &self,
        _: &str,
        _: &DialCx<'_>,
        _: &Address,
    ) -> io::Result<Arc<dyn PacketSession>> {
        Err(io::ErrorKind::PermissionDenied.into())
    }
}

// The callback consumes the selected numeric address without creating a socket.
// A bad candidate at the end must block the entire batch, including a good first address.
async fn pinned(env: &DialEnv, target: &Address, local: IpAddr) -> Res<()> {
    let public = if local.is_ipv4() {
        IpAddr::V4(Ipv4Addr::new(1, 1, 1, 1))
    } else {
        IpAddr::V6(Ipv6Addr::new(0x2606, 0x4700, 0x4700, 0, 0, 0, 0, 0x1111))
    };
    let cx = DialCx::new(env, Initiator::Proxy, None);
    for mixed in [false, true] {
        let mut ips = LookupIps::default();
        let list = if local.is_ipv4() {
            &mut ips.v4
        } else {
            &mut ips.v6
        };
        list.push(public);
        if mixed {
            list.push(local);
        }
        let attempts = AtomicUsize::new(0);
        let result = dial_found(&cx, ips, target, IpVersion::Dual, |peer| {
            attempts.fetch_add(1, Ordering::Relaxed);
            std::future::ready(Ok(peer))
        })
        .await;
        let count = attempts.load(Ordering::Relaxed);
        let correct = if mixed {
            count == 0 && matches!(result, Err(e) if e.kind() == io::ErrorKind::PermissionDenied)
        } else {
            count == 1 && result.ok() == Some(SocketAddr::new(public, target.port()))
        };
        if !correct {
            return Err(NO_DIAL);
        }
    }
    Ok(())
}

async fn verify(ip: IpAddr) -> Res<()> {
    if !ip.is_loopback() {
        return Err(NO_DIAL);
    }
    let listener = TcpListener::bind(SocketAddr::new(ip, 0))
        .await
        .map_err(|_| "s0Bind")?;
    let address = listener.local_addr().map_err(|_| "s0Bind")?;
    let platform = Arc::new(Local::default());
    let resolver = Arc::new(Resolver {
        ip,
        lookups: AtomicUsize::new(0),
    });
    let env = DialEnv {
        sockets: Arc::new(Sockets::new(platform.clone())),
        resolver: resolver.clone(),
        nodes: platform.clone(),
        events: Arc::new(NullSink),
        sock_opts: SockOpts::default(),
        tcp_concurrent: true,
        ipv6: true,
        mesh: None,
    };
    let domain = Address::new(HOST, address.port());
    let direct = DialCx::new(&env, Initiator::Direct, None);
    let mut client = dial_tcp(&direct, &domain, IpVersion::Dual, &env.sock_opts)
        .await
        .map_err(|_| "s0Direct")?;
    let (mut server, peer) = listener.accept().await.map_err(|_| "s0Accept")?;
    if !peer.ip().is_loopback() {
        return Err(NO_DIAL);
    }
    client.write_all(b"local").await.map_err(|_| "s0Write")?;
    let mut output = [0u8; 5];
    server.read_exact(&mut output).await.map_err(|_| "s0Read")?;
    if output != *b"local" {
        return Err("s0Read");
    }
    drop(client);
    drop(server);
    let before = platform.sockets.load(Ordering::Relaxed);
    pinned(&env, &domain, ip).await?;
    if resolver.lookups.load(Ordering::Relaxed) != 1 {
        return Err(NO_DIAL);
    }
    for original in [domain, Address::Socket(address)] {
        for role in [EndpointRole::Proxy, EndpointRole::Probe] {
            let mut protected = DialCx::new(&env, Initiator::Proxy, None);
            protected.endpoint = Some(role);
            let requests = resolver.lookups.load(Ordering::Relaxed);
            let result = dial_tcp(&protected, &original, IpVersion::Dual, &env.sock_opts).await;
            if !matches!(result,Err(e) if e.kind()==io::ErrorKind::PermissionDenied)
                || resolver.lookups.load(Ordering::Relaxed)
                    != requests + usize::from(original.domain().is_some())
            {
                return Err(NO_DIAL);
            }
        }
        for role in [EndpointRole::Relay, EndpointRole::Resolver] {
            if env.sockets.check_endpoint(role, &original, address).is_ok() {
                return Err(NO_DIAL);
            }
        }
    }
    if before != platform.sockets.load(Ordering::Relaxed) {
        return Err(NO_DIAL);
    }
    Ok(())
}

pub(super) fn run() -> Res<Value> {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|_| "runtime")?;
    runtime.block_on(async {
        let mut families = Vec::new();
        for ip in [
            IpAddr::V4(Ipv4Addr::LOCALHOST),
            IpAddr::V6(Ipv6Addr::LOCALHOST),
        ] {
            let result = tokio::time::timeout(Duration::from_secs(2), verify(ip))
                .await
                .map_err(|_| "timeout")?;
            let error = result.err().unwrap_or("");
            families.push(json!({"family":if ip.is_ipv4() {4} else {6},"error":error}));
        }
        Ok(json!({"loopback":families}))
    })
}

#[test]
fn dual_stack_loopback_allows_direct_and_rejects_rebound_or_literal_private_targets() {
    let output = run().unwrap();
    assert_eq!(
        output,
        json!({"loopback":[{"family":4,"error":""},{"family":6,"error":""}]})
    );
}
