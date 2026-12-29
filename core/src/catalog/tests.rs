use super::*;
use crate::library::atomic_json;
use std::io::Write;

fn sample(count: usize) -> Vec<u8> {
    let rows: Vec<_> = (0..count)
        .map(|i| {
            json!({
                "name":format!("Cards {i:04}"),"owner":"Maker",
                "id":format!("Mod{i}"),"pathname":format!("Maker@Cards{i}"),
                "repo":format!("https://github.com/Maker/Cards{i}"),"version":"2",
                "download_url":format!("https://github.com/Maker/Cards{i}/archive/main.zip"),
                "categories":["Jokers","中文"]
            })
        })
        .collect();
    gzip(&serde_json::to_vec(&rows).unwrap())
}

fn gzip(bytes: &[u8]) -> Vec<u8> {
    let mut enc = flate2::write::GzEncoder::new(vec![], flate2::Compression::fast());
    enc.write_all(bytes).unwrap();
    enc.finish().unwrap()
}

#[test]
fn compressed_text_index_has_the_same_entries_and_rejects_truncation() {
    let bytes = b"1. **[Example](https://github.com/Maker/Example)** - example";
    let mut encoded = gzip(bytes);
    let plain = providers::parse("ledger", bytes).unwrap();
    let compressed = providers::parse("ledger", &encoded).unwrap();
    assert_eq!(compressed[0].key, plain[0].key);
    encoded.pop();
    assert!(providers::parse("ledger", &encoded).is_err());
}
#[test]
fn bounded_page_and_search_all_sources_without_duplication() {
    let folder = tempfile::tempdir().unwrap();
    let root = folder.path();
    save(root, "bmi", &sample(438)).unwrap();
    let ledger=b"1. **[Cards](https://github.com/Maker/Cards0)** - same\n1. **[New](https://github.com/NewOrg/NewMod)** - additional";
    assert_eq!(save(root, "ledger", ledger).unwrap(), 2);
    let mut keys = HashSet::new();
    for n in 1..=22 {
        let data = page(root, &json!({"online":true,"page":n})).unwrap();
        assert_eq!(data["total"], 439);
        assert_eq!(data["pages"], 22);
        let items = data["items"].as_array().unwrap();
        assert_eq!(items.len(), if n == 22 { 19 } else { 20 });
        for row in items {
            assert!(keys.insert(row["key"].as_str().unwrap().to_owned()))
        }
    }
    let result = page(
        root,
        &json!({"online":true,"source":"ledger","query":"neworg","page":2048}),
    )
    .unwrap();
    assert_eq!(result["page"], 1);
    assert_eq!(result["items"][0]["name"], "New");
    let result = page(root, &json!({"online":true,"query":"中文","perPage":5000})).unwrap();
    assert_eq!(result["perPage"], 40);
    assert_eq!(result["total"], 438);
    let empty = page(
        root,
        &json!({"online":true,"query":"missing mod","page":42}),
    )
    .unwrap();
    assert_eq!(
        (empty["pages"].as_u64(), empty["page"].as_u64()),
        (Some(1), Some(1))
    );
    assert_eq!(empty["items"], json!([]));
}

#[test]
fn broken_refresh_preserves_disk_snapshot() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    save(root, "bmi", &sample(4)).unwrap();
    for bytes in [b"not-json".as_slice(), b"[]", b"\x1f\x8b"] {
        assert!(save(root, "bmi", bytes).is_err());
    }
    memory().lock().unwrap().remove(&path(root, "bmi"));
    assert_eq!(load(root, "bmi").unwrap().entries.len(), 4);
    for url in [
        "http://github.com/o/r/archive/master.zip",
        "https://github.com.evil.example/a/archive/file",
        "file:///tmp/x",
        "https://a@github.com/a/archive/abc",
        "https://github.com:8081/o/r/archive/file",
    ] {
        assert!(!net::archive_url(url))
    }
    assert!(!net::icon_url(
        "https://raw.githubusercontent.com/else/photo.jpg"
    ));
}

#[test]
fn thunderstore_keeps_mod_versions_dependencies_and_filters_tools() {
    let mut a = json!({"name":"Color_Pack","owner":"Art","categories":["Mods"],
        "versions":[{"is_active":false,"version_number":"3"},{"version_number":"2.1.0",
        "dependencies":["Core-Framework-1.0.0"],
        "icon":"https://ccdn.thunderstore.io/live/repository/icons/Art-Color_Pack-2.1.0.png",
        "file_size":44,"website_url":"https://github.com/Maker/Cards0"}]});
    let mut input = vec![a.clone()];
    a["categories"] = json!(["Tools"]);
    a["name"] = json!("Launcher");
    input.push(a.clone());
    a["categories"] = json!(["Mods"]);
    a["is_deprecated"] = json!(true);
    a["name"] = json!("Obsolete");
    input.push(a);
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    let bytes = serde_json::to_vec(&input).unwrap();
    assert_eq!(save(root, "thunderstore", &bytes).unwrap(), 1);
    assert_eq!(save(root, "thunderstore", &gzip(&bytes)).unwrap(), 1);
    let data = page(root, &json!({"online":true})).unwrap();
    let row = &data["items"][0];
    assert_eq!(row["version"], "2.1.0");
    assert_eq!(row["dependencies"], json!(["Core-Framework-1.0.0"]));
    assert_eq!(
        row["download"],
        "https://thunderstore.io/package/download/Art/Color_Pack/2.1.0/"
    );
    save(root, "bmi", &sample(1)).unwrap();
    let merged = page(root, &json!({"online":true})).unwrap();
    assert_eq!(merged["total"], 1);
    assert_eq!(merged["items"][0]["icon"], row["icon"]);
    assert!(install(
        root,
        &json!({"key":"thunderstore:Art/Color_Pack","version":"stale","instance":"a"})
    )
    .is_err());
}

#[test]
fn local_manifest_and_immutable_icon_with_no_network() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path();
    let digest = "8e".repeat(32);
    let stored = root.join("packages").join(&digest);
    fs::create_dir_all(stored.join("assets/2x")).unwrap();
    fs::write(stored.join("assets/2x/modicon.png"), b"example").unwrap();
    atomic_json(
        &stored.join("manifest.json"),
        &json!({"id":"Mod0","name":"Alice","author":["One","Two"],
        "description":"custom","dependencies":["Base"]}),
    )
    .unwrap();
    let inst = root.join("instances/a");
    fs::create_dir_all(&inst).unwrap();
    atomic_json(&inst.join("instance.json"), &json!({"id":"a","name":"A","game":"synthetic",
        "mods":{"Mod0":{"package":{"id":"Mod0","name":"Alice","version":"1","digest":digest},"enabled":false}}})).unwrap();
    let data = page(root, &json!({"instance":"a","filter":"disabled"})).unwrap();
    let row = &data["items"][0];
    assert_eq!(row["source"], "local");
    assert_eq!(row["author"], "One, Two");
    assert_eq!(row["description"], "custom");
    assert!(row["localIcon"].as_str().unwrap().ends_with("modicon.png"));
    assert_eq!(row["enabled"], false);
    assert_eq!(
        page(root, &json!({"instance":"a","filter":"enabled"})).unwrap()["total"],
        0
    );
    save(root, "bmi", &sample(1)).unwrap();
    let result = page(root, &json!({"online":true,"instance":"a"})).unwrap();
    assert_eq!(result["items"][0]["installedVersion"], "1");
    assert_eq!(result["items"][0]["enabled"], false);
}
