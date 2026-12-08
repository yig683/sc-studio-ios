//! Android JNI köprüsü ve arka plan sunucusu yaşam döngüsü.

use crate::accounts::Identity;
use crate::cookies::{has_login_cookie, CookieRec};
use crate::state::AppState;
use crate::ui::{UiEvent, UiSender};
use anyhow::anyhow;
use jni::objects::{GlobalRef, JClass, JObject, JObjectArray, JString, JValue};
use jni::sys::{jboolean, jdouble, jint, jlong, jstring, JNI_FALSE, JNI_TRUE};
use jni::{JNIEnv, JavaVM};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

#[derive(Clone, Copy)]
struct FfmpegProgressMeta {
    duration_secs: f64,
    index: usize,
    total: usize,
}

static JVM: OnceLock<JavaVM> = OnceLock::new();
static BRIDGE: OnceLock<GlobalRef> = OnceLock::new();
static APP_STATE: OnceLock<Arc<AppState>> = OnceLock::new();
static FFMPEG_JOBS: OnceLock<Mutex<HashMap<i64, FfmpegProgressMeta>>> = OnceLock::new();
static NEXT_JOB_ID: AtomicI64 = AtomicI64::new(1);

fn ffmpeg_jobs() -> &'static Mutex<HashMap<i64, FfmpegProgressMeta>> {
    FFMPEG_JOBS.get_or_init(|| Mutex::new(HashMap::new()))
}

fn jstr_to_string(env: &mut JNIEnv, s: &JString) -> String {
    if s.is_null() {
        return String::new();
    }
    env.get_string(s)
        .map(String::from)
        .unwrap_or_default()
}

fn with_bridge<F, R>(f: F) -> Result<R, String>
where
    F: FnOnce(&mut JNIEnv, &JObject) -> Result<R, String>,
{
    let jvm = JVM.get().ok_or_else(|| "JVM henüz hazır değil".to_string())?;
    let bridge = BRIDGE
        .get()
        .ok_or_else(|| "NativeBridge henüz hazır değil".to_string())?;
    let mut env = jvm
        .attach_current_thread()
        .map_err(|e| format!("JNI thread bağlanamadı: {e}"))?;
    let obj = bridge.as_obj();
    f(&mut env, obj)
}

pub fn emit_ui_event(event: UiEvent) -> Result<(), String> {
    let payload = event.to_json_value().to_string();
    with_bridge(|env, bridge| {
        env.with_local_frame(8, |env| -> jni::errors::Result<()> {
            let jjson = env.new_string(&payload)?;
            env.call_method(
                bridge,
                "onUiEvent",
                "(Ljava/lang/String;)V",
                &[JValue::Object(&jjson)],
            )?;
            Ok(())
        })
        .map_err(|e| format!("onUiEvent hatası: {e}"))
    })
}

fn invoke_ffmpeg_sync(job_id: i64, args: &[String]) -> anyhow::Result<()> {
    let err_msg = with_bridge(|env, bridge| {
        env.with_local_frame(args.len() as i32 + 8, |env| -> jni::errors::Result<String> {
            let str_cls = env.find_class("java/lang/String")?;
            let empty = env.new_string("")?;
            let arr: JObjectArray = env.new_object_array(args.len() as i32, str_cls, &empty)?;
            for (idx, a) in args.iter().enumerate() {
                let s = env.new_string(a)?;
                env.set_object_array_element(&arr, idx as i32, s)?;
            }
            let arr_obj: JObject = arr.into();
            let res = env.call_method(
                bridge,
                "runFfmpeg",
                "(J[Ljava/lang/String;)Ljava/lang/String;",
                &[JValue::Long(job_id), JValue::Object(&arr_obj)],
            )?;
            let res_obj = res.l()?;
            if res_obj.is_null() {
                Ok(String::new())
            } else {
                let jres = JString::from(res_obj);
                Ok(jstr_to_string(env, &jres))
            }
        })
        .map_err(|e| format!("runFfmpeg hatası: {e}"))
    })
    .map_err(|e| anyhow!(e))?;

    if err_msg.is_empty() {
        Ok(())
    } else {
        Err(anyhow!("dönüştürme başarısız: {err_msg}"))
    }
}

pub fn cancel_ffmpeg_android(job_id: i64) {
    let _ = with_bridge(|env, bridge| {
        env.call_method(bridge, "cancelFfmpeg", "(J)V", &[JValue::Long(job_id)])
            .map_err(|e| format!("cancelFfmpeg hatası: {e}"))?;
        Ok(())
    });
}

pub async fn run_ffmpeg_android(
    state: Arc<AppState>,
    args: Vec<String>,
    duration_secs: f64,
    index: usize,
    total: usize,
) -> anyhow::Result<()> {
    let job_id = NEXT_JOB_ID.fetch_add(1, Ordering::Relaxed);
    if let Ok(mut map) = ffmpeg_jobs().lock() {
        map.insert(
            job_id,
            FfmpegProgressMeta {
                duration_secs,
                index,
                total,
            },
        );
    }

    let mut task = tokio::task::spawn_blocking(move || invoke_ffmpeg_sync(job_id, &args));
    let mut cancel_poll = tokio::time::interval(std::time::Duration::from_millis(120));

    let res = loop {
        if state.cancel_download.load(Ordering::SeqCst) {
            cancel_ffmpeg_android(job_id);
            let _ = task.await;
            if let Ok(mut map) = ffmpeg_jobs().lock() {
                map.remove(&job_id);
            }
            return Err(anyhow!("İndirme durduruldu"));
        }
        tokio::select! {
            joined = &mut task => {
                break joined.map_err(|e| anyhow!("FFmpeg görevi çöktü: {e}"))?;
            }
            _ = cancel_poll.tick() => {}
        }
    };

    if let Ok(mut map) = ffmpeg_jobs().lock() {
        map.remove(&job_id);
    }
    res
}

pub async fn run_ffmpeg_simple(args: &[String]) -> anyhow::Result<()> {
    let job_id = NEXT_JOB_ID.fetch_add(1, Ordering::Relaxed);
    let owned = args.to_vec();
    tokio::task::spawn_blocking(move || invoke_ffmpeg_sync(job_id, &owned))
        .await
        .map_err(|e| anyhow!("FFmpeg önizleme görevi çöktü: {e}"))?
}

pub fn notify_track_saved(path: &Path, title: &str, artist: &str) {
    let path_s = path.to_string_lossy().to_string();
    let title_s = title.to_string();
    let artist_s = artist.to_string();
    let _ = with_bridge(|env, bridge| {
        env.with_local_frame(8, |env| -> jni::errors::Result<()> {
            let jp = env.new_string(&path_s)?;
            let jt = env.new_string(&title_s)?;
            let ja = env.new_string(&artist_s)?;
            env.call_method(
                bridge,
                "onTrackSaved",
                "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;)V",
                &[
                    JValue::Object(&jp),
                    JValue::Object(&jt),
                    JValue::Object(&ja),
                ],
            )?;
            Ok(())
        })
        .map_err(|e| e.to_string())
    });
}

pub fn open_folder(path: &Path) {
    let path_s = path.to_string_lossy().to_string();
    let _ = with_bridge(|env, bridge| {
        env.with_local_frame(4, |env| -> jni::errors::Result<()> {
            let jp = env.new_string(&path_s)?;
            env.call_method(
                bridge,
                "openFolder",
                "(Ljava/lang/String;)V",
                &[JValue::Object(&jp)],
            )?;
            Ok(())
        })
        .map_err(|e| e.to_string())
    });
}

pub fn share_file(path: &Path) {
    let path_s = path.to_string_lossy().to_string();
    let _ = with_bridge(|env, bridge| {
        env.with_local_frame(4, |env| -> jni::errors::Result<()> {
            let jp = env.new_string(&path_s)?;
            env.call_method(
                bridge,
                "shareFile",
                "(Ljava/lang/String;)V",
                &[JValue::Object(&jp)],
            )?;
            Ok(())
        })
        .map_err(|e| e.to_string())
    });
}

pub fn open_external_url(url: &str) {
    let url_s = url.to_string();
    let _ = with_bridge(|env, bridge| {
        env.with_local_frame(4, |env| -> jni::errors::Result<()> {
            let ju = env.new_string(&url_s)?;
            env.call_method(
                bridge,
                "openExternalUrl",
                "(Ljava/lang/String;)V",
                &[JValue::Object(&ju)],
            )?;
            Ok(())
        })
        .map_err(|e| e.to_string())
    });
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

// ============================================================ JNI GİRİŞLERİ

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeStartServer(
    mut env: JNIEnv,
    _class: JClass,
    bridge: JObject,
    data_dir: JString,
    music_dir: JString,
    downloads_dir: JString,
) -> jint {
    if let Some(existing) = APP_STATE.get() {
        let port = *existing.port.blocking_read();
        if port > 0 {
            return port as jint;
        }
    }

    if JVM.get().is_none() {
        if let Ok(vm) = env.get_java_vm() {
            let _ = JVM.set(vm);
        }
    }
    if BRIDGE.get().is_none() && !bridge.is_null() {
        if let Ok(g) = env.new_global_ref(&bridge) {
            let _ = BRIDGE.set(g);
        }
    }

    let data_path = PathBuf::from(jstr_to_string(&mut env, &data_dir));
    let music_path = PathBuf::from(jstr_to_string(&mut env, &music_dir));
    let downloads_path = PathBuf::from(jstr_to_string(&mut env, &downloads_dir));
    crate::paths::init_android_paths(data_path, music_path, downloads_path);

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
    port as jint
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeGetScBridgeJs(
    env: JNIEnv,
    _class: JClass,
) -> jstring {
    env.new_string(crate::ui::SC_BRIDGE_JS)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeHandleScIpc(
    mut env: JNIEnv,
    _class: JClass,
    page: JString,
    body: JString,
) {
    let Some(state) = APP_STATE.get() else {
        return;
    };
    let page_s = jstr_to_string(&mut env, &page);
    let body_s = jstr_to_string(&mut env, &body);
    crate::ui::handle_ipc(state, &page_s, &body_s);
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeUpdateBrowserState(
    mut env: JNIEnv,
    _class: JClass,
    open: jboolean,
    url: JString,
) {
    let Some(state) = APP_STATE.get() else {
        return;
    };
    state.browser_open.store(open != JNI_FALSE, Ordering::Relaxed);
    let url_s = jstr_to_string(&mut env, &url);
    if let Ok(mut slot) = state.browser_url.lock() {
        *slot = url_s;
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeCancelPendingLogin(
    _env: JNIEnv,
    _class: JClass,
) {
    if let Some(state) = APP_STATE.get() {
        state.login_pending.store(false, Ordering::SeqCst);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeOnFfmpegProgress(
    _env: JNIEnv,
    _class: JClass,
    job_id: jlong,
    time_ms: jdouble,
) {
    let Some(state) = APP_STATE.get() else {
        return;
    };
    let meta = ffmpeg_jobs()
        .lock()
        .ok()
        .and_then(|map| map.get(&job_id).copied());
    let Some(meta) = meta else {
        return;
    };
    if meta.duration_secs <= 0.0 || !time_ms.is_finite() || time_ms < 0.0 {
        return;
    }
    let ratio = (time_ms / 1000.0 / meta.duration_secs).clamp(0.0, 1.0);
    let overall = ((meta.index.saturating_sub(1)) as f64 + ratio) / meta.total.max(1) as f64;
    if let Ok(mut c) = state.curator.try_write() {
        c.progress = overall as f32;
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeSaveAccountCookies(
    mut env: JNIEnv,
    _class: JClass,
    user_id: JString,
    username: JString,
    avatar_url: JString,
    permalink_url: JString,
    cookies_json: JString,
) {
    let id = Identity {
        user_id: jstr_to_string(&mut env, &user_id),
        username: jstr_to_string(&mut env, &username),
        avatar_url: jstr_to_string(&mut env, &avatar_url),
        permalink_url: jstr_to_string(&mut env, &permalink_url),
    };
    if !id.is_valid() {
        return;
    }
    let json_s = jstr_to_string(&mut env, &cookies_json);
    let recs: Vec<CookieRec> = serde_json::from_str(&json_s).unwrap_or_default();
    if has_login_cookie(&recs) {
        crate::accounts::upsert_session(&id, None, Some(&recs));
    } else {
        crate::accounts::upsert_session(&id, None, None);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeLoadAccountSession(
    mut env: JNIEnv,
    _class: JClass,
    user_id: JString,
) -> jstring {
    let uid = jstr_to_string(&mut env, &user_id);
    let entry = crate::accounts::get(&uid);
    let cookies = crate::accounts::load_cookies(&uid).unwrap_or_default();
    let token = crate::accounts::token_for(&uid).unwrap_or_default();
    let payload = serde_json::json!({
        "found": entry.is_some(),
        "cookies": cookies,
        "token": token,
    })
    .to_string();
    env.new_string(payload)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeApplyAccountAuth(
    mut env: JNIEnv,
    _class: JClass,
    user_id: JString,
) -> jboolean {
    let Some(state) = APP_STATE.get() else {
        return JNI_FALSE;
    };
    let uid = jstr_to_string(&mut env, &user_id);
    let Some(entry) = crate::accounts::get(&uid) else {
        return JNI_FALSE;
    };
    let auth = Identity::from(&entry).to_auth();
    let _ = crate::auth::save(&auth);
    *state.auth.blocking_write() = auth;
    state.login_pending.store(false, Ordering::SeqCst);
    JNI_TRUE
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeClearAuth(
    _env: JNIEnv,
    _class: JClass,
) {
    let _ = crate::auth::clear();
    if let Some(state) = APP_STATE.get() {
        *state.auth.blocking_write() = Default::default();
        state.login_pending.store(false, Ordering::SeqCst);
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeIsDownloading(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    let downloading = APP_STATE
        .get()
        .and_then(|s| s.curator.try_read().ok().map(|c| c.downloading))
        .unwrap_or(false);
    if downloading {
        JNI_TRUE
    } else {
        JNI_FALSE
    }
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeGetCurrentIdentity(
    env: JNIEnv,
    _class: JClass,
) -> jstring {
    let id = APP_STATE
        .get()
        .map(|s| Identity::from(&*s.auth.blocking_read()))
        .unwrap_or_default();
    let payload = serde_json::to_string(&id).unwrap_or_else(|_| "{}".to_string());
    env.new_string(payload)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeCheckOauthCookie(
    mut env: JNIEnv,
    _class: JClass,
    token: JString,
) {
    let Some(state) = APP_STATE.get() else {
        return;
    };
    if !state.login_pending.load(Ordering::SeqCst) {
        return;
    }
    let tok = jstr_to_string(&mut env, &token).trim().to_string();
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
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/131.0.0.0 Safari/537.36")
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
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeLoadCurrentAccountSession(
    env: JNIEnv,
    _class: JClass,
) -> jstring {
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
    env.new_string(payload)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "system" fn Java_com_scstudio_app_NativeBridge_nativeValidateOauthToken(
    mut env: JNIEnv,
    _class: JClass,
    token: JString,
) -> jint {
    let tok = jstr_to_string(&mut env, &token).trim().to_string();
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
