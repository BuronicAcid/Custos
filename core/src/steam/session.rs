use super::{depot, Command, Credential, Games, Run, Shared, Source, APP};
use crate::library;
use anyhow::{anyhow, Context, Result};
use sha2::{Digest, Sha256};
use std::{
    path::{Path, PathBuf},
    time::Duration,
};
use steamwire::{
    enums::EOSType,
    handlers::{
        auth::AuthSessionDetails,
        user::{LogOnDetails, UserCallback},
    },
    protos::steam::{c_msg_client_games_played::GamePlayed, CMsgClientGamesPlayed},
    Config, EMsg, EResult, Event, Events, ProtoMsg, ProtocolType, SteamClient,
};
use tokio::{
    sync::{mpsc, watch},
    task::JoinSet,
    time::{sleep, sleep_until, timeout, Instant},
};

const DEVICE: &str = if cfg!(target_os = "ios") {
    "Custos · iOS"
} else if cfg!(target_os = "android") {
    "Custos · Android"
} else if cfg!(target_os = "windows") {
    "Custos · Windows"
} else {
    "Custos · Mac"
};
fn os() -> EOSType {
    if cfg!(target_os = "ios") {
        EOSType::IOSUnknown
    } else if cfg!(target_os = "android") {
        EOSType::AndroidUnknown
    } else {
        steamwire::handlers::user::default_os_type()
    }
}

// Never forward the raw HTTP/CM error (which can contain a URL or user data).
fn login_error(e: &steamwire::Error) -> String {
    match e.result() {
        Some(EResult::RateLimitExceeded) => "Steam 登录请求过多，请稍后重试。".into(),
        Some(code) => format!("Steam 登录未获确认（{}），请重新扫码。", code.0),
        None => "Steam 登录连接中断，请检查网络后重试。".into(),
    }
}

async fn connect() -> steamwire::Result<(SteamClient, Events)> {
    let config = Config {
        protocols: ProtocolType::WebSocket.into(),
        event_capacity: Some(1024),
        connection_timeout: Duration::from_secs(5),
        ..Default::default()
    };
    timeout(Duration::from_secs(28), SteamClient::connect(config))
        .await
        .map_err(|_| steamwire::Error::Timeout)?
}

async fn qr(client: &SteamClient, state: &Shared) -> Result<Credential> {
    let mut session = client
        .begin_auth_session_via_qr(&AuthSessionDetails {
            device_friendly_name: DEVICE.into(),
            os_type: os(),
            ..Default::default()
        })
        .await
        .map_err(|e| anyhow!(login_error(&e)))?;
    let mut changed = true;
    loop {
        if changed {
            let url = session.challenge_url();
            anyhow::ensure!(
                url.starts_with("https://s.team/q/") && url.len() < 2048,
                "Steam 返回了无法识别的登录码。"
            );
            let mut v = state.lock().unwrap();
            v.phase = "qr";
            v.qr = Some(url.into());
        }
        sleep(session.interval()).await;
        let (tokens, rotate) = session.poll().await.map_err(|e| anyhow!(login_error(&e)))?;
        if let Some(t) = tokens {
            anyhow::ensure!(
                !t.account_name.is_empty() && !t.refresh_token.is_empty(),
                "Steam 登录未完成，请重新扫码。"
            );
            // Keep the device's login ID stable across reconnects without
            // colliding with the official desktop client on the same LAN.
            return Ok(Credential {
                account: t.account_name,
                token: t.refresh_token,
                login_id: (uuid::Uuid::new_v4().as_u128() as u32).max(1),
            });
        }
        changed = rotate;
    }
}

pub(super) async fn run(
    root: PathBuf,
    state: Shared,
    mut rx: mpsc::Receiver<Command>,
    mut games: watch::Receiver<Games>,
) {
    let mut login = state.lock().unwrap().login.clone();
    let mut retries = 0;
    let result: Result<()> = async {
        loop {
            if retries != 0 {
                {
                    let mut v = state.lock().unwrap();
                    v.phase = "reconnecting";
                    v.owned = None;
                    v.progress = None;
                    v.playing = false;
                    v.blocked = false;
                    v.error = None;
                    v.qr = None;
                }
                if retries > 6 {
                    return Err(anyhow!("Steam 连接已断开，请检查网络后重试。"));
                }
                sleep(Duration::from_secs(1 << retries.min(5))).await;
            }
            let (client, mut events) = match connect().await {
                Ok(link) => link,
                Err(_) if login.is_some() => {
                    retries += 1;
                    continue;
                }
                Err(_) => return Err(anyhow!("无法连接 Steam 登录服务器，请检查网络后重试。")),
            };
            let fresh = login.is_none();
            if fresh {
                login = Some(
                    timeout(Duration::from_secs(600), qr(&client, &state))
                        .await
                        .context("二维码已过期，请重新扫码。")??,
                );
                let mut v = state.lock().unwrap();
                v.qr = None;
                v.phase = "connecting";
            }
            let auth = login.as_ref().unwrap();
            let logged = match client
                .log_on(LogOnDetails {
                    username: auth.account.clone(),
                    access_token: Some(auth.token.clone()),
                    client_os_type: os(),
                    machine_name: DEVICE.into(),
                    login_id: Some(auth.login_id),
                    should_remember_password: true,
                    ..Default::default()
                })
                .await
            {
                Ok(l) => l,
                Err(e) if steamwire::client::is_transient(&e) => {
                    retries += 1;
                    continue;
                }
                Err(e) => {
                    let mut v = state.lock().unwrap();
                    v.login = None;
                    v.account = None;
                    v.save_login = false;
                    return Err(anyhow!(login_error(&e)));
                }
            };
            let user = logged.steam_id.as_u64();
            anyhow::ensure!(user != 0, "Steam 账号信息无效，请重新登录。");
            {
                let mut v = state.lock().unwrap();
                v.phase = "checking";
                v.account = Some(auth.account.clone());
                v.save_login |= v.login.is_none();
                v.login = login.clone();
            }
            let started = Instant::now();
            let mut link = Connection {
                client,
                announced: None,
            };
            let retry = serve(
                &root,
                &state,
                user,
                &mut link,
                &mut events,
                &mut rx,
                &mut games,
            )
            .await?;
            if !retry {
                break;
            }
            retries = if started.elapsed() > Duration::from_secs(60) {
                1
            } else {
                retries + 1
            };
        }
        Ok(())
    }
    .await;
    if let Err(e) = result {
        let mut v = state.lock().unwrap();
        v.phase = "error";
        v.qr = None;
        v.playing = false;
        v.blocked = false;
        v.owned = None;
        v.progress = None;
        v.error = Some(e.to_string());
    }
}

fn playing_message(run: Option<&Run>, owner: u32) -> CMsgClientGamesPlayed {
    CMsgClientGamesPlayed {
        games_played: run
            .into_iter()
            .map(|r| GamePlayed {
                game_id: Some(APP as u64),
                process_id: Some(r.pid),
                owner_id: Some(owner),
                game_build_id: Some(r.build),
                ..Default::default()
            })
            .collect(),
        client_os_type: Some(os().0 as u32),
        ..Default::default()
    }
}

struct Connection {
    client: SteamClient,
    announced: Option<Run>,
}
impl Connection {
    fn report(&mut self, run: Option<Run>) -> steamwire::Result<()> {
        if self.announced == run {
            return Ok(());
        }
        let owner = self
            .client
            .steam_id()
            .ok_or(steamwire::Error::NotConnected)?
            .account_id();
        self.client.send(ProtoMsg::new(
            EMsg::ClientGamesPlayed,
            playing_message(run.as_ref(), owner),
        ))?;
        self.announced = run;
        Ok(())
    }
}
impl Drop for Connection {
    fn drop(&mut self) {
        if self.client.is_logged_on() {
            let _ = self.report(None);
            let _ = self.client.log_off();
        }
    }
}

fn desired(games: &Games, owned: bool, blocked: bool, previous: Option<&Run>) -> Option<Run> {
    if !owned || blocked {
        return None;
    }
    previous
        .filter(|p| games.values().any(|r| r == *p))
        .or_else(|| games.values().next())
        .cloned()
}

enum Job {
    Checked(Result<depot::Entitlement>),
    Downloaded(Result<String>),
    Minutes(Result<Option<i32>>),
}

// A hash-named directory can survive a damaged or manually edited archive.
// Never give it Steam provenance based on the name alone.
fn verify_existing(dest: &Path, expected: &library::Game) -> Result<bool> {
    let meta = match dest.symlink_metadata() {
        Ok(meta) => meta,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(e) => return Err(e.into()),
    };
    let archive = dest.join("game.love");
    let record = dest.join("game.json");
    anyhow::ensure!(
        meta.is_dir()
            && archive.symlink_metadata()?.is_file()
            && record.symlink_metadata()?.is_file(),
        "invalid game folder"
    );
    let game: library::Game = library::read_json(&record)?;
    let mut hash = Sha256::new();
    std::io::copy(&mut std::fs::File::open(archive)?, &mut hash)?;
    anyhow::ensure!(
        game.id == expected.id
            && game.version == expected.version
            && format!("{:x}", hash.finalize()) == expected.id,
        "invalid local archive"
    );
    Ok(true)
}

async fn install(
    root: &Path,
    client: &SteamClient,
    ent: &depot::Entitlement,
    state: &Shared,
) -> Result<String> {
    let dir = tempfile::Builder::new()
        .prefix("custos-steam-")
        .tempdir()
        .context("无法创建下载目录。")?;
    let path = depot::download(client, ent, dir.path(), |p| {
        let mut v = state.lock().unwrap();
        if v.phase == "downloading" {
            v.progress = Some(p.clamp(0., 1.) * 0.98);
        }
    })
    .await?;
    // Archive verification can take seconds. Do it away from the host and CM
    // workers. Only the verified directory is published to the library.
    let root = root.to_owned();
    let build = ent.build;
    let manifest = ent.manifest;
    let stage = tokio::task::spawn_blocking(move || -> Result<_> {
        let _keep = dir;
        std::fs::create_dir_all(root.join("games"))?;
        let tmp = tempfile::Builder::new()
            .prefix(".steam-")
            .tempdir_in(&root)?;
        std::fs::create_dir(tmp.path().join("games"))?;
        let game = library::import_game(tmp.path(), &path)?;
        let source = Source {
            app: APP,
            depot: depot::MAC,
            build,
            manifest,
            sha256: game.id.clone(),
        };
        let src = tmp.path().join("games").join(&game.id);
        library::atomic_json(&src.join("steam.json"), &source)?;
        Ok((tmp, game, src, source, root))
    })
    .await
    .context("校验 Steam 游戏文件失败。")?
    .context("游戏包校验失败，请检查可用空间并重试。")?;
    let (_tmp, game, src, source, root) = stage;
    let guard = tokio::task::spawn_blocking(move || -> Result<_> {
        let dest = root.join("games").join(&game.id);
        let lock = crate::library_lock(&root).context("暂时无法写入 Custos 游戏库。")?;
        let exists = verify_existing(&dest, &game)
            .context("本机同版本游戏文件校验失败。已保留原文件，请检查游戏库后重试。")?;
        Ok((lock, dest, exists, game.id))
    })
    .await
    .context("无法检查现有游戏文件。")??;
    // No background writer survives cancellation. Only this session can
    // commit an import, with the library locked until the rename completes.
    let (_lock, dest, exists, id) = guard;
    if exists {
        library::atomic_json(&dest.join("steam.json"), &source)
            .context("无法保存 Steam 版本信息。")?;
    } else {
        std::fs::rename(&src, &dest).context("无法将游戏包加入 Custos 游戏库。")?;
    }
    Ok(id)
}

async fn serve(
    root: &Path,
    state: &Shared,
    user: u64,
    link: &mut Connection,
    events: &mut Events,
    rx: &mut mpsc::Receiver<Command>,
    games: &mut watch::Receiver<Games>,
) -> Result<bool> {
    let mut jobs = JoinSet::new();
    let mut verified: Option<depot::Entitlement> = None;
    let mut blocked = false;
    let mut downloading = false;
    let mut read_at = Instant::now() + Duration::from_secs(90);
    let mut check = true;
    let mut pending_refresh = false;
    loop {
        if check {
            let c = link.client.clone();
            jobs.spawn_local(async move { Job::Checked(depot::inspect(&c, user).await) });
            check = false;
        }
        tokio::select! {
            biased;
            event = events.recv() => match event {
                Some(Event::Message(packet)) => match UserCallback::from_packet(&packet) {
                    Some(UserCallback::PlayingSessionState(msg)) => blocked = msg.playing_blocked(),
                    Some(UserCallback::LoggedOff(msg)) => {
                        match EResult(msg.eresult()) {
                            EResult::Invalid | EResult::Fail | EResult::NoConnection
                            | EResult::ServiceUnavailable | EResult::TryAnotherCM => return Ok(true),
                            _ => {
                                let mut v = state.lock().unwrap();
                                v.login = None;
                                v.account = None;
                                v.save_login = false;
                                return Err(anyhow!("Steam 已结束本次会话，请重新扫码登录。"));
                            }
                        }
                    },
                    _ => continue,
                },
                Some(Event::Lagged(_)) | Some(Event::Disconnected { .. }) | None => return Ok(true),
                _ => continue,
            },
            command = rx.recv() => match command {
                None => return Ok(false),
                Some(Command::Refresh) => {
                    if jobs.is_empty() {
                        check = true;
                    } else {
                        pending_refresh = true;
                    }
                },
                Some(Command::Download) => {
                    let Some(ent) = verified.clone().filter(|e| e.owned) else { continue };
                    let client = link.client.clone();
                    let state = state.clone();
                    let root = root.to_owned();
                    downloading = true;
                    jobs.spawn_local(async move {
                        Job::Downloaded(install(&root, &client, &ent, &state).await)
                    });
                },
                Some(Command::Cancel) if downloading => {
                    jobs.shutdown().await;
                    downloading = false;
                    let mut v = state.lock().unwrap();
                    v.phase = "ready";
                    v.progress = None;
                    v.error = None;
                },
                Some(Command::Cancel) => {}
            },
            change = games.changed() => {
                if change.is_err() {
                    return Ok(false);
                }
            },
            Some(done) = jobs.join_next(), if !jobs.is_empty() => {
                match done.context("Steam 后台任务中断，请重试。")? {
                    Job::Checked(result) => {
                        let ent = result?;
                        let mut v = state.lock().unwrap();
                        v.phase = "ready";
                        v.owned = Some(ent.owned);
                        v.minutes = ent.owned.then_some(ent.minutes);
                        v.build = ent.owned.then_some(ent.build);
                        v.error = None;
                        verified = Some(ent);
                    },
                    Job::Downloaded(result) => {
                        downloading = false;
                        let mut v = state.lock().unwrap();
                        v.phase = "ready";
                        v.progress = None;
                        match result {
                            Ok(id) => {
                                v.game = Some(id);
                                v.error = None;
                            },
                            Err(e) => v.error = Some(e.to_string()),
                        }
                    },
                    Job::Minutes(Ok(Some(minutes))) => {
                        state.lock().unwrap().minutes = Some(minutes);
                    },
                    Job::Minutes(Ok(None)) => {
                        return Err(anyhow!("Steam 未确认当前账号仍持有 Balatro，请重新验证。"));
                    },
                    Job::Minutes(Err(_)) => {
                        // A temporary failure to read the counter must not
                        // disconnect an active download or a live game.
                        read_at = Instant::now() + Duration::from_secs(30);
                    }
                }
                if pending_refresh && jobs.is_empty() {
                    pending_refresh = false;
                    check = true;
                }
            },
            _ = sleep_until(read_at), if jobs.is_empty() && verified.as_ref().is_some_and(|e| e.owned) => {
                let c = link.client.clone();
                jobs.spawn_local(async move { Job::Minutes(depot::minutes(&c, user).await) });
                read_at = Instant::now() + Duration::from_secs(90);
            },
        }
        let target = desired(
            &games.borrow(),
            verified.as_ref().is_some_and(|e| e.owned),
            blocked,
            link.announced.as_ref(),
        );
        if target.is_none() && link.announced.is_some() {
            read_at = Instant::now() + Duration::from_secs(4);
        }
        if link.report(target).is_err() {
            return Ok(true);
        }
        let mut v = state.lock().unwrap();
        v.blocked = blocked;
        v.playing = link.announced.is_some();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn duplicate_requires_a_complete_matching_archive() {
        let root = tempfile::tempdir().unwrap();
        let dest = root.path().join("version");
        let expected = library::Game {
            id: format!("{:x}", Sha256::digest(b"original")),
            version: "example".into(),
        };
        assert!(!verify_existing(&dest, &expected).unwrap());
        std::fs::create_dir(&dest).unwrap();
        library::atomic_json(&dest.join("game.json"), &expected).unwrap();
        assert!(verify_existing(&dest, &expected).is_err());
        std::fs::write(dest.join("game.love"), b"original").unwrap();
        assert!(verify_existing(&dest, &expected).unwrap());
        std::fs::write(dest.join("game.love"), b"modified").unwrap();
        assert!(verify_existing(&dest, &expected).is_err());
        assert!(!dest.join("steam.json").exists());
    }
    #[test]
    fn presence_requires_ownership_foreground_and_no_remote_game() {
        let mut games = Games::new();
        assert_eq!(desired(&games, true, false, None), None);
        let a = Run { pid: 11, build: 9 };
        let b = Run { pid: 12, build: 10 };
        games.insert("b".into(), b.clone());
        assert_eq!(desired(&games, false, false, None), None);
        assert_eq!(desired(&games, true, true, None), None);
        assert_eq!(desired(&games, true, false, None), Some(b.clone()));
        games.insert("a".into(), a.clone());
        assert_eq!(desired(&games, true, false, Some(&b)), Some(b.clone()));
        assert_eq!(desired(&games, true, true, Some(&b)), None);
        games.remove("b");
        let next = desired(&games, true, false, Some(&b));
        assert_eq!(next, Some(a.clone()));
        let msg = playing_message(next.as_ref(), 5);
        assert_eq!(msg.games_played.len(), 1);
        let game = &msg.games_played[0];
        assert_eq!(
            (
                game.game_id(),
                game.process_id(),
                game.owner_id(),
                game.game_build_id()
            ),
            (APP as u64, 11, 5, 9)
        );
        games.clear();
        assert_eq!(desired(&games, true, false, Some(&a)), None);
        assert!(playing_message(None, 5).games_played.is_empty());
    }
    #[tokio::test]
    #[ignore = "manual network test against Steam, does not scan or log in"]
    async fn steam_qr_handshake() {
        let (client, _events) = connect().await.expect("Steam CM connection");
        let view =
            std::sync::Arc::new(std::sync::Mutex::new(super::super::View::new("connecting")));
        let result = timeout(Duration::from_secs(35), async {
            tokio::select! {
                response = qr(&client, &view) => {
                    Err(response.err().unwrap_or_else(|| anyhow!("unexpected login")))
                },
                _ = async {
                    while view.lock().unwrap().phase != "qr" {
                        sleep(Duration::from_millis(100)).await;
                    }
                } => Ok(())
            }
        })
        .await
        .unwrap();
        client.disconnect();
        result.unwrap();
    }
}
