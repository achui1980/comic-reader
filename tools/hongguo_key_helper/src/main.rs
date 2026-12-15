use hongguo_reader_demo::{
    api::{ApiClient, ApiConfig},
    identity::{IdentityStore, KeyStore, WrappingKey},
    signer::{Signer, SignerConfig},
};
use std::{error::Error, fs, io::Read, path::PathBuf};

fn read_bounded(path: &str, limit: u64) -> Result<Vec<u8>, Box<dyn Error>> {
    if !PathBuf::from(path).is_absolute() {
        return Err("invalid runtime path".into());
    }
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(limit + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() as u64 > limit {
        return Err("runtime file too large".into());
    }
    Ok(bytes)
}

fn register() -> Result<i64, Box<dyn Error>> {
    let root = PathBuf::from(std::env::var_os("HOME").ok_or("missing HOME")?)
        .join("Library/Application Support/hongguo-reader-demo");
    let mut runtime_bytes = Vec::new();
    fs::File::open(root.join("runtime.json"))?
        .take(65537)
        .read_to_end(&mut runtime_bytes)?;
    if runtime_bytes.len() > 65536 {
        return Err("runtime file too large".into());
    }
    let runtime: serde_json::Value = serde_json::from_slice(&runtime_bytes)?;
    let value = |name: &str| -> Result<&str, Box<dyn Error>> {
        let path = runtime[name].as_str().ok_or("missing runtime path")?;
        if !PathBuf::from(path).is_absolute() {
            return Err("invalid runtime path".into());
        }
        Ok(path)
    };

    let mut config = SignerConfig::default();
    config.args = vec!["-jar".into(), value("HG_SIGNER_JAR")?.into()];
    for name in [
        "HG_SIGNER_APK",
        "HG_SIGNER_LIBRARY",
        "HG_SIGNER_S4_CONSTANT",
        "HG_SIGNER_PREFIX_CONSTANT",
        "HG_SIGNER_LICENSE",
    ] {
        config.env.insert(name.into(), value(name)?.into());
    }
    let store = IdentityStore::new(&root)?;
    let identity = store
        .configure_signer(&mut config)?
        .ok_or("missing identity")?;
    let key_store = KeyStore::new(&root, &identity)?;
    let wrapping: [u8; 16] = read_bounded(value("HG_WRAPPING_KEY_FILE")?, 16)?
        .try_into()
        .map_err(|_| "invalid wrapping key")?;
    let ca = read_bounded(value("HG_CA_CERT")?, 1024 * 1024)?;
    let mut client = ApiClient::new(
        Signer::start(config)?,
        ApiConfig {
            root_certificate_pem: Some(ca),
            ..ApiConfig::default()
        },
    )?;
    Ok(key_store
        .register(&mut client, &WrappingKey::new(wrapping))?
        .key_version)
}

fn main() {
    match register() {
        Ok(version) => println!("{version}"),
        Err(_) => {
            eprintln!("密钥注册失败；请检查本地配置和待确认标记");
            std::process::exit(1);
        }
    }
}
