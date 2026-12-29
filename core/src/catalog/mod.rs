//! One catalog for all hosts. Only a bounded, filtered page crosses the C ABI.
mod local;
mod net;
mod providers;

use crate::{
    field, identifier,
    library::{atomic_json, read_json},
    Instance, Selection,
};
use anyhow::{ensure, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    fs,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
    time::{SystemTime, UNIX_EPOCH},
};

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Listing {
    key: String,
    source: String,
    name: String,
    mod_id: String,
    author: String,
    version: String,
    description: String,
    icon: String,
    color: String,
    link: String,
    repo: String,
    download: String,
    categories: Vec<String>,
    dependencies: Vec<String>,
    downloads: Option<u64>,
    bytes: Option<u64>,
    updated: String,
    // These values are attached only when joining an instance, never in an index.
    local_icon: String,
    enabled: Option<bool>,
    digest: String,
    installed_version: String,
    #[serde(skip)]
    search: String,
    #[serde(skip)]
    repository: Option<String>,
}
impl Listing {
    fn prepare(&mut self) {
        self.repository = providers::repo_key(&self.repo);
        self.search = format!(
            "{}\n{}\n{}\n{}\n{}\n{}",
            self.name,
            self.author,
            self.mod_id,
            self.repo,
            self.key,
            self.categories.join(" ")
        )
        .to_lowercase();
    }
    fn installed(&mut self, selection: &Selection) {
        self.enabled = Some(selection.enabled);
        self.installed_version = selection.package.version.clone();
        self.digest = selection.package.digest.clone();
        self.mod_id = selection.package.id.clone();
    }
}

#[derive(Serialize, Deserialize)]
struct Snapshot {
    time: u64,
    entries: Vec<Listing>,
}
impl Snapshot {
    fn prepare(mut self) -> Arc<Self> {
        for item in &mut self.entries {
            item.prepare()
        }
        Arc::new(self)
    }
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
type Cache = Mutex<HashMap<PathBuf, Arc<Snapshot>>>;
fn memory() -> &'static Cache {
    static CACHE: OnceLock<Cache> = OnceLock::new();
    CACHE.get_or_init(Default::default)
}
fn path(root: &Path, source: &str) -> PathBuf {
    root.join("catalog").join(format!("{source}.json"))
}
fn load(root: &Path, source: &str) -> Option<Arc<Snapshot>> {
    let path = path(root, source);
    if let Some(v) = memory().lock().unwrap().get(&path).cloned() {
        return Some(v);
    }
    // These snapshots are validated and bounded when saved. Decode from a
    // contiguous slice rather than performing one filesystem read per byte.
    let data: Snapshot = serde_json::from_slice(&fs::read(&path).ok()?).ok()?;
    let prepared = data.prepare();
    let mut guard = memory().lock().unwrap();
    Some(guard.entry(path).or_insert(prepared).clone())
}
fn save(root: &Path, source: &str, bytes: &[u8]) -> Result<usize> {
    let entries = providers::parse(source, bytes)?;
    let count = entries.len();
    let path = path(root, source);
    fs::create_dir_all(path.parent().unwrap())?;
    let data = Snapshot {
        time: now(),
        entries,
    }
    .prepare();
    atomic_json(&path, &*data)?;
    memory().lock().unwrap().insert(path, data);
    Ok(count)
}

fn receipt(root: &Path, digest: &str) -> PathBuf {
    root.join("catalog/installed")
        .join(format!("{digest}.json"))
}

struct Index<'a> {
    by_id: HashMap<String, &'a Listing>,
    by_key: HashMap<&'a str, &'a Listing>,
    by_repo: HashMap<&'a str, &'a Listing>,
    duplicates: HashSet<&'a str>,
    thumbnails: HashMap<&'a str, &'a str>,
}
impl<'a> Index<'a> {
    fn new(snapshots: &'a [Arc<Snapshot>]) -> Self {
        let mut out = Self {
            by_id: HashMap::new(),
            by_key: HashMap::new(),
            by_repo: HashMap::new(),
            duplicates: HashSet::new(),
            thumbnails: HashMap::new(),
        };
        let mut per_provider = HashSet::new();
        for row in snapshots.iter().flat_map(|x| &x.entries) {
            out.by_key.insert(&row.key, row);
            if !row.mod_id.is_empty() {
                out.by_id.entry(row.mod_id.to_lowercase()).or_insert(row);
            }
            if let Some(repo) = row.repository.as_deref() {
                if !per_provider.insert((&row.source, repo)) {
                    out.duplicates.insert(repo);
                }
                if row.source == "thunderstore" && !row.icon.is_empty() {
                    out.thumbnails.insert(repo, &row.icon);
                }
                out.by_repo.entry(repo).or_insert(row);
            }
        }
        out
    }
    fn preferred(&self, row: &Listing) -> bool {
        let Some(repo) = row.repository.as_deref() else {
            return true;
        };
        self.duplicates.contains(repo) || self.by_repo[repo].key == row.key
    }
    fn enrich(&self, row: &mut Listing) {
        if let Some(repo) = row
            .repository
            .clone()
            .filter(|r| !self.duplicates.contains(r.as_str()))
        {
            if let Some(other) = self.by_repo.get(repo.as_str()) {
                local::merge(row, other)
            }
            if let Some(icon) = self.thumbnails.get(repo.as_str()) {
                row.icon = icon.to_string()
            }
        }
    }
}

fn page(root: &Path, q: &Value) -> Result<Value> {
    let online = q["online"].as_bool().unwrap_or(false);
    let src = q["source"].as_str().unwrap_or("all");
    let filter = q["filter"].as_str().unwrap_or("all");
    let per = q["perPage"].as_u64().unwrap_or(20).clamp(1, 40) as usize;
    let query = q["query"]
        .as_str()
        .unwrap_or("")
        .trim()
        .chars()
        .take(160)
        .collect::<String>()
        .to_lowercase();
    let mut sources = vec![];
    let mut data = vec![];
    for (id, name, _) in providers::SOURCES {
        let snap = load(root, id);
        let n = snap.as_ref().map_or(0, |s| s.entries.len());
        let t = snap.as_ref().map_or(0, |s| s.time);
        sources.push(json!({"id":id,"name":name,"count":n,"time":t,"stale":t==0||now().saturating_sub(t)>43200}));
        if let Some(snap) = snap {
            data.push(snap)
        }
    }
    let index = Index::new(&data);
    let instance = if q["instance"].as_str().is_some_and(|v| !v.is_empty()) {
        let id = identifier(q, "instance")?;
        Some(read_json::<Instance>(
            &root.join("instances").join(id).join("instance.json"),
        )?)
    } else {
        None
    };
    let mut installed = Vec::new();
    let mut by_id = HashMap::new();
    let mut by_key = HashMap::new();
    let mut by_repo = HashMap::new();
    let mut enabled = 0;
    if let Some(instance) = &instance {
        for s in instance.mods.values() {
            let p = &s.package;
            ensure!(
                p.digest.len() == 64 && p.digest.bytes().all(|b| b.is_ascii_hexdigit()),
                "无效的模组摘要"
            );
            let mut row = local::listing(root, s);
            let saved: Option<Listing> = read_json(&receipt(root, &p.digest)).ok();
            let id = p.id.to_lowercase();
            let origin = saved
                .as_ref()
                .and_then(|r| index.by_key.get(r.key.as_str()).copied())
                .or(saved.as_ref())
                .or_else(|| index.by_id.get(&id).copied());
            if let Some(o) = origin {
                row.link = o.link.clone();
                row.repo = o.repo.clone();
                row.source = o.source.clone();
                row.updated = o.updated.clone();
                local::merge(&mut row, o);
                by_key.insert(o.key.clone(), s);
                if let Some(repo) =
                    providers::repo_key(&o.repo).filter(|r| !index.duplicates.contains(r.as_str()))
                {
                    by_repo.insert(repo, s);
                }
            } else {
                row.source = "local".into()
            }
            row.key = format!("local:{}", p.id);
            row.installed(s);
            row.prepare();
            index.enrich(&mut row);
            by_id.insert(id, s);
            if s.enabled {
                enabled += 1
            }
            installed.push(row);
        }
    }
    let mut matches: Vec<&Listing> = if online {
        data.iter()
            .flat_map(|x| x.entries.iter())
            .filter(|row| {
                (if src == "all" {
                    index.preferred(row)
                } else {
                    src == row.source
                }) && (query.is_empty() || row.search.contains(&query))
            })
            .collect()
    } else {
        installed
            .iter()
            .filter(|r| {
                (filter == "all" || (filter == "enabled") == r.enabled.unwrap_or(false))
                    && (query.is_empty() || r.search.contains(&query))
            })
            .collect()
    };
    matches.sort_unstable_by(|a, b| a.search.cmp(&b.search).then(a.key.cmp(&b.key)));
    let total = matches.len();
    let pages = total.div_ceil(per).max(1);
    let page = (q["page"].as_u64().unwrap_or(1) as usize).clamp(1, pages);
    let rows: Vec<Listing> = matches
        .into_iter()
        .skip((page - 1) * per)
        .take(per)
        .map(|r| {
            let mut row = r.clone();
            if online {
                index.enrich(&mut row);
                let selected = by_key
                    .get(&row.key)
                    .or_else(|| by_id.get(&row.mod_id.to_lowercase()))
                    .or_else(|| row.repository.as_ref().and_then(|repo| by_repo.get(repo)));
                if let Some(s) = selected {
                    row.installed(s);
                    local::merge(&mut row, &local::listing(root, s));
                }
            }
            row
        })
        .collect();
    Ok(
        json!({"items":rows,"page":page,"pages":pages,"total":total,"perPage":per,
        "installedCount":installed.len(),"enabledCount":enabled,"sources":sources}),
    )
}

fn install(root: &Path, q: &Value) -> Result<Value> {
    let key = field(q, "key")?;
    let (source, _) = key.split_once(':').context("请选择有效的模组")?;
    ensure!(providers::SOURCES.iter().any(|e| e.0 == source), "未知来源");
    let snapshot = load(root, source).context("请刷新目录")?;
    let row = snapshot
        .entries
        .iter()
        .find(|item| item.key == key)
        .context("此模组已从目录移除")?;
    ensure!(
        row.version == field(q, "version")?,
        "此版本已变更，请重新打开详情"
    );
    let instance = identifier(q, "instance")?;
    let manifest = root.join("instances").join(instance).join("instance.json");
    ensure!(manifest.is_file(), "请选择目标实例");
    let tmp = tempfile::Builder::new()
        .prefix(".fetch-")
        .tempdir_in(root)?;
    // Lovely-only ZIPs have no manifest. Give their root a stable, unique
    // fallback name instead of treating every such mod as "download".
    let stem = if crate::valid_mod_id(&row.mod_id) {
        row.mod_id.clone()
    } else {
        use sha2::{Digest, Sha256};
        let key_hash = format!("{:x}", Sha256::digest(key.as_bytes()));
        format!("Lovely-{}", &key_hash[..16])
    };
    let path = tmp.path().join(format!("{stem}.zip"));
    net::archive(&row.download, &path)?;
    let _lock = crate::library_lock(root)?;
    let mut inst: Instance = read_json(&manifest)?;
    let package =
        crate::install(root, &path).context("未找到单个可用的 Steamodded 或 Lovely 模组")?;
    ensure!(package.id != "CustosPlatform", "不能替换启动器的适配组件");
    let previous = inst.mods.get(&package.id);
    if let Some(old) = previous {
        ensure!(
            old.package.digest == package.digest
                || q["replace"].as_str() == Some(&old.package.digest),
            "同名模组已安装。请先核对已安装版本再替换。"
        );
    }
    let enabled = previous.map(|s| s.enabled).unwrap_or(true);
    let target = receipt(root, &package.digest);
    fs::create_dir_all(target.parent().unwrap())?;
    atomic_json(&target, row)?;
    inst.mods.insert(
        package.id.clone(),
        Selection {
            package: package.clone(),
            enabled,
        },
    );
    atomic_json(&manifest, &inst)?;
    Ok(json!(package))
}

pub(super) fn request(root: &Path, op: &str, q: &Value) -> Result<Value> {
    match op {
        "catalog_page" => page(root, q),
        "catalog_refresh" => {
            let source = field(q, "source")?;
            let (_, _, url) = providers::SOURCES
                .iter()
                .find(|s| s.0 == source)
                .context("未知的模组源")?;
            let count = save(root, source, &net::index(url)?)?;
            Ok(json!(count))
        }
        "catalog_install" => install(root, q),
        "catalog_icon" => Ok(json!(net::icon(root, field(q, "url")?)?)),
        _ => anyhow::bail!("未知目录操作"),
    }
}
#[cfg(test)]
mod tests;
