mod bundles;
mod catalog;
mod library;
mod steam;
use anyhow::{bail, ensure, Context, Result};
use fs2::FileExt;
use library::*;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    ffi::{CStr, CString},
    fs,
    os::raw::c_char,
    path::{Path, PathBuf},
};
use uuid::Uuid;

#[derive(Clone, Serialize, Deserialize)]
struct Package {
    id: String,
    name: String,
    version: String,
    digest: String,
}
#[derive(Clone, Serialize, Deserialize)]
struct Selection {
    package: Package,
    enabled: bool,
}
fn default_haptics() -> bool {
    true
}

#[derive(Clone, Serialize, Deserialize)]
struct Instance {
    id: String,
    name: String,
    game: String,
    #[serde(default = "default_haptics")]
    haptics: bool,
    mods: BTreeMap<String, Selection>,
}

fn field<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    v[k].as_str().with_context(|| format!("missing {k}"))
}
fn identifier(v: &Value, k: &str) -> Result<String> {
    let s = field(v, k)?;
    ensure!(
        !s.is_empty()
            && s.len() <= 128
            && s.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-'),
        "invalid {k}"
    );
    Ok(s.into())
}
fn mod_root(dir: &Path) -> Result<(PathBuf, String, String, String)> {
    if dir.join("version.lua").is_file() && dir.join("src/preflight/loader.lua").is_file() {
        let version = fs::read_to_string(dir.join("version.lua"))?;
        let v = version
            .trim()
            .strip_prefix("return ")
            .context("invalid Steamodded version")?
            .trim_matches(['"', '\'']);
        return Ok((
            dir.into(),
            "Steamodded".into(),
            "Steamodded".into(),
            v.into(),
        ));
    }
    for e in fs::read_dir(dir)? {
        let p = e?.path();
        if p.extension().and_then(|x| x.to_str()) != Some("json") {
            continue;
        }
        if let Ok(v) = read_json::<Value>(&p) {
            if let (Some(id), Some(name), Some(version)) =
                (v["id"].as_str(), v["name"].as_str(), v["version"].as_str())
            {
                return Ok((dir.into(), id.into(), name.into(), version.into()));
            }
        }
    }
    // Steamodded also supports the original header-based Lua mods.
    for entry in fs::read_dir(dir)? {
        use std::io::Read;
        let path = entry?.path();
        if path.extension().and_then(|v| v.to_str()) != Some("lua") {
            continue;
        }
        let mut bytes = Vec::new();
        fs::File::open(path)?.take(8192).read_to_end(&mut bytes)?;
        let text = String::from_utf8_lossy(&bytes);
        if !text
            .lines()
            .take(3)
            .any(|l| l.contains("STEAMODDED HEADER"))
        {
            continue;
        }
        let property = |name: &str| {
            text.lines().take(32).find_map(|line| {
                let (key, value) = line.trim_start_matches('-').trim().split_once(':')?;
                (key.trim() == name).then(|| value.trim().to_string())
            })
        };
        if let Some(id) = property("MOD_ID") {
            let name = property("MOD_NAME").unwrap_or_else(|| id.clone());
            return Ok((
                dir.into(),
                id,
                name,
                property("VERSION").unwrap_or_else(|| "local".into()),
            ));
        }
    }
    if dir.join("lovely.toml").exists() || dir.join("lovely").is_dir() {
        let name = dir
            .file_name()
            .and_then(|s| s.to_str())
            .context("missing package name")?;
        return Ok((dir.into(), name.into(), name.into(), "local".into()));
    }
    let dirs = directories(dir)?
        .into_iter()
        .filter(|p| p.file_name().is_some_and(|s| s != "__MACOSX"))
        .collect::<Vec<_>>();
    ensure!(dirs.len() == 1, "expected one Steamodded or Lovely mod");
    mod_root(&dirs[0])
}

fn valid_mod_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 160
        && id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-._".contains(&c))
        && id != "."
        && id != ".."
}

fn install(root: &Path, input: &Path) -> Result<Package> {
    let stage = tempfile::Builder::new().prefix(".mod-").tempdir_in(root)?;
    let source = input.canonicalize()?;
    ensure!(
        !stage.path().starts_with(&source),
        "source contains Custos library"
    );
    let unpacked = stage.path().join(
        if input.is_dir() {
            input.file_name()
        } else {
            input.file_stem()
        }
        .context("missing filename")?,
    );
    unpack(input, &unpacked)?;
    let (dir, id, name, version) = mod_root(&unpacked)?;
    ensure!(valid_mod_id(&id), "invalid mod ID");
    let digest = tree_hash(&dir)?;
    let dest = root.join("packages").join(&digest);
    if !dest.exists() {
        fs::rename(dir, dest)?
    }
    Ok(Package {
        id,
        name,
        version,
        digest,
    })
}

fn prepare_all_in_jest(mods: &Path) -> Result<()> {
    // Only replace the known 0.7.2a shader in the writable runtime copy.
    let path = mods.join("allinjest/assets/shaders/spritesheet_shaders/misprint_spritesheet.fs");
    if !path.is_file() {
        return Ok(());
    }
    let original = fs::read(&path)?;
    if format!("{:x}", Sha256::digest(original))
        == "9d17fe69282f2c076cdf172d7f091b8d0ddecff4b5bfeae56749ec3724d58393"
    {
        use std::io::Write;
        let mut replacement = tempfile::NamedTempFile::new_in(path.parent().unwrap())?;
        replacement.write_all(include_bytes!("misprint.fs"))?;
        replacement.persist(path)?;
    }
    Ok(())
}

fn active_set(inst: &Instance) -> Result<String> {
    let enabled: Vec<_> = inst.mods.values().filter(|s| s.enabled).collect();
    Ok(format!(
        "{:x}",
        Sha256::digest(serde_json::to_vec(&enabled)?)
    ))
}

fn list<T: serde::de::DeserializeOwned>(dir: &Path, name: &str) -> Result<Vec<T>> {
    directories(dir)?
        .iter()
        .map(|p| read_json(&p.join(name)))
        .collect()
}
fn create(root: &Path, mut record: Instance, source: Option<&Path>) -> Result<Value> {
    let parent = root.join("instances");
    let stage = tempfile::Builder::new()
        .prefix(".instance-")
        .tempdir_in(&parent)?;
    record.id = Uuid::new_v4().to_string();
    let save = stage.path().join("save");
    if let Some(source) = source {
        copy_tree(&source.join("save"), &save)?;
        let sets = source.join("modsets");
        if sets.exists() {
            copy_tree(&sets, &stage.path().join("modsets"))?;
        }
    } else {
        fs::create_dir(&save)?;
    }
    fs::create_dir(stage.path().join("runs"))?;
    atomic_json(&stage.path().join("instance.json"), &record)?;
    fs::rename(stage.path(), parent.join(&record.id))?;
    Ok(json!(record))
}

fn library_lock(root: &Path) -> Result<fs::File> {
    let lock = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(root.join(".lock"))?;
    lock.lock_exclusive()?;
    Ok(lock)
}

pub fn request(root: &Path, q: &Value) -> Result<Value> {
    let op = field(q, "op")?;
    #[cfg(target_os = "android")]
    if op == "launch" {
        // Android may remove :game from ActivityManager before its file
        // descriptors close. Retry off the UI thread, outside the library
        // lock, and re-read the manifest on each attempt.
        return retry_launch(|| request_once(root, q, op));
    }
    request_once(root, q, op)
}

#[derive(Debug)]
struct ActiveInstance;

impl std::fmt::Display for ActiveInstance {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("instance is currently running")
    }
}

fn lock_inactive(file: &fs::File) -> Result<()> {
    if let Err(error) = file.try_lock_exclusive() {
        if error.kind() == std::io::ErrorKind::WouldBlock
            || error.raw_os_error() == fs2::lock_contended_error().raw_os_error()
        {
            return Err(error).context(ActiveInstance);
        }
        return Err(error).context("cannot lock instance");
    }
    Ok(())
}

#[cfg(any(target_os = "android", test))]
fn retry_launch<T>(mut launch: impl FnMut() -> Result<T>) -> Result<T> {
    use std::time::Duration;
    let deadline = std::time::Instant::now() + Duration::from_secs(2);
    loop {
        let error = match launch() {
            Ok(value) => return Ok(value),
            Err(error) => error,
        };
        let remaining = deadline.saturating_duration_since(std::time::Instant::now());
        if !error.is::<ActiveInstance>() || remaining.is_zero() {
            return Err(error);
        }
        std::thread::sleep(remaining.min(Duration::from_millis(60)));
    }
}

fn request_once(root: &Path, q: &Value, op: &str) -> Result<Value> {
    if op.starts_with("steam_") {
        return steam::request(root, op, q);
    }
    for d in ["instances", "games", "packages"] {
        fs::create_dir_all(root.join(d))?;
    }
    let root = root.canonicalize()?;
    if op.starts_with("catalog_") {
        return catalog::request(&root, op, q);
    }
    let _lock = library_lock(&root)?;
    match op {
        "list" => {
            return Ok(
                json!({"games":list::<Game>(&root.join("games"),"game.json")?,"instances":list::<Instance>(&root.join("instances"),"instance.json")?}),
            )
        }
        "clean_cache" => {
            let records = list::<Instance>(&root.join("instances"), "instance.json")?;
            let mut keep = std::collections::HashSet::new();
            let mut removed = 0;
            for inst in records {
                for s in inst.mods.values() {
                    keep.insert(s.package.digest.clone());
                }
                let dir = root.join("instances").join(&inst.id);
                let sets = dir.join("modsets");
                if !sets.is_dir() {
                    continue;
                }
                let guard = fs::OpenOptions::new()
                    .create(true)
                    .truncate(false)
                    .write(true)
                    .open(dir.join(".active"))?;
                if guard.try_lock_exclusive().is_err() {
                    continue;
                }
                let current = active_set(&inst)?;
                for set in directories(&sets)? {
                    if set.file_name().and_then(|s| s.to_str()) != Some(current.as_str()) {
                        fs::remove_dir_all(set)?;
                        removed += 1;
                    }
                }
            }
            for package in directories(&root.join("packages"))? {
                if !keep.contains(package.file_name().unwrap().to_string_lossy().as_ref()) {
                    fs::remove_dir_all(package)?;
                    removed += 1;
                }
            }
            return Ok(json!(removed));
        }
        "validate_pack" => {
            let mut z = zip::ZipArchive::new(fs::File::open(field(q, "path")?)?)?;
            let meta: Value = serde_json::from_reader(std::io::Read::take(
                z.by_name("custos.json")?,
                1024 * 1024,
            ))?;
            ensure!(
                meta["format"] == 1 && meta["kind"] == "pack",
                "请选择 Custos 整合包"
            );
            return Ok(json!(true));
        }
        "read_index" => {
            use std::io::Read;
            let file = fs::File::open(field(q, "path")?)?;
            let mut bytes = Vec::new();
            flate2::read::GzDecoder::new(file)
                .take(12 * 1024 * 1024 + 1)
                .read_to_end(&mut bytes)?;
            ensure!(bytes.len() <= 12 * 1024 * 1024, "index too large");
            return Ok(serde_json::from_slice(&bytes)?);
        }
        "import_bundle" => return bundles::read(&root, q, None),
        "import_game" => return Ok(json!(import_game(&root, Path::new(field(q, "path")?))?)),
        "create" => {
            let game = identifier(q, "game")?;
            ensure!(
                root.join("games").join(&game).join("game.love").is_file(),
                "unknown game"
            );
            let mut mods = BTreeMap::new();
            if let Some(paths) = q["presets"].as_array() {
                for path in paths {
                    let package = install(
                        &root,
                        Path::new(path.as_str().context("invalid preset path")?),
                    )?;
                    let enabled = !(package.id == "SilkTouch"
                        && q["desktopControls"].as_bool() == Some(true));
                    mods.insert(package.id.clone(), Selection { package, enabled });
                }
            }
            return create(
                &root,
                Instance {
                    id: String::new(),
                    name: field(q, "name")?.into(),
                    game,
                    haptics: true,
                    mods,
                },
                None,
            );
        }
        _ => {}
    }
    let id = identifier(q, "instance")?;
    let dir = root.join("instances").join(id);
    let manifest = dir.join("instance.json");
    let mut inst: Instance = read_json(&manifest)?;
    let _inactive = match op {
        "clone" | "import_slot" | "launch" | "delete" | "export_bundle" | "apply_pack" => {
            let lock = fs::OpenOptions::new()
                .create(true)
                .truncate(false)
                .write(true)
                .open(dir.join(".active"))?;
            lock_inactive(&lock)?;
            Some(lock)
        }
        _ => None,
    };
    match op {
        "export_bundle" => {
            return bundles::export(&root, inst, Path::new(field(q, "path")?), field(q, "kind")?)
        }
        "apply_pack" => {
            bundles::read(&root, q, Some(&mut inst))?;
        }
        "haptics" => {
            inst.haptics = q["enabled"].as_bool().context("missing enabled")?;
        }
        "rename" => {
            let name = field(q, "name")?.trim();
            ensure!(!name.is_empty(), "请输入实例名称");
            inst.name = name.into();
        }
        "remove_mod" => {
            inst.mods.remove(field(q, "mod")?).context("unknown mod")?;
        }
        "delete" => {
            let removed = dir.with_file_name(format!(".deleted-{}", Uuid::new_v4()));
            fs::rename(&dir, &removed)?;
            drop(_inactive);
            fs::remove_dir_all(removed)?;
            return Ok(json!(true));
        }
        "clone" => {
            inst.name = field(q, "name")?.into();
            return create(&root, inst, Some(&dir));
        }
        "install" => {
            let package = install(&root, Path::new(field(q, "path")?))?;
            inst.mods.insert(
                package.id.clone(),
                Selection {
                    package,
                    enabled: true,
                },
            );
        }
        "toggle" => {
            let sel = inst.mods.get_mut(field(q, "mod")?).context("unknown mod")?;
            sel.enabled = q["enabled"].as_bool().context("missing enabled flag")?;
        }
        "import_slot" => {
            let source = Path::new(field(q, "path")?).canonicalize()?;
            let slot = source
                .file_name()
                .and_then(|s| s.to_str())
                .context("select a slot folder")?;
            ensure!(
                ["1", "2", "3"].contains(&slot) && source.join("profile.jkr").is_file(),
                "select a Balatro slot folder (1, 2 or 3)"
            );
            let target = dir.join("save").join(slot);
            ensure!(!target.exists(), "slot already exists in this instance");
            let stage = tempfile::tempdir_in(&dir)?;
            copy_tree(&source, stage.path())?;
            fs::rename(stage.path(), target)?;
        }
        "logs" => {
            let mut runs = directories(&dir.join("runs"))?;
            runs.reverse();
            let mut out = String::new();
            for r in runs.iter().take(5) {
                for file in ["launch.json", "runtime.log"] {
                    if let Ok(mut f) = fs::File::open(r.join(file)) {
                        use std::io::{Read, Seek, SeekFrom};
                        let start = f.metadata()?.len().saturating_sub(128 * 1024);
                        f.seek(SeekFrom::Start(start))?;
                        let mut b = Vec::new();
                        f.read_to_end(&mut b)?;
                        out.push_str(&String::from_utf8_lossy(&b));
                        out.push('\n');
                    }
                }
            }
            return Ok(json!(out));
        }
        "launch" => {
            if let Some(preset) = q["platformPreset"].as_str() {
                if let Some(current) = inst.mods.get_mut("CustosPlatform") {
                    // Upgrade the platform adapter distributed by Custos 0.1. Preserve user patches.
                    if current.package.digest
                        == "5debc77d3057c853cfecf1f4c0ce423f87c2efe73de0abd67c8c4cea442dcb1c"
                    {
                        let next = install(&root, Path::new(preset))?;
                        ensure!(next.id == "CustosPlatform", "invalid platform adapter");
                        current.package = next;
                        atomic_json(&manifest, &inst)?;
                    }
                }
            }
            let game: Game = read_json(&root.join("games").join(&inst.game).join("game.json"))?;
            let stamp = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)?
                .as_millis();
            let run = dir.join("runs").join(format!("{stamp}-{}", Uuid::new_v4()));
            let stage = tempfile::Builder::new()
                .prefix(".launch-")
                .tempdir_in(dir.join("runs"))?;
            let enabled = inst.mods.values().filter(|e| e.enabled).collect::<Vec<_>>();
            let key = active_set(&inst)?;
            let sets = dir.join("modsets");
            fs::create_dir_all(&sets)?;
            let mods = sets.join(key);
            if !mods.exists() {
                let new_set = tempfile::Builder::new().prefix(".set-").tempdir_in(&sets)?;
                for entry in enabled {
                    copy_tree(
                        &root.join("packages").join(&entry.package.digest),
                        &new_set.path().join(&entry.package.id),
                    )?;
                }
                fs::rename(new_set.path(), &mods)?;
            }
            if inst
                .mods
                .get("allinjest")
                .is_some_and(|entry| entry.enabled)
            {
                prepare_all_in_jest(&mods)?;
            }
            let result = json!({"game":root.join("games").join(&inst.game).join("game.love"),"save":dir.join("save"),"mods":mods,"log":run.join("runtime.log"),"version":game.version,"instance":inst});
            atomic_json(&stage.path().join("launch.json"), &result)?;
            fs::rename(stage.path(), run)?;
            return Ok(result);
        }
        _ => bail!("unknown operation {op}"),
    }
    atomic_json(&manifest, &inst)?;
    Ok(json!(inst))
}

/// Return a JSON response owned by the caller. Release it with [custos_free].
///
/// # Safety
/// Each non-null argument must point to a readable, NUL-terminated UTF-8
/// string that remains valid and unmodified for the duration of the call.
#[no_mangle]
pub unsafe extern "C" fn custos_request(root: *const c_char, query: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| -> Result<Value> {
        ensure!(!root.is_null() && !query.is_null(), "missing input");
        request(
            Path::new(CStr::from_ptr(root).to_str()?),
            &serde_json::from_slice(CStr::from_ptr(query).to_bytes())?,
        )
    });
    let value = match result {
        Ok(Ok(v)) => json!({"value":v}),
        Ok(Err(e)) => json!({"error":format!("{e:#}")}),
        Err(_) => json!({"error":"core panic"}),
    };
    CString::new(value.to_string()).unwrap().into_raw()
}
/// Release a response allocated by [custos_request].
///
/// # Safety
/// Pass null or the unmodified pointer returned by [custos_request], exactly
/// once. No references to the response may survive this call.
#[no_mangle]
pub unsafe extern "C" fn custos_free(p: *mut c_char) {
    if !p.is_null() {
        drop(CString::from_raw(p))
    }
}

#[cfg(test)]
mod relaunch_tests {
    use super::*;

    #[test]
    fn waits_for_the_exiting_game_without_bypassing_its_lock() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join(".active");
        let mut child = Some(fs::File::create(&path).unwrap());
        lock_inactive(child.as_ref().unwrap()).unwrap();
        let mut calls = 0;
        let held = retry_launch(|| {
            calls += 1;
            let file = fs::OpenOptions::new().write(true).open(&path)?;
            if calls == 2 {
                drop(child.take());
            }
            lock_inactive(&file)?;
            Ok(file)
        })
        .unwrap();
        assert_eq!(calls, 2);
        let other = fs::OpenOptions::new().write(true).open(path).unwrap();
        assert!(lock_inactive(&other).unwrap_err().is::<ActiveInstance>());
        drop(held);
        lock_inactive(&other).unwrap();
    }

    #[test]
    fn a_live_game_keeps_its_lock_after_the_grace_period() {
        let original = tempfile::NamedTempFile::new().unwrap();
        lock_inactive(original.as_file()).unwrap();
        let next = original.reopen().unwrap();
        let start = std::time::Instant::now();
        let error = retry_launch(|| lock_inactive(&next)).unwrap_err();
        assert!(error.is::<ActiveInstance>());
        assert!(start.elapsed() >= std::time::Duration::from_secs(2));
        assert!(lock_inactive(&next).is_err());
    }

    #[test]
    fn never_retries_other_failures() {
        let mut calls = 0;
        let result: Result<()> = retry_launch(|| {
            calls += 1;
            bail!("an unrelated failure")
        });
        assert!(result.is_err());
        assert_eq!(calls, 1);
    }
}
