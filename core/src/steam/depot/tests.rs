use super::*;
use steamwire::{cdn::FileData, protos::steam::c_player_get_owned_games_response::Game};

#[test]
fn ownership_excludes_other_games_and_family_licenses() {
    let mut reply = CPlayerGetOwnedGamesResponse::default();
    assert!(owned_minutes(&reply).is_err());
    reply.game_count = Some(1);
    assert!(owned_minutes(&reply).is_err());
    reply.game_count = Some(0);
    assert_eq!(owned_minutes(&reply).unwrap(), None);
    reply.game_count = None;
    reply.games = vec![
        Game {
            appid: Some(480),
            playtime_forever: Some(999),
            ..Default::default()
        },
        Game {
            appid: Some(APP as i32),
            family_shared: Some(true),
            ..Default::default()
        },
    ];
    let mut unrelated = reply.clone();
    unrelated.games.pop();
    assert!(owned_minutes(&unrelated).is_err());
    assert_eq!(owned_minutes(&reply).unwrap(), None);
    reply.games[1].family_shared = None;
    assert_eq!(owned_minutes(&reply).unwrap(), Some(0));
    reply.games[1].playtime_forever = Some(60);
    reply.games[1].playtime_disconnected = Some(23);
    assert_eq!(owned_minutes(&reply).unwrap(), Some(60));
}

#[test]
fn ownership_ticket_requires_success_and_the_correct_app() {
    let mut ticket = CMsgClientGetAppOwnershipTicketResponse {
        app_id: Some(APP),
        ticket: Some(vec![1, 2]),
        ..Default::default()
    };
    assert!(validate_ticket(&ticket).is_err());
    ticket.eresult = Some(EResult::AccessDenied.0 as u32);
    assert!(validate_ticket(&ticket).is_err());
    ticket.eresult = Some(EResult::OK.0 as u32);
    validate_ticket(&ticket).unwrap();
    ticket.app_id = Some(480);
    assert!(validate_ticket(&ticket).is_err());
    ticket.app_id = Some(APP);
    ticket.ticket = Some(vec![]);
    assert!(validate_ticket(&ticket).is_err());
}

#[test]
fn transient_failures_do_not_claim_ownership_is_missing_or_leak_details() {
    let denied = depot_permission_error(steamwire::Error::Steam(EResult::AccessDenied));
    let timeout = depot_permission_error(steamwire::Error::Timeout);
    let other = depot_permission_error(steamwire::Error::Other("sensitive".into()));
    assert_ne!(timeout.to_string(), denied.to_string());
    assert_eq!(other.to_string(), timeout.to_string());
    assert!(!format!("{other:#}").contains("sensitive"));
}

#[test]
fn public_mac_version_uses_current_build_and_full_width_manifest() {
    let product = |manifest: &str| {
        let text = r#""appinfo" {
            "depots" {
                "branches" { "public" { "buildid" "414" } }
                "2379781" { "manifests" { "public" "123" } }
                "2379782" { "manifests" { "beta" "987" "public" REPLACE } }
            }
        }"#
        .replace("REPLACE", manifest);
        KeyValue::parse_text(&text).unwrap()
    };
    let current = product(r#"{ "gid" "18446744073709551614" }"#);
    assert_eq!(public_version(&current).unwrap(), (414, u64::MAX - 1));
    assert_eq!(public_version(&product("\"555\"")).unwrap(), (414, 555));
    assert!(public_version(&product("\"0\"")).is_err());
    assert!(public_version(&product("\"bad\"")).is_err());
}

#[test]
fn only_send_cdn_tokens_to_the_scoped_https_host() {
    let mut server = CContentServerDirectoryServerInfo {
        host: Some("cache123.steamcontent.com".into()),
        allowed_app_ids: vec![480],
        https_support: Some("optional".into()),
        ..Default::default()
    };
    assert!(endpoint(&server).is_none());
    server.allowed_app_ids.push(APP);
    let edge = endpoint(&server).unwrap();
    assert!(edge.is_https());
    assert_eq!(edge.port, 443);
    server.https_support = Some("unavailable".into());
    assert!(endpoint(&server).is_none());
    server.https_support = Some("mandatory".into());
    assert!(endpoint(&server).is_some());
    for host in [
        "cache.steamcontent.com.invalid",
        "bad/path.steamcontent.com",
        "user@cache.steamcontent.com",
        "127.0.0.1",
        "notsteamcontent.com",
    ] {
        server.vhost = Some(host.into());
        assert!(endpoint(&server).is_none());
    }
    for fragment in ["?auth=sample", "&auth=sample", "auth=sample", "sample"] {
        assert_eq!(query_token(fragment).as_deref(), Some("auth=sample"));
    }
    assert!(query_token("").is_none());
}

fn fixture() -> DepotManifest {
    let mut m = DepotManifest::default();
    m.files.push(FileData {
        file_name: ARCHIVE.to_owned(),
        file_hash: Sha1::digest(b"firstnext").to_vec(),
        total_size: 9,
        chunks: vec![
            ChunkData {
                offset: 0,
                compressed_length: 7,
                uncompressed_length: 5,
                chunk_id: Sha1::digest(b"first").to_vec(),
                ..Default::default()
            },
            ChunkData {
                offset: 5,
                compressed_length: 6,
                uncompressed_length: 4,
                chunk_id: Sha1::digest(b"next").to_vec(),
                ..Default::default()
            },
        ],
        ..Default::default()
    });
    m
}

#[test]
fn ambiguous_unsafe_or_truncated_archive_is_rejected() {
    let mut m = fixture();
    m.files.push(m.files[0].clone());
    assert!(archive_plan(&m).is_err());
    m.files.remove(1);
    m.files[0].file_name = "../Balatro.love".into();
    assert!(archive_plan(&m).is_err());
    m.files[0].file_name = ARCHIVE.into();
    m.files[0].link_target = Some("another".into());
    assert!(archive_plan(&m).is_err());
    m.files[0].link_target = None;
    m.files[0].chunks[1].offset = 4;
    assert!(archive_plan(&m).is_err());
    m.files[0].chunks.pop();
    assert!(archive_plan(&m).is_err());
}

struct LocalChunks {
    corrupt: bool,
}

impl ChunkSource for LocalChunks {
    async fn chunk(&self, c: &ChunkData) -> steamwire::Result<Vec<u8>> {
        match (c.offset, self.corrupt) {
            (0, _) => Ok(b"first".to_vec()),
            (5, false) => Ok(b"next".to_vec()),
            _ => Ok(b"nope".to_vec()),
        }
    }
}

#[tokio::test]
async fn windows_depot_paths_select_only_the_exact_mac_archive() {
    let mut manifest = fixture();
    manifest.files[0].file_name = r"Balatro.app\Contents\Resources\Balatro.love".into();
    let temp = tempfile::tempdir().unwrap();
    write_archive(
        LocalChunks { corrupt: false },
        &manifest,
        temp.path(),
        |_| {},
    )
    .await
    .unwrap();
    let archive = temp.path().join(PathBuf::from_iter(ARCHIVE.split('/')));
    assert_eq!(std::fs::read(archive).unwrap(), b"firstnext");
    manifest.files.push(fixture().files.remove(0));
    assert!(archive_plan(&manifest).is_err());
    manifest.files.pop();
    for name in [
        r"..\Balatro.app\Contents\Resources\Balatro.love",
        r"C:\Balatro.app\Contents\Resources\Balatro.love",
        r"Balatro.app\Contents\Resources\.\Balatro.love",
        r"Other\Balatro.love",
    ] {
        manifest.files[0].file_name = name.into();
        assert!(archive_plan(&manifest).is_err());
    }
}

#[tokio::test]
async fn only_publish_the_requested_archive_after_verification() {
    let temp = tempfile::tempdir().unwrap();
    let mut manifest = fixture();
    manifest.files.push(FileData {
        file_name: "Other".into(),
        ..Default::default()
    });
    let path = temp.path().join(ARCHIVE);
    write_archive(
        LocalChunks { corrupt: true },
        &manifest,
        temp.path(),
        |_| {},
    )
    .await
    .unwrap_err();
    assert!(!path.exists());
    let last = std::cell::Cell::new(0.);
    write_archive(
        LocalChunks { corrupt: false },
        &manifest,
        temp.path(),
        |p| {
            assert!(p > last.get() && p < 1.);
            last.set(p);
        },
    )
    .await
    .unwrap();
    assert_eq!(last.get(), 0.99);
    assert_eq!(std::fs::read(path).unwrap(), b"firstnext");
    assert!(!temp.path().join("Other").exists());
}

#[tokio::test]
async fn refusal_refreshes_once_and_preserves_verified_chunks() {
    struct RefuseOnce<'a>(&'a AtomicUsize);
    impl ChunkSource for RefuseOnce<'_> {
        async fn chunk(&self, chunk: &ChunkData) -> steamwire::Result<Vec<u8>> {
            if self.0.fetch_add(1, Ordering::Relaxed) == 1 {
                return Err(steamwire::Error::HttpStatus(403));
            }
            LocalChunks { corrupt: false }.chunk(chunk).await
        }
    }
    let temp = tempfile::tempdir().unwrap();
    let manifest = fixture();
    let calls = AtomicUsize::new(0);
    with_auth_refresh(async || {
        write_archive(RefuseOnce(&calls), &manifest, temp.path(), |_| {}).await
    })
    .await
    .unwrap();
    assert_eq!(calls.load(Ordering::Relaxed), 3);
    assert_eq!(
        std::fs::read(temp.path().join(ARCHIVE)).unwrap(),
        b"firstnext"
    );
    let mut attempts = 0;
    with_auth_refresh(async || {
        attempts += 1;
        Err(CdnRefused.into())
    })
    .await
    .unwrap_err();
    assert_eq!(attempts, 2);
    attempts = 0;
    with_auth_refresh(async || {
        attempts += 1;
        Err(anyhow!("not an authorization error"))
    })
    .await
    .unwrap_err();
    assert_eq!(attempts, 1);
}
