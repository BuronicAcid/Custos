use super::Listing;
use anyhow::{ensure, Context, Result};
use reqwest::Url;
use serde_json::Value;
use std::{collections::HashSet, io::Read};

pub(super) const SOURCES: [(&str, &str, &str); 3] = [
    ("bmi","Balatro Mod Index","https://media.githubusercontent.com/media/frostice482/balatro-mod-index-tiny/master/out.json.gz"),
    ("thunderstore","Thunderstore","https://thunderstore.io/c/balatro/api/v1/package/"),
    ("ledger","Mod Ledger","https://raw.githubusercontent.com/Cheesy-Brik/BaltroModsLedger/master/README.md"),
];

pub(super) fn text(v: &Value, max: usize) -> String {
    let s: String = v
        .as_str()
        .unwrap_or_default()
        .trim()
        .chars()
        .filter(|c| !c.is_control() || *c == '\n')
        .take(max)
        .collect();
    s
}

pub(super) fn strings(v: &Value) -> Vec<String> {
    if let Some(array) = v.as_array() {
        array
            .iter()
            .take(40)
            .map(|v| text(v, 140))
            .filter(|s| !s.is_empty())
            .collect()
    } else if let Some(s) = v.as_str() {
        s.split(',')
            .take(40)
            .map(|s| s.trim().chars().take(140).collect::<String>())
            .filter(|s| !s.is_empty())
            .collect()
    } else {
        vec![]
    }
}

fn slug(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 180
        && !matches!(s, "." | "..")
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
}

fn github_pair(link: &str) -> Option<(&str, &str)> {
    let path = link
        .strip_prefix("https://github.com/")?
        .trim_end_matches('/')
        .trim_end_matches(".git");
    let (owner, repo) = path.split_once('/')?;
    (slug(owner) && slug(repo)).then_some((owner, repo))
}

pub(super) fn repo_key(url: &str) -> Option<String> {
    let (owner, repo) = github_pair(url)?;
    Some(format!("{owner}/{repo}").to_ascii_lowercase())
}

pub(super) fn thumbnail(slug: &str) -> String {
    if !slug
        .split_once('@')
        .is_some_and(|(a, b)| self::slug(a) && self::slug(b))
    {
        return String::new();
    }
    format!("https://raw.githubusercontent.com/kasimeka/balatro-mod-index/main/mods/{slug}/thumbnail.jpg")
}

fn bmi(v: &Value) -> Option<Listing> {
    let pathname = text(&v["pathname"], 256);
    let name = text(&v["name"], 160);
    let original = text(&v["repo"], 512);
    let repo = original
        .trim_end_matches('/')
        .split('/')
        .take(5)
        .collect::<Vec<_>>()
        .join("/");
    let download =
        text(&v["download_url"], 2048).replacen("http://github.com/", "https://github.com/", 1);
    if pathname.is_empty()
        || name.is_empty()
        || repo_key(&repo).is_none()
        || !super::net::archive_url(&download)
    {
        return None;
    }
    let id = text(&v["id"], 160);
    Some(Listing {
        key: format!("bmi:{pathname}"),
        source: "bmi".into(),
        mod_id: if crate::valid_mod_id(&id) {
            id
        } else {
            String::new()
        },
        name,
        author: text(&v["owner"], 180),
        version: text(&v["version"], 120),
        description: text(&v["description"], 8000),
        categories: strings(&v["categories"]),
        icon: thumbnail(&pathname),
        color: text(&v["badge_colour"], 8),
        link: repo.clone(),
        repo,
        download,
        ..Default::default()
    })
}

fn thunderstore(v: &Value) -> Option<Listing> {
    let cats = strings(&v["categories"]);
    if v["is_deprecated"] == true
        || v["has_nsfw_content"] == true
        || cats.iter().any(|s| s == "Modpacks")
        || (cats.iter().any(|s| s == "Tools") && !cats.iter().any(|s| s == "Mods"))
    {
        return None;
    }
    let author = text(&v["owner"], 100);
    let name = text(&v["name"], 120);
    if !slug(&author) || !slug(&name) {
        return None;
    }
    let latest = v["versions"]
        .as_array()?
        .iter()
        .find(|l| l["is_active"] != false)?;
    let version = text(&latest["version_number"], 64);
    if !slug(&version) {
        return None;
    }
    let repo = text(&latest["website_url"], 512);
    let icon = text(&latest["icon"], 1024);
    Some(Listing {
        key: format!("thunderstore:{author}/{name}"),
        source: "thunderstore".into(),
        name: name.replace('_', " "),
        author: author.clone(),
        description: text(&latest["description"], 8000),
        categories: cats,
        download: format!("https://thunderstore.io/package/download/{author}/{name}/{version}/"),
        link: format!("https://thunderstore.io/c/balatro/p/{author}/{name}/"),
        repo: if repo_key(&repo).is_some() {
            repo
        } else {
            String::new()
        },
        icon: if super::net::icon_url(&icon) {
            icon
        } else {
            String::new()
        },
        dependencies: strings(&latest["dependencies"]),
        updated: text(&v["date_updated"], 10),
        bytes: latest["file_size"].as_u64(),
        downloads: latest["downloads"].as_u64(),
        version,
        ..Default::default()
    })
}

fn ledger(line: &str) -> Option<Listing> {
    let (name, more) = line.trim().strip_prefix("1. **[")?.split_once("](")?;
    let (link, rest) = more.split_once(")**")?;
    let (owner, repo) = github_pair(link)?;
    if name.is_empty() || name.len() > 160 {
        return None;
    }
    let desc = rest
        .split('⭐')
        .next()?
        .trim()
        .trim_start_matches('-')
        .trim();
    Some(Listing {
        key: format!("ledger:{owner}/{repo}"),
        source: "ledger".into(),
        name: name.into(),
        author: owner.into(),
        version: "HEAD".into(),
        description: desc.chars().take(8000).collect(),
        link: link.into(),
        repo: link.into(),
        icon: thumbnail(&format!("{owner}@{repo}")),
        download: format!("https://codeload.github.com/{owner}/{repo}/zip/HEAD"),
        ..Default::default()
    })
}

pub(super) fn parse(source: &str, bytes: &[u8]) -> Result<Vec<Listing>> {
    const MAX: u64 = 16 * 1024 * 1024;
    ensure!(bytes.len() <= MAX as usize, "目录过大");
    let mut decoded = vec![];
    let bytes = if bytes.starts_with(&[0x1f, 0x8b]) {
        flate2::read::GzDecoder::new(bytes)
            .take(MAX + 1)
            .read_to_end(&mut decoded)?;
        ensure!(decoded.len() <= MAX as usize, "目录解压后过大");
        &decoded[..]
    } else {
        bytes
    };
    let mut entries: Vec<Listing> = match source {
        "bmi" | "thunderstore" => {
            let input: Vec<Value> = serde_json::from_slice(bytes).context("无法识别模组目录")?;
            let parse = if source == "bmi" { bmi } else { thunderstore };
            input.iter().filter_map(parse).collect()
        }
        "ledger" => std::str::from_utf8(bytes)?
            .lines()
            .filter_map(ledger)
            .collect(),
        _ => anyhow::bail!("未知的模组源"),
    };
    let mut seen = HashSet::new();
    entries.retain(|l| seen.insert(l.key.clone()) && Url::parse(&l.link).is_ok());
    ensure!(
        !entries.is_empty() && entries.len() <= 12_000,
        "模组源没有返回可用目录"
    );
    Ok(entries)
}
