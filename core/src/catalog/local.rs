use super::{
    providers::{strings, text},
    Listing,
};
use crate::{library::read_json, Selection};
use serde_json::Value;
use std::{
    collections::HashMap,
    fs,
    io::Read,
    path::{Path, PathBuf},
    sync::{Mutex, OnceLock},
};

fn mod_info(dir: &Path, id: &str) -> Value {
    let Ok(list) = fs::read_dir(dir) else {
        return Value::Null;
    };
    let mut paths: Vec<_> = list
        .flatten()
        .map(|p| p.path())
        .filter(|p| {
            p.symlink_metadata()
                .is_ok_and(|m| m.is_file() && m.len() < 2_000_000)
        })
        .collect();
    paths.sort();
    for p in &paths {
        if !p.extension().is_some_and(|s| s == "json") {
            continue;
        }
        if let Ok(v) = read_json::<Value>(p) {
            if v["id"] == id {
                return v;
            }
        }
    }
    for p in paths {
        if !p.extension().is_some_and(|s| s == "lua") {
            continue;
        }
        let Ok(f) = fs::File::open(p) else { continue };
        let mut bytes = vec![];
        if f.take(8192).read_to_end(&mut bytes).is_err() {
            continue;
        }
        let header = String::from_utf8_lossy(&bytes);
        if !header
            .lines()
            .take(3)
            .any(|l| l.contains("STEAMODDED HEADER"))
        {
            continue;
        }
        let mut v = serde_json::json!({});
        for line in header.lines().take(35) {
            let Some((key, s)) = line.trim_start_matches('-').trim().split_once(':') else {
                continue;
            };
            let to = match key.trim() {
                "MOD_ID" => "id",
                "MOD_AUTHOR" => "author",
                "MOD_DESCRIPTION" => "description",
                "BADGE_COLOUR" => "badge_colour",
                "DEPENDENCIES" => "dependencies",
                _ => continue,
            };
            v[to] = s.trim().trim_matches(['[', ']']).into();
        }
        if v["id"] == id {
            return v;
        }
    }
    Value::Null
}

fn icon_file(dir: &Path) -> Option<PathBuf> {
    let canonical = dir.canonicalize().ok()?;
    for sub in [
        "",
        "assets/2x",
        "assets/1x",
        "assets",
        "Assets/2x",
        "Assets/1x",
    ] {
        let folder = dir.join(sub);
        let Ok(files) = fs::read_dir(&folder) else {
            continue;
        };
        let mut icons: Vec<_> = files
            .flatten()
            .filter_map(|e| {
                let name = e
                    .file_name()
                    .to_string_lossy()
                    .to_ascii_lowercase()
                    .replace(['-', '_', ' '], "");
                let priority = match name.as_str() {
                    "icon.png" | "modicon.png" | "icon.jpg" => 0,
                    "logo.png" | "thumbnail.jpg" | "thumbnail.png" => 1,
                    _ if name.ends_with("modicon.png") => 2,
                    _ => return None,
                };
                let p = e.path();
                if !p
                    .symlink_metadata()
                    .is_ok_and(|m| m.is_file() && m.len() < 5 * 1024 * 1024)
                {
                    return None;
                }
                let path = p.canonicalize().ok()?;
                path.starts_with(&canonical).then_some((priority, path))
            })
            .collect();
        icons.sort();
        if let Some((_, p)) = icons.into_iter().next() {
            return Some(p);
        }
    }
    None
}

// Package directories are immutable and addressed by content digest. Never
// add pictures, receipts or metadata to a signed mod tree or a user's save.
pub(super) fn listing(root: &Path, selection: &Selection) -> Listing {
    let p = &selection.package;
    let dir = root.join("packages").join(&p.digest);
    static CACHE: OnceLock<Mutex<HashMap<PathBuf, Listing>>> = OnceLock::new();
    let cache = CACHE.get_or_init(Default::default);
    if let Some(info) = cache.lock().unwrap().get(&dir).cloned() {
        return info;
    }
    let v = mod_info(&dir, &p.id);
    let (owner, summary, category) = match p.id.as_str() {
        "CustosPlatform" => ("Custos", "适配当前设备的游戏启动、操作与显示。", "平台适配"),
        "Steamodded" => ("Steamodded", "为其他模组提供加载和扩展功能。", "模组框架"),
        "SilkTouch" => ("HuyTheKiller", "为触控设备提供拖动和购买操作。", "触控"),
        _ => ("", "", ""),
    };
    let mut row = Listing {
        name: p.name.clone(),
        mod_id: p.id.clone(),
        version: p.version.clone(),
        digest: p.digest.clone(),
        author: strings(&v["author"]).join(", "),
        description: text(&v["description"], 8000),
        color: text(&v["badge_colour"], 8),
        dependencies: strings(&v["dependencies"]),
        local_icon: icon_file(&dir)
            .map(|p| p.to_string_lossy().to_string())
            .unwrap_or_default(),
        ..Default::default()
    };
    if row.author.is_empty() {
        row.author = owner.into()
    }
    if row.description.is_empty() {
        row.description = summary.into()
    }
    if !category.is_empty() {
        row.categories.push(category.into())
    }
    let mut guard = cache.lock().unwrap();
    if guard.len() >= 512 {
        guard.clear()
    }
    guard.insert(dir, row.clone());
    row
}

pub(super) fn merge(row: &mut Listing, info: &Listing) {
    if row.mod_id.is_empty() {
        row.mod_id = info.mod_id.clone()
    }
    if row.description.is_empty() {
        row.description = info.description.clone()
    }
    if row.author.is_empty() {
        row.author = info.author.clone()
    }
    if row.icon.is_empty() {
        row.icon = info.icon.clone()
    }
    if row.color.is_empty() {
        row.color = info.color.clone()
    }
    if row.local_icon.is_empty() {
        row.local_icon = info.local_icon.clone()
    }
    if row.categories.is_empty() {
        row.categories = info.categories.clone()
    }
    if row.dependencies.is_empty() {
        row.dependencies = info.dependencies.clone()
    }
}
