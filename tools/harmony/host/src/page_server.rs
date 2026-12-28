use super::{MAX_ANSWER, endpoint, read_frame, same_owner, valid_key, worker, write_frame};
use crate::{Duration, Res, Value, bridge_budget, field};
use std::fs;
use std::os::unix::fs::{FileTypeExt, MetadataExt, PermissionsExt};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::Notify;
use tokio::time::{Instant, sleep_until, timeout};

const MAX_SLOTS: usize = 2;
const LEASE_MS: u64 = 4000;
static PORTS: Mutex<Vec<Arc<Port>>> = Mutex::new(Vec::new());

struct Bound {
    path: PathBuf,
    dev: u64,
    ino: u64,
}

impl Drop for Bound {
    fn drop(&mut self) {
        if let Ok(meta) = fs::symlink_metadata(&self.path)
            && meta.file_type().is_socket()
            && (meta.dev(), meta.ino()) == (self.dev, self.ino)
        {
            let _ = fs::remove_file(&self.path);
        }
    }
}

struct State {
    expiry: Instant,
    active: bool,
    offer: Option<Arc<str>>,
    pending: Option<Arc<Vec<u8>>>,
}

struct Port {
    token: String,
    state: Mutex<State>,
    changed: Notify,
}

impl Port {
    fn live(&self) -> Res<std::sync::MutexGuard<'_, State>> {
        let state = self.state.lock().map_err(|_| "channel")?;
        if state.active && Instant::now() < state.expiry {
            Ok(state)
        } else {
            Err("expired")
        }
    }

    fn close(&self) {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.active = false;
        state.pending = None;
        state.offer = None;
        drop(state);
        self.changed.notify_one();
    }

    async fn respond(&self, mut stream: UnixStream) -> Res<()> {
        same_owner(&stream)?;
        drop(self.live()?);
        write_frame(&mut stream, b"ready").await?;
        if read_frame(&mut stream, 32).await? != self.token.as_bytes() {
            return Err("channel");
        }
        write_frame(&mut stream, self.token.as_bytes()).await?;
        let payload = read_frame(&mut stream, bridge_budget::PAGE).await?;
        if stream.read(&mut [0; 1]).await.map_err(|_| "channel")? != 0 {
            return Err("channel");
        }
        if payload == b"?" {
            let offer = self.live()?.offer.clone().ok_or("channel")?;
            write_frame(&mut stream, offer.as_bytes()).await?;
        } else {
            std::str::from_utf8(&payload).map_err(|_| "channel")?;
            self.live()?.pending = Some(Arc::new(payload));
            write_frame(&mut stream, b"ok").await?;
        }
        stream.shutdown().await.map_err(|_| "channel")
    }

    async fn expired(&self) {
        while let Ok(deadline) = self.live().map(|s| s.expiry) {
            tokio::select! {
                _ = self.changed.notified() => {},
                _ = sleep_until(deadline) => {},
            }
        }
    }

    async fn serve(self: Arc<Self>, listener: UnixListener, _bound: Bound) {
        loop {
            let connection = tokio::select! {
                biased;
                _ = self.expired() => break,
                result = listener.accept() => match result {
                    Ok((stream, _)) => stream,
                    Err(_) => break,
                },
            };
            tokio::select! {
                biased;
                _ = self.expired() => break,
                _ = timeout(Duration::from_millis(750), self.respond(connection)) => {}
            }
        }
        self.close();
        PORTS
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .retain(|p| !Arc::ptr_eq(p, &self));
    }

    fn take(&self, expected: &str) -> Res<Value> {
        let bytes = self.live()?.pending.clone().ok_or("channel")?;
        let data = if bytes.first() == Some(&b'{') {
            serde_json::from_slice::<Value>(&bytes).map_err(|_| "channel")?
        } else {
            Value::String(
                std::str::from_utf8(&bytes)
                    .map_err(|_| "channel")?
                    .to_owned(),
            )
        };
        if !expected.is_empty()
            && !["pageId", "replyId"]
                .iter()
                .any(|k| data[*k].as_str() == Some(expected))
        {
            return Err("channel");
        }
        let mut state = self.live()?;
        if !state
            .pending
            .as_ref()
            .is_some_and(|v| Arc::ptr_eq(v, &bytes))
        {
            return Err("channel");
        }
        state.pending = None;
        Ok(data)
    }
}

fn find(token: &str) -> Res<Arc<Port>> {
    PORTS
        .lock()
        .map_err(|_| "channel")?
        .iter()
        .find(|p| p.token == token)
        .cloned()
        .ok_or("channel")
}

pub(super) fn release(token: &str) -> i32 {
    let mut ports = PORTS.lock().unwrap_or_else(|e| e.into_inner());
    let Some(index) = ports.iter().position(|p| p.token == token) else {
        return 0;
    };
    let port = ports.swap_remove(index);
    drop(ports);
    port.close();
    1
}

fn listen(path: PathBuf, token: &str, offer: &str, lease: Duration) -> Res<Value> {
    if offer.len() > MAX_ANSWER || !valid_key(token) {
        return Err("size");
    }
    let runtime = worker()?;
    let _entered = runtime.enter();
    let listener = UnixListener::bind(&path).map_err(|_| "channel")?;
    let meta = fs::symlink_metadata(&path).map_err(|_| "channel")?;
    if !meta.file_type().is_socket() || meta.uid() != unsafe { libc::geteuid() } {
        return Err("channel");
    }
    let bound = Bound {
        path,
        dev: meta.dev(),
        ino: meta.ino(),
    };
    fs::set_permissions(&bound.path, fs::Permissions::from_mode(0o600)).map_err(|_| "channel")?;
    let port = Arc::new(Port {
        token: token.to_owned(),
        state: Mutex::new(State {
            active: true,
            expiry: Instant::now() + lease,
            pending: None,
            offer: (!offer.is_empty()).then(|| Arc::from(offer)),
        }),
        changed: Notify::new(),
    });
    let mut ports = PORTS.lock().map_err(|_| "channel")?;
    if ports.len() >= MAX_SLOTS || ports.iter().any(|p| p.token == token) {
        return Err("busy");
    }
    ports.push(port.clone());
    drop(ports);
    runtime.spawn(port.serve(listener, bound));
    Ok(Value::Bool(true))
}

pub(super) fn dispatch(op: &str, args: &Value) -> Res<Value> {
    let token = field(args, "detailToken")?;
    if !valid_key(token) {
        return Err("channel");
    }
    if op == "page.take" {
        let key = args["key"].as_str().unwrap_or_default();
        if !key.is_empty() && !valid_key(key) {
            return Err("channel");
        }
        return find(token)?.take(key);
    }
    let lease = args["leaseMs"]
        .as_u64()
        .filter(|ms| (1..=LEASE_MS).contains(ms))
        .ok_or("expired")?;
    let lease = Duration::from_millis(lease);
    match op {
        "page.listen" => listen(
            endpoint(field(args, "dir")?, token)?,
            token,
            field(args, "text")?,
            lease,
        ),
        "page.renew" => {
            let port = find(token)?;
            port.live()?.expiry = Instant::now() + lease;
            port.changed.notify_one();
            Ok(Value::Bool(true))
        }
        _ => Err("unsupported"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::page_io::round_trip;
    use serde_json::json;

    #[test]
    fn second_frame_or_trailing_byte_never_replaces_the_pending_reply() {
        let runtime = worker().unwrap();
        runtime.block_on(async {
            let token = "d".repeat(32);
            let port = Port {
                token: token.clone(),
                state: Mutex::new(State {
                    active: true,
                    expiry: Instant::now() + Duration::from_secs(4),
                    pending: Some(Arc::new(b"first".to_vec())),
                    offer: None,
                }),
                changed: Notify::new(),
            };
            for extra in [vec![0], vec![0, 0, 0, 1, 63]] {
                let (mut client, server) = UnixStream::pair().unwrap();
                let send = async {
                    assert_eq!(read_frame(&mut client, 5).await.unwrap(), b"ready");
                    write_frame(&mut client, token.as_bytes()).await.unwrap();
                    assert_eq!(read_frame(&mut client, 32).await.unwrap(), token.as_bytes());
                    let bytes = [&[0, 0, 0, 3][..], b"bad", &extra].concat();
                    client.write_all(&bytes).await.unwrap();
                    client.shutdown().await.unwrap();
                };
                let (_, result) = tokio::join!(send, port.respond(server));
                assert_eq!(result, Err("channel"));
            }
            assert_eq!(port.take(""), Ok(json!("first")));
        });
    }

    #[test]
    fn bounded_relay_reuses_one_socket_expires_and_never_unlinks_a_replacement() {
        let base = std::env::temp_dir().join(format!("flow-test-{}", std::process::id()));
        fs::create_dir(&base).unwrap();
        let path = base.join("port");
        let second = base.join("second");
        let spare = base.join("spare");
        let lease = Duration::from_secs(4);
        let token = "a".repeat(32);
        let other = "b".repeat(32);
        let key = "c".repeat(32);
        let last = "d".repeat(32);
        fs::write(&path, "sample").unwrap();
        assert!(listen(path.clone(), &token, "", lease).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"sample");
        fs::remove_file(&path).unwrap();
        assert!(listen(path.clone(), &token, "offer", lease).is_ok());
        assert!(listen(second.clone(), &other, "", lease).is_ok());
        assert_eq!(listen(spare.clone(), &last, "", lease), Err("busy"));
        assert!(!spare.exists());
        let rt = worker().unwrap();
        rt.block_on(async {
            let connect = || UnixStream::connect(&path);
            assert!(
                round_trip(connect().await.unwrap(), &other, "?")
                    .await
                    .is_err()
            );
            for i in 0..500 {
                let data = json!({"entry":i, "pageId":key});
                assert_eq!(
                    round_trip(connect().await.unwrap(), &token, "?")
                        .await
                        .unwrap(),
                    "offer"
                );
                assert_eq!(
                    round_trip(connect().await.unwrap(), &token, &data.to_string())
                        .await
                        .unwrap(),
                    "ok"
                );
                assert!(find(&token).unwrap().take(&other).is_err());
                assert_eq!(find(&token).unwrap().take(&key).unwrap(), data);
                assert!(find(&token).unwrap().take(&key).is_err());
            }
            let reply = json!({"replyId":key,"result":true});
            round_trip(connect().await.unwrap(), &token, &reply.to_string())
                .await
                .unwrap();
            assert!(find(&token).unwrap().take(&other).is_err());
            assert_eq!(find(&token).unwrap().take(&key).unwrap(), reply);
            let data = "x".repeat(bridge_budget::PAGE);
            assert_eq!(
                round_trip(connect().await.unwrap(), &token, &data)
                    .await
                    .unwrap(),
                "ok"
            );
            assert_eq!(
                find(&token).unwrap().take("").unwrap().as_str(),
                Some(data.as_str())
            );
            let mut pending = connect().await.unwrap();
            assert_eq!(read_frame(&mut pending, 5).await.unwrap(), b"ready");
            let held = find(&token).unwrap();
            assert_eq!(release(&token), 1);
            assert_eq!(release(&token), 0);
            assert!(held.live().is_err());
            assert!(read_frame(&mut pending, 5).await.is_err());
            fs::remove_file(&second).unwrap();
            fs::write(&second, "unrelated").unwrap();
            release(&other);
            assert!(listen(spare.clone(), &last, "private", Duration::from_millis(70)).is_ok());
            let lease = find(&last).unwrap();
            let mut refreshing = UnixStream::connect(&spare).await.unwrap();
            assert_eq!(read_frame(&mut refreshing, 5).await.unwrap(), b"ready");
            dispatch("page.renew", &json!({"detailToken":last, "leaseMs":700})).unwrap();
            tokio::time::sleep(Duration::from_millis(120)).await;
            write_frame(&mut refreshing, last.as_bytes()).await.unwrap();
            assert_eq!(
                read_frame(&mut refreshing, 32).await.unwrap(),
                last.as_bytes()
            );
            write_frame(&mut refreshing, b"?").await.unwrap();
            refreshing.shutdown().await.unwrap();
            assert_eq!(read_frame(&mut refreshing, 12).await.unwrap(), b"private");
            dispatch("page.renew", &json!({"detailToken":last, "leaseMs":65})).unwrap();
            tokio::time::sleep(Duration::from_millis(125)).await;
            assert!(lease.live().is_err());
            assert!(!spare.exists() && !path.exists());
            assert_eq!(fs::read(&second).unwrap(), b"unrelated");
        });
        fs::remove_file(&second).unwrap();
        fs::remove_dir(base).unwrap();
    }
}
