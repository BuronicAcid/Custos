use super::*;
use std::io::{self, Write};
use zip::{write::SimpleFileOptions, CompressionMethod, ZipWriter};

#[derive(Serialize, Deserialize)]
struct Bundle {
    format: u32,
    kind: String,
    instance: Instance,
    save_hash: Option<String>,
}

fn platform(id: &str) -> bool {
    matches!(id, "CustosPlatform" | "SilkTouch")
}

fn append(zip: &mut ZipWriter<&mut fs::File>, dir: &Path, prefix: &str) -> Result<()> {
    for entry in fs::read_dir(dir)? {
        let e = entry?;
        let name = format!(
            "{}/{}",
            prefix,
            e.file_name()
                .into_string()
                .map_err(|_| anyhow::anyhow!("invalid filename"))?
        );
        let ty = e.file_type()?;
        if ty.is_dir() {
            zip.add_directory(format!("{name}/"), SimpleFileOptions::default())?;
            append(zip, &e.path(), &name)?;
        } else {
            ensure!(ty.is_file(), "unsupported file in bundle");
            zip.start_file(
                name,
                SimpleFileOptions::default().compression_method(CompressionMethod::Deflated),
            )?;
            io::copy(&mut fs::File::open(e.path())?, zip)?;
        }
    }
    Ok(())
}

pub(super) fn export(
    root: &Path,
    mut inst: Instance,
    dir: &Path,
    dest: &Path,
    kind: &str,
) -> Result<Value> {
    ensure!(matches!(kind, "pack" | "snapshot"), "unknown bundle kind");
    let parent = dest
        .parent()
        .context("missing output directory")?
        .canonicalize()?;
    ensure!(
        !parent.starts_with(root.join("instances"))
            && !parent.starts_with(root.join("packages"))
            && !parent.starts_with(root.join("games")),
        "invalid output directory"
    );
    let mut tmp = tempfile::NamedTempFile::new_in(parent)?;
    let mut zip = ZipWriter::new(tmp.as_file_mut());
    inst.mods.retain(|id, _| !platform(id));
    for (id, selected) in &inst.mods {
        append(
            &mut zip,
            &root.join("packages").join(&selected.package.digest),
            &format!("mods/{id}"),
        )?;
    }
    let save_hash = if kind == "snapshot" {
        let save = dir.join("save");
        zip.add_directory("save/", SimpleFileOptions::default())?;
        append(&mut zip, &save, "save")?;
        Some(tree_hash(&save)?)
    } else {
        None
    };
    zip.start_file("custos.json", SimpleFileOptions::default())?;
    zip.write_all(&serde_json::to_vec(&Bundle {
        format: 1,
        kind: kind.into(),
        instance: inst,
        save_hash,
    })?)?;
    zip.finish()?;
    tmp.as_file().sync_all()?;
    tmp.persist_noclobber(dest)?;
    Ok(json!(true))
}

pub(super) fn read(root: &Path, q: &Value, target: Option<&mut Instance>) -> Result<Value> {
    let tmp = tempfile::Builder::new()
        .prefix(".bundle-")
        .tempdir_in(root)?;
    let path = Path::new(field(q, "path")?);
    ensure!(path.is_file(), "select a Custos archive");
    unpack(path, tmp.path())?;
    let b: Bundle = read_json(&tmp.path().join("custos.json"))?;
    ensure!(
        b.format == 1 && matches!(b.kind.as_str(), "snapshot" | "pack"),
        "unsupported Custos archive"
    );
    ensure!(
        b.instance.game.len() == 64 && b.instance.game.bytes().all(|b| b.is_ascii_hexdigit()),
        "invalid game digest"
    );
    ensure!(
        root.join("games")
            .join(&b.instance.game)
            .join("game.json")
            .is_file(),
        "请先导入相同版本的游戏文件"
    );
    let mut record = b.instance;
    record.sync_id = if b.kind == "snapshot" {
        Some(record.sync_id.unwrap_or_else(|| record.id.clone()))
    } else {
        None
    };
    for (id, s) in &record.mods {
        ensure!(
            valid_mod_id(id) && !platform(id) && id == &s.package.id,
            "invalid mod ID"
        );
        let source = tmp.path().join("mods").join(id);
        ensure!(
            source.is_dir() && tree_hash(&source)? == s.package.digest,
            "mod checksum mismatch: {id}"
        );
        let stored = install(root, &source)?;
        ensure!(
            stored.id == *id
                && stored.digest == s.package.digest
                && stored.version == s.package.version,
            "invalid mod metadata: {id}"
        );
    }
    if let Some(t) = target {
        ensure!(
            b.kind == "pack" && record.game == t.game,
            "整合包需要相同的游戏版本"
        );
        t.mods.retain(|id, _| platform(id));
        t.mods.extend(record.mods);
        return Ok(json!(t));
    }
    for preset in q["presets"].as_array().into_iter().flatten() {
        let package = install(root, Path::new(preset.as_str().context("invalid preset")?))?;
        if platform(&package.id) {
            record.mods.insert(
                package.id.clone(),
                Selection {
                    package,
                    enabled: true,
                },
            );
        }
    }
    let source = if b.kind == "snapshot" {
        ensure!(
            Some(tree_hash(&tmp.path().join("save"))?) == b.save_hash,
            "save checksum mismatch"
        );
        // create() only copies save and modsets. Foreign runtime directories never enter the library.
        ensure!(!tmp.path().join("modsets").exists(), "unexpected modsets");
        Some(tmp.path())
    } else {
        None
    };
    create(root, record, source)
}
