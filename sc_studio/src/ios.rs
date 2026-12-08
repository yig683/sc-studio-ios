//! iOS C-FFI köprüsü ve arka plan HTTP sunucusu yaşam döngüsü.

use crate::accounts::Identity;
use crate::cookies::{has_login_cookie, CookieRec};
use crate::state::AppState;
use crate::ui::{UiEvent, UiSender};
use anyhow::{anyhow, Result};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct IosCallbacks {
    pub on_ui_event: Option<extern "C" fn(*const c_char)>,
    pub on_open_folder: Option<extern "C" fn(*const c_char)>,
    pub on_share_file: Option<extern "C" fn(*const c_char)>,
    pub on_open_external_url: Option<extern "C" fn(*const c_char)>,
    pub on_track_saved: Option<extern "C" fn(*const c_char, *const c_char, *const c_char)>,
    pub on_decode_to_wav: Option<extern "C" fn(*const c_char, *const c_char, f64) -> i32>,
}

static CALLBACKS: OnceLock<IosCallbacks> = OnceLock::new();
static APP_STATE: OnceLock<Arc<AppState>> = OnceLock::new();

fn cstr_to_string(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr).to_string_lossy().into_owned() }
}

fn to_cstring(s: &str) -> CString {
    CString::new(s.replace('\0', "")).unwrap_or_else(|_| CString::new("").unwrap())
}

fn string_to_cptr(s: &str) -> *mut c_char {
    to_cstring(s).into_raw()
}

pub fn emit_ui_event(event: UiEvent) -> std::result::Result<(), String> {
    let Some(cb) = CALLBACKS.get().and_then(|c| c.on_ui_event) else {
        return Err("iOS arayüz geri çağrısı henüz hazır değil".to_string());
    };
    let payload = to_cstring(&event.to_json_value().to_string());
    cb(payload.as_ptr());
    Ok(())
}

pub fn notify_track_saved(path: &Path, title: &str, artist: &str) {
    if let Some(cb) = CALLBACKS.get().and_then(|c| c.on_track_saved) {
        let p = to_cstring(&path.to_string_lossy());
        let t = to_cstring(title);
        let a = to_cstring(artist);
        cb(p.as_ptr(), t.as_ptr(), a.as_ptr());
    }
}

pub fn open_folder(path: &Path) {
    if let Some(cb) = CALLBACKS.get().and_then(|c| c.on_open_folder) {
        let p = to_cstring(&path.to_string_lossy());
        cb(p.as_ptr());
    }
}

pub fn share_file(path: &Path) {
    if let Some(cb) = CALLBACKS.get().and_then(|c| c.on_share_file) {
        let p = to_cstring(&path.to_string_lossy());
        cb(p.as_ptr());
    }
}

pub fn open_external_url(url: &str) {
    if let Some(cb) = CALLBACKS.get().and_then(|c| c.on_open_external_url) {
        let u = to_cstring(url);
        cb(u.as_ptr());
    }
}

pub fn decode_to_wav_native(input_path: &Path, wav_path: &Path, max_secs: f64) -> Result<()> {
    let Some(cb) = CALLBACKS.get().and_then(|c| c.on_decode_to_wav) else {
        return Err(anyhow!("iOS AVAssetReader geri çağrısı hazır değil"));
    };
    let inp = to_cstring(&input_path.to_string_lossy());
    let out = to_cstring(&wav_path.to_string_lossy());
    let code = cb(inp.as_ptr(), out.as_ptr(), max_secs);
    if code == 0 && wav_path.is_file() {
        Ok(())
    } else {
        Err(anyhow!("AVAssetReader ses çözme hatası (kod: {code})"))
    }
}

fn start_server(state: Arc<AppState>) -> std::io::Result<u16> {
    let (tx, rx) = std::sync::mpsc::channel::<std::io::Result<u16>>();

    std::thread::Builder::new()
        .name("scs-http".into())
        .spawn(move || {
            let runtime = match tokio::runtime::Builder::new_multi_thread()
                .worker_threads(4)
                .enable_all()
                .build()
            {
                Ok(rt) => rt,
                Err(e) => {
                    let _ = tx.send(Err(e));
                    return;
                }
            };

            runtime.block_on(async move {
                let listener = match tokio::net::TcpListener::bind(("127.0.0.1", 0)).await {
                    Ok(l) => l,
                    Err(e) => {
                        let _ = tx.send(Err(e));
                        return;
                    }
                };
                let port = match listener.local_addr() {
                    Ok(addr) => addr.port(),
                    Err(e) => {
                        let _ = tx.send(Err(e));
                        return;
                    }
                };
                *state.port.write().await = port;
                let _ = tx.send(Ok(port));

                let router = crate::api::router(Arc::clone(&state));
                if let Err(e) = axum::serve(listener, router).await {
                    eprintln!("Sunucu hatası: {e}");
                }
            });
        })?;

    rx.recv()
        .unwrap_or_else(|_| Err(std::io::Error::other("sunucu thread'i kapandı")))
}

// ============================================================ C FFI GİRİŞLERİ

#[no_mangle]
pub extern "C" fn scs_ios_set_callbacks(cbs: IosCallbacks) {
    let _ = CALLBACKS.set(cbs);
}

#[no_mangle]
pub extern "C" fn scs_ios_start_server(
    data_dir: *const c_char,
    music_dir: *const c_char,
    downloads_dir: *const c_char,
) -> i32 {
    if let Some(existing) = APP_STATE.get() {
        let port = *existing.port.blocking_read();
        if port > 0 {
            return port as i32;
        }
    }

    let data_path = PathBuf::from(cstr_to_string(data_dir));
    let music_path = PathBuf::from(cstr_to_string(music_dir));
    let downloads_path = PathBuf::from(cstr_to_string(downloads_dir));
    crate::paths::init_ios_paths(data_path, music_path, downloads_path);

    if let Err(e) = crate::paths::bootstrap() {
        eprintln!("bootstrap hatası: {e}");
        return -1;
    }

    let cfg = crate::config::load();
    let _ = crate::download::cleanup_stale_parts(&cfg.target_dir());
    crate::paths::cleanup_preview_cache();

    let state = match AppState::new(cfg) {
        Ok(s) => Arc::new(s),
        Err(e) => {
            eprintln!("AppState oluşturulamadı: {e}");
            return -1;
        }
    };

    if let Ok(mut slot) = state.ui_tx.lock() {
        *slot = Some(UiSender::new());
    }

    let port = match start_server(Arc::clone(&state)) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("Sunucu başlatılamadı: {e}");
            return -1;
        }
    };

    let _ = APP_STATE.set(state);
    port as i32
}

#[no_mangle]
pub extern "C" fn scs_ios_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe {
            let _ = CString::from_raw(ptr);
        }
    }
}

#[no_mangle]
pub extern "C" fn scs_ios_get_sc_bridge_js() -> *mut c_char {
    string_to_cptr(crate::ui::SC_BRIDGE_JS)
}

#[no_mangle]
pub extern "C" fn scs_ios_handle_sc_ipc(page: *const c_char, body: *const c_char) {
    let Some(state) = APP_STATE.get() else {
        return;
    };
    let page_s = cstr_to_string(page);
    let body_s = cstr_to_string(body);
    crate::ui::handle_ipc(state, &page_s, &body_s);
}

#[no_mangle]
pub extern "C" fn scs_ios_update_browser_state(open: bool, url: *const c_char) {
    use std::sync::atomic::Ordering;
    let Some(state) = APP_STATE.get() else {
        return;
    };
    state.browser_open.store(open, Ordering::Relaxed);
    let url_s = cstr_to_string(url);
    if let Ok(mut slot) = state.browser_url.lock() {
        *slot = url_s;
    }
}

#[no_mangle]
pub extern "C" fn scs_ios_cancel_pending_login() {
    use std::sync::atomic::Ordering;
    if let Some(state) = APP_STATE.get() {
        state.login_pending.store(false, Ordering::SeqCst);
    }
}

#[no_mangle]
pub extern "C" fn scs_ios_save_account_cookies(
    user_id: *const c_char,
    username: *const c_char,
    avatar_url: *const c_char,
    permalink_url: *const c_char,
    cookies_json: *const c_char,
) {
    let id = Identity {
        user_id: cstr_to_string(user_id),
        username: cstr_to_string(username),
        avatar_url: cstr_to_string(avatar_url),
        permalink_url: cstr_to_string(permalink_url),
    };
    if !id.is_valid() {
        return;
    }
    let json_s = cstr_to_string(cookies_json);
    let recs: Vec<CookieRec> = serde_json::from_str(&json_s).unwrap_or_default();
    if has_login_cookie(&recs) {
        crate::accounts::upsert_session(&id, None, Some(&recs));
    } else {
        crate::accounts::upsert_session(&id, None, None);
    }
}

#[no_mangle]
pub extern "C" fn scs_ios_load_account_session(user_id: *const c_char) -> *mut c_char {
    let uid = cstr_to_string(user_id);
    let entry = crate::accounts::get(&uid);
    let cookies = crate::accounts::load_cookies(&uid).unwrap_or_default();
    let token = crate::accounts::token_for(&uid).unwrap_or_default();
    let payload = serde_json::json!({
        "found": entry.is_some(),
        "cookies": cookies,
        "token": token,
    })
    .to_string();
    string_to_cptr(&payload)
}

#[no_mangle]
pub extern "C" fn scs_ios_load_current_account_session() -> *mut c_char {
    let auth = APP_STATE
        .get()
        .map(|s| s.auth.blocking_read().clone())
        .unwrap_or_default();
    let payload = if auth.is_signed_in() && !auth.user_id.is_empty() {
        let cookies = crate::accounts::load_cookies(&auth.user_id).unwrap_or_default();
        let token = crate::accounts::token_for(&auth.user_id).unwrap_or_default();
        serde_json::json!({
            "signed_in": true,
            "user_id": auth.user_id,
            "cookies": cookies,
            "token": token,
            "access_token": auth.access_token,
        })
        .to_string()
    } else {
        serde_json::json!({ "signed_in": false }).to_string()
    };
    string_to_cptr(&payload)
}

#[no_mangle]
pub extern "C" fn scs_ios_apply_account_auth(user_id: *const c_char) -> bool {
    use std::sync::atomic::Ordering;
    let Some(state) = APP_STATE.get() else {
        return false;
    };
    let uid = cstr_to_string(user_id);
    let Some(entry) = crate::accounts::get(&uid) else {
        return false;
    };
    let auth = Identity::from(&entry).to_auth();
    let _ = crate::auth::save(&auth);
    *state.auth.blocking_write() = auth;
    state.login_pending.store(false, Ordering::SeqCst);
    true
}

#[no_mangle]
pub extern "C" fn scs_ios_clear_auth() {
    use std::sync::atomic::Ordering;
    let _ = crate::auth::clear();
    if let Some(state) = APP_STATE.get() {
        *state.auth.blocking_write() = Default::default();
        state.login_pending.store(false, Ordering::SeqCst);
    }
}

#[no_mangle]
pub extern "C" fn scs_ios_is_downloading() -> bool {
    APP_STATE
        .get()
        .and_then(|s| s.curator.try_read().ok().map(|c| c.downloading))
        .unwrap_or(false)
}

#[no_mangle]
pub extern "C" fn scs_ios_get_current_identity() -> *mut c_char {
    let id = APP_STATE
        .get()
        .map(|s| Identity::from(&*s.auth.blocking_read()))
        .unwrap_or_default();
    let payload = serde_json::to_string(&id).unwrap_or_else(|_| "{}".to_string());
    string_to_cptr(&payload)
}

#[no_mangle]
pub extern "C" fn scs_ios_check_oauth_cookie(token: *const c_char) {
    use std::sync::atomic::Ordering;
    let Some(state) = APP_STATE.get() else {
        return;
    };
    if !state.login_pending.load(Ordering::SeqCst) {
        return;
    }
    let tok = cstr_to_string(token).trim().to_string();
    if tok.len() < 12 {
        return;
    }

    let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return;
    };

    let me_opt: Option<serde_json::Value> = rt.block_on(async {
        let client = reqwest::Client::builder()
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
            .timeout(std::time::Duration::from_secs(15))
            .build()
            .ok()?;
        let resp = client
            .get("https://api-v2.soundcloud.com/me")
            .header(reqwest::header::AUTHORIZATION, format!("OAuth {tok}"))
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        resp.json::<serde_json::Value>().await.ok()
    });

    let Some(me) = me_opt else {
        return;
    };
    let id = me
        .get("id")
        .and_then(|v| v.as_u64().map(|n| n.to_string()).or_else(|| v.as_str().map(str::to_string)))
        .unwrap_or_default();
    let username = me
        .get("username")
        .and_then(|v| v.as_str())
        .or_else(|| me.get("full_name").and_then(|v| v.as_str()))
        .unwrap_or("")
        .trim()
        .to_string();
    if id.is_empty() || username.is_empty() {
        return;
    }

    let avatar_url = me
        .get("avatar_url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let permalink_url = me
        .get("permalink_url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();

    let identity = Identity {
        user_id: id.clone(),
        username: username.clone(),
        avatar_url: avatar_url.clone(),
        permalink_url: permalink_url.clone(),
    };
    crate::accounts::upsert_session(&identity, Some(&tok), None);

    let payload = serde_json::json!({
        "type": "sc_user",
        "id": id,
        "username": username,
        "avatar_url": avatar_url,
        "permalink_url": permalink_url,
    })
    .to_string();
    crate::ui::handle_ipc(state, "https://soundcloud.com", &payload);
}

#[no_mangle]
pub extern "C" fn scs_ios_validate_oauth_token(token: *const c_char) -> i32 {
    let tok = cstr_to_string(token).trim().to_string();
    if tok.len() < 12 {
        return -1;
    }

    let Ok(rt) = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    else {
        return 0;
    };

    rt.block_on(async {
        let Ok(client) = reqwest::Client::builder()
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
            .connect_timeout(std::time::Duration::from_secs(6))
            .timeout(std::time::Duration::from_secs(8))
            .build()
        else {
            return 0;
        };
        let Ok(resp) = client
            .get("https://api-v2.soundcloud.com/me")
            .header(reqwest::header::AUTHORIZATION, format!("OAuth {tok}"))
            .send()
            .await
        else {
            return 0;
        };
        if resp.status().is_success() {
            1
        } else if resp.status() == reqwest::StatusCode::UNAUTHORIZED
            || resp.status() == reqwest::StatusCode::FORBIDDEN
        {
            -1
        } else {
            0
        }
    })
}
