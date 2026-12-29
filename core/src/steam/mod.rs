//! One account per host process. All network I/O lives on the Rust runtime.
//! A replaced session owns its own state, so a late response cannot update a new login.
mod depot;
mod session;

use crate::{field, identifier, library, Instance};
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
    sync::{Arc, Mutex, OnceLock},
};
use tokio::sync::{mpsc, oneshot, watch};

const APP: u32 = 2379780;

#[derive(Clone, Serialize, Deserialize)]
struct Credential {
    account: String,
    token: String,
    login_id: u32,
}

#[derive(Serialize)]
struct View {
    phase: &'static str,
    qr: Option<String>,
    account: Option<String>,
    owned: Option<bool>,
    minutes: Option<i32>,
    build: Option<u32>,
    progress: Option<f64>,
    game: Option<String>,
    error: Option<String>,
    playing: bool,
    blocked: bool,
    #[serde(skip)]
    login: Option<Credential>,
    #[serde(skip)]
    save_login: bool,
}

impl View {
    fn new(phase: &'static str) -> Self {
        Self {
            phase,
            qr: None,
            account: None,
            owned: None,
            minutes: None,
            build: None,
            progress: None,
            game: None,
            error: None,
            playing: false,
            blocked: false,
            login: None,
            save_login: false,
        }
    }

    fn snapshot(&mut self, take_login: bool) -> Result<Value> {
        let mut value = serde_json::to_value(&*self)?;
        if take_login && self.save_login {
            if let Some(c) = &self.login {
                value["credential"] = Value::String(serde_json::to_string(c)?);
            }
            self.save_login = false;
        }
        Ok(value)
    }
}

type Shared = Arc<Mutex<View>>;
type Games = BTreeMap<String, Run>;
#[derive(Clone, PartialEq, Eq, Debug)]
struct Run {
    pid: u32,
    build: u32,
}

enum Command {
    Refresh,
    Download,
    Cancel,
}
struct Session {
    root: PathBuf,
    state: Shared,
    control: mpsc::Sender<Command>,
    // Dropping the sender cancels the QR, any download, and the connection.
    _cancel: oneshot::Sender<()>,
}

struct Host {
    session: Option<Session>,
    games: watch::Sender<Games>,
}

impl Host {
    fn new() -> Self {
        Self {
            session: None,
            games: watch::channel(Games::new()).0,
        }
    }
    fn forget_session(&mut self) {
        self.session = None;
        // A new sign-in must never inherit another account's live instances.
        // A reconnect with the existing credential keeps the current channel.
        self.games = watch::channel(Games::new()).0;
    }
    fn start(&mut self, root: &Path, login: Option<Credential>) -> Result<()> {
        let mut view = View::new("connecting");
        view.login = login;
        let state = Arc::new(Mutex::new(view));
        let (control, rx) = mpsc::channel(8);
        let (cancel, mut closed) = oneshot::channel();
        let games = self.games.subscribe();
        let worker_root = root.to_owned();
        let worker_state = state.clone();
        // steamwire streams borrow the CDN client across await points. Keep
        // them on one thread, including during cancellation and reconnect.
        std::thread::Builder::new()
            .name("custos-steam".into())
            .spawn(move || {
                let Ok(rt) = tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                else {
                    let mut v = worker_state.lock().unwrap();
                    v.phase = "error";
                    v.error = Some("无法启动 Steam 服务。".into());
                    return;
                };
                let local = tokio::task::LocalSet::new();
                local.block_on(&rt, async move {
                    tokio::select! {
                        biased;
                        _ = &mut closed => {},
                        _ = session::run(worker_root, worker_state, rx, games) => {}
                    }
                    // Drop the connection first, then let its outbound writer
                    // flush the empty games list and logout before shutdown.
                    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
                });
                rt.shutdown_background();
            })
            .context("无法启动 Steam 会话。")?;
        self.session = Some(Session {
            root: root.to_owned(),
            state,
            control,
            _cancel: cancel,
        });
        Ok(())
    }

    fn handle(&mut self, root: &Path, op: &str, q: &Value) -> Result<Value> {
        if let Some(session) = &self.session {
            ensure!(session.root == root, "Steam 会话属于另一游戏库。");
        }
        match op {
            "steam_status" => {}
            "steam_logout" => self.forget_session(),
            "steam_restore" | "steam_login" => {
                let saved = if op == "steam_restore" {
                    let value = field(q, "credential")?;
                    ensure!(value.len() <= 32768, "请重新扫码登录。");
                    let saved: Credential = serde_json::from_str(value)
                        .map_err(|_| anyhow::anyhow!("请重新扫码登录。"))?;
                    ensure!(
                        !saved.account.is_empty() && !saved.token.is_empty(),
                        "请重新扫码登录。"
                    );
                    Some(saved)
                } else {
                    None
                };
                if let Some(session) = &self.session {
                    ensure!(
                        session.state.lock().unwrap().phase == "error",
                        "请先退出当前 Steam 账号。"
                    );
                }
                self.forget_session();
                self.start(root, saved)?;
            }
            "steam_play" => {
                let id = identifier(q, "id")?;
                let active = q["active"].as_bool().context("missing active")?;
                if active {
                    if self.session.is_none() {
                        return Ok(json!(false));
                    }
                    let game = identifier(q, "game")?;
                    let pid = match q.get("pid") {
                        None => std::process::id(),
                        Some(n) => n
                            .as_u64()
                            .and_then(|v| u32::try_from(v).ok())
                            .filter(|&v| v > 0)
                            .context("invalid pid")?,
                    };
                    let Some(build) = trusted_build(root, &id, &game) else {
                        if let Some(session) = &self.session {
                            session.state.lock().unwrap().error = Some(
                                "当前游戏文件还未与 Steam 版本匹配。请从 Steam 下载后再同步时长。"
                                    .into(),
                            );
                        }
                        return Ok(json!(false));
                    };
                    self.games.send_if_modified(|games| {
                        let run = Run { pid, build };
                        games.insert(id, run.clone()).as_ref() != Some(&run)
                    });
                } else {
                    self.games
                        .send_if_modified(|games| games.remove(&id).is_some());
                }
                return Ok(json!(true));
            }
            "steam_cancel" | "steam_refresh" | "steam_download" => {
                let Some(s) = &self.session else {
                    return View::new("signed_out").snapshot(false);
                };
                let mut v = s.state.lock().unwrap();
                match (op, v.phase) {
                    ("steam_cancel", "downloading") => s.control.try_send(Command::Cancel).ok(),
                    ("steam_cancel", "checking" | "qr" | "connecting" | "reconnecting") => {
                        drop(v);
                        self.forget_session();
                        return View::new("signed_out").snapshot(false);
                    }
                    ("steam_refresh", "error") => {
                        let saved = v.login.clone().context("请重新扫码登录。")?;
                        drop(v);
                        self.start(root, Some(saved))?;
                        Some(())
                    }
                    ("steam_refresh", "ready") => {
                        s.control
                            .try_send(Command::Refresh)
                            .context("Steam 会话不可用，请重新登录。")?;
                        v.phase = "checking";
                        v.error = None;
                        Some(())
                    }
                    ("steam_download", "ready") if v.owned == Some(true) => {
                        s.control
                            .try_send(Command::Download)
                            .context("Steam 会话不可用，请重新登录。")?;
                        v.progress = Some(0.);
                        v.game = None;
                        v.phase = "downloading";
                        v.error = None;
                        Some(())
                    }
                    ("steam_download", _) => {
                        bail!("请先登录拥有 Balatro 的 Steam 账号并完成验证。")
                    }
                    _ => Some(()),
                };
            }
            _ => bail!("unknown Steam operation"),
        }
        if let Some(s) = &self.session {
            s.state.lock().unwrap().snapshot(op == "steam_status")
        } else {
            View::new("signed_out").snapshot(false)
        }
    }
}

pub(super) fn request(root: &Path, op: &str, q: &Value) -> Result<Value> {
    static HOST: OnceLock<Mutex<Host>> = OnceLock::new();
    HOST.get_or_init(|| Mutex::new(Host::new()))
        .lock()
        .unwrap()
        .handle(root, op, q)
}

#[derive(Serialize, Deserialize)]
struct Source {
    app: u32,
    depot: u32,
    build: u32,
    manifest: u64,
    sha256: String,
}

// Provenance identifies a *build*, never the account entitlement. Offline play
// and importing older files remain available regardless of login state.
fn trusted_build(root: &Path, id: &str, game: &str) -> Option<u32> {
    let inst: Instance =
        library::read_json(&root.join("instances").join(id).join("instance.json")).ok()?;
    if inst.id != id || inst.game != game {
        return None;
    }
    let dir = root.join("games").join(game);
    if !dir.join("game.love").is_file() {
        return None;
    }
    if let Ok(s) = library::read_json::<Source>(&dir.join("steam.json")) {
        if s.app == APP
            && s.depot == depot::MAC
            && s.manifest != 0
            && s.build != 0
            && s.sha256 == game
        {
            return Some(s.build);
        }
    }
    // The original Mac archive, checked against the local Steam depot manifest.
    (game == "48c7a0791796a969d2cd0891ebdc9922b2988eb5aaad8ad7a72775a02772e24e").then_some(17459173)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn credential_only_crosses_bridge_once_and_never_in_normal_state() {
        let mut v = View::new("checking");
        v.login = Some(Credential {
            account: "example".into(),
            token: "secret-fixture".into(),
            login_id: 15,
        });
        v.save_login = true;
        assert!(!v
            .snapshot(false)
            .unwrap()
            .to_string()
            .contains("secret-fixture"));
        assert!(v.snapshot(true).unwrap()["credential"]
            .as_str()
            .unwrap()
            .contains("secret-fixture"));
        assert!(v.snapshot(true).unwrap().get("credential").is_none());
        assert!(!serde_json::to_string(&v)
            .unwrap()
            .contains("secret-fixture"));
    }

    #[test]
    fn logout_isolates_old_and_new_instance_events() {
        let dir = tempfile::tempdir().unwrap();
        let mut host = Host::new();
        let old = host.games.subscribe();
        host.games.send_modify(|list| {
            list.insert("a".into(), Run { pid: 5, build: 1 });
        });
        let response = host.handle(dir.path(), "steam_logout", &json!({})).unwrap();
        assert_eq!(response["phase"], "signed_out");
        assert!(host.games.borrow().is_empty());
        host.games.send_modify(|list| {
            list.insert("b".into(), Run { pid: 6, build: 2 });
        });
        assert!(!old.borrow().contains_key("b"));
        assert!(old.has_changed().is_err());
    }

    #[test]
    fn offline_host_denies_download_play_and_malformed_restore() {
        let dir = tempfile::tempdir().unwrap();
        let mut h = Host::new();
        assert_ne!(
            h.handle(dir.path(), "steam_download", &json!({})).unwrap()["phase"],
            "downloading"
        );
        assert_eq!(
            h.handle(dir.path(), "steam_play", &json!({"id":"a","active":true}))
                .unwrap(),
            false
        );
        let e = h
            .handle(
                dir.path(),
                "steam_restore",
                &json!({"credential":"sentinel-not-json"}),
            )
            .unwrap_err();
        assert!(!e.to_string().contains("sentinel"));
        assert!(h.games.borrow().is_empty());
        assert!(h.session.is_none());
    }

    #[test]
    fn provenance_must_match_the_launched_instance() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let game = "ac".repeat(32);
        let folder = root.join("games").join(&game);
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::create_dir_all(root.join("instances/a")).unwrap();
        std::fs::write(folder.join("game.love"), b"synthetic").unwrap();
        library::atomic_json(
            &root.join("instances/a/instance.json"),
            &json!({"id":"a","name":"a","game":game,"mods":{}}),
        )
        .unwrap();
        assert!(trusted_build(root, "a", &game).is_none());
        let mut src = Source {
            app: APP,
            depot: depot::MAC,
            build: 1,
            manifest: 2,
            sha256: "bogus".into(),
        };
        library::atomic_json(&folder.join("steam.json"), &src).unwrap();
        assert!(trusted_build(root, "a", &game).is_none());
        src.sha256 = game.clone();
        library::atomic_json(&folder.join("steam.json"), &src).unwrap();
        assert_eq!(trusted_build(root, "a", &game), Some(1));
        assert!(trusted_build(root, "a", "bogus").is_none());
        assert!(trusted_build(root, "b", &game).is_none());
    }
}
