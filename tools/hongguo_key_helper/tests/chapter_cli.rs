use std::{fs, process::Command};

fn run(args: &[&str]) -> std::process::Output {
    run_profile(args, None)
}

fn run_profile(args: &[&str], profile: Option<serde_json::Value>) -> std::process::Output {
    let root = std::env::temp_dir().join(format!(
        "hongguo-cli-test-{}-{}",
        std::process::id(),
        std::thread::current().name().unwrap_or("test")
    ));
    fs::create_dir_all(&root).unwrap();
    let file = root
        .join("Library/Application Support/hongguo-reader-demo-novel-protocol/novel-profile.json");
    let original = profile.map(|value| serde_json::to_vec(&value).unwrap());
    if let Some(bytes) = &original {
        fs::create_dir_all(file.parent().unwrap()).unwrap();
        fs::write(&file, bytes).unwrap();
    }
    let result = Command::new(env!("CARGO_BIN_EXE_hongguo-chapter-helper"))
        .args(args)
        .env("HOME", &root)
        .output()
        .unwrap();
    if let Some(bytes) = original {
        assert_eq!(fs::read(&file).unwrap(), bytes, "只读命令不能修改资料");
        for directory in [
            &root,
            &root.join("Library"),
            &root.join("Library/Application Support"),
            file.parent().unwrap(),
        ] {
            assert_eq!(
                fs::read_dir(directory).unwrap().count(),
                1,
                "只读命令不能创建其他文件"
            );
        }
        fs::remove_file(&file).unwrap();
        fs::remove_dir(file.parent().unwrap()).unwrap();
        fs::remove_dir(root.join("Library/Application Support")).unwrap();
        fs::remove_dir(root.join("Library")).unwrap();
    } else {
        assert!(
            fs::read_dir(&root).unwrap().next().is_none(),
            "只读命令不能创建注册资料"
        );
    }
    fs::remove_dir(&root).unwrap();
    result
}

#[test]
fn chapter_rejects_invalid_ids_without_registration() {
    let result = run(&["--chapter", "123", "../1"]);
    assert!(!result.status.success());
    assert!(result.stdout.is_empty());
    assert!(
        String::from_utf8(result.stderr)
            .unwrap()
            .contains("作品 ID 和章节 ID 必须是数字")
    );
}

#[test]
fn chapter_requires_existing_novel_profile_without_creating_one() {
    let result = run(&["--chapter", "123", "456"]);
    assert!(!result.status.success());
    assert!(result.stdout.is_empty());
    assert!(
        String::from_utf8(result.stderr)
            .unwrap()
            .contains("请先在小说阅读器中完成新协议配置")
    );
}

#[test]
fn unknown_arguments_do_not_fall_through_to_registration() {
    let result = run(&["--chapter", "123"]);
    assert!(!result.status.success());
    assert!(
        String::from_utf8(result.stderr)
            .unwrap()
            .contains("参数无效")
    );
}

#[test]
fn empty_arguments_never_register() {
    let result = run(&[]);
    assert!(!result.status.success());
    assert!(
        String::from_utf8(result.stderr)
            .unwrap()
            .contains("参数无效")
    );
}

#[test]
fn pending_registration_is_rejected_without_changing_existing_profile() {
    let profile = serde_json::json!({
        "registration":{"cdid":"test","openudid":"test","clientudid":"test","oaid":"test","req_id":"test",
            "device":{"model":"test","brand":"test","channel":"test","os_api":34,"os_version":"14","build":"test","resolution":"1080*1920","dpi":420}},
        "registered":{"device_id":"123","install_id":"456"},
        "cookies":{"ttreq":"","store_region":"cn","store_region_src":"did"},
        "key":null,"pending":"ContentKey"
    });
    let result = run_profile(&["--chapter", "123", "456"], Some(profile));
    assert!(!result.status.success());
    assert!(result.stdout.is_empty());
    assert!(
        String::from_utf8(result.stderr)
            .unwrap()
            .contains("待确认的注册操作")
    );
}
