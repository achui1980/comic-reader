//! Read-only adapter: never open ProfileStore or invoke device/key registration.
use hongguo_reader_demo::{
    crypto::{decrypt_chapter, unwrap_legacy_key},
    identity::WrappingKey,
    model::RegisteredKey,
    novel_protocol::{
        client::device_pairs,
        profile::{KeyBinding, Profile},
        signing::{Entropy, SigningEnvironment, sign_request},
        transport::{API_HOST, HttpTransport, PreparedRequest, Transport},
    },
};
use http::{HeaderMap, HeaderName, HeaderValue, Method};
use serde_json::Value;
use std::{
    fs,
    io::Read,
    path::Path,
    time::{SystemTime, UNIX_EPOCH},
};

type Result<T> = std::result::Result<T, &'static str>;

fn numeric(value: &str) -> bool {
    !value.is_empty() && value.len() <= 24 && value.bytes().all(|b| b.is_ascii_digit())
}

fn read(path: &Path, limit: u64) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    fs::File::open(path)
        .map_err(|_| "无法读取本机红果配置")?
        .take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "无法读取本机红果配置")?;
    if bytes.len() as u64 > limit {
        return Err("本机红果配置超过大小限制");
    }
    Ok(bytes)
}

pub fn load(book: &str, item: &str) -> Result<String> {
    if !numeric(book) || !numeric(item) {
        return Err("作品 ID 和章节 ID 必须是数字");
    }
    let home = std::env::var_os("HOME").ok_or("无法找到用户目录")?;
    let root = Path::new(&home).join("Library/Application Support");
    let profile_file = root.join("hongguo-reader-demo-novel-protocol/novel-profile.json");
    let profile_bytes =
        read(&profile_file, 8 * 1024 * 1024).map_err(|_| "请先在小说阅读器中完成新协议配置")?;
    let profile: Profile =
        serde_json::from_slice(&profile_bytes).map_err(|_| "小说阅读器新协议资料无效")?;
    if profile.pending.is_some() {
        return Err("小说阅读器有待确认的注册操作，请先完成恢复");
    }
    let id = profile
        .registered
        .as_ref()
        .ok_or("小说阅读器尚未完成设备配置")?;
    let binding = profile.key.as_ref().ok_or("小说阅读器尚未完成密钥配置")?;
    if !numeric(&id.device_id) || !numeric(&id.install_id) || binding.device_id != id.device_id {
        return Err("小说阅读器身份与密钥不匹配");
    }
    let runtime: Value = serde_json::from_slice(&read(
        &root.join("hongguo-reader-demo/runtime.json"),
        65536,
    )?)
    .map_err(|_| "本机红果配置格式无效")?;
    let runtime_file = |name: &str, limit: u64| -> Result<Vec<u8>> {
        let path = Path::new(runtime[name].as_str().ok_or("本机红果配置缺少文件路径")?);
        if !path.is_absolute() {
            return Err("本机红果配置文件路径无效");
        }
        read(path, limit)
    };
    let wrapping: [u8; 16] = runtime_file("HG_WRAPPING_KEY_FILE", 16)?
        .try_into()
        .map_err(|_| "包装密钥长度无效")?;
    let ca = runtime_file("HG_CA_CERT", 65536)?;
    let transport = HttpTransport::with_ca(Some(&ca)).map_err(|_| "红果网络配置无效")?;
    let request = prepare(&profile, book, item)?;
    let response = transport
        .execute(request)
        .map_err(|_| "红果章节请求失败，请检查网络")?;
    if response.status != 200 {
        return Err("红果章节 HTTP 请求失败");
    }
    if response.body.is_empty() {
        return Err("红果章节接口返回空内容");
    }
    let value: Value =
        serde_json::from_slice(&response.body).map_err(|_| "红果章节响应格式无效")?;
    decode(&value, binding, &WrappingKey::new(wrapping), item)
}

fn prepare(profile: &Profile, book: &str, item: &str) -> Result<PreparedRequest> {
    let id = profile.registered.as_ref().ok_or("缺少设备身份")?;
    let mut pairs = device_pairs(profile).map_err(|_| "新协议设备参数无效")?;
    pairs.extend([
        ("book_id".into(), book.into()),
        ("item_id".into(), item.into()),
        ("key_register_ts".into(), "0".into()),
        ("req_type".into(), "1".into()),
        ("unlock_mode".into(), "1".into()),
    ]);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| "系统时间无效")?
        .as_millis() as i64;
    let mut random = [0u8; 24];
    fs::File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut random))
        .map_err(|_| "无法获取签名随机数")?;
    let r = |i: usize| u32::from_le_bytes(random[i * 4..i * 4 + 4].try_into().unwrap());
    let entropy = Entropy {
        now_secs: now / 1000,
        message_random: r(0),
        key_random: r(1),
        packed_random: r(2),
        gorgon_random: r(3),
        helios_random: r(4),
    };
    let environment = SigningEnvironment {
        launch_ms: now,
        pid: std::process::id() as i64,
        ppid: 1,
        request_counter: 1,
    };
    let signed = sign_request(&pairs, now, &id.device_id, None, &entropy, &environment)
        .map_err(|_| "红果新协议签名失败")?;
    let d = &profile.registration.device;
    let ua = format!(
        "com.phoenix.read/73932 (Linux; U; Android {}; zh_CN; {}; Build/{}; Cronet/TTNetVersion:8d40f833 2026-03-03 QuicVersion:21ac1950 2025-11-18)",
        d.os_version, d.model, d.build
    );
    let cookie = format!(
        "passport_csrf_token=; passport_csrf_token_default=; store-region={}; store-region-src={}; install_id={}; ttreq={}",
        profile.cookies.store_region,
        profile.cookies.store_region_src,
        id.install_id,
        profile.cookies.ttreq
    );
    let mut headers = HeaderMap::new();
    for (name, value) in [
        ("host", API_HOST),
        ("user-agent", &ua),
        ("accept-encoding", "identity"),
        ("x-ss-dp", "8662"),
        ("lc", "101"),
        ("cookie", &cookie),
        ("x-reading-request", &format!("{now}-{}", r(5))),
    ] {
        headers.insert(
            HeaderName::from_bytes(name.as_bytes()).map_err(|_| "请求头无效")?,
            HeaderValue::from_str(value).map_err(|_| "请求头无效")?,
        );
    }
    for (name, value) in signed.headers {
        headers.insert(
            HeaderName::from_bytes(name.as_bytes()).map_err(|_| "签名头无效")?,
            HeaderValue::from_str(&value).map_err(|_| "签名头无效")?,
        );
    }
    Ok(PreparedRequest {
        method: Method::GET,
        url: format!("https://{API_HOST}/reading/reader/full/v?{}", signed.query),
        headers,
        body: None,
    })
}

fn decode(
    response: &Value,
    binding: &KeyBinding,
    wrapping: &WrappingKey,
    item: &str,
) -> Result<String> {
    let data = &response["data"];
    if response["code"] != 0
        || data["crypt_status"] != 0
        || !matches!(data["compress_status"].as_i64(), Some(0 | 1))
        || data["text_type"] != 2
    {
        return Err("章节暂不可读取或响应状态无效");
    }
    if data["key_version"].as_i64() != Some(binding.key_version) {
        return Err("章节密钥版本已变更，请先在小说阅读器中更新密钥");
    }
    let envelope: Value =
        serde_json::from_slice(&binding.response).map_err(|_| "已保存密钥响应无效")?;
    if envelope["code"] != 0 || envelope["data"]["keyver"].as_i64() != Some(binding.key_version) {
        return Err("已保存密钥版本无效");
    }
    let registered = RegisteredKey {
        legacy_key: envelope["data"]["key"]
            .as_str()
            .ok_or("已保存密钥无效")?
            .into(),
        key_version: binding.key_version,
        key_register_ts: None,
    };
    let key = unwrap_legacy_key(&registered, wrapping).map_err(|_| "章节密钥解包失败")?;
    let clear = decrypt_chapter(
        data["content"].as_str().ok_or("章节缺少正文")?,
        &key,
        data["compress_status"] == 1,
    )
    .map_err(|_| "章节解密或解压失败")?;
    let payload: Value = serde_json::from_str(&clear).map_err(|_| "漫画图片列表格式无效")?;
    let matches_item = payload["itemId"].as_str() == Some(item)
        || payload["itemId"].as_u64().map(|v| v.to_string()).as_deref() == Some(item);
    if !payload.is_object()
        || !matches_item
        || payload["encrypt"] != true
        || !payload["picInfos"].is_array()
    {
        return Err("漫画章节元数据无效");
    }
    Ok(clear)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    // Independently generated AES-CBC fixtures, with synthetic keys only.
    const KEY: &str = "AAAAAAAAAAAAAAAAAAAAAJFPEoCppS9rRjlRfYzN0rxzPYio1nRyEqL1u3QJMvNM";
    const PLAIN: &str = "AAAAAAAAAAAAAAAAAAAAAM9rbCzmwMt3YiiwGT5cXM3Yg0xL2j+H6NOTQIp2UJ84wxZzgxule4O8xE2ZEyqjcZK5KP4LyQIHA0JAxLP/RC6KOxT9I2sjojmkfIqAdpofzbiW3jvzUBNaeHKLRw667K7xO8gkIL25C8ggX3+esrKrTzWOtFsErSVp6neyPDrqNz8EytlH/MheXDZ/5JVbeohClHXA21Gowe4uMiQCZ5USHyUZox+I001a1jb9TPNH";
    const GZIP: &str = "AAAAAAAAAAAAAAAAAAAAADt167nqXcbYk8BDmPmPO42tMtsepKBYrCCeNq9BkRlaUWApEj61lFaGnrbM2s8yYt8yM5NV2X+vJUYrPggSOty0OthKyCfxej90o92Ln3BKH4i9SjnH/15J8M1mz33bbNioDBNWJPilfbPQnRKUxPzpPA8sz4LGBQ0mk9FncIxg8vJVaHwBgRZYAYc7rhMSi2LdByUS77VXULKS0oUq1Mg=";
    fn fixture(compressed: bool) -> (Value, KeyBinding, WrappingKey) {
        (
            json!({"code":0,"data":{"crypt_status":0,"compress_status":i64::from(compressed),
            "text_type":2,"key_version":7,"content":if compressed { GZIP } else { PLAIN }}}),
            KeyBinding {
                device_id: "123".into(),
                key_version: 7,
                response: serde_json::to_vec(&json!({"code":0,"data":{"key":KEY,"keyver":7}}))
                    .unwrap(),
            },
            WrappingKey::new([7; 16]),
        )
    }
    #[test]
    fn decodes_compressed_and_uncompressed_comic_json_without_html_conversion() {
        for compressed in [false, true] {
            let (response, binding, wrapping) = fixture(compressed);
            let result: Value =
                serde_json::from_str(&decode(&response, &binding, &wrapping, "456").unwrap())
                    .unwrap();
            assert_eq!(result["picInfos"][0]["width"], 10);
            assert_eq!(result["picInfos"][0]["height"], 20);
            assert_eq!(
                result["picInfos"][0]["picUrl"],
                "https://p3-novel1-sign.byteimg.com/p"
            );
        }
    }
    #[test]
    fn rejects_changed_key_versions_in_chapter_and_saved_envelope() {
        let (mut response, mut binding, wrapping) = fixture(true);
        response["data"]["key_version"] = json!(8);
        assert!(decode(&response, &binding, &wrapping, "456").is_err());
        response["data"]["key_version"] = json!(7);
        binding.response =
            serde_json::to_vec(&json!({"code":0,"data":{"key":KEY,"keyver":8}})).unwrap();
        assert!(decode(&response, &binding, &wrapping, "456").is_err());
    }
    #[test]
    fn rejects_compression_mismatch_and_wrong_chapter() {
        let (mut response, binding, wrapping) = fixture(true);
        assert!(decode(&response, &binding, &wrapping, "457").is_err());
        response["data"]["compress_status"] = json!(0);
        assert!(decode(&response, &binding, &wrapping, "456").is_err());
    }
    #[test]
    fn refuses_registration_challenges_and_unknown_statuses() {
        for (field, value) in [
            ("crypt_status", 2),
            ("compress_status", 2),
            ("text_type", 1),
        ] {
            let (mut response, binding, wrapping) = fixture(true);
            response["data"][field] = json!(value);
            assert!(decode(&response, &binding, &wrapping, "456").is_err());
        }
    }
}
