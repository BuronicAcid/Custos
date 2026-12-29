use anyhow::{ensure, Context, Result};
use reqwest::{redirect, Client, Url};
use sha2::{Digest, Sha256};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    sync::OnceLock,
    time::{Duration, Instant},
};

// Only idempotent catalog reads are retried. Never include signed redirect
// URLs in an error that a host could display or write to its log.
#[derive(Debug)]
struct Interrupted(&'static str);
impl std::fmt::Display for Interrupted {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.0)
    }
}
impl std::error::Error for Interrupted {}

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

enum Payload {
    Index,
    Icon,
    Archive,
}

// The synchronous ABI is called from host worker queues. Keep HTTP work out
// of the library/Steam mutexes and share connections across scrolling rows.
fn fetch(url: &str, payload: Payload, timeout: Duration, mut sink: impl Write) -> Result<u16> {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    static HTTP: OnceLock<Client> = OnceLock::new();
    let u = Url::parse(url)?;
    ensure!(allowed(&u), "模组链接不受支持");
    let limit = match payload {
        Payload::Index => 16 * 1024 * 1024,
        Payload::Icon => 5 * 1024 * 1024,
        Payload::Archive => 512 * 1024 * 1024,
    };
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
        // Thunderstore returns every version of every package. Ask for
        // compression on plain indexes only. The parser bounds the decoded
        // body independently. The BMI mirror already serves a gzip file.
        let gzip = matches!(payload, Payload::Index) && !u.path().ends_with(".gz");
        let mut request = HTTP.get().unwrap().get(u).timeout(timeout);
        if gzip {
            request = request.header(reqwest::header::ACCEPT_ENCODING, "gzip");
        }
        let mut response = request
            .send()
            .await
            .map_err(|_| Interrupted("连接模组源失败，请检查网络"))?;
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
            .map_err(|_| Interrupted("下载中断，请重试"))?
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

// A stalled network must not double the page's loading timeout. Discard the
// first response in full before retrying, especially for compressed indexes.
fn small_read(
    budget: Duration,
    mut read: impl FnMut(Duration, &mut Vec<u8>) -> Result<u16>,
) -> Result<(u16, Vec<u8>)> {
    let start = Instant::now();
    let mut data = Vec::new();
    let first = read(budget, &mut data);
    let retry = match &first {
        Ok(status) => matches!(status, 408 | 500 | 502 | 503 | 504),
        Err(err) => err.is::<Interrupted>(),
    };
    if retry && budget.saturating_sub(start.elapsed()) > Duration::from_secs(1) {
        data.clear();
        std::thread::sleep(Duration::from_millis(250));
        let remaining = budget.saturating_sub(start.elapsed());
        if !remaining.is_zero() {
            return Ok((read(remaining, &mut data)?, data));
        }
    }
    Ok((first?, data))
}

pub(super) fn index(url: &str) -> Result<Vec<u8>> {
    let (code, data) = small_read(Duration::from_secs(40), |timeout, data| {
        fetch(url, Payload::Index, timeout, data)
    })?;
    ensure!(code == 200, "模组源暂不可用（HTTP {code}）");
    Ok(data)
}

pub(super) fn archive(url: &str, path: &Path) -> Result<()> {
    ensure!(archive_url(url), "模组下载链接不受支持");
    let file = fs::File::create(path)?;
    let code = fetch(
        url,
        Payload::Archive,
        Duration::from_secs(300),
        std::io::BufWriter::new(&file),
    )?;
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
    let result = small_read(Duration::from_secs(15), |timeout, bytes| {
        fetch(url, Payload::Icon, timeout, bytes)
    });
    if !matches!(result, Ok((200, _))) && path.is_file() {
        return Ok(Some(path));
    }
    let (status, bytes) = result?;
    if matches!(status, 404 | 410) {
        fs::write(&absent, [])?;
        return Ok(None);
    }
    ensure!(
        status == 200
            && (bytes.starts_with(&[0xff, 0xd8, 0xff]) || bytes.starts_with(b"\x89PNG\r\n\x1a\n")),
        "无可用图标"
    );
    let mut tmp = tempfile::NamedTempFile::new_in(cache)?;
    tmp.write_all(&bytes)?;
    tmp.persist(&path)?;
    Ok(Some(path))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn interrupted_index_retries_once_without_partial_bytes() {
        let mut calls = 0;
        let budget = Duration::from_secs(10);
        let (code, bytes) = small_read(budget, |remaining, data| {
            calls += 1;
            if calls == 1 {
                data.extend_from_slice(b"partial gzip");
                return Err(Interrupted("interrupted").into());
            }
            assert!(remaining < budget);
            assert!(data.is_empty());
            data.extend_from_slice(b"complete");
            Ok(200)
        })
        .unwrap();
        assert_eq!(
            (code, bytes.as_slice(), calls),
            (200, b"complete".as_slice(), 2)
        );
    }

    #[test]
    fn limited_retry_respects_not_found_rate_limits_and_validation_errors() {
        for code in [200, 404, 410, 429, 503] {
            let mut count = 0;
            let result = small_read(Duration::from_secs(10), |_, _| {
                count += 1;
                Ok(code)
            })
            .unwrap();
            assert_eq!(result.0, code);
            assert_eq!(count, if code == 503 { 2 } else { 1 });
        }
        let mut count = 0;
        assert!(small_read(Duration::from_secs(10), |_, _| {
            count += 1;
            Err(anyhow::anyhow!("too large"))
        })
        .is_err());
        assert_eq!(count, 1);
    }
}
