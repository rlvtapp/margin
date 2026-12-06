//! HTTP routes: the phone's device and subscription calls, and the hooks providers call.
//!
//! Bodies are read as raw bytes and parsed here, so a provider's handshake or an odd content
//! type never gets in the way, and every error maps to the status codes in the protocol.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use axum::body::Bytes;
use axum::extract::{ConnectInfo, DefaultBodyLimit, MatchedPath, Path, Query, Request, State};
use axum::http::{header, Extensions, HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use base64::engine::general_purpose::{STANDARD, URL_SAFE};
use base64::Engine;
use serde::Deserialize;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use tokio::sync::Semaphore;
use tokio::task::JoinSet;
use tower::limit::ConcurrencyLimitLayer;

use crate::apns::{Push, PushOutcome, PushSender, PushType};
use crate::config::is_valid_topic;
use crate::store::{constant_time_eq, Device, Environment, Kind, Store, StoreError, Target};

/// Largest request body accepted, in bytes.
pub const BODY_LIMIT: usize = 64 * 1024;

/// Shortest gap between two new-mail pushes (or verification pushes) for one subscription, in ms.
pub const PUSH_INTERVAL_MS: i64 = 10_000;

/// Maximum accepted length of a JMAP `verificationCode`, in bytes.
pub const MAX_VERIFICATION_CODE_LEN: usize = 256;

/// Maximum concurrent in-flight HTTP requests accepted by the router.
pub const MAX_CONCURRENT_REQUESTS: usize = 256;

/// Maximum time a single HTTP request handler may run before timing out.
pub const REQUEST_TIMEOUT: Duration = Duration::from_secs(15);

/// Maximum concurrent APNs deliveries during a single Gmail Pub/Sub fan-out.
pub const GMAIL_FANOUT_CONCURRENCY: usize = 8;

/// Overall timeout for a Gmail Pub/Sub fan-out so slow APNs calls stay under Pub/Sub's deadline.
pub const GMAIL_FANOUT_TIMEOUT: Duration = Duration::from_secs(8);

/// Maximum number of per-IP entries retained in the in-memory rate limiter.
const MAX_RATE_LIMIT_IPS: usize = 10_000;

/// Current time in milliseconds. Replaceable so tests can move time forward.
pub type Clock = Arc<dyn Fn() -> i64 + Send + Sync>;

/// The wall clock.
pub fn system_clock() -> Clock {
    Arc::new(|| {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0)
    })
}

#[derive(Clone)]
struct Bucket {
    tokens: f64,
    last: Instant,
}

impl Bucket {
    fn new(capacity: f64, now: Instant) -> Self {
        Self {
            tokens: capacity,
            last: now,
        }
    }

    fn take(&mut self, capacity: f64, refill_per_sec: f64, now: Instant) -> bool {
        let elapsed = now.saturating_duration_since(self.last).as_secs_f64();
        self.tokens = (self.tokens + elapsed * refill_per_sec).min(capacity);
        self.last = now;
        if self.tokens >= 1.0 {
            self.tokens -= 1.0;
            true
        } else {
            false
        }
    }
}

struct RateLimiterState {
    global: Bucket,
    per_ip: HashMap<String, Bucket>,
}

/// Lightweight in-memory token bucket limiter (per-IP with a global backstop).
pub struct RateLimiter {
    per_ip_capacity: f64,
    per_ip_refill: f64,
    global_capacity: f64,
    global_refill: f64,
    state: Mutex<RateLimiterState>,
}

impl RateLimiter {
    pub fn new(
        per_ip_capacity: f64,
        per_ip_refill: f64,
        global_capacity: f64,
        global_refill: f64,
    ) -> Self {
        let now = Instant::now();
        Self {
            per_ip_capacity,
            per_ip_refill,
            global_capacity,
            global_refill,
            state: Mutex::new(RateLimiterState {
                global: Bucket::new(global_capacity, now),
                per_ip: HashMap::new(),
            }),
        }
    }

    pub fn allow(&self, key: &str) -> bool {
        let now = Instant::now();
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if !state
            .global
            .take(self.global_capacity, self.global_refill, now)
        {
            return false;
        }
        if !state.per_ip.contains_key(key) && state.per_ip.len() >= MAX_RATE_LIMIT_IPS {
            state
                .per_ip
                .retain(|_, b| now.saturating_duration_since(b.last) < Duration::from_secs(300));
            if state.per_ip.len() >= MAX_RATE_LIMIT_IPS {
                state.per_ip.clear();
            }
        }
        let bucket = state
            .per_ip
            .entry(key.to_string())
            .or_insert_with(|| Bucket::new(self.per_ip_capacity, now));
        bucket.take(self.per_ip_capacity, self.per_ip_refill, now)
    }
}

impl Default for RateLimiter {
    fn default() -> Self {
        Self::new(60.0, 1.0, 300.0, 20.0)
    }
}

/// Shared state for every request.
#[derive(Clone)]
pub struct AppState {
    pub store: Arc<Store>,
    pub sender: Arc<dyn PushSender>,
    /// Base address used to build hook URLs, without a trailing slash.
    pub public_url: String,
    pub gmail_push_token: String,
    /// Optional allowlist of APNs topics; when empty, any valid reverse-DNS ASCII topic is allowed.
    pub allowed_topics: Vec<String>,
    pub rate_limiter: Arc<RateLimiter>,
    pub clock: Clock,
}

/// Builds the router with all routes, body/concurrency/timeout limits and redacted request logging.
pub fn router(state: AppState) -> Router {
    Router::new()
        .route("/healthz", get(healthz))
        .route("/v1/devices", post(register_device))
        .route("/v1/devices/{id}", delete(delete_device))
        .route("/v1/subscriptions", post(create_subscription))
        .route("/v1/subscriptions/{id}", delete(delete_subscription))
        .route("/v1/hooks/graph/{id}", post(graph_hook))
        .route("/v1/hooks/jmap/{id}", post(jmap_hook))
        .route("/v1/hooks/gmail", post(gmail_hook))
        .route_layer(middleware::from_fn(log_request))
        .layer(middleware::from_fn(request_timeout))
        .layer(ConcurrencyLimitLayer::new(MAX_CONCURRENT_REQUESTS))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
        .with_state(state)
}

/// Logs method, matched route template and status only. Raw path parameters and query strings are
/// never logged, so JMAP/Graph capability secrets and Pub/Sub tokens stay out of logs.
async fn log_request(request: Request, next: Next) -> Response {
    let method = request.method().clone();
    let path = request
        .extensions()
        .get::<MatchedPath>()
        .map(|matched| matched.as_str().to_string())
        .unwrap_or_else(|| "<unmatched>".to_string());
    let response = next.run(request).await;
    tracing::info!(%method, %path, status = response.status().as_u16(), "request");
    response
}

/// Bounds request execution time so stalled handlers cannot pile up indefinitely.
async fn request_timeout(request: Request, next: Next) -> Response {
    match tokio::time::timeout(REQUEST_TIMEOUT, next.run(request)).await {
        Ok(response) => response,
        Err(_) => {
            tracing::warn!("request timed out");
            ApiError(StatusCode::GATEWAY_TIMEOUT, "request timed out").into_response()
        }
    }
}

/// An error answer: a status and a short reason in JSON.
struct ApiError(StatusCode, &'static str);

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        let mut response = (self.0, Json(json!({ "error": self.1 }))).into_response();
        if self.0 == StatusCode::TOO_MANY_REQUESTS {
            response
                .headers_mut()
                .insert(header::RETRY_AFTER, HeaderValue::from_static("1"));
        }
        response
    }
}

impl From<StoreError> for ApiError {
    fn from(error: StoreError) -> Self {
        match error {
            StoreError::Db(db_err) => {
                tracing::error!(error = %db_err, "database error");
                ApiError(StatusCode::INTERNAL_SERVER_ERROR, "internal error")
            }
            StoreError::TokenOwnedByAnotherDevice => {
                ApiError(StatusCode::FORBIDDEN, "token belongs to another device")
            }
            StoreError::LimitExceeded(message) => ApiError(StatusCode::TOO_MANY_REQUESTS, message),
        }
    }
}

type ApiResult = Result<Response, ApiError>;

async fn run_db<T, F>(store: &Arc<Store>, f: F) -> Result<T, ApiError>
where
    T: Send + 'static,
    F: FnOnce(&Store) -> Result<T, StoreError> + Send + 'static,
{
    let store = Arc::clone(store);
    tokio::task::spawn_blocking(move || f(&store))
        .await
        .map_err(|error| {
            tracing::error!(%error, "database worker task failed");
            ApiError(StatusCode::INTERNAL_SERVER_ERROR, "internal error")
        })?
        .map_err(ApiError::from)
}

fn parse_json<T: for<'de> Deserialize<'de>>(body: &[u8]) -> Result<T, ApiError> {
    serde_json::from_slice(body).map_err(|_| ApiError(StatusCode::BAD_REQUEST, "invalid JSON body"))
}

fn client_rate_key(headers: &HeaderMap, peer: Option<SocketAddr>) -> String {
    if let Some(ip) = headers
        .get("fly-client-ip")
        .and_then(|v| v.to_str().ok())
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        return ip.to_string();
    }
    if let Some(ip) = headers
        .get("x-forwarded-for")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.split(',').next())
        .map(str::trim)
        .filter(|v| !v.is_empty())
    {
        return ip.to_string();
    }
    if let Some(addr) = peer {
        return addr.ip().to_string();
    }
    "unknown".to_string()
}

fn check_rate_limit(
    state: &AppState,
    headers: &HeaderMap,
    peer: Option<SocketAddr>,
) -> Result<(), ApiError> {
    let key = client_rate_key(headers, peer);
    if !state.rate_limiter.allow(&key) {
        return Err(ApiError(
            StatusCode::TOO_MANY_REQUESTS,
            "rate limit exceeded",
        ));
    }
    Ok(())
}

/// Finds the device behind `Authorization: Bearer <secret>`.
async fn authenticate(state: &AppState, headers: &HeaderMap) -> Result<Device, ApiError> {
    let unauthorized = ApiError(StatusCode::UNAUTHORIZED, "missing or invalid device secret");
    let secret = headers
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .map(str::trim)
        .filter(|secret| !secret.is_empty())
        .ok_or(ApiError(unauthorized.0, unauthorized.1))?
        .to_string();
    run_db(&state.store, move |store| store.authenticate(&secret))
        .await?
        .ok_or(unauthorized)
}

fn is_hex(value: &str) -> bool {
    !value.is_empty() && value.bytes().all(|b| b.is_ascii_hexdigit())
}

// ---- Health ----

async fn healthz(State(state): State<AppState>) -> ApiResult {
    run_db(&state.store, |store| store.ping()).await?;
    Ok("ok".into_response())
}

// ---- Devices ----

#[derive(Deserialize)]
struct RegisterDevice {
    token: String,
    environment: String,
    topic: String,
}

async fn register_device(
    State(state): State<AppState>,
    headers: HeaderMap,
    extensions: Extensions,
    body: Bytes,
) -> ApiResult {
    let peer = extensions.get::<ConnectInfo<SocketAddr>>().map(|c| c.0);
    check_rate_limit(&state, &headers, peer)?;
    let authenticated_device_id = if headers.contains_key(header::AUTHORIZATION) {
        Some(authenticate(&state, &headers).await?.id)
    } else {
        None
    };

    let request: RegisterDevice = parse_json(&body)?;
    let token = request.token.trim().to_ascii_lowercase();
    if !is_hex(&token) || token.len() > 200 {
        return Err(ApiError(
            StatusCode::BAD_REQUEST,
            "token must be the APNs token in hex",
        ));
    }
    let environment = Environment::parse(&request.environment).ok_or(ApiError(
        StatusCode::BAD_REQUEST,
        "environment must be production or sandbox",
    ))?;
    let topic = request.topic;
    if !is_valid_topic(&topic) {
        return Err(ApiError(
            StatusCode::BAD_REQUEST,
            "topic must be a valid reverse-DNS app bundle id",
        ));
    }
    if !state.allowed_topics.is_empty() && !state.allowed_topics.iter().any(|t| t == &topic) {
        return Err(ApiError(StatusCode::FORBIDDEN, "topic is not allowed"));
    }

    let now = (state.clock)();
    let (device, secret) = run_db(&state.store, move |store| {
        store.register_device(
            &token,
            environment,
            &topic,
            authenticated_device_id.as_deref(),
            now,
        )
    })
    .await?;
    Ok((
        StatusCode::CREATED,
        Json(json!({ "device": device, "secret": secret })),
    )
        .into_response())
}

async fn delete_device(
    State(state): State<AppState>,
    Path(id): Path<String>,
    headers: HeaderMap,
) -> ApiResult {
    let device = authenticate(&state, &headers).await?;
    if !constant_time_eq(device.id.as_bytes(), id.as_bytes()) {
        return Err(ApiError(StatusCode::FORBIDDEN, "not this device"));
    }
    let device_id = device.id;
    run_db(&state.store, move |store| store.delete_device(&device_id)).await?;
    Ok(StatusCode::NO_CONTENT.into_response())
}

// ---- Subscriptions ----

#[derive(Deserialize)]
struct CreateSubscription {
    kind: String,
    account: String,
    address_hash: Option<String>,
}

async fn create_subscription(
    State(state): State<AppState>,
    headers: HeaderMap,
    extensions: Extensions,
    body: Bytes,
) -> ApiResult {
    let peer = extensions.get::<ConnectInfo<SocketAddr>>().map(|c| c.0);
    check_rate_limit(&state, &headers, peer)?;
    let device = authenticate(&state, &headers).await?;
    let request: CreateSubscription = parse_json(&body)?;
    let kind = Kind::parse(&request.kind).ok_or(ApiError(
        StatusCode::BAD_REQUEST,
        "kind must be graph, gmail or jmap",
    ))?;
    let account = request.account.trim().to_string();
    if account.is_empty() || account.len() > 256 {
        return Err(ApiError(StatusCode::BAD_REQUEST, "account is required"));
    }
    let address_hash = match kind {
        Kind::Gmail => {
            let hash = request
                .address_hash
                .map(|hash| hash.trim().to_ascii_lowercase())
                .filter(|hash| hash.len() == 64 && is_hex(hash))
                .ok_or(ApiError(
                    StatusCode::BAD_REQUEST,
                    "address_hash must be the sha256 hex of the lowercased address",
                ))?;
            Some(hash)
        }
        // Only gmail needs the hash; it is not stored for the others.
        Kind::Graph | Kind::Jmap => None,
    };
    let device_id = device.id;
    let now = (state.clock)();
    let created = run_db(&state.store, move |store| {
        store.create_subscription(&device_id, kind, &account, address_hash.as_deref(), now)
    })
    .await?;
    let url = match kind {
        Kind::Graph => format!("{}/v1/hooks/graph/{}", state.public_url, created.id),
        Kind::Jmap => format!("{}/v1/hooks/jmap/{}", state.public_url, created.id),
        // Gmail pings arrive through the one shared Pub/Sub push endpoint.
        Kind::Gmail => format!("{}/v1/hooks/gmail", state.public_url),
    };
    let mut answer = json!({ "id": created.id, "url": url });
    if let Some(client_state) = created.client_state {
        answer["client_state"] = Value::String(client_state);
    }
    Ok((StatusCode::CREATED, Json(answer)).into_response())
}

async fn delete_subscription(
    State(state): State<AppState>,
    Path(id): Path<String>,
    headers: HeaderMap,
) -> ApiResult {
    let device = authenticate(&state, &headers).await?;
    let device_id = device.id;
    let deleted = run_db(&state.store, move |store| {
        store.delete_subscription(&device_id, &id)
    })
    .await?;
    if deleted {
        Ok(StatusCode::NO_CONTENT.into_response())
    } else {
        Err(ApiError(StatusCode::NOT_FOUND, "no such subscription"))
    }
}

// ---- Hooks ----

#[derive(Deserialize)]
struct GraphNotifications {
    #[serde(default)]
    value: Vec<GraphNotification>,
}

#[derive(Deserialize)]
struct GraphNotification {
    #[serde(rename = "clientState")]
    client_state: Option<String>,
}

async fn graph_hook(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Query(query): Query<HashMap<String, String>>,
    body: Bytes,
) -> ApiResult {
    // Only known Graph subscriptions answer validation or notification requests.
    let target = run_db(&state.store, move |store| store.target(Kind::Graph, &id))
        .await?
        .ok_or(ApiError(StatusCode::NOT_FOUND, "no such subscription"))?;
    if let Some(token) = query.get("validationToken") {
        return Ok((
            StatusCode::OK,
            [
                (
                    header::CONTENT_TYPE,
                    HeaderValue::from_static("text/plain; charset=utf-8"),
                ),
                (
                    HeaderName::from_static("x-content-type-options"),
                    HeaderValue::from_static("nosniff"),
                ),
            ],
            token.clone(),
        )
            .into_response());
    }
    let notifications: GraphNotifications = parse_json(&body)?;
    let expected = target.client_state.clone().unwrap_or_default();
    for item in notifications.value {
        let matches = item.client_state.is_some_and(|given| {
            !expected.is_empty() && constant_time_eq(given.as_bytes(), expected.as_bytes())
        });
        if matches {
            push_new_mail(&state, &target).await?;
            break;
        }
    }
    Ok(StatusCode::ACCEPTED.into_response())
}

async fn jmap_hook(
    State(state): State<AppState>,
    Path(id): Path<String>,
    body: Bytes,
) -> ApiResult {
    let target = run_db(&state.store, move |store| store.target(Kind::Jmap, &id))
        .await?
        .ok_or(ApiError(StatusCode::NOT_FOUND, "no such subscription"))?;
    let object: Value = parse_json(&body)?;
    match object.get("@type").and_then(Value::as_str) {
        Some("StateChange") => push_new_mail(&state, &target).await?,
        Some("PushVerification") => {
            let code = object
                .get("verificationCode")
                .and_then(Value::as_str)
                .ok_or(ApiError(
                    StatusCode::BAD_REQUEST,
                    "verificationCode is missing",
                ))?;
            if code.is_empty() || code.len() > MAX_VERIFICATION_CODE_LEN {
                return Err(ApiError(
                    StatusCode::BAD_REQUEST,
                    "verificationCode is invalid",
                ));
            }
            push_verification(&state, &target, code).await?;
        }
        _ => {}
    }
    Ok(StatusCode::ACCEPTED.into_response())
}

#[derive(Deserialize)]
struct PubSubPush {
    message: PubSubMessage,
}

#[derive(Deserialize)]
struct PubSubMessage {
    data: String,
}

#[derive(Deserialize)]
struct GmailNotification {
    #[serde(rename = "emailAddress")]
    email_address: String,
}

async fn gmail_hook(
    State(state): State<AppState>,
    Query(query): Query<HashMap<String, String>>,
    body: Bytes,
) -> ApiResult {
    let given = query.get("token").map(String::as_str).unwrap_or("");
    if given.is_empty() || !constant_time_eq(given.as_bytes(), state.gmail_push_token.as_bytes()) {
        return Err(ApiError(StatusCode::FORBIDDEN, "wrong token"));
    }
    // A message that can't be read is acknowledged anyway: redelivering it won't help.
    let Some(address_hash) = gmail_address_hash(&body) else {
        tracing::warn!("ignored an unreadable gmail notification");
        return Ok(StatusCode::NO_CONTENT.into_response());
    };
    let targets = run_db(&state.store, move |store| {
        store.gmail_targets(&address_hash)
    })
    .await?;
    if targets.is_empty() {
        return Ok(StatusCode::NO_CONTENT.into_response());
    }

    let semaphore = Arc::new(Semaphore::new(GMAIL_FANOUT_CONCURRENCY));
    let mut tasks = JoinSet::new();
    for target in targets {
        let state = state.clone();
        let semaphore = Arc::clone(&semaphore);
        tasks.spawn(async move {
            let Ok(_permit) = semaphore.acquire_owned().await else {
                return;
            };
            if let Err(ApiError(_, reason)) = push_new_mail(&state, &target).await {
                tracing::warn!(kind = "gmail", reason, "failed to process gmail target");
            }
        });
    }

    let fanout = async {
        while tasks.join_next().await.is_some() {}
    };
    if tokio::time::timeout(GMAIL_FANOUT_TIMEOUT, fanout)
        .await
        .is_err()
    {
        tracing::warn!("gmail push fan-out timed out before all deliveries finished");
    }

    Ok(StatusCode::NO_CONTENT.into_response())
}

/// Decodes a Pub/Sub push body and returns the sha256 hex of the lowercased address.
fn gmail_address_hash(body: &[u8]) -> Option<String> {
    let push: PubSubPush = serde_json::from_slice(body).ok()?;
    let data = push.message.data.trim();
    let decoded = STANDARD
        .decode(data)
        .or_else(|_| URL_SAFE.decode(data))
        .ok()?;
    let notification: GmailNotification = serde_json::from_slice(&decoded).ok()?;
    let address = notification.email_address.trim().to_lowercase();
    if address.is_empty() {
        return None;
    }
    Some(hex::encode(Sha256::digest(address.as_bytes())))
}

// ---- Pushes ----

/// Sends the "new mail" alert for a subscription, at most once per [`PUSH_INTERVAL_MS`].
async fn push_new_mail(state: &AppState, target: &Target) -> Result<(), ApiError> {
    let sub_id = target.subscription_id.clone();
    let now = (state.clock)();
    let allowed = run_db(&state.store, move |store| {
        store.claim_push(&sub_id, now, PUSH_INTERVAL_MS)
    })
    .await?;
    if !allowed {
        return Ok(());
    }
    let payload = json!({
        "aps": {
            "alert": {
                "title-loc-key": "PUSH_NEW_MAIL_TITLE",
                "loc-key": "PUSH_NEW_MAIL",
            },
            "sound": "default",
            "content-available": 1,
            "mutable-content": 1,
            "thread-id": target.account,
        },
        "margin": {
            "account": target.account,
            "subscription": target.subscription_id,
        },
    });
    deliver(
        state,
        target,
        PushType::Alert,
        Some(target.subscription_id.clone()),
        payload,
    )
    .await
}

/// Sends the silent push that carries a JMAP verification code to the phone, throttled to at most
/// once per [`PUSH_INTERVAL_MS`].
async fn push_verification(state: &AppState, target: &Target, code: &str) -> Result<(), ApiError> {
    let sub_id = target.subscription_id.clone();
    let now = (state.clock)();
    let allowed = run_db(&state.store, move |store| {
        store.claim_verification(&sub_id, now, PUSH_INTERVAL_MS)
    })
    .await?;
    if !allowed {
        return Ok(());
    }
    let payload = json!({
        "aps": { "content-available": 1 },
        "margin": { "subscription": target.subscription_id, "verify": code },
    });
    deliver(state, target, PushType::Background, None, payload).await
}

async fn deliver(
    state: &AppState,
    target: &Target,
    push_type: PushType,
    collapse_id: Option<String>,
    payload: Value,
) -> Result<(), ApiError> {
    let push = Push {
        device_token: target.device.token.clone(),
        environment: target.device.environment,
        topic: target.device.topic.clone(),
        push_type,
        collapse_id,
        payload,
    };
    match state.sender.send(push).await {
        PushOutcome::Delivered => {}
        PushOutcome::Unregistered => {
            tracing::info!(
                kind = target.kind.as_str(),
                "device token invalid or unregistered; removing device"
            );
            let device_id = target.device.id.clone();
            run_db(&state.store, move |store| store.delete_device(&device_id)).await?;
        }
        PushOutcome::Failed(reason) => {
            tracing::warn!(kind = target.kind.as_str(), %reason, "push failed");
        }
    }
    Ok(())
}
