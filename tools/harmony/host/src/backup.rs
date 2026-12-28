use super::{Res, Value, field, json};
use aes_gcm::{
    Aes256Gcm, KeyInit,
    aead::{Aead, Payload},
};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::{Engine, engine::general_purpose::STANDARD};
use std::io::Read;

const VERSION: &str = "FLCLASH-FCB-1.";
const CATALOG: &str = "FLCLASH-LIBRARY-1.";
const LIMIT: usize = 2 * 1024 * 1024;

fn cipher(phrase: &str, salt: &[u8]) -> Res<Aes256Gcm> {
    let params = Params::new(32768, 3, 1, Some(32)).map_err(|_| "backup")?;
    let mut key = [0u8; 32];
    Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
        .hash_password_into(phrase.as_bytes(), salt, &mut key)
        .map_err(|_| "backup")?;
    let cipher = Aes256Gcm::new((&key).into());
    key.fill(0);
    Ok(cipher)
}

// Version fixes the KDF cost. A file cannot request extra allocation or iterations.
pub fn run(op: &str, args: &Value) -> Res<Value> {
    let text = field(args, "text")?;
    let phrase = field(args, "passphrase")?;
    if !(8..=128).contains(&phrase.len()) || phrase.trim().is_empty() {
        return Err("passphrase");
    }
    let (version, limit) = match args.get("mode").and_then(Value::as_str) {
        Some("catalog") => (CATALOG, 8 * 1024 * 1024),
        None => (VERSION, LIMIT),
        _ => return Err("backup"),
    };
    let aad = version.as_bytes();
    if op == "backup.seal" {
        if text.is_empty() || text.len() > limit {
            return Err("size");
        }
        let mut header = [0u8; 28];
        std::fs::File::open("/dev/urandom")
            .and_then(|mut f| f.read_exact(&mut header))
            .map_err(|_| "rng")?;
        let (salt, iv) = header.split_at(16);
        let sealed = cipher(phrase, salt)?
            .encrypt(
                iv.try_into().map_err(|_| "backup")?,
                Payload {
                    msg: text.as_bytes(),
                    aad,
                },
            )
            .map_err(|_| "backup")?;
        let encoded = STANDARD.encode([header.as_slice(), &sealed].concat());
        Ok(json!({"text":format!("{version}{encoded}")}))
    } else {
        if text.len() > limit * 3 / 2 {
            return Err("size");
        }
        let bytes = STANDARD
            .decode(text.strip_prefix(version).ok_or("backup")?)
            .map_err(|_| "backup")?;
        if !(45..=limit + 44).contains(&bytes.len()) {
            return Err("backup");
        }
        let (salt, body) = bytes.split_at(16);
        let (iv, data) = body.split_at(12);
        let plain = cipher(phrase, salt)?
            .decrypt(
                iv.try_into().map_err(|_| "backup")?,
                Payload { msg: data, aad },
            )
            .map_err(|_| "backup")?;
        Ok(json!({"text":String::from_utf8(plain).map_err(|_| "backup")?}))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn sealed_backup_requires_the_phrase_and_all_bytes() {
        let call = |op: &str, text: &str, pass: &str| {
            run(op, &json!({"text":text, "passphrase":pass}))
                .map(|v| v["text"].as_str().unwrap().to_owned())
        };
        let plain = "rules: [MATCH,DIRECT]\n# 示例";
        let pass = "example test only";
        let a = call("backup.seal", plain, pass).unwrap();
        let b = call("backup.seal", plain, pass).unwrap();
        assert_ne!(a, b);
        assert!(!a.contains("DIRECT"));
        assert_eq!(call("backup.open", &a, pass).unwrap(), plain);
        assert_eq!(call("backup.open", &a, "unrelated"), Err("backup"));
        let mut corrupt = STANDARD.decode(a.strip_prefix(VERSION).unwrap()).unwrap();
        corrupt[28] ^= 1;
        assert_eq!(
            call(
                "backup.open",
                &format!("{VERSION}{}", STANDARD.encode(corrupt)),
                pass
            ),
            Err("backup")
        );
        assert_eq!(call("backup.open", &a[..30], pass), Err("backup"));
        assert_eq!(call("backup.seal", plain, "short"), Err("passphrase"));
        assert_eq!(
            call("backup.seal", &"x".repeat(LIMIT + 1), pass),
            Err("size")
        );
    }

    #[test]
    fn catalog_is_portable_and_separate_from_single_profile_files() {
        let call = |op: &str, text: &str, pass: &str| {
            run(op, &json!({"mode":"catalog","text":text,"passphrase":pass}))
                .map(|v| v["text"].as_str().unwrap().to_owned())
        };
        let pass = "test only phrase";
        let body = "界".repeat(710_000);
        let sealed = call("backup.seal", &body, pass).unwrap();
        assert!(sealed.starts_with(CATALOG));
        assert_eq!(call("backup.open", &sealed, pass).unwrap(), body);
        assert_eq!(call("backup.open", &sealed, "wrong phrase"), Err("backup"));
        assert_eq!(call("backup.open", &sealed[..100], pass), Err("backup"));
        let small = call("backup.seal", "private", pass).unwrap();
        let renamed = small.replacen(CATALOG, VERSION, 1);
        assert_eq!(
            run("backup.open", &json!({"text":renamed,"passphrase":pass})),
            Err("backup")
        );
        assert_eq!(
            call("backup.seal", &"x".repeat(8 * 1024 * 1024 + 1), pass),
            Err("size")
        );
    }
}
