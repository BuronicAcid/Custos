//! Balatro's desktop archive is also the input to the mobile Custos runtime.
//! Only a live, signed-in Steam session can authorize a new download.
use super::APP;
use anyhow::{anyhow, ensure, Context, Result};
use sha1::{Digest, Sha1};
use std::{
    path::{Path, PathBuf},
    sync::atomic::{AtomicUsize, Ordering},
    time::Duration,
};
use steamwire::{
    cdn::{
        depot::ChunkSource, CdnClient, ChunkData, ConnectionProtocol, DepotDownloader,
        DepotManifest, DepotPlan, Progress, Server,
    },
    handlers::apps::PicsRequest,
    kv::KeyValue,
    protos::steam::{
        CContentServerDirectoryGetServersForSteamPipeRequest,
        CContentServerDirectoryGetServersForSteamPipeResponse, CContentServerDirectoryServerInfo,
        CMsgClientGetAppOwnershipTicketResponse, CPlayerGetOwnedGamesRequest,
        CPlayerGetOwnedGamesResponse,
    },
    services::Player,
    EResult, SteamClient,
};
use tokio::{sync::OnceCell, time::timeout};

pub(super) const MAC: u32 = 2_379_782;
const ARCHIVE: &str = "Balatro.app/Contents/Resources/Balatro.love";

#[derive(Clone)]
pub(super) struct Entitlement {
    pub owned: bool,
    pub minutes: i32,
    pub build: u32,
    pub manifest: u64,
    owner: u64,
}

fn check_account(client: &SteamClient, steam_id: u64) -> Result<()> {
    ensure!(
        steam_id != 0
            && client.is_logged_on()
            && client.steam_id().map(|id| id.as_u64()) == Some(steam_id),
        "Steam 登录状态已变化，请重新验证游戏。"
    );
    Ok(())
}

fn owned_minutes(reply: &CPlayerGetOwnedGamesResponse) -> Result<Option<i32>> {
    // An empty protobuf message does not prove absence. A filtered result
    // should explicitly report zero games or include the requested app.
    if reply.games.is_empty() {
        ensure!(
            reply.game_count == Some(0),
            "Steam 返回的游戏库信息不完整，请重试。"
        );
        return Ok(None);
    }
    let mut matching = reply
        .games
        .iter()
        .filter(|game| game.appid() == APP as i32)
        .peekable();
    ensure!(
        reply.game_count != Some(0) && matching.peek().is_some(),
        "Steam 返回了不匹配的游戏库信息，请重试。"
    );
    Ok(matching
        .find(|game| !game.family_shared())
        .map(|game| game.playtime_forever().max(0)))
}

pub(super) async fn minutes(client: &SteamClient, steam_id: u64) -> Result<Option<i32>> {
    check_account(client, steam_id)?;
    let reply = timeout(
        Duration::from_secs(20),
        Player::new(client).get_owned_games(CPlayerGetOwnedGamesRequest {
            steamid: Some(steam_id),
            appids_filter: vec![APP],
            include_family_licenses: Some(false),
            ..Default::default()
        }),
    )
    .await
    .context("查询 Steam 游戏库超时，请重试。")?
    .map_err(|_| anyhow!("无法读取 Steam 游戏库，请重新连接。"))?;
    check_account(client, steam_id)?;
    owned_minutes(&reply)
}

fn validate_ticket(ticket: &CMsgClientGetAppOwnershipTicketResponse) -> Result<()> {
    ensure!(
        ticket.eresult == Some(EResult::OK.0 as u32)
            && ticket.app_id() == APP
            && !ticket.ticket().is_empty(),
        "Steam 未返回有效的 Balatro 授权。"
    );
    Ok(())
}

fn public_version(app: &KeyValue) -> Result<(u32, u64)> {
    let depots = &app["depots"];
    let build = depots["branches"]["public"]["buildid"]
        .as_u32()
        .filter(|n| *n > 0)
        .context("Steam 没有返回 Balatro 的公开版本。")?;
    let branch = &depots[MAC.to_string().as_str()]["manifests"]["public"];
    let manifest = branch["gid"]
        .as_u64()
        .or_else(|| branch.as_u64())
        .filter(|n| *n > 0)
        .context("Steam 没有返回 Balatro 的 Mac 版下载清单。")?;
    Ok((build, manifest))
}

pub(super) async fn inspect(client: &SteamClient, steam_id: u64) -> Result<Entitlement> {
    let Some(minutes) = minutes(client, steam_id).await? else {
        return Ok(Entitlement {
            owned: false,
            minutes: 0,
            build: 0,
            manifest: 0,
            owner: steam_id,
        });
    };
    timeout(Duration::from_secs(40), async {
        let ticket = client
            .get_app_ownership_ticket(APP)
            .await
            .map_err(|_| anyhow!("Steam 未确认当前账号的 Balatro 授权，请重新验证。"))?;
        validate_ticket(&ticket)?;
        let tokens = client
            .pics_get_access_tokens(&[APP], &[])
            .await
            .map_err(|_| anyhow!("无法取得 Steam 版本查询许可。"))?;
        let access_token = tokens
            .app_access_tokens
            .iter()
            .find(|t| t.appid() == APP)
            .map(|t| t.access_token())
            .unwrap_or_default();
        let info = client
            .pics_get_product_info(
                &[PicsRequest {
                    id: APP,
                    access_token,
                }],
                &[],
            )
            .await
            .map_err(|_| anyhow!("无法查询 Balatro 版本。"))?;
        let app = info.apps.get(&APP).context("Steam 未返回 Balatro 信息。")?;
        let (build, manifest) = public_version(&app.key_values)?;
        check_account(client, steam_id)?;
        Ok(Entitlement {
            owned: true,
            minutes,
            build,
            manifest,
            owner: steam_id,
        })
    })
    .await
    .context("验证 Steam 游戏授权超时，请重试。")?
}

// Read the raw directory flag: steamwire's convenience API maps both
// "optional" and "unavailable" to HTTP. Only the former can be upgraded.
fn endpoint(info: &CContentServerDirectoryServerInfo) -> Option<Server> {
    if !matches!(info.https_support(), "mandatory" | "optional")
        || info.use_as_proxy()
        || (!info.allowed_app_ids.is_empty() && !info.allowed_app_ids.contains(&APP))
    {
        return None;
    }
    let host = if info.vhost().is_empty() {
        info.host()
    } else {
        info.vhost()
    };
    let host = host.to_ascii_lowercase();
    if !host
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-'))
        || host.split('.').any(str::is_empty)
        || host.contains("lancache")
        || ![".steamcontent.com", ".steamstatic.com", ".akamaized.net"]
            .iter()
            .any(|suffix| host.ends_with(suffix))
    {
        return None;
    }
    let mut server = Server::from_proto(info);
    server.vhost = host;
    server.protocol = ConnectionProtocol::Https;
    server.port = 443;
    Some(server)
}

fn query_token(token: &str) -> Option<String> {
    let value = token.trim_start_matches(['?', '&']);
    if value.is_empty() {
        return None;
    }
    Some(
        if value.starts_with("auth=") || token.starts_with(['?', '&']) {
            value.to_owned()
        } else {
            format!("auth={value}")
        },
    )
}

struct Edge {
    server: Server,
    token: OnceCell<Option<String>>,
}

async fn content_servers(client: &SteamClient) -> Result<Vec<Edge>> {
    let directory: CContentServerDirectoryGetServersForSteamPipeResponse = client
        .call_service(
            "ContentServerDirectory.GetServersForSteamPipe#1",
            CContentServerDirectoryGetServersForSteamPipeRequest {
                cell_id: Some(client.cell_id().unwrap_or_default()),
                max_servers: Some(20),
                ..Default::default()
            },
        )
        .await
        .map_err(|_| anyhow!("无法获取 Steam 内容服务器列表。"))?;
    let mut edges: Vec<Edge> = Vec::new();
    for server in directory.servers.iter().filter_map(endpoint) {
        if !edges.iter().any(|e| e.server.vhost == server.vhost) {
            edges.push(Edge {
                server,
                token: OnceCell::new(),
            });
            if edges.len() == 4 {
                break;
            }
        }
    }
    ensure!(!edges.is_empty(), "未找到可用的 Steam 内容服务器。");
    Ok(edges)
}

impl Edge {
    async fn token(&self, client: &SteamClient) -> Option<&str> {
        self.token
            .get_or_try_init(|| async {
                // A content server may allow an authorized request with just the
                // manifest request code. Cache an explicit empty token, but not
                // a temporary transport failure.
                let reply = timeout(
                    Duration::from_secs(8),
                    client.get_cdn_auth_token(APP, MAC, &self.server.vhost),
                )
                .await
                .map_err(|_| ())?
                .map_err(|_| ())?;
                Ok::<_, ()>(query_token(&reply.token))
            })
            .await
            .ok()?
            .as_deref()
    }
}

#[derive(Debug)]
struct CdnRefused;

impl std::fmt::Display for CdnRefused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Steam 内容服务器拒绝了下载许可，请刷新后重试。")
    }
}

impl std::error::Error for CdnRefused {}

async fn with_auth_refresh(mut fetch: impl AsyncFnMut() -> Result<()>) -> Result<()> {
    match fetch().await {
        Err(e) if e.is::<CdnRefused>() => fetch().await,
        result => result,
    }
}

fn depot_permission_error(error: steamwire::Error) -> anyhow::Error {
    match error.result() {
        Some(EResult::AccessDenied | EResult::InsufficientPrivilege | EResult::Revoked) => {
            anyhow!("Steam 未授权此账号下载 Balatro 的 Mac 版。")
        }
        _ => anyhow!("无法获取 Steam 内容授权，请检查网络并重试。"),
    }
}

struct Source<'a> {
    client: &'a SteamClient,
    cdn: CdnClient,
    key: Vec<u8>,
    edges: Vec<Edge>,
    preferred: AtomicUsize,
}

impl Source<'_> {
    async fn manifest(&self, id: u64, code: u64) -> Result<DepotManifest> {
        let mut refused = false;
        for (index, edge) in self.edges.iter().enumerate() {
            match self
                .cdn
                .download_manifest(
                    MAC,
                    id,
                    code,
                    &edge.server,
                    Some(&self.key),
                    None,
                    edge.token(self.client).await,
                )
                .await
            {
                Ok(manifest) if manifest.depot_id == MAC && manifest.manifest_gid == id => {
                    // If requesting a token failed but the CDN served this
                    // manifest, don't repeat the token RPC for every chunk.
                    let _ = edge.token.set(None);
                    self.preferred.store(index, Ordering::Relaxed);
                    return Ok(manifest);
                }
                Err(steamwire::Error::HttpStatus(401 | 403)) => refused = true,
                _ => {}
            }
        }
        if refused {
            return Err(CdnRefused.into());
        }
        Err(anyhow!(
            "无法从 Steam 获取匹配的 Balatro 下载清单，请刷新后重试。"
        ))
    }
}

impl ChunkSource for Source<'_> {
    async fn chunk(&self, chunk: &ChunkData) -> steamwire::Result<Vec<u8>> {
        let start = self.preferred.load(Ordering::Relaxed);
        let mut refused = None;
        for retry in 0..self.edges.len() {
            let index = (start + retry) % self.edges.len();
            let edge = &self.edges[index];
            let result = self
                .cdn
                .download_depot_chunk(
                    MAC,
                    chunk,
                    &edge.server,
                    Some(&self.key),
                    None,
                    edge.token(self.client).await,
                )
                .await;
            match result {
                Ok(bytes) if Sha1::digest(&bytes).as_slice() == chunk.chunk_id.as_slice() => {
                    let _ = edge.token.set(None);
                    self.preferred.store(index, Ordering::Relaxed);
                    return Ok(bytes);
                }
                Err(e @ steamwire::Error::HttpStatus(401 | 403)) => refused = Some(e),
                _ => {}
            }
        }
        if let Some(error) = refused {
            return Err(error);
        }
        Err(steamwire::Error::Other(
            "Steam 游戏分块下载或校验失败。".into(),
        ))
    }
}

fn archive_plan(manifest: &DepotManifest) -> Result<DepotPlan> {
    // steamwire converts depot names to the host OS separator, even when
    // downloading a Mac depot on Windows. Keep the exact path and count
    // both spellings together so an ambiguous manifest is still rejected.
    let windows = ARCHIVE.replace('/', "\\");
    let plan = DepotPlan::new(None, manifest, |path| path == ARCHIVE || path == windows);
    ensure!(
        plan.files.len() == 1 && plan.directories.is_empty() && plan.symlinks.is_empty(),
        "Steam 清单中缺少唯一的 Balatro.love 文件。"
    );
    let file = &plan.files[0].file;
    ensure!(
        file.link_target.is_none()
            && file.file_hash.len() == 20
            && (1..=512 * 1024 * 1024).contains(&file.total_size),
        "Steam 游戏归档信息异常。"
    );
    let mut chunks: Vec<_> = file.chunks.iter().collect();
    chunks.sort_unstable_by_key(|c| c.offset);
    let mut end = 0;
    for chunk in chunks {
        ensure!(
            chunk.offset == end
                && chunk.chunk_id.len() == 20
                && (1..=16 * 1024 * 1024).contains(&chunk.uncompressed_length)
                && (1..=32 * 1024 * 1024).contains(&chunk.compressed_length),
            "Steam 分块信息异常。"
        );
        end += u64::from(chunk.uncompressed_length);
    }
    ensure!(end == file.total_size, "Steam 游戏归档的分块不完整。");
    Ok(plan)
}

pub(super) async fn download(
    client: &SteamClient,
    ent: &Entitlement,
    dest: &Path,
    progress: impl Fn(f64) + Send + Sync,
) -> Result<PathBuf> {
    ensure!(ent.owned && ent.manifest != 0, "请先验证 Balatro 授权。");
    check_account(client, ent.owner)?;
    ensure!(
        dest.symlink_metadata().is_ok_and(|m| m.is_dir())
            && dest.read_dir().is_ok_and(|mut d| d.next().is_none()),
        "请使用空的 Steam 下载暂存目录。"
    );
    progress(0.0);
    timeout(Duration::from_secs(600), async {
        let key = client
            .get_depot_decryption_key(MAC, APP)
            .await
            .map_err(depot_permission_error)?;
        ensure!(key.len() == 32, "Steam 内容授权无效。");
        let http = reqwest::Client::builder()
            .https_only(true)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|_| anyhow!("无法建立安全的 Steam 下载连接。"))?;
        // All hosts must have failed before retrying authorization. Keep the
        // same staging directory so DepotDownloader verifies and reuses chunks.
        let mut reported = 0.0;
        with_auth_refresh(async || {
            check_account(client, ent.owner)?;
            let edges = content_servers(client).await?;
            let code = client
                .get_manifest_request_code(MAC, APP, ent.manifest, Some("public"), None)
                .await
                .map_err(|_| anyhow!("无法获取 Steam 版本下载许可，请刷新后重试。"))?;
            let source = Source {
                client,
                cdn: CdnClient::with_http_client(http.clone()),
                key: key.clone(),
                edges,
                preferred: AtomicUsize::new(0),
            };
            let manifest = source.manifest(ent.manifest, code).await?;
            write_archive(source, &manifest, dest, |p| {
                if p > reported {
                    reported = p;
                    progress(p);
                }
            })
            .await
        })
        .await?;
        check_account(client, ent.owner)?;
        progress(1.0);
        Ok(dest.join(PathBuf::from_iter(ARCHIVE.split('/'))))
    })
    .await
    .context("Steam 下载超时，请重试。")?
}

async fn write_archive(
    source: impl ChunkSource,
    manifest: &DepotManifest,
    dest: &Path,
    mut progress: impl FnMut(f64),
) -> Result<()> {
    let plan = archive_plan(manifest)?;
    let mut done = 0u64;
    let total = plan.total_size();
    DepotDownloader::with_source(source)
        .with_parallel(4)
        .download(dest, &plan, |event| {
            if let Progress::Chunk { bytes, .. } = event {
                done += bytes;
                progress((done as f64 / total as f64).min(0.99));
            }
        })
        .await
        .map_err(|e| match e {
            steamwire::Error::HttpStatus(401 | 403) => CdnRefused.into(),
            steamwire::Error::Io(_) => anyhow!("无法写入游戏文件，请检查可用空间。"),
            _ => anyhow!("Steam 游戏文件下载或校验失败，请重试。"),
        })?;
    Ok(())
}

#[cfg(test)]
mod tests;
