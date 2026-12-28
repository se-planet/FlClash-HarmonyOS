use base64::{Engine as _, engine::general_purpose::STANDARD};
use flate2::read::{MultiGzDecoder, ZlibDecoder};
use serde_json::{Value, json};
use std::io::{Cursor, Read};

const MAX_BYTES: usize = 2 * 1024 * 1024;

fn looks_like_zlib(bytes: &[u8]) -> bool {
    if bytes.len() < 2 || bytes[0] & 0x0f != 8 {
        return false;
    }
    (u16::from(bytes[0]) << 8 | u16::from(bytes[1])) % 31 == 0
}

fn read_capped(mut reader: impl Read) -> Result<Vec<u8>, &'static str> {
    let mut output = Vec::new();
    reader
        .take((MAX_BYTES + 1) as u64)
        .read_to_end(&mut output)
        .map_err(|_| "encoding")?;
    if output.len() > MAX_BYTES {
        return Err("size");
    }
    Ok(output)
}

/// Decode a subscription body that was compressed without a Content-Encoding header.
/// The bridge exchanges base64 so ArkTS never has to coerce arbitrary binary to text.
pub(super) fn run(args: &Value) -> Result<Value, &'static str> {
    let encoded = args.get("data").and_then(Value::as_str).ok_or("encoding")?;
    if encoded.len() > ((MAX_BYTES + 2) / 3) * 4 {
        return Err("size");
    }
    let bytes = STANDARD.decode(encoded).map_err(|_| "encoding")?;
    if bytes.len() > MAX_BYTES {
        return Err("size");
    }
    let output = if bytes.starts_with(&[0x1f, 0x8b]) {
        read_capped(MultiGzDecoder::new(Cursor::new(bytes)))?
    } else if looks_like_zlib(&bytes) {
        read_capped(ZlibDecoder::new(Cursor::new(bytes)))?
    } else {
        bytes
    };
    Ok(json!(STANDARD.encode(output)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::{Compression, write::{GzEncoder, ZlibEncoder}};
    use std::io::Write;

    fn encoded(bytes: &[u8]) -> String { STANDARD.encode(bytes) }

    #[test]
    fn leaves_plain_bytes_untouched() {
        let input = encoded(b"proxies: []\n");
        assert_eq!(run(&json!({"data": input})).unwrap(), encoded(b"proxies: []\n"));
    }

    #[test]
    fn inflates_unlabelled_gzip_and_zlib() {
        let mut gzip = GzEncoder::new(Vec::new(), Compression::default());
        gzip.write_all(b"rules:\n  - MATCH,DIRECT\n").unwrap();
        let mut zlib = ZlibEncoder::new(Vec::new(), Compression::default());
        zlib.write_all(b"rules:\n  - MATCH,DIRECT\n").unwrap();
        for body in [gzip.finish().unwrap(), zlib.finish().unwrap()] {
            let got = run(&json!({"data": encoded(&body)})).unwrap();
            assert_eq!(got, encoded(b"rules:\n  - MATCH,DIRECT\n"));
        }
    }
}
