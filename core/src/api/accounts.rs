use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex};

use crate::authenticator::{
    NeoRFAccount, NeoRFAccountType, NeoRFAuthlibLoginOutcome, NeoRFAuthlibPendingSession,
    NeoRFOwnership, NeoRFYggdrasil,
};
use crate::foundation::time;
use crate::providers::authlib::{NeoRFAuthServer, NeoRFGameProfile, neorf_normalize_api_root};
use base64::Engine;

use super::types::*;
use crate::neorf::core_adapter;

static NEORF_ACCOUNT_STATES: LazyLock<Mutex<HashMap<String, NeoRFAccount>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static NEORF_ACCOUNT_LOCKS: LazyLock<Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static NEORF_PENDING_AUTHLIB_LOGINS: LazyLock<Mutex<HashMap<String, NeoRFPendingAuthlibLogin>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

const NEORF_PENDING_AUTHLIB_TTL_MILLIS: u64 = 10 * 60 * 1000;

#[derive(Clone)]
struct NeoRFPendingAuthlibLogin {
    server: NeoRFAuthServer,
    session: NeoRFAuthlibPendingSession,
    expires_at: u64,
}

pub(crate) fn neorf_to_view(snapshot: core_adapter::NeoRFAccountSnapshot) -> NeoRFAccountView {
    NeoRFAccountView {
        access_token: snapshot.access_token,
        client_token: snapshot.client_token,
        uuid: snapshot.uuid,
        name: snapshot.name,
        refresh_token: snapshot.refresh_token,
        user_properties: snapshot.user_properties,
        kind: snapshot.kind,
        online: snapshot.online,
        access_token_expires_in: snapshot.access_token_expires_in,
        demo: snapshot.demo,
        ownership: snapshot.ownership,
        entitlements: snapshot.entitlements,
        xuid: snapshot.xuid,
        gamertag: snapshot.gamertag,
        age_group: snapshot.age_group,
        skins: snapshot
            .skins
            .into_iter()
            .map(|skin| NeoRFSkinView {
                id: skin.id,
                state: skin.state,
                url: skin.url,
                variant: skin.variant,
                alias: skin.alias,
            })
            .collect(),
        capes: snapshot
            .capes
            .into_iter()
            .map(|cape| NeoRFCapeView {
                id: cape.id,
                state: cape.state,
                url: cape.url,
                alias: cape.alias,
            })
            .collect(),
        client_id: snapshot.client_id,
        az_user_id: snapshot.az_user_id,
        az_banned: snapshot.az_banned,
        az_money: snapshot.az_money,
        az_verified: snapshot.az_verified,
        json: snapshot.json,
        account_id: snapshot.account_id,
        provider: snapshot.provider,
        server_name: snapshot.server_name,
        server_url: snapshot.server_url,
    }
}

fn neorf_normalize_account(mut account: NeoRFAccount) -> NeoRFAccount {
    account.ensure_id();
    if account.meta.kind == NeoRFAccountType::Mojang && account.meta.online == Some(true) {
        account.meta.kind = NeoRFAccountType::Authlib;
        if let Some(raw) = account.auth_server.as_deref() {
            let root = raw.trim().trim_end_matches('/');
            let root = root.strip_suffix("/authserver").unwrap_or(root);
            account.auth_server = Some(root.to_owned());
        }
    }
    if account.meta.kind == NeoRFAccountType::Authlib {
        if let Some(raw) = account.auth_server.take()
            && let Ok(root) = neorf_normalize_api_root(&raw)
        {
            account.auth_server = Some(root);
        }
        if let Some(server) = &account.authlib_server {
            account.auth_server = Some(server.api_root.clone());
        }
    }
    account
}

fn neorf_lock_account(account_id: &str) -> Arc<tokio::sync::Mutex<()>> {
    let mut locks = NEORF_ACCOUNT_LOCKS
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    locks
        .entry(account_id.to_owned())
        .or_insert_with(|| Arc::new(tokio::sync::Mutex::new(())))
        .clone()
}

fn neorf_remember_account(account: &NeoRFAccount) -> NeoRFAccount {
    let mut states = NEORF_ACCOUNT_STATES
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    states.insert(account.account_id.clone(), account.clone());
    account.clone()
}

fn neorf_latest_account(account: NeoRFAccount) -> NeoRFAccount {
    let mut states = NEORF_ACCOUNT_STATES
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    if let Some(cached) = states.get(&account.account_id) {
        return cached.clone();
    }
    states.insert(account.account_id.clone(), account.clone());
    account
}

fn neorf_carry_identity(mut refreshed: NeoRFAccount, original: &NeoRFAccount) -> NeoRFAccount {
    refreshed.account_id = original.account_id.clone();
    refreshed.client_id = original.client_id.clone();
    refreshed.auth_server = original.auth_server.clone();
    refreshed.authlib_server = original.authlib_server.clone();
    refreshed
}

fn neorf_remember_new(mut account: NeoRFAccount) -> NeoRFAccount {
    account.ensure_id();
    let account = neorf_normalize_account(account);
    neorf_remember_account(&account)
}

fn neorf_server_view(server: &NeoRFAuthServer) -> NeoRFAuthServerView {
    NeoRFAuthServerView {
        api_root: server.api_root.clone(),
        server_name: server.server_name.clone(),
        homepage: server.homepage.clone(),
        register: server.register.clone(),
        non_email_login: server.non_email_login,
    }
}

fn neorf_profile_view(profile: &NeoRFGameProfile) -> NeoRFProfileView {
    NeoRFProfileView {
        id: profile.id.clone(),
        name: profile.name.clone(),
    }
}

pub fn neorf_account_from_json(json: String) -> Result<NeoRFAccountView, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&json)?);
    let account = neorf_latest_account(account);
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

pub fn neorf_account_forget(account_id: String) {
    NEORF_ACCOUNT_STATES
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .remove(&account_id);
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct NeoRFDeviceCodeHandle {
    pub info: NeoRFDeviceCodeInfo,
    pub code_json: String,
}

pub async fn neorf_microsoft_begin_login(
    client_id: Option<String>,
) -> Result<NeoRFDeviceCodeHandle, String> {
    let auth = core_adapter::neorf_authenticator(client_id)?;
    let flow = auth.device_code().await.map_err(|e| e.to_string())?;
    let info = NeoRFDeviceCodeInfo {
        user_code: flow.user_code().to_owned(),
        verification_uri: flow.verification_uri().to_owned(),
        verification_uri_complete: flow.verification_uri_complete(),
        message: flow.message().to_owned(),
        expires_in: flow.expires_in(),
    };
    let code_json = core_adapter::neorf_snapshot_device_code(flow.device_code());
    Ok(NeoRFDeviceCodeHandle { info, code_json })
}

pub async fn neorf_microsoft_complete_login(
    client_id: Option<String>,
    code_json: String,
) -> Result<NeoRFAccountView, String> {
    let stored_client_id = core_adapter::neorf_normalize_client_id(&client_id);
    let auth = core_adapter::neorf_authenticator(client_id)?;
    let code = core_adapter::neorf_parse_device_code(&code_json)?;
    let session = auth
        .microsoft()
        .wait_device_code(&code)
        .await
        .map_err(|e| e.to_string())?;
    let mut account = auth.complete(session).await.map_err(|e| e.to_string())?;
    account.client_id = stored_client_id;
    let account = neorf_remember_new(account);
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

pub async fn neorf_microsoft_wait_for_login(
    client_id: Option<String>,
) -> Result<NeoRFAccountView, String> {
    let stored_client_id = core_adapter::neorf_normalize_client_id(&client_id);
    let auth = core_adapter::neorf_authenticator(client_id)?;
    let flow = auth.device_code().await.map_err(|e| e.to_string())?;
    let mut account = flow.wait().await.map_err(|e| e.to_string())?;
    account.client_id = stored_client_id;
    let account = neorf_remember_new(account);
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub struct NeoRFAuthorizeRequestView {
    pub url: String,
    pub state: String,
    pub redirect_uri: String,
    pub code_verifier: Option<String>,
}

pub fn neorf_microsoft_authorize_request(
    client_id: Option<String>,
    redirect_uri: Option<String>,
) -> Result<NeoRFAuthorizeRequestView, String> {
    let auth = core_adapter::neorf_authenticator(client_id)?;
    let request = match redirect_uri.filter(|uri| !uri.trim().is_empty()) {
        Some(uri) => auth.authorize_request_with_redirect(uri),
        None => auth.authorize_request(),
    };
    Ok(NeoRFAuthorizeRequestView {
        url: request.url,
        state: request.state,
        redirect_uri: request.redirect_uri,
        code_verifier: request.code_verifier,
    })
}

pub async fn neorf_microsoft_login_with_redirect(
    client_id: Option<String>,
    request: NeoRFAuthorizeRequestView,
    redirect_url: String,
) -> Result<NeoRFAccountView, String> {
    let stored_client_id = core_adapter::neorf_normalize_client_id(&client_id);
    let auth = core_adapter::neorf_authenticator(client_id)?;
    let core_request = crate::authenticator::NeoRFAuthorizeRequest {
        url: request.url,
        state: request.state,
        redirect_uri: request.redirect_uri.clone(),
        code_verifier: request.code_verifier.clone(),
    };
    let code = core_request
        .extract_code(&redirect_url)
        .map_err(|e| e.to_string())?;
    let mut account = auth
        .login_with_code(
            &code,
            &request.redirect_uri,
            request.code_verifier.as_deref(),
        )
        .await
        .map_err(|e| e.to_string())?;
    account.client_id = stored_client_id;
    let account = neorf_remember_new(account);
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

async fn neorf_refresh_account(account: &NeoRFAccount) -> Result<NeoRFAccount, String> {
    match account.kind() {
        NeoRFAccountType::Xbox => {
            let auth = core_adapter::neorf_authenticator(account.client_id.clone())?;
            let refreshed = auth.refresh(account).await.map_err(|e| e.to_string())?;
            if !refreshed.uuid.eq_ignore_ascii_case(&account.uuid) {
                return Err("微软刷新后的角色与原账号不一致，请重新登录".to_owned());
            }
            Ok(neorf_carry_identity(refreshed, account))
        }
        NeoRFAccountType::Authlib => {
            let client = core_adapter::neorf_authlib()?;
            let refreshed = client.refresh(account).await.map_err(|e| e.to_string())?;
            Ok(neorf_carry_identity(refreshed, account))
        }
        NeoRFAccountType::Mojang if account.meta.online == Some(true) => {
            Err("旧版第三方账号需要重新登录".to_owned())
        }
        NeoRFAccountType::Mojang => Err("离线账号不需要刷新".to_owned()),
        NeoRFAccountType::AzAuth => {
            let server = account
                .auth_server
                .as_deref()
                .filter(|value| !value.trim().is_empty())
                .ok_or_else(|| "账号缺少 AzAuth 站点地址，请重新登录".to_owned())?;
            let client = core_adapter::neorf_azauth(server)?;
            let refreshed = client.verify(account).await.map_err(|e| e.to_string())?;
            Ok(neorf_carry_identity(refreshed, account))
        }
    }
}

async fn neorf_refresh_profile(account: &NeoRFAccount) -> Result<NeoRFAccount, String> {
    match account.kind() {
        NeoRFAccountType::Xbox => {
            let auth = core_adapter::neorf_authenticator(account.client_id.clone())?;
            let refreshed = auth
                .refresh_profile(account)
                .await
                .map_err(|e| e.to_string())?;
            Ok(neorf_carry_identity(refreshed, account))
        }
        NeoRFAccountType::Authlib => {
            let client = core_adapter::neorf_authlib()?;
            let refreshed = client
                .refresh_profile(account)
                .await
                .map_err(|e| e.to_string())?;
            Ok(neorf_carry_identity(refreshed, account))
        }
        NeoRFAccountType::AzAuth => neorf_refresh_account(account).await,
        NeoRFAccountType::Mojang if account.meta.online == Some(true) => {
            Err("旧版第三方账号需要重新登录".to_owned())
        }
        NeoRFAccountType::Mojang => Err("离线账号没有可刷新的游戏资料".to_owned()),
    }
}

async fn neorf_refresh_locked(
    account: NeoRFAccount,
    operation: impl AsyncFn(&NeoRFAccount) -> Result<NeoRFAccount, String>,
) -> Result<NeoRFAccount, String> {
    let lock = neorf_lock_account(&account.account_id);
    let _guard = lock.lock().await;
    let current = neorf_latest_account(account);
    let refreshed = operation(&current).await?;
    Ok(neorf_remember_account(&refreshed))
}

pub async fn neorf_account_refresh(account_json: String) -> Result<NeoRFAccountView, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&account_json)?);
    let refreshed = neorf_refresh_locked(account, neorf_refresh_account).await?;
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&refreshed)))
}

pub async fn neorf_account_refresh_profile(
    account_json: String,
) -> Result<NeoRFAccountView, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&account_json)?);
    let refreshed = neorf_refresh_locked(account, neorf_refresh_profile).await?;
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&refreshed)))
}

async fn neorf_prepare_for_launch(account: &NeoRFAccount) -> Result<NeoRFAccount, String> {
    match account.kind() {
        NeoRFAccountType::Xbox => neorf_refresh_account(account).await,
        NeoRFAccountType::Authlib => {
            let client = core_adapter::neorf_authlib()?;
            let mut current = account.clone();
            match client.refresh_server(current.clone()).await {
                Ok(updated) => current = updated,
                Err(error) if current.authlib_server.is_none() => {
                    return Err(error.to_string());
                }
                Err(_) => {}
            }
            let valid = client.validate(&current).await.map_err(|e| e.to_string())?;
            if !valid {
                current = client.refresh(&current).await.map_err(|e| e.to_string())?;
            }
            Ok(current)
        }
        NeoRFAccountType::AzAuth => neorf_refresh_account(account).await,
        NeoRFAccountType::Mojang if account.meta.online == Some(true) => {
            Err("旧版第三方账号需要重新登录".to_owned())
        }
        NeoRFAccountType::Mojang => Ok(account.clone()),
    }
}

pub(crate) async fn neorf_prepare_account_for_launch(
    account: NeoRFAccount,
) -> Result<NeoRFAccount, String> {
    let account = neorf_normalize_account(account);
    neorf_refresh_locked(account, neorf_prepare_for_launch).await
}

pub async fn neorf_account_prepare_launch(
    account_json: String,
) -> Result<NeoRFAccountView, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&account_json)?);
    let prepared = neorf_prepare_account_for_launch(account).await?;
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&prepared)))
}

pub fn neorf_account_is_expired(account_json: String) -> Result<bool, String> {
    let account = core_adapter::neorf_parse_account(&account_json)?;
    Ok(account.is_expired())
}

pub fn neorf_account_is_game_pass(account_json: String) -> Result<bool, String> {
    let account = core_adapter::neorf_parse_account(&account_json)?;
    Ok(account.meta.ownership == NeoRFOwnership::GamePass)
}

pub fn neorf_offline_account(username: String) -> Result<NeoRFAccountView, String> {
    let username = username.trim();
    if !(3..=16).contains(&username.chars().count())
        || !username
            .chars()
            .all(|character| character.is_ascii_alphanumeric() || character == '_')
    {
        return Err("离线用户名需为 3 到 16 位字母、数字或下划线".to_owned());
    }
    let account = neorf_remember_new(NeoRFYggdrasil::offline(username));
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

pub async fn neorf_authlib_discover_server(input: String) -> Result<NeoRFAuthServerView, String> {
    let client = core_adapter::neorf_authlib()?;
    let server = client
        .discover_server(&input)
        .await
        .map_err(|error| error.to_string())?;
    Ok(neorf_server_view(&server))
}

#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
pub enum NeoRFAuthlibLoginView {
    LoggedIn {
        account: NeoRFAccountView,
    },
    SelectProfile {
        selection_id: String,
        server: NeoRFAuthServerView,
        profiles: Vec<NeoRFProfileView>,
    },
}

fn neorf_prune_pending(now: u64) {
    NEORF_PENDING_AUTHLIB_LOGINS
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .retain(|_, pending| pending.expires_at > now);
}

pub async fn neorf_authlib_login(
    server_url: String,
    username: String,
    password: String,
) -> Result<NeoRFAuthlibLoginView, String> {
    let client = core_adapter::neorf_authlib()?;
    let server = client
        .discover_server(&server_url)
        .await
        .map_err(|error| error.to_string())?;
    let outcome = client
        .login(&server, &username, &password)
        .await
        .map_err(|error| error.to_string())?;
    match outcome {
        NeoRFAuthlibLoginOutcome::NeoRFAccount(account) => {
            let account = neorf_remember_new(*account);
            Ok(NeoRFAuthlibLoginView::LoggedIn {
                account: neorf_to_view(core_adapter::neorf_snapshot(&account)),
            })
        }
        NeoRFAuthlibLoginOutcome::SelectProfile { session, profiles } => {
            let now = time::neorf_unix_now_millis();
            neorf_prune_pending(now);
            let selection_id = NeoRFAccount::new_id();
            let views = profiles.iter().map(neorf_profile_view).collect();
            NEORF_PENDING_AUTHLIB_LOGINS
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .insert(
                    selection_id.clone(),
                    NeoRFPendingAuthlibLogin {
                        server: server.clone(),
                        session,
                        expires_at: now.saturating_add(NEORF_PENDING_AUTHLIB_TTL_MILLIS),
                    },
                );
            Ok(NeoRFAuthlibLoginView::SelectProfile {
                selection_id,
                server: neorf_server_view(&server),
                profiles: views,
            })
        }
    }
}

pub async fn neorf_authlib_select_profile(
    selection_id: String,
    profile_id: String,
) -> Result<NeoRFAccountView, String> {
    let pending = NEORF_PENDING_AUTHLIB_LOGINS
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .get(&selection_id)
        .cloned()
        .ok_or_else(|| "登录会话不存在或已失效，请重新登录".to_owned())?;
    if pending.expires_at <= time::neorf_unix_now_millis() {
        NEORF_PENDING_AUTHLIB_LOGINS
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .remove(&selection_id);
        return Err("登录会话已过期，请重新登录".to_owned());
    }
    let client = core_adapter::neorf_authlib()?;
    let account = client
        .select_profile(&pending.server, &pending.session, &profile_id)
        .await
        .map_err(|error| error.to_string())?;
    NEORF_PENDING_AUTHLIB_LOGINS
        .lock()
        .unwrap_or_else(|error| error.into_inner())
        .remove(&selection_id);
    let account = neorf_remember_new(account);
    Ok(neorf_to_view(core_adapter::neorf_snapshot(&account)))
}

pub async fn neorf_authlib_validate(account_json: String) -> Result<bool, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&account_json)?);
    let account = neorf_latest_account(account);
    let client = core_adapter::neorf_authlib()?;
    client
        .validate(&account)
        .await
        .map_err(|error| error.to_string())
}

pub async fn neorf_authlib_signout(account_json: String) -> Result<bool, String> {
    let account = neorf_normalize_account(core_adapter::neorf_parse_account(&account_json)?);
    let account = neorf_latest_account(account);
    let client = core_adapter::neorf_authlib()?;
    client
        .signout(&account)
        .await
        .map_err(|error| error.to_string())
}

#[cfg(windows)]
fn neorf_dpapi_protect(data: &[u8]) -> Result<Vec<u8>, String> {
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{
        CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData,
    };

    let length = u32::try_from(data.len()).map_err(|_| "账号数据过大".to_owned())?;
    let input = CRYPT_INTEGER_BLOB {
        cbData: length,
        pbData: data.as_ptr() as *mut u8,
    };
    let mut output = CRYPT_INTEGER_BLOB::default();
    let success = unsafe {
        CryptProtectData(
            &input,
            std::ptr::null(),
            std::ptr::null(),
            std::ptr::null(),
            std::ptr::null(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut output,
        )
    };
    if success == 0 {
        return Err(format!(
            "Windows 凭据保护失败：{}",
            std::io::Error::last_os_error()
        ));
    }
    let protected =
        unsafe { std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec() };
    unsafe {
        LocalFree(output.pbData as *mut std::ffi::c_void);
    }
    Ok(protected)
}

#[cfg(windows)]
fn neorf_dpapi_unprotect(data: &[u8]) -> Result<Vec<u8>, String> {
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{
        CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptUnprotectData,
    };

    let length = u32::try_from(data.len()).map_err(|_| "账号保护数据过大".to_owned())?;
    let input = CRYPT_INTEGER_BLOB {
        cbData: length,
        pbData: data.as_ptr() as *mut u8,
    };
    let mut output = CRYPT_INTEGER_BLOB::default();
    let success = unsafe {
        CryptUnprotectData(
            &input,
            std::ptr::null_mut(),
            std::ptr::null(),
            std::ptr::null(),
            std::ptr::null(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut output,
        )
    };
    if success == 0 {
        return Err(format!(
            "Windows 凭据解密失败：{}",
            std::io::Error::last_os_error()
        ));
    }
    let plain =
        unsafe { std::slice::from_raw_parts(output.pbData, output.cbData as usize).to_vec() };
    unsafe {
        LocalFree(output.pbData as *mut std::ffi::c_void);
    }
    Ok(plain)
}

#[cfg(target_os = "macos")]
const NEORF_MACOS_KEYCHAIN_SERVICE: &str = "NeoRF.Launcher";
#[cfg(target_os = "macos")]
const NEORF_MACOS_KEYCHAIN_ACCOUNT: &str = "accounts-master-key";
#[cfg(target_os = "macos")]
const NEORF_MACOS_PAYLOAD_MAGIC: &[u8; 4] = b"NRF1";

#[cfg(target_os = "macos")]
fn neorf_macos_keychain_read_key() -> Result<Option<Vec<u8>>, String> {
    let output = std::process::Command::new("/usr/bin/security")
        .args([
            "find-generic-password",
            "-s",
            NEORF_MACOS_KEYCHAIN_SERVICE,
            "-a",
            NEORF_MACOS_KEYCHAIN_ACCOUNT,
            "-w",
        ])
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .map_err(|error| format!("无法访问 macOS 钥匙串：{error}"))?;
    if !output.status.success() {
        return Ok(None);
    }
    let text = String::from_utf8_lossy(&output.stdout);
    let decoded = base64::engine::general_purpose::STANDARD
        .decode(text.trim())
        .map_err(|_| "macOS 钥匙串中的账号密钥格式损坏".to_owned())?;
    if decoded.len() != 32 {
        return Err("macOS 钥匙串中的账号密钥长度不正确".to_owned());
    }
    Ok(Some(decoded))
}

#[cfg(target_os = "macos")]
fn neorf_macos_keychain_write_key(key: &[u8]) -> Result<(), String> {
    let encoded = base64::engine::general_purpose::STANDARD.encode(key);
    let status = std::process::Command::new("/usr/bin/security")
        .args([
            "add-generic-password",
            "-U",
            "-s",
            NEORF_MACOS_KEYCHAIN_SERVICE,
            "-a",
            NEORF_MACOS_KEYCHAIN_ACCOUNT,
            "-w",
            &encoded,
        ])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status()
        .map_err(|error| format!("无法写入 macOS 钥匙串：{error}"))?;
    if !status.success() {
        return Err("无法把账号密钥写入 macOS 钥匙串".to_owned());
    }
    Ok(())
}

#[cfg(target_os = "macos")]
fn neorf_macos_master_key() -> Result<Vec<u8>, String> {
    if let Some(key) = neorf_macos_keychain_read_key()? {
        return Ok(key);
    }
    use ring::rand::SecureRandom;
    let mut key = vec![0u8; 32];
    ring::rand::SystemRandom::new()
        .fill(&mut key)
        .map_err(|_| "无法生成账号加密密钥".to_owned())?;
    neorf_macos_keychain_write_key(&key)?;
    Ok(key)
}

#[cfg(target_os = "macos")]
fn neorf_macos_seal(data: &[u8], nonce: &[u8; 12]) -> Result<Vec<u8>, String> {
    use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
    let key = neorf_macos_master_key()?;
    let unbound = UnboundKey::new(&AES_256_GCM, &key)
        .map_err(|_| "初始化账号加密密钥失败".to_owned())?;
    let sealing = LessSafeKey::new(unbound);
    let mut sealed = data.to_vec();
    sealing
        .seal_in_place_append_tag(
            Nonce::assume_unique_for_key(*nonce),
            Aad::empty(),
            &mut sealed,
        )
        .map_err(|_| "加密账号数据失败".to_owned())?;
    let mut output = Vec::with_capacity(4 + 12 + sealed.len());
    output.extend_from_slice(NEORF_MACOS_PAYLOAD_MAGIC);
    output.extend_from_slice(nonce);
    output.extend_from_slice(&sealed);
    Ok(output)
}

#[cfg(target_os = "macos")]
fn neorf_dpapi_protect(data: &[u8]) -> Result<Vec<u8>, String> {
    use ring::rand::SecureRandom;
    let mut nonce = [0u8; 12];
    ring::rand::SystemRandom::new()
        .fill(&mut nonce)
        .map_err(|_| "无法生成账号加密随机数".to_owned())?;
    neorf_macos_seal(data, &nonce)
}

#[cfg(target_os = "macos")]
fn neorf_dpapi_unprotect(data: &[u8]) -> Result<Vec<u8>, String> {
    use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
    if data.len() < 4 + 12 + 16 || &data[..4] != NEORF_MACOS_PAYLOAD_MAGIC {
        return Err("账号保护数据格式损坏".to_owned());
    }
    let mut nonce = [0u8; 12];
    nonce.copy_from_slice(&data[4..16]);
    let key = neorf_macos_master_key()?;
    let unbound = UnboundKey::new(&AES_256_GCM, &key)
        .map_err(|_| "初始化账号加密密钥失败".to_owned())?;
    let opening = LessSafeKey::new(unbound);
    let mut plain = data[16..].to_vec();
    let decrypted = opening
        .open_in_place(Nonce::assume_unique_for_key(nonce), Aad::empty(), &mut plain)
        .map_err(|_| "账号数据解密失败".to_owned())?;
    Ok(decrypted.to_vec())
}

#[cfg(not(any(windows, target_os = "macos")))]
fn neorf_dpapi_protect(_data: &[u8]) -> Result<Vec<u8>, String> {
    Err("当前系统没有可用的账号凭据保护".to_owned())
}

#[cfg(not(any(windows, target_os = "macos")))]
fn neorf_dpapi_unprotect(_data: &[u8]) -> Result<Vec<u8>, String> {
    Err("当前系统没有可用的账号凭据保护".to_owned())
}

pub fn neorf_protect_accounts_payload(plaintext: String) -> Result<String, String> {
    let encrypted = neorf_dpapi_protect(plaintext.as_bytes())?;
    Ok(base64::engine::general_purpose::STANDARD.encode(encrypted))
}

pub fn neorf_unprotect_accounts_payload(payload: String) -> Result<String, String> {
    let encrypted = base64::engine::general_purpose::STANDARD
        .decode(payload.trim())
        .map_err(|_| "账号保护数据格式损坏".to_owned())?;
    let plaintext = neorf_dpapi_unprotect(&encrypted)?;
    String::from_utf8(plaintext).map_err(|_| "账号保护内容不是有效文本".to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn account_payload_round_trips_through_windows_protection() {
        let plaintext = r#"[{"access_token":"example-secret"}]"#;
        let protected = neorf_protect_accounts_payload(plaintext.to_owned()).unwrap();
        assert_ne!(protected, plaintext);
        assert!(!protected.contains("example-secret"));
        assert_eq!(
            neorf_unprotect_accounts_payload(protected).unwrap(),
            plaintext
        );
    }

    #[test]
    fn malformed_protected_payload_is_rejected() {
        assert!(neorf_unprotect_accounts_payload("not-base64".to_owned()).is_err());
        assert!(neorf_unprotect_accounts_payload("AAAA".to_owned()).is_err());
    }

    #[test]
    fn offline_accounts_are_stable_and_use_offline_provider() {
        let first = neorf_offline_account("NeoRF_Test".to_owned()).unwrap();
        let second = neorf_offline_account("NeoRF_Test".to_owned()).unwrap();
        assert_eq!(first.uuid, second.uuid);
        assert_eq!(first.account_id, second.account_id);
        assert_eq!(first.provider, "offline");
        assert_eq!(first.account_id, format!("offline:{}", first.uuid));
    }

    #[test]
    fn offline_account_rejects_invalid_names() {
        assert!(neorf_offline_account("".to_owned()).is_err());
        assert!(neorf_offline_account("ab".to_owned()).is_err());
        assert!(neorf_offline_account("bad name".to_owned()).is_err());
        assert!(neorf_offline_account("玩家".to_owned()).is_err());
    }

    #[test]
    fn legacy_yggdrasil_account_migrates_to_authlib() {
        let account = crate::authenticator::NeoRFAccount {
            account_id: String::new(),
            access_token: "access".into(),
            client_token: "client".into(),
            uuid: "00112233445566778899aabbccddeeff".into(),
            name: "Alex".into(),
            refresh_token: None,
            user_properties: "{}".into(),
            meta: crate::authenticator::NeoRFAccountMeta::offline(NeoRFAccountType::Mojang, true),
            xbox_account: None,
            profile: crate::authenticator::NeoRFAccountProfile::default(),
            client_id: None,
            auth_server: Some("https://example.com/api/yggdrasil/authserver/".into()),
            user_info: None,
            authlib_server: None,
        };
        let migrated = neorf_normalize_account(account.clone());
        assert_eq!(migrated.kind(), NeoRFAccountType::Authlib);
        assert!(!migrated.account_id.is_empty());
        assert_eq!(
            migrated.auth_server.as_deref(),
            Some("https://example.com/api/yggdrasil/")
        );
    }
}
