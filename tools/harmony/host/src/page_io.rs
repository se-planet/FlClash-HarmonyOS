#[path = "page_server.rs"]
mod server;
use super::{Duration, Res, Runtime, Value, bridge_budget, field};
use std::path::PathBuf;
use std::sync::OnceLock;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::UnixStream;

const MAX_ANSWER: usize = 24 * 1024;
static WORKER: OnceLock<Option<Runtime>> = OnceLock::new();

fn valid_key(value: &str) -> bool {
    value.len() == 32
        && value
            .bytes()
            .all(|c| matches!(c, b'0'..=b'9' | b'a'..=b'f'))
}

fn endpoint(dir: &str, token: &str) -> Res<PathBuf> {
    if !valid_key(token) || !dir.is_ascii() || dir.len() + 21 > 103 {
        return Err("channel");
    }
    let base = dir
        .strip_prefix("/data/storage/el2/base/")
        .ok_or("channel")?;
    let tail = base
        .strip_prefix("haps/entry/")
        .or_else(|| {
            if cfg!(feature = "s0-probes") {
                base.strip_prefix("haps/entry_test/")
            } else {
                None
            }
        })
        .unwrap_or(base);
    if tail != "files" {
        let sub = tail.strip_prefix("files/").ok_or("channel")?;
        if !cfg!(feature = "s0-probes")
            || !["s004-", "s0p-"]
                .iter()
                .any(|prefix| sub.strip_prefix(prefix).is_some_and(valid_key))
        {
            return Err("channel");
        }
    }
    Ok(PathBuf::from(dir).join(format!("p-{}", &token[..18])))
}

async fn write_frame(stream: &mut UnixStream, value: &[u8]) -> Res<()> {
    if value.is_empty() || value.len() > bridge_budget::PAGE {
        return Err("size");
    }
    stream
        .write_u32(value.len() as u32)
        .await
        .map_err(|_| "channel")?;
    stream.write_all(value).await.map_err(|_| "channel")
}

async fn read_frame(stream: &mut UnixStream, max: usize) -> Res<Vec<u8>> {
    let bytes = stream.read_u32().await.map_err(|_| "channel")? as usize;
    if bytes == 0 || bytes > max {
        return Err("size");
    }
    let mut data = vec![0; bytes];
    stream.read_exact(&mut data).await.map_err(|_| "channel")?;
    Ok(data)
}

fn same_owner(stream: &UnixStream) -> Res<()> {
    let credentials = stream.peer_cred().map_err(|_| "channel")?;
    if credentials.uid() != unsafe { libc::getuid() }
        || credentials.uid() != unsafe { libc::geteuid() }
        || credentials.pid().is_none_or(|pid| pid <= 0)
    {
        return Err("channel");
    }
    Ok(())
}

async fn round_trip(mut stream: UnixStream, token: &str, value: &str) -> Res<String> {
    same_owner(&stream)?;
    if read_frame(&mut stream, 5).await? != b"ready" {
        return Err("channel");
    }
    write_frame(&mut stream, token.as_bytes()).await?;
    if read_frame(&mut stream, 32).await? != token.as_bytes() {
        return Err("channel");
    }
    write_frame(&mut stream, value.as_bytes()).await?;
    stream.shutdown().await.map_err(|_| "channel")?;
    let reply = read_frame(&mut stream, if value == "?" { MAX_ANSWER } else { 2 }).await?;
    if value != "?" && reply != b"ok" {
        return Err("channel");
    }
    if stream.read(&mut [0; 1]).await.map_err(|_| "channel")? != 0 {
        return Err("channel");
    }
    String::from_utf8(reply).map_err(|_| "channel")
}

fn worker() -> Res<&'static Runtime> {
    WORKER
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(1)
                .thread_name("fl-local-page")
                .enable_io()
                .enable_time()
                .build()
                .ok()
        })
        .as_ref()
        .ok_or("channel")
}

pub(super) fn release(token: &str) -> i32 {
    server::release(token)
}

pub(super) fn dispatch(op: &str, args: &Value) -> Res<Value> {
    if op != "page.exchange" {
        return server::dispatch(op, args);
    }
    let text = field(args, "text")?;
    if text.is_empty() || text.len() > bridge_budget::PAGE {
        return Err("size");
    }
    let token = field(args, "detailToken")?;
    let path = endpoint(field(args, "dir")?, token)?;
    let runtime = worker()?;
    runtime.block_on(async {
        let task = async {
            let stream = UnixStream::connect(path).await.map_err(|_| "channel")?;
            round_trip(stream, token, text).await.map(Value::String)
        };
        tokio::time::timeout(Duration::from_millis(750), task)
            .await
            .map_err(|_| "channel")?
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    const TOKEN: &str = "0123456789abcdef0123456789abcdef";
    const HOME: &str = "/data/storage/el2/base/haps/entry/files";

    #[test]
    fn restricts_endpoints_to_private_files() {
        assert_eq!(
            endpoint("/data/storage/el2/base/haps/entry_test/files", TOKEN).is_ok(),
            cfg!(feature = "s0-probes")
        );
        assert_eq!(
            endpoint(HOME, TOKEN).unwrap(),
            PathBuf::from(HOME).join("p-0123456789abcdef01")
        );
        for path in [
            "",
            "/tmp",
            "/data/storage/el2/base/haps/other/files",
            "/data/storage/el2/base/files/..",
            "/data/storage/el2/base/files/../files",
            "/data/storage/el2/base/files/s0p-",
        ] {
            assert!(endpoint(path, TOKEN).is_err());
        }
        for key in ["", "0123456789abcdef0123456789abcde/", "abcdef"] {
            assert!(endpoint(HOME, key).is_err());
        }
    }

    #[test]
    fn frame_boundaries_preserve_split_lengths_and_multibyte_text() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap();
        rt.block_on(async {
            let payload = "停用明细🔒".as_bytes();
            let frame = [&(payload.len() as u32).to_be_bytes()[..], payload].concat();
            for split in 0..=frame.len() {
                for truncate in [true, false] {
                    let (mut reader, mut writer) = UnixStream::pair().unwrap();
                    let send = async {
                        writer.write_all(&frame[..split]).await.unwrap();
                        tokio::task::yield_now().await;
                        if !truncate {
                            writer.write_all(&frame[split..]).await.unwrap();
                        }
                        writer.shutdown().await.unwrap();
                    };
                    let (result, _) = tokio::join!(read_frame(&mut reader, payload.len()), send);
                    if truncate && split < frame.len() {
                        assert_eq!(result, Err("channel"));
                    } else {
                        assert_eq!(result.unwrap(), payload);
                    }
                }
            }
            for length in [0, 33, u32::MAX] {
                let (mut reader, mut writer) = UnixStream::pair().unwrap();
                writer.write_u32(length).await.unwrap();
                let result =
                    tokio::time::timeout(Duration::from_millis(200), read_frame(&mut reader, 32))
                        .await
                        .unwrap();
                assert_eq!(result, Err("size"));
            }
        });
    }

    #[test]
    fn peer_must_prove_the_entire_lease_before_payload() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap();
        rt.block_on(async {
            for valid in [false, true] {
                let (a, mut b) = UnixStream::pair().unwrap();
                let payload = "样".repeat(60000);
                let server = async {
                    write_frame(&mut b, b"ready").await.unwrap();
                    assert_eq!(read_frame(&mut b, 32).await.unwrap(), TOKEN.as_bytes());
                    write_frame(
                        &mut b,
                        if valid {
                            TOKEN.as_bytes()
                        } else {
                            b"0123456789abcdef0123456789abcdea"
                        },
                    )
                    .await
                    .unwrap();
                    if valid {
                        assert_eq!(
                            read_frame(&mut b, bridge_budget::PAGE).await.unwrap(),
                            payload.as_bytes()
                        );
                        write_frame(&mut b, b"ok").await.unwrap();
                        b.shutdown().await.unwrap();
                    } else {
                        assert_eq!(b.read(&mut [0; 1]).await.unwrap(), 0);
                    }
                };
                let (response, _) = tokio::join!(round_trip(a, TOKEN, &payload), server);
                assert_eq!(response.is_ok(), valid);
            }
        });
    }

    #[test]
    fn only_a_single_answer_followed_by_release_can_commit() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap();
        rt.block_on(async {
            for trailing in [false, true] {
                let (a, mut b) = UnixStream::pair().unwrap();
                let server = async {
                    write_frame(&mut b, b"ready").await.unwrap();
                    assert_eq!(read_frame(&mut b, 32).await.unwrap(), TOKEN.as_bytes());
                    write_frame(&mut b, TOKEN.as_bytes()).await.unwrap();
                    assert_eq!(read_frame(&mut b, 8).await.unwrap(), b"result");
                    write_frame(&mut b, b"ok").await.unwrap();
                    if trailing {
                        b.write_all(b"!").await.unwrap();
                    }
                    b.shutdown().await.unwrap();
                };
                let (response, _) = tokio::join!(round_trip(a, TOKEN, "result"), server);
                assert_eq!(response.is_ok(), !trailing);
            }
        });
    }

    #[test]
    fn oversized_invalid_or_truncated_reply_cannot_commit() {
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap();
        rt.block_on(async {
            for bytes in [
                vec![0, 0, 0, 0],
                vec![0, 0, 96, 1],
                vec![0, 0, 0, 2, 65],
                vec![0, 0, 0, 1, 255],
            ] {
                let (a, mut b) = UnixStream::pair().unwrap();
                let server = async {
                    write_frame(&mut b, b"ready").await.unwrap();
                    assert!(read_frame(&mut b, 32).await.is_ok());
                    write_frame(&mut b, TOKEN.as_bytes()).await.unwrap();
                    assert_eq!(read_frame(&mut b, 1).await.unwrap(), b"?");
                    b.write_all(&bytes).await.unwrap();
                    b.shutdown().await.unwrap();
                };
                let (response, _) = tokio::join!(round_trip(a, TOKEN, "?"), server);
                assert!(response.is_err());
            }
        });
    }
}
