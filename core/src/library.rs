use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::{self, Read, Seek, SeekFrom, Write},
    path::{Component, Path, PathBuf},
};
use tempfile::NamedTempFile;
use zip::ZipArchive;

#[derive(Clone, Serialize, Deserialize)]
pub struct Game {
    pub id: String,
    pub version: String,
}

pub fn directories(root: &Path) -> Result<Vec<PathBuf>> {
    let mut dirs = Vec::new();
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        if entry.file_type()?.is_dir() && !entry.file_name().to_string_lossy().starts_with('.') {
            dirs.push(entry.path());
        }
    }
    dirs.sort();
    Ok(dirs)
}

pub fn atomic_json(path: &Path, object: &impl Serialize) -> Result<()> {
    let mut file = NamedTempFile::new_in(path.parent().context("missing parent")?)?;
    serde_json::to_writer_pretty(&mut file, object)?;
    file.as_file_mut().sync_all()?;
    file.persist(path)?;
    Ok(())
}

pub fn read_json<T: serde::de::DeserializeOwned>(path: &Path) -> Result<T> {
    Ok(serde_json::from_reader(io::BufReader::new(
        fs::File::open(path)?,
    ))?)
}

fn safe_member(path: &Path) -> bool {
    !path.as_os_str().is_empty()
        && !path.to_string_lossy().contains(['\\', ':'])
        && path.components().all(|c| matches!(c, Component::Normal(_)))
}

fn check_archive(archive: &mut ZipArchive<fs::File>) -> Result<()> {
    ensure!(archive.len() <= 65000, "too many archive entries");
    let mut total = 0u64;
    let mut seen = std::collections::HashSet::new();
    for i in 0..archive.len() {
        let file = archive.by_index(i)?;
        let name = file.enclosed_name().context("unsafe archive path")?;
        ensure!(
            safe_member(&name) && seen.insert(name.to_string_lossy().to_lowercase()),
            "unsafe or duplicate archive entry"
        );
        ensure!(
            file.unix_mode().unwrap_or(0) & 0o170000 != 0o120000,
            "archive contains symlink"
        );
        total = total
            .checked_add(file.size())
            .context("archive size overflow")?;
        ensure!(total <= 2_147_483_648, "archive exceeds 2 GiB");
    }
    Ok(())
}

pub fn import_game(root: &Path, input: &Path) -> Result<Game> {
    let mut archive = ZipArchive::new(fs::File::open(input)?)?;
    check_archive(&mut archive)?;
    let version = {
        let mut value = String::new();
        archive
            .by_name("version.jkr")?
            .take(4096)
            .read_to_string(&mut value)?;
        value
            .lines()
            .next()
            .filter(|v| !v.trim().is_empty())
            .context("missing game version")?
            .trim()
            .to_owned()
    };
    ensure!(archive.by_name("main.lua")?.size() > 0, "missing main.lua");
    for index in 0..archive.len() {
        io::copy(&mut archive.by_index(index)?, &mut io::sink()).context("damaged game entry")?;
    }
    let prefix = archive.offset();
    let mut input = archive.into_inner();
    input.seek(SeekFrom::Start(prefix))?;
    let parent = root.join("games");
    let stage = tempfile::Builder::new()
        .prefix(".import-")
        .tempdir_in(&parent)?;
    let mut output = fs::File::create(stage.path().join("game.love"))?;
    let mut hash = Sha256::new();
    let mut buffer = [0; 65536];
    loop {
        let n = input.read(&mut buffer)?;
        if n == 0 {
            break;
        }
        output.write_all(&buffer[..n])?;
        hash.update(&buffer[..n]);
    }
    output.sync_all()?;
    drop(output);
    let game = Game {
        id: format!("{:x}", hash.finalize()),
        version,
    };
    atomic_json(&stage.path().join("game.json"), &game)?;
    if !parent.join(&game.id).exists() {
        fs::rename(stage.path(), parent.join(&game.id))?;
    }
    Ok(game)
}

pub fn copy_tree(from: &Path, to: &Path) -> Result<()> {
    ensure!(from.symlink_metadata()?.is_dir(), "expected a directory");
    fs::create_dir_all(to)?;
    for child in fs::read_dir(from)? {
        let child = child?;
        let target = to.join(child.file_name());
        let kind = child.file_type()?;
        if kind.is_dir() {
            copy_tree(&child.path(), &target)?;
        } else if kind.is_file() {
            fs::copy(child.path(), target)?;
        } else {
            bail!("unsupported directory entry {}", child.path().display());
        }
    }
    Ok(())
}

pub fn unpack(input: &Path, to: &Path) -> Result<()> {
    if input.is_dir() {
        return copy_tree(input, to);
    }
    let mut archive = ZipArchive::new(fs::File::open(input)?)?;
    check_archive(&mut archive)?;
    archive.extract(to)?;
    Ok(())
}

pub fn tree_hash(path: &Path) -> Result<String> {
    fn visit(root: &Path, here: &Path, sha: &mut Sha256) -> Result<()> {
        let mut entries = fs::read_dir(here)?.collect::<io::Result<Vec<_>>>()?;
        entries.sort_by_key(|e| e.file_name());
        for e in entries {
            if e.file_type()?.is_dir() {
                visit(root, &e.path(), sha)?;
            } else {
                let p = e.path();
                let name = p
                    .strip_prefix(root)?
                    .to_str()
                    .context("invalid filename")?
                    .replace('\\', "/");
                sha.update((name.len() as u64).to_le_bytes());
                sha.update(name.as_bytes());
                sha.update(e.metadata()?.len().to_le_bytes());
                io::copy(&mut fs::File::open(p)?, sha)?;
            }
        }
        Ok(())
    }
    let mut sha = Sha256::new();
    visit(path, path, &mut sha)?;
    Ok(format!("{:x}", sha.finalize()))
}
