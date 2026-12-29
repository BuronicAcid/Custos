use anyhow::{anyhow, ensure, Context, Result};
use reqwest::{redirect, Client, Url};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::Duration,
};

fn host(url: &Url) -> Option<&str> {
    if url.scheme() != "https"
        || url.port().is_some()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.fragment().is_some()
    {
        return None;
    }
    url.host_str()
}
fn allowed(url: &Url) -> bool {
    matches!(
        host(url),
        Some(
            "github.com"
                | "codeload.github.com"
                | "raw.githubusercontent.com"
                | "media.githubusercontent.com"
                | "objects.githubusercontent.com"
                | "release-assets.githubusercontent.com"
                | "thunderstore.io"
                | "ccdn.thunderstore.io"
                | "cdn.thunderstore.io"
        )
    )
}
pub(super) fn archive_url(value: &str) -> bool {
    Url::parse(value).is_ok_and(|u| match host(&u) {
        Some("github.com") => {
            u.path().contains("/archive/")
                || u.path().contains("/releases/download/")
                || u.path().contains("/releases/latest/download/")
        }
        Some("codeload.github.com") => u.path().contains("/zip/"),
        Some("thunderstore.io") => u.path().starts_with("/package/download/"),
        _ => false,
    })
}
pub(super) fn icon_url(value: &str) -> bool {
    Url::parse(value).is_ok_and(|u| match host(&u) {
        Some("raw.githubusercontent.com") => {
            u.path()
                .starts_with("/kasimeka/balatro-mod-index/main/mods/")
                && u.path().ends_with("/thumbnail.jpg")
        }
        Some("ccdn.thunderstore.io" | "cdn.thunderstore.io") => {
            u.path().contains("/icons/") && u.path().ends_with(".png")
        }
        _ => false,
    })
}

// The synchronous ABI is called from host worker queues. Keep HTTP work out
// of the library/Steam mutexes and share connections across scrolling rows.
fn fetch(url: &str, limit: u64, seconds: u64, mut sink: impl Write) -> Result<u16> {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    static HTTP: OnceLock<Client> = OnceLock::new();
    let u = Url::parse(url)?;
    ensure!(allowed(&u), "模组链接不受支持");
    if RT.get().is_none() {
        let rt = tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("custos-catalog")
            .build()?;
        let _ = RT.set(rt);
    }
    RT.get().unwrap().block_on(async {
        if HTTP.get().is_none() {
            let c = Client::builder()
                .https_only(true)
                .user_agent("Custos-ModBrowser/0.5")
                .connect_timeout(Duration::from_secs(12))
                .redirect(redirect::Policy::custom(|attempt| {
                    if attempt.previous().len() < 6 && allowed(attempt.url()) {
                        attempt.follow()
                    } else {
                        attempt.stop()
                    }
                }))
                .build()
                .context("无法初始化目录服务")?;
            let _ = HTTP.set(c);
        }
        let mut response = HTTP
            .get()
            .unwrap()
            .get(u)
            .timeout(Duration::from_secs(seconds))
            .send()
            .await
            .map_err(|_| anyhow!("连接模组源失败，请检查网络"))?;
        if !response.status().is_success() {
            return Ok(response.status().as_u16());
        }
        ensure!(
            response.content_length().unwrap_or(0) <= limit,
            "文件超过大小限制"
        );
        let mut received = 0;
        while let Some(data) = response
            .chunk()
            .await
            .map_err(|_| anyhow!("下载中断，请重试"))?
        {
            received += data.len() as u64;
            ensure!(received <= limit, "文件超过大小限制");
            sink.write_all(&data)?;
        }
        ensure!(received > 0, "服务器返回空文件");
        sink.flush()?;
        Ok(200)
    })
}

pub(super) fn index(url: &str) -> Result<Vec<u8>> {
    let mut data = vec![];
    let code = fetch(url, 16 * 1024 * 1024, 40, &mut data)?;
    ensure!(code == 200, "模组源暂不可用（HTTP {code}）");
    Ok(data)
}

pub(super) fn archive(url: &str, path: &Path) -> Result<()> {
    ensure!(archive_url(url), "模组下载链接不受支持");
    let file = fs::File::create(path)?;
    let code = fetch(url, 512 * 1024 * 1024, 300, std::io::BufWriter::new(&file))?;
    ensure!(
        code == 200,
        "无法下载此版本（HTTP {code}），请刷新目录或查看项目主页"
    );
    file.sync_all()?;
    Ok(())
}

pub(super) fn icon(root: &Path, url: &str) -> Result<Option<PathBuf>> {
    ensure!(icon_url(url), "不支持的图标来源");
    let cache = root.join("catalog/icons");
    let key = format!("{:x}", Sha256::digest(url.as_bytes()));
    let path = cache.join(&key);
    let absent = cache.join(format!("{key}.missing"));
    let fresh = |p: &Path, ttl: u64| {
        p.metadata()
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.elapsed().ok())
            .is_some_and(|d| d.as_secs() < ttl)
    };
    if fresh(&path, 604800) {
        return Ok(Some(path));
    }
    if fresh(&absent, 86400) {
        return Ok(None);
    }
    fs::create_dir_all(&cache)?;
    let mut bytes = Vec::new();
    let result = fetch(url, 5 * 1024 * 1024, 15, &mut bytes);
    if !matches!(result, Ok(200)) && path.is_file() {
        return Ok(Some(path));
    }
    if matches!(result, Ok(404 | 410)) {
        fs::write(&absent, [])?;
        return Ok(None);
    }
    ensure!(
        result? == 200
            && (bytes.starts_with(&[0xff, 0xd8, 0xff]) || bytes.starts_with(b"\x89PNG\r\n\x1a\n")),
        "无可用图标"
    );
    let mut tmp = tempfile::NamedTempFile::new_in(cache)?;
    tmp.write_all(&bytes)?;
    tmp.persist(&path)?;
    Ok(Some(path))
}
