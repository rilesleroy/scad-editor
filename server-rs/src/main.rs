//! scad-editor server: serves the built UI (../dist) and the same API as the Node dev server
//! (server/plugin.ts), so the page can't tell them apart. File events go out as Server-Sent
//! Events instead of Vite's HMR channel.
//!
//!   GET /api/files · GET|PUT|DELETE /api/file?path= (project files only, GET also reads .csv; PUT &create=1 won't overwrite)
//!   POST /api/mkdir?path= · POST /api/move?from=&to= · GET /api/events (SSE)
//!   GET|PUT /api/keys · GET /api/chats · GET|PUT|DELETE /api/chat?id=
//!   POST /api/voice/session {settings} · GET /api/voice/voices · ANY /llm/<provider>/<path> · GET /api/metrics
//!
//! Run from scad-editor/ (`npm run serve`). Environment: CAD_ROOT (../hardware), DIST (dist), HOST (127.0.0.1), PORT (8080),
//! ALLOWED_HOSTS (extra Host names, comma separated), RUST_LOG, LOG_FORMAT=json,
//! <PROVIDER>_BASE_URL, *_API_KEY.

mod metrics;
mod projects;

use anyhow::{Context, anyhow, bail};
use axum::{
    Json, Router,
    body::{Body, Bytes},
    extract::{DefaultBodyLimit, MatchedPath, Path as UrlPath, Query, Request, State},
    http::{HeaderMap, HeaderValue, Method, StatusCode, Uri, header},
    middleware::{self, Next},
    response::{IntoResponse, Response, sse},
    routing::{any, get, post},
};
use futures_util::StreamExt;
use metrics::Metrics;
use notify::{EventKind, RecursiveMode, Watcher, event::ModifyKind};
use serde::Deserialize;
use serde_json::{Value, json};
use sha1::{Digest, Sha1};
use std::collections::HashMap;
use std::future::IntoFuture;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Instant, SystemTime};
use tokio::sync::broadcast;
use tokio_stream::wrappers::BroadcastStream;
use tower_http::services::{ServeDir, ServeFile};
use tracing::{Instrument, debug, error, info, info_span, instrument, warn};
use tracing_subscriber::{EnvFilter, Layer, layer::SubscriberExt, util::SubscriberInitExt};

const PROVIDERS_JSON: &str = include_str!("../../src/agent/providers.json");
const VOICE_AGENT_JSON: &str = include_str!("../../src/agent/voice-agent.json");
/// Request headers passed through to LLM providers; the key is added by us.
const FORWARD: [&str; 4] = ["content-type", "accept", "anthropic-version", "anthropic-beta"];
const UPSTREAM_HEADERS: [&str; 5] = ["content-type", "location", "request-id", "x-request-id", "retry-after"];

#[derive(Deserialize, Clone)]
#[serde(rename_all = "camelCase")]
struct Provider {
    id: String,
    label: String,
    kind: String,
    base: String,
    env: String,
    needs_key: bool,
}

#[derive(Deserialize)]
struct ProviderTable {
    llm: Vec<Provider>,
    voice: Provider,
}

struct App {
    root: PathBuf,
    root_str: String,
    key_file: PathBuf,
    chat_dir: PathBuf,
    voice_file: PathBuf,
    providers: Vec<Provider>, // LLMs
    voice: Provider,
    voice_agent: Value,
    allowed_hosts: Vec<String>,
    http: reqwest::Client,
    events: broadcast::Sender<(&'static str, String)>,
    tree_pending: AtomicBool,
    keys_lock: Mutex<()>,
    metrics: Metrics,
    /// Flips to true on shutdown, ending the never-ending event streams so the server can exit.
    stopping: tokio::sync::watch::Sender<bool>,
}

type Shared = Arc<App>;

// --- errors ------------------------------------------------------------------------

/// Any failure in an /api handler: 400 with the message as text, like the Node server.
#[derive(Debug)]
struct ApiError(StatusCode, String);

impl<E: Into<anyhow::Error>> From<E> for ApiError {
    fn from(e: E) -> Self {
        ApiError(StatusCode::BAD_REQUEST, format!("{:#}", e.into()))
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, self.1).into_response()
    }
}

type ApiResult<T = Response> = Result<T, ApiError>;

fn json_error(status: StatusCode, message: impl Into<String>) -> Response {
    (status, Json(json!({ "error": { "message": message.into() } }))).into_response()
}

// --- main ----------------------------------------------------------------------------

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    init_logging();
    let env = |k: &str, d: &str| std::env::var(k).unwrap_or_else(|_| d.to_owned());

    let root = std::fs::canonicalize(env("CAD_ROOT", "../hardware")).context("CAD_ROOT")?;
    let dist = PathBuf::from(env("DIST", "dist"));
    if !dist.join("index.html").exists() {
        warn!(dist = %dist.display(), "no built UI found; run `npm run build` in scad-editor");
    }
    let config = std::env::var("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|_| PathBuf::from(std::env::var("HOME").unwrap_or_default()).join(".config"))
        .join("scad-editor");
    let root_str = root.to_string_lossy().into_owned();
    let table: ProviderTable = serde_json::from_str(PROVIDERS_JSON)?;
    let voice_agent: Value = serde_json::from_str(VOICE_AGENT_JSON)?;
    let chat_dir = config.join("chats").join(&hex::encode(Sha1::digest(&root_str))[..12]);

    let app = Arc::new(App {
        root: root.clone(),
        root_str,
        key_file: config.join("keys.json"),
        chat_dir,
        voice_file: config.join("voice.json"),
        providers: table.llm,
        voice: table.voice,
        voice_agent,
        allowed_hosts: env("ALLOWED_HOSTS", "").split(',').map(str::trim).filter(|s| !s.is_empty()).map(str::to_owned).collect(),
        http: http_client()?,
        events: broadcast::channel(256).0,
        tree_pending: AtomicBool::new(false),
        keys_lock: Mutex::new(()),
        metrics: Metrics::new(),
        stopping: tokio::sync::watch::channel(false).0,
    });

    let _watcher = watch(app.clone())?;

    let api = api_router(app.clone());
    let router = api.fallback_service(ServeDir::new(&dist).fallback(ServeFile::new(dist.join("index.html"))));

    let addr = format!("{}:{}", env("HOST", "127.0.0.1"), env("PORT", "8080"));
    let listener = tokio::net::TcpListener::bind(&addr).await.with_context(|| format!("bind {addr}"))?;
    info!(%addr, root = %root.display(), dist = %dist.display(), "scad-editor server listening on http://{addr}");
    if !addr.starts_with("127.") && !addr.starts_with("localhost") {
        warn!("listening beyond localhost: there is no login, so anyone who can reach this port can edit files and spend your API keys");
    }
    // graceful shutdown waits for every response, and an LLM stream can run for minutes; a second
    // Ctrl-C or the grace period cuts them off (returning, not exit(), so responses finish cleanly)
    let mut stop = app.stopping.subscribe();
    let force = async move {
        let _ = stop.wait_for(|s| *s).await;
        tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = tokio::time::sleep(std::time::Duration::from_secs(5)) => {} }
    };
    tokio::select! {
        r = axum::serve(listener, router).with_graceful_shutdown(shutdown(app.clone())).into_future() => r?,
        _ = force => warn!("forced shutdown: dropped requests still in flight"),
    }
    info!("shut down");
    Ok(())
}

/// The JSON API router (shared with tests so the real routes are exercised over HTTP).
fn api_router(app: Shared) -> Router {
    Router::new()
        .route("/api/files", get(files))
        .route("/api/file", get(read_file).put(write_file).delete(delete_path))
        .route("/api/mkdir", post(mkdir))
        .route("/api/move", post(move_path))
        .route("/api/project", post(projects::project_api))
        .route("/api/keys", get(get_keys).put(put_keys))
        .route("/api/chats", get(list_chats))
        .route("/api/chat", get(get_chat).put(put_chat).delete(delete_chat))
        .route("/api/voice/session", post(voice_session))
        .route("/api/voice/voices", get(voice_voices))
        .route("/api/events", get(events))
        .route("/api/metrics", get(metrics))
        .route("/llm/{id}/{*rest}", any(llm))
        .route_layer(middleware::from_fn_with_state(app.clone(), observe))
        .layer(DefaultBodyLimit::max(64 << 20)) // chats and requests carry base64 renders
        .with_state(app)
}

/// Ctrl-C, or SIGTERM from a process manager (systemd, Docker, the editor's preview pane). Shutting
/// down cleanly lets in-flight responses finish.
async fn shutdown(app: Shared) {
    let mut term = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()).expect("SIGTERM handler");
    tokio::select! { _ = tokio::signal::ctrl_c() => {}, _ = term.recv() => {} }
    info!("shutting down");
    app.stopping.send_replace(true);
}

/// Logs to stderr (pretty, or JSON with LOG_FORMAT=json), filtered by RUST_LOG.
fn init_logging() {
    let filter = EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("scad_server=info,tower_http=warn"));
    let fmt = if std::env::var("LOG_FORMAT").as_deref() == Ok("json") {
        tracing_subscriber::fmt::layer().json().with_current_span(true).boxed()
    } else {
        tracing_subscriber::fmt::layer().compact().boxed()
    };
    tracing_subscriber::registry().with(filter).with(fmt).init();
}

/// The client for every upstream (LLM, voice) call. Redirects are never followed: otherwise a
/// provider could bounce the request — and its x-api-key / authorization header — to another host.
fn http_client() -> anyhow::Result<reqwest::Client> {
    Ok(reqwest::Client::builder()
        .connect_timeout(std::time::Duration::from_secs(10))
        .redirect(reqwest::redirect::Policy::none())
        .build()?)
}

// --- request middleware: origin check, span, timing ----------------------------------

/// Only this page may call the API: blocks DNS rebinding (Host) and other sites (Origin, and
/// Sec-Fetch-Site for the no-cors GETs an <img> or <script> sends without an Origin).
fn allowed(app: &App, headers: &HeaderMap) -> bool {
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or("");
    let name = host.rsplit_once(':').filter(|(_, port)| port.chars().all(|c| c.is_ascii_digit())).map_or(host, |(n, _)| n);
    let local = matches!(name, "localhost" | "127.0.0.1" | "[::1]") || app.allowed_hosts.iter().any(|h| h == name || h == host);
    let origin = headers.get(header::ORIGIN).and_then(|v| v.to_str().ok());
    let site = headers.get("sec-fetch-site"); // absent from curl and older browsers; "none" is the address bar
    local
        && origin.is_none_or(|o| o == format!("http://{host}") || o == format!("https://{host}"))
        && site.is_none_or(|s| s == "same-origin" || s == "none")
}

async fn observe(State(app): State<Shared>, req: Request, next: Next) -> Response {
    if !allowed(&app, req.headers()) {
        warn!(path = %req.uri().path(), host = ?req.headers().get(header::HOST), origin = ?req.headers().get(header::ORIGIN), "refused request from another origin");
        return (StatusCode::FORBIDDEN, "forbidden").into_response();
    }
    let method = req.method().clone();
    let route = req.extensions().get::<MatchedPath>().map_or_else(|| req.uri().path().to_owned(), |m| m.as_str().to_owned());
    let path = req.uri().path().to_owned();
    let span = info_span!("request", %method, %route);
    let start = Instant::now();
    let res = next.run(req).instrument(span.clone()).await;
    let ms = start.elapsed().as_secs_f64() * 1000.0;
    let status = res.status();
    if route == "/api/events" {
        return res; // long-lived; its duration means nothing
    }
    if route != "/api/metrics" {
        // the Server panel polls this every 3 s; counting it would swamp the real requests
        app.metrics.record(&format!("{method} {route}"), ms, status.is_client_error() || status.is_server_error(), 0);
    }
    let _e = span.enter();
    if status.is_server_error() {
        error!(status = status.as_u16(), ms = format_args!("{ms:.1}"), "{method} {path}");
    } else if route == "/api/metrics" || route == "/api/files" && method == Method::GET {
        debug!(status = status.as_u16(), ms = format_args!("{ms:.1}"), "{method} {path}");
    } else {
        info!(status = status.as_u16(), ms = format_args!("{ms:.1}"), "{method} {path}");
    }
    res
}

async fn metrics(State(app): State<Shared>) -> Json<Value> {
    let mut v = app.metrics.snapshot();
    v["sse_clients"] = json!(app.events.receiver_count());
    Json(v)
}

// --- project files -----------------------------------------------------------------

/// Models, their exports, the KiCad boards/schematics they're built around, and SPICE netlists.
const PROJECT_EXTS: [&str; 6] = [".scad", ".stl", ".kicad_pcb", ".kicad_sch", ".cir", ".sp"];
/// Optional project / part manifests (src/ui/manifest.ts), exact names.
const MANIFESTS: [&str; 2] = ["project.json", "part.json"];
/// The user-preference file (src/agent/prefs.ts), root only.
const PREFS: &str = "prefs.json";
/// Read-only support assets: listed, readable and watched, but never writable / deletable / movable.
const ASSET_EXTS: [&str; 12] = [
    ".md", ".txt", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".kicad_pro", ".3mf", ".pdf", ".csv",
];
const TYPES: &str = ".scad, .stl, .kicad_pcb, .kicad_sch, .cir or .sp";

fn is_project_file(p: &str) -> bool {
    if MANIFESTS.contains(&p.rsplit('/').next().unwrap_or(p)) {
        return true;
    }
    if p == PREFS {
        return true;
    }
    let lower = p.to_ascii_lowercase();
    // KiCad's _autosave-<name> copies would otherwise show up as a second board or schematic
    let base = lower.rsplit('/').next().unwrap_or(&lower);
    !base.starts_with("_autosave-") && PROJECT_EXTS.iter().any(|e| lower.ends_with(e))
}

/// Read-only support assets (never writable / deletable / movable): the finite allowlist.
fn is_asset(p: &str) -> bool {
    let lower = p.to_ascii_lowercase();
    ASSET_EXTS.iter().any(|e| lower.ends_with(e))
}

/// Everything but exports: an open page re-reads these when they change on disk.
fn is_live_file(p: &str) -> bool {
    (is_project_file(p) || is_asset(p)) && !p.to_ascii_lowercase().ends_with(".stl")
}

/// What GET /api/file may serve: everything write_file may write, plus the read-only assets.
fn is_readable(p: &str) -> bool {
    is_project_file(p) || is_asset(p)
}

/// Names the UI may create: no dot-files, nothing odd (same rule as the Node server).
fn valid_name(p: &str) -> bool {
    let word = |c: char| c.is_ascii_alphanumeric() || c == '_';
    p.split('/').all(|seg| {
        let mut cs = seg.chars();
        cs.next().is_some_and(word) && cs.all(|c| word(c) || " .()+-".contains(c))
    })
}

/// Join without touching the disk, resolving `..` lexically.
fn lexical_join(root: &Path, p: &str) -> PathBuf {
    let mut out = root.to_path_buf();
    for c in Path::new(p).components() {
        match c {
            Component::ParentDir => { out.pop(); }
            Component::Normal(s) => out.push(s),
            Component::RootDir | Component::Prefix(_) => out = PathBuf::from(c.as_os_str()), // absolute: caught below
            Component::CurDir => {}
        }
    }
    out
}

impl App {
    /// A client path inside the project, refusing anything (including via symlinks) that leaves it.
    fn safe(&self, p: &str) -> anyhow::Result<PathBuf> {
        let abs = lexical_join(&self.root, p);
        if !abs.starts_with(&self.root) {
            bail!("path is outside the project");
        }
        // the deepest part that exists decides where symlinks really lead; lstat, so a dangling
        // link stops the walk and fails canonicalize instead of letting a write create its target
        let mut existing = abs.as_path();
        while std::fs::symlink_metadata(existing).is_err() {
            existing = existing.parent().ok_or_else(|| anyhow!("path is outside the project"))?;
        }
        if !std::fs::canonicalize(existing)?.starts_with(&self.root) {
            bail!("path is outside the project");
        }
        Ok(abs)
    }

    /// An entry to remove or rename: only its folder is resolved, never the entry itself, so a stale
    /// (dangling) link inside the project can be cleaned up; removing or moving a link never touches its target.
    fn safe_entry(&self, p: &str) -> anyhow::Result<PathBuf> {
        let abs = lexical_join(&self.root, p);
        if !abs.starts_with(&self.root) || abs == self.root {
            bail!("path is outside the project");
        }
        let parent = abs.parent().context("no parent")?;
        self.safe(&parent.strip_prefix(&self.root)?.to_string_lossy())?;
        Ok(abs)
    }

    fn rel(&self, abs: &Path) -> Option<String> {
        let r = abs.strip_prefix(&self.root).ok()?;
        let s = r.to_string_lossy().into_owned(); // Unix only: a backslash is part of the name
        (!s.is_empty()).then_some(s)
    }
}

fn list(dir: &Path, app: &App, files: &mut Vec<String>, dirs: &mut Vec<String>) {
    // one unreadable folder (permissions, a directory removed mid-walk) must not fail the whole tree
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') || name == "node_modules" {
            continue;
        }
        let p = e.path();
        let Some(rel) = app.rel(&p) else { continue };
        match e.file_type() {
            Ok(t) if t.is_dir() => {
                dirs.push(rel.clone());
                list(&p, app, files, dirs);
            }
            // the relative path, not the basename: a nested prefs.json is neither listed nor writable
            Ok(_) if is_project_file(&rel) || is_asset(&rel) => files.push(rel),
            _ => {}
        }
    }
}

async fn files(State(app): State<Shared>) -> ApiResult<Json<Value>> {
    let (mut files, mut dirs) = (vec![], vec![]);
    list(&app.root, &app, &mut files, &mut dirs);
    files.sort();
    dirs.sort();
    Ok(Json(json!({ "root": app.root_str, "files": files, "dirs": dirs, "readOnly": false })))
}

type Params = Query<HashMap<String, String>>;
fn param<'a>(q: &'a Params, k: &str) -> &'a str {
    q.get(k).map(String::as_str).unwrap_or("")
}

/// Content type for a readable path: project code is text; assets get their real type —
/// except SVG, which is served as `text/plain` so an uploaded SVG can never execute scripts.
fn mime_for(p: &str) -> &'static str {
    let lower = p.to_ascii_lowercase();
    if lower.ends_with(".png") { "image/png" }
    else if lower.ends_with(".jpg") || lower.ends_with(".jpeg") { "image/jpeg" }
    else if lower.ends_with(".gif") { "image/gif" }
    else if lower.ends_with(".webp") { "image/webp" }
    else if lower.ends_with(".pdf") { "application/pdf" }
    else if lower.ends_with(".csv") { "text/csv; charset=utf-8" }
    else if lower.ends_with(".kicad_pro") { "application/json" }
    else if lower.ends_with(".svg") { "text/plain; charset=utf-8" }
    else if lower.ends_with(".3mf") { "application/octet-stream" }
    else { "text/plain; charset=utf-8" }
}

async fn read_file(State(app): State<Shared>, q: Params) -> ApiResult {
    let p = param(&q, "path");
    // project files and read-only assets, as in the Node server and site/main.go
    if !is_readable(p) {
        bail_api("not a project file")?;
    }
    let data = tokio::fs::read(app.safe(p)?).await?;
    Ok((
        [
            (header::CONTENT_TYPE, HeaderValue::from_static(mime_for(p))),
            (header::X_CONTENT_TYPE_OPTIONS, HeaderValue::from_static("nosniff")),
        ],
        data,
    ).into_response())
}

#[instrument(skip_all, fields(path = param(&q, "path"), bytes = body.len()))]
async fn write_file(State(app): State<Shared>, q: Params, body: Bytes) -> ApiResult<&'static str> {
    let p = param(&q, "path");
    let abs = app.safe(p)?;
    if !is_project_file(p) {
        bail_api(format!("only {TYPES} files can be written"))?;
    }
    let exists = abs.exists();
    if exists && q.contains_key("create") {
        bail_api(format!("{p} already exists"))?;
    }
    if !exists && !valid_name(p) {
        bail_api(format!("invalid file name: {p}"))?; // existing files may keep odd names
    }
    if let Some(parent) = abs.parent() {
        tokio::fs::create_dir_all(parent).await?;
    }
    tokio::fs::write(&abs, &body).await?;
    Ok("ok")
}

fn bail_api(msg: impl Into<String>) -> ApiResult<()> {
    Err(ApiError(StatusCode::BAD_REQUEST, msg.into()))
}

#[instrument(skip_all, fields(path = param(&q, "path")))]
async fn delete_path(State(app): State<Shared>, q: Params) -> ApiResult<&'static str> {
    let p = param(&q, "path");
    if lexical_join(&app.root, p) == app.root {
        bail_api("cannot delete the project root")?;
    }
    let abs = app.safe_entry(p)?;
    if std::fs::symlink_metadata(&abs)?.is_dir() {
        let mut rd = std::fs::read_dir(&abs)?;
        if rd.any(|e| e.map(|e| e.file_name() != ".DS_Store").unwrap_or(true)) {
            bail_api(format!("{p} is not empty"))?;
        }
        // remove_dir refuses anything written since the check, so a racing save is never lost
        let _ = std::fs::remove_file(abs.join(".DS_Store"));
        std::fs::remove_dir(&abs)?;
    } else {
        if !is_project_file(p) {
            bail_api(format!("only {TYPES} files can be deleted"))?;
        }
        std::fs::remove_file(&abs)?; // a link goes, its target stays
    }
    Ok("ok")
}

async fn mkdir(State(app): State<Shared>, q: Params) -> ApiResult<&'static str> {
    let p = param(&q, "path");
    if !valid_name(p) {
        bail_api(format!("invalid folder name: {p}"))?;
    }
    let abs = app.safe(p)?;
    if abs.exists() {
        bail_api(format!("{p} already exists"))?;
    }
    std::fs::create_dir_all(abs)?;
    Ok("ok")
}

/// Rename without replacing: rename(2) silently replaces a destination created after the lstat
/// check. Reserve the name with an exclusive create first — the kernel returns EEXIST, not a
/// check-then-act — then rename over our own placeholder, which loses nothing.
fn rename_no_replace(a: &Path, b: &Path, is_dir: bool) -> std::io::Result<()> {
    if is_dir {
        std::fs::create_dir(b)?;
    } else {
        std::fs::OpenOptions::new().write(true).create_new(true).open(b)?;
    }
    if let Err(e) = std::fs::rename(a, b) {
        let _ = if is_dir { std::fs::remove_dir(b) } else { std::fs::remove_file(b) };
        return Err(e);
    }
    Ok(())
}

#[instrument(skip_all, fields(from = param(&q, "from"), to = param(&q, "to")))]
async fn move_path(State(app): State<Shared>, q: Params) -> ApiResult<&'static str> {
    let (from, to) = (param(&q, "from"), param(&q, "to"));
    if lexical_join(&app.root, from) == app.root {
        bail_api("cannot move the project root")?;
    }
    let (a, b) = (app.safe_entry(from)?, app.safe(to)?);
    if !valid_name(to) {
        bail_api(format!("invalid name: {to}"))?;
    }
    let is_dir = std::fs::symlink_metadata(&a)?.is_dir();
    if !is_dir && !is_project_file(to) {
        bail_api(format!("files must stay {TYPES}"))?;
    }
    // the same entry under another case is a case-only rename on a case-insensitive disk;
    // lstat, so a link renamed onto its own target can't replace the file with the link
    let same_entry = match std::fs::symlink_metadata(&b) {
        Ok(mb) => {
            use std::os::unix::fs::MetadataExt;
            let ma = std::fs::symlink_metadata(&a)?;
            let lower = |p: &Path| p.to_string_lossy().to_lowercase();
            if (ma.dev(), ma.ino()) != (mb.dev(), mb.ino()) || lower(&a) != lower(&b) {
                bail_api(format!("{to} already exists"))?;
            }
            true
        }
        Err(_) => false,
    };
    if is_dir && b.starts_with(&a) {
        bail_api("cannot move a folder into itself")?;
    }
    if let Some(parent) = b.parent() {
        std::fs::create_dir_all(parent)?;
    }
    if same_entry {
        std::fs::rename(&a, &b)?; // one entry under two spellings: a case-only rename
    } else {
        rename_no_replace(&a, &b, is_dir).map_err(|e| match e.kind() {
            std::io::ErrorKind::AlreadyExists => ApiError(StatusCode::BAD_REQUEST, format!("{to} already exists")),
            _ => ApiError::from(e),
        })?;
    }
    Ok("ok")
}

// --- file events ---------------------------------------------------------------------

/// Watch the project and push `scad:file` (a model, board, schematic or netlist changed), `scad:tree` (something appeared
/// or vanished) and `scad:resync` (events were lost) to every open page.
fn watch(app: Shared) -> anyhow::Result<notify::RecommendedWatcher> {
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let mut watcher = notify::recommended_watcher(move |res| { let _ = tx.send(res); })?;
    watcher.watch(&app.root, RecursiveMode::Recursive)?;
    tokio::spawn(async move {
        while let Some(res) = rx.recv().await {
            match res {
                Ok(ev) => on_fs_event(&app, ev),
                Err(e) => warn!(error = %e, "file watcher error"),
            }
        }
    });
    Ok(watcher)
}

fn on_fs_event(app: &Shared, ev: notify::Event) {
    if ev.need_rescan() {
        // the OS dropped events (often reported for the root, or with no paths): re-read everything
        let _ = app.events.send(("scad:resync", "{}".into()));
        return;
    }
    for path in &ev.paths {
        let Some(rel) = app.rel(path) else { continue };
        if rel.split('/').any(|s| s.starts_with('.') || s == "node_modules") {
            continue;
        }
        let live = is_live_file(&rel);
        // FSEvents coalesces bursts (create + write + delete arrive as one "created"), so whether
        // the path exists now decides what happened, not the reported kind
        let exists = path.exists();
        let kind = match ev.kind {
            EventKind::Create(_) | EventKind::Remove(_) | EventKind::Modify(ModifyKind::Name(_)) => Some(if exists { "add" } else { "unlink" }),
            EventKind::Modify(ModifyKind::Data(_) | ModifyKind::Any | ModifyKind::Other) => Some(if exists { "change" } else { "unlink" }),
            _ => None,
        };
        let Some(kind) = kind else { continue };
        debug!(%rel, kind, "file event");
        if live {
            let _ = app.events.send(("scad:file", json!({ "path": rel, "kind": kind }).to_string()));
        }
        if kind != "change" {
            tree_changed(app);
        }
    }
}

/// Coalesce bursts (a git checkout, an export of several STLs) into one tree refresh.
fn tree_changed(app: &Shared) {
    if app.tree_pending.swap(true, Ordering::SeqCst) {
        return;
    }
    let app = app.clone();
    tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(60)).await;
        app.tree_pending.store(false, Ordering::SeqCst);
        let _ = app.events.send(("scad:tree", "{}".into()));
    });
}

async fn events(State(app): State<Shared>) -> sse::Sse<impl futures_util::Stream<Item = Result<sse::Event, std::convert::Infallible>>> {
    info!(clients = app.events.receiver_count() + 1, "page connected for file events");
    let mut stopping = app.stopping.subscribe();
    let stopped = async move { let _ = stopping.wait_for(|s| *s).await; };
    let stream = BroadcastStream::new(app.events.subscribe()).take_until(stopped).map(|m| {
        Ok(match m {
            Ok((name, data)) => sse::Event::default().event(name).data(data),
            // fell behind and missed events: tell the page to re-read everything
            Err(_) => sse::Event::default().event("scad:resync").data("{}"),
        })
    });
    sse::Sse::new(stream).keep_alive(sse::KeepAlive::default())
}

// --- keys ------------------------------------------------------------------------------

impl App {
    fn provider(&self, id: &str) -> Option<&Provider> {
        self.providers.iter().find(|p| p.id == id)
    }

    /// Only a missing file means "no keys": a corrupt one is an error, so a save can't wipe the others.
    fn read_keys(&self) -> anyhow::Result<serde_json::Map<String, Value>> {
        match std::fs::read_to_string(&self.key_file) {
            Ok(text) => match serde_json::from_str(&text)? {
                Value::Object(m) => Ok(m),
                _ => bail!("{} is not a JSON object", self.key_file.display()),
            },
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Default::default()),
            Err(e) => Err(e.into()),
        }
    }

    fn key_for(&self, id: &str) -> (Option<String>, Option<&'static str>) {
        if let Some(k) = self.read_keys().ok().and_then(|m| m.get(id).and_then(Value::as_str).map(str::to_owned)).filter(|k| !k.is_empty()) {
            return (Some(k), Some("pasted"));
        }
        match self.provider(id).and_then(|p| std::env::var(&p.env).ok()).filter(|k| !k.is_empty()) {
            Some(k) => (Some(k), Some("env")),
            None => (None, None),
        }
    }

    fn key_status(&self) -> Value {
        Value::Array(self.providers.iter().map(|p| {
            let (k, source) = self.key_for(&p.id);
            let hint = k.as_deref().map(|k| format!("…{}", k.chars().rev().take(4).collect::<Vec<_>>().into_iter().rev().collect::<String>()));
            json!({ "id": p.id, "hasKey": k.is_some(), "hint": hint.unwrap_or_default(), "source": source })
        }).collect())
    }
}

/// Write a private file atomically (owner-only, in an owner-only directory).
fn write_private(path: &Path, data: &[u8]) -> anyhow::Result<()> {
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
    let dir = path.parent().context("no parent dir")?;
    std::fs::DirBuilder::new().recursive(true).mode(0o700).create(dir)?;
    // unique per write: handlers run in parallel, and two writes sharing a temp file corrupt it
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let tmp = path.with_extension(format!("{}.{}.tmp", std::process::id(), SEQ.fetch_add(1, Ordering::Relaxed)));
    let mut f = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&tmp)?;
    f.write_all(data)?;
    f.sync_all()?;
    std::fs::rename(tmp, path)?; // the new file is 0600 even if the old one wasn't
    Ok(())
}

async fn get_keys(State(app): State<Shared>) -> Json<Value> {
    Json(app.key_status())
}

#[derive(Deserialize)]
struct KeyUpdate {
    provider: String,
    key: Option<String>,
}

async fn put_keys(State(app): State<Shared>, Json(u): Json<KeyUpdate>) -> ApiResult<Json<Value>> {
    if app.provider(&u.provider).is_none() {
        bail_api(format!("unknown provider {}", u.provider))?;
    }
    {
        let _lock = app.keys_lock.lock().unwrap();
        let mut keys = app.read_keys()?;
        match u.key.as_deref().map(str::trim).filter(|k| !k.is_empty()) {
            Some(k) => { keys.insert(u.provider.clone(), json!(k)); }
            None => { keys.remove(&u.provider); }
        }
        write_private(&app.key_file, serde_json::to_string_pretty(&keys)?.as_bytes())?;
    }
    info!(provider = %u.provider, removed = u.key.as_deref().is_none_or(|k| k.trim().is_empty()), "API key updated"); // never the key itself
    Ok(Json(app.key_status()))
}

// --- chat history ----------------------------------------------------------------------

impl App {
    fn chat_file(&self, id: &str) -> anyhow::Result<PathBuf> {
        if id.is_empty() || id.len() > 64 || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
            bail!("invalid chat id: {id}");
        }
        Ok(self.chat_dir.join(format!("{id}.json")))
    }
}

/// The title is near the start of each file, so listing doesn't parse whole chats (renders make them big).
fn chat_title(file: &Path) -> String {
    let mut head = vec![0; 4096];
    let n = std::fs::File::open(file).and_then(|mut f| f.read(&mut head)).unwrap_or(0);
    let head = String::from_utf8_lossy(&head[..n]);
    head.find("\"title\":")
        .and_then(|i| serde_json::Deserializer::from_str(head[i + 8..].trim_start()).into_iter::<String>().next()?.ok())
        .unwrap_or_else(|| "untitled".into())
}

async fn list_chats(State(app): State<Shared>) -> ApiResult<Json<Value>> {
    let mut list = vec![];
    if let Ok(rd) = std::fs::read_dir(&app.chat_dir) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            let Some(id) = name.strip_suffix(".json") else { continue };
            let updated = e.metadata()?.modified()?.duration_since(SystemTime::UNIX_EPOCH)?.as_secs_f64() * 1000.0;
            list.push(json!({ "id": id, "title": chat_title(&e.path()), "updated": updated }));
        }
    }
    list.sort_by(|a, b| b["updated"].as_f64().partial_cmp(&a["updated"].as_f64()).unwrap());
    Ok(Json(Value::Array(list)))
}

async fn get_chat(State(app): State<Shared>, q: Params) -> ApiResult {
    let data = tokio::fs::read(app.chat_file(param(&q, "id"))?).await?;
    Ok(([(header::CONTENT_TYPE, "application/json")], data).into_response())
}

async fn put_chat(State(app): State<Shared>, q: Params, body: Bytes) -> ApiResult<&'static str> {
    let f = app.chat_file(param(&q, "id"))?;
    let c: Value = serde_json::from_slice(&body)?;
    if !c["title"].is_string() || !c["messages"].is_array() {
        bail_api("not a chat")?;
    }
    write_private(&f, &body)?;
    Ok("ok")
}

async fn delete_chat(State(app): State<Shared>, q: Params) -> ApiResult<&'static str> {
    match std::fs::remove_file(app.chat_file(param(&q, "id"))?) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.into()),
        _ => Ok("ok"),
    }
}

// --- LLM proxy -------------------------------------------------------------------------

/// Logs and records an upstream stream once it ends (or the page goes away mid-stream).
struct UpstreamDone {
    app: Shared,
    provider: String,
    status: u16,
    start: Instant,
    ttfb_ms: f64,
    bytes: AtomicU64,
}

impl Drop for UpstreamDone {
    fn drop(&mut self) {
        let total = self.start.elapsed().as_secs_f64() * 1000.0;
        let bytes = self.bytes.load(Ordering::Relaxed);
        let failed = self.status >= 400;
        self.app.metrics.record(&format!("llm {} total", self.provider), total, failed, bytes);
        info!(provider = %self.provider, status = self.status, ttfb_ms = format_args!("{:.0}", self.ttfb_ms), total_ms = format_args!("{total:.0}"), bytes, "llm response finished");
    }
}

/// The upstream path must stay under the provider's base (same rule as the Node server): no empty
/// first segment and no `.` or `..` segment in any spelling that resolves to one. axum has already
/// decoded `rest` once, and reqwest's URL parser still reads `%2e` as `.` and `\` as `/`.
fn under_base(rest: &str) -> bool {
    let p = rest.to_ascii_lowercase().replace("%2e", ".").replace("%2f", "/").replace("%5c", "\\");
    !p.starts_with(['/', '\\']) && p.split(['/', '\\']).all(|s| s != "." && s != "..")
}

/// The URL actually sent, if it is still under `base`. The parser drops tabs and newlines and ends
/// the path at a decoded `?` or `#`, turning `.\t.` or `..?` into `..` after `under_base` passed it,
/// so this checks what the parser made of the string rather than the string.
fn upstream_url(base: &str, rest: &str, query: Option<&str>) -> Option<reqwest::Url> {
    let root = reqwest::Url::parse(&format!("{}/", base.trim_end_matches('/'))).ok()?;
    let url = reqwest::Url::parse(&format!("{root}{rest}{}", query.map(|q| format!("?{q}")).unwrap_or_default())).ok()?;
    (url.origin() == root.origin() && url.path().starts_with(root.path())).then_some(url)
}

/// <NAME>_BASE_URL overrides the upstream, as it does for the providers' own SDKs.
fn base_url(p: &Provider) -> String {
    let base_env = format!("{}_BASE_URL", p.env.trim_end_matches("_API_KEY"));
    std::env::var(&base_env).unwrap_or(p.base.clone())
}

async fn llm(
    State(app): State<Shared>,
    UrlPath((id, rest)): UrlPath<(String, String)>,
    method: Method,
    uri: Uri,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    if !under_base(&rest) {
        return json_error(StatusCode::BAD_REQUEST, format!("invalid provider path {rest}"));
    }
    let Some(p) = app.provider(&id).cloned() else {
        return json_error(StatusCode::NOT_FOUND, format!("unknown provider {id}"));
    };
    let (key, _) = app.key_for(&id);
    if p.needs_key && key.is_none() {
        return json_error(StatusCode::UNAUTHORIZED, format!("No API key for {}. Paste one in the chat panel (Keys).", p.label));
    }
    let base = base_url(&p);
    let Some(url) = upstream_url(&base, &rest, uri.query()) else {
        return json_error(StatusCode::BAD_REQUEST, format!("invalid provider path {rest}"));
    };

    let mut out = HeaderMap::new();
    for h in FORWARD {
        if let Some(v) = headers.get(h) {
            out.insert(h, v.clone());
        }
    }
    if let Some(k) = key {
        let (name, value) = if p.kind == "anthropic" { ("x-api-key", k) } else { ("authorization", format!("Bearer {k}")) };
        match HeaderValue::from_str(&value) {
            Ok(mut v) => { v.set_sensitive(true); out.insert(name, v); }
            Err(_) => return json_error(StatusCode::BAD_REQUEST, format!("the {} key contains characters a header can't carry", p.label)),
        }
    }
    let start = Instant::now();
    let span = info_span!("llm", provider = %id, path = %rest, req_bytes = body.len());
    let send = app.http.request(method.clone(), url).headers(out);
    let send = if method == Method::GET || method == Method::HEAD { send } else { send.body(body) };
    let up = match send.send().instrument(span).await {
        Ok(r) => r,
        Err(e) => {
            app.metrics.record(&format!("llm {id} ttfb"), start.elapsed().as_secs_f64() * 1000.0, true, 0);
            warn!(provider = %id, error = %e, "llm upstream unreachable");
            return json_error(StatusCode::BAD_GATEWAY, format!("{} is unreachable: {e}", p.label));
        }
    };
    let ttfb_ms = start.elapsed().as_secs_f64() * 1000.0;
    let status = up.status();
    app.metrics.record(&format!("llm {id} ttfb"), ttfb_ms, status.as_u16() >= 400, 0);
    if !status.is_success() {
        warn!(provider = %id, status = status.as_u16(), "llm upstream returned an error");
    }

    let mut res = Response::builder().status(status);
    for h in UPSTREAM_HEADERS {
        if let Some(v) = up.headers().get(h) {
            res = res.header(h, v);
        }
    }
    let done = Arc::new(UpstreamDone { app: app.clone(), provider: id, status: status.as_u16(), start, ttfb_ms, bytes: AtomicU64::new(0) });
    // the closure owns `done`, so it reports when the stream ends or the page disconnects
    let stream = up.bytes_stream().map(move |chunk| {
        if let Ok(c) = &chunk {
            done.bytes.fetch_add(c.len() as u64, Ordering::Relaxed);
        }
        chunk
    });
    res.body(Body::from_stream(stream)).unwrap_or_else(|e| json_error(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))
}

// --- voice (ElevenLabs) -------------------------------------------------------------------

/// The agent config for the Voice area's settings over voice-agent.json (same rules as
/// applyVoiceSettings in src/agent/voice-agent.ts); errors on malformed input from the page.
fn apply_voice_settings(base: &Value, s: &Value) -> anyhow::Result<Value> {
    let mut out = base.clone();
    let text = |k: &str, max: usize| -> anyhow::Result<Option<String>> {
        match &s[k] {
            Value::Null => Ok(None),
            Value::String(v) if v.is_empty() => Ok(None),
            Value::String(v) if v.chars().count() <= max => Ok(Some(v.clone())),
            _ => bail!("voice {k} must be text under {max} characters"),
        }
    };
    let id = |k: &str| -> anyhow::Result<Option<String>> {
        let ok = |v: &str| (1..=64).contains(&v.len()) && v.chars().all(|c| c.is_ascii_alphanumeric() || "_.@:-".contains(c));
        match &s[k] {
            Value::Null => Ok(None),
            Value::String(v) if v.is_empty() => Ok(None),
            Value::String(v) if ok(v) => Ok(Some(v.clone())),
            _ => bail!("invalid voice {k}"),
        }
    };
    let (prompt, first, llm, lang, voice) = (text("prompt", 20000)?, text("firstMessage", 500)?, id("llm")?, id("language")?, id("voiceId")?);
    if !out["conversation_config"]["agent"].is_object() { return Ok(out) } // tests run without a base config
    let a = &mut out["conversation_config"]["agent"];
    if let Some(v) = first { a["first_message"] = json!(v) }
    if let Some(v) = lang { a["language"] = json!(v) }
    if let Some(v) = prompt { a["prompt"]["prompt"] = json!(v) }
    if let Some(v) = llm { a["prompt"]["llm"] = json!(v) }
    if let Some(v) = voice { out["conversation_config"]["tts"] = json!({ "voice_id": v }) }
    Ok(out)
}

/// Same hash as the Node server (sha1 of compact JSON), so switching servers doesn't re-sync the agent.
fn config_hash(v: &Value) -> String { hex::encode(Sha1::digest(v.to_string())) }

async fn voice_voices(State(app): State<Shared>) -> Response {
    let run = async {
        let id = app.voice.id.as_str();
        let (Some(key), _) = app.key_for(id) else { bail!("No ElevenLabs API key. Paste one under 🔑 API keys.") };
        let url = format!("{}/v2/voices?page_size=100&include_total_count=false&sort=name&sort_direction=asc", base_url(&app.voice).trim_end_matches('/'));
        let r = app.http.get(url).header("xi-api-key", key).send().await?;
        let status = r.status();
        let v: Value = serde_json::from_str(&r.text().await?)?;
        if !status.is_success() { bail!("ElevenLabs {}", status.as_u16()) }
        anyhow::Ok(Value::Array(v["voices"].as_array().cloned().unwrap_or_default().iter().map(|x| json!({
            "id": x["voice_id"], "name": x["name"], "category": x["category"], "preview": x["preview_url"], "labels": x["labels"],
        })).collect()))
    };
    match run.await {
        Ok(v) => Json(v).into_response(),
        Err(e) => json_error(StatusCode::BAD_GATEWAY, format!("{e:#}")),
    }
}

async fn voice_session(State(app): State<Shared>, body: Bytes) -> Response {
    let settings: Value = if body.is_empty() { Value::Null } else {
        match serde_json::from_slice(&body) { Ok(v) => v, Err(e) => return json_error(StatusCode::BAD_REQUEST, e.to_string()) }
    };
    let agent = match apply_voice_settings(&app.voice_agent, &settings) {
        Ok(a) => a,
        Err(e) => return json_error(StatusCode::BAD_REQUEST, format!("{e:#}")),
    };
    match voice_signed_url(&app, &base_url(&app.voice), &agent).await {
        Ok(v) => Json(v).into_response(),
        Err(e) => {
            warn!(error = %format!("{e:#}"), "voice session failed");
            json_error(StatusCode::BAD_GATEWAY, format!("{e:#}"))
        }
    }
}

/// Create the brainstorm agent on first use (or after it was deleted), re-sync it when
/// voice-agent.json changes, and return a signed conversation URL for the page.
#[instrument(skip_all)]
async fn voice_signed_url(app: &App, base: &str, config: &Value) -> anyhow::Result<Value> {
    let hash = config_hash(config);
    let id = app.voice.id.as_str();
    let (Some(key), _) = app.key_for(id) else { bail!("No ElevenLabs API key. Paste one under 🔑 API keys.") };
    let base = base.trim_end_matches('/');
    let call = |method: Method, path: String, body: Option<&Value>| {
        let mut req = app.http.request(method.clone(), format!("{base}{path}")).header("xi-api-key", &key);
        if let Some(b) = body {
            req = req.header("content-type", "application/json").body(b.to_string());
        }
        async move {
            let start = Instant::now();
            let r = req.send().await.map_err(|e| (599, e.to_string()))?;
            let status = r.status();
            let text = r.text().await.map_err(|e| (599, e.to_string()))?;
            info!(%method, %path, status = status.as_u16(), ms = format_args!("{:.0}", start.elapsed().as_secs_f64() * 1000.0), "elevenlabs call");
            if !status.is_success() {
                return Err((status.as_u16(), text.chars().take(300).collect::<String>()));
            }
            serde_json::from_str::<Value>(&text).map_err(|e| (599, e.to_string()))
        }
    };
    let not_found = |e: &(u16, String)| e.0 == 404;

    let saved: Value = std::fs::read_to_string(&app.voice_file).ok().and_then(|t| serde_json::from_str(&t).ok()).unwrap_or(Value::Null);
    let mut agent = saved["agent_id"].as_str().map(str::to_owned);
    let save = |id: &str| write_private(&app.voice_file, json!({ "agent_id": id, "hash": hash }).to_string().as_bytes());
    if let Some(id) = agent.clone().filter(|_| saved["hash"].as_str() != Some(&hash)) {
        match call(Method::PATCH, format!("/v1/convai/agents/{id}"), Some(config)).await {
            Ok(_) => { save(&id)?; info!(agent = %id, "voice agent updated to the current config"); }
            Err(e) if not_found(&e) => { warn!(agent = %id, "voice agent was deleted; creating a new one"); agent = None; }
            Err(e) => return Err(anyhow::anyhow!("ElevenLabs {} {}", e.0, e.1)),
        }
    }
    let create = || async {
        let created = call(Method::POST, "/v1/convai/agents/create".into(), Some(config)).await.map_err(|(s, m)| anyhow::anyhow!("ElevenLabs {s} {m}"))?;
        let id = created["agent_id"].as_str().context("ElevenLabs returned no agent_id")?.to_owned();
        save(&id)?;
        info!(agent = %id, "voice agent created");
        anyhow::Ok(id)
    };
    let signed = |id: &str| call(Method::GET, format!("/v1/convai/conversation/get-signed-url?agent_id={id}"), None);
    let agent = match agent {
        Some(id) => id,
        None => create().await?,
    };
    // the agent can vanish with the config unchanged (deleted in the dashboard, key for another account)
    let conv = |r: Result<Value, (u16, String)>| r.map_err(|(s, m)| anyhow::anyhow!("ElevenLabs {s} {m}"));
    match signed(&agent).await {
        Err(e) if not_found(&e) => {
            warn!(agent = %agent, "voice agent is gone; creating a new one");
            conv(signed(&create().await?).await)
        }
        r => conv(r),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_and_paths() {
        assert!(valid_name("parts/lid (v2).scad"));
        assert!(!valid_name(".hidden.scad"));
        assert!(!valid_name("a//b.scad"));
        assert!(!valid_name("würfel.scad")); // ASCII only, like JS \w
        let root = Path::new("/p/cad");
        assert_eq!(lexical_join(root, "a/../b.scad"), Path::new("/p/cad/b.scad"));
        assert!(!lexical_join(root, "../../etc/passwd").starts_with(root));
        assert!(!lexical_join(root, "/etc/passwd").starts_with(root));
    }

    #[test]
    fn title_from_head() {
        let dir = std::env::temp_dir().join(format!("scad-chat-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let f = dir.join("c.json");
        std::fs::write(&f, r#"{"title":"make the \"box\" taller — test","system":"x","messages":[]}"#).unwrap();
        assert_eq!(chat_title(&f), r#"make the "box" taller — test"#);
        std::fs::remove_dir_all(dir).unwrap();
    }

    fn test_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("scad-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::canonicalize(dir).unwrap()
    }

    fn test_app(root: PathBuf) -> Shared {
        Arc::new(App {
            root_str: root.to_string_lossy().into_owned(),
            key_file: root.join("keys.json"),
            chat_dir: root.join("chats"),
            voice_file: root.join("voice.json"),
            root,
            providers: vec![],
            voice: Provider { id: "elevenlabs".into(), label: String::new(), kind: "voice".into(), base: String::new(), env: String::new(), needs_key: false },
            voice_agent: Value::Null,
            allowed_hosts: vec![],
            http: http_client().unwrap(),
            events: broadcast::channel(16).0,
            tree_pending: AtomicBool::new(false),
            keys_lock: Mutex::new(()),
            metrics: Metrics::new(),
            stopping: tokio::sync::watch::channel(false).0,
        })
    }

    #[test]
    fn safe_refuses_dangling_symlinks() {
        let dir = test_dir("safe");
        let root = dir.join("cad");
        std::fs::create_dir(&root).unwrap();
        // a write through either link would create a file outside the project
        std::os::unix::fs::symlink("../outside/evil.stl", root.join("lib.stl")).unwrap();
        std::os::unix::fs::symlink("../nowhere", root.join("sub")).unwrap();
        let app = test_app(root);
        assert!(app.safe("lib.stl").is_err());
        assert!(app.safe("sub/x.scad").is_err());
        assert!(app.safe("new.scad").is_ok());
        assert!(app.safe("new/dir/x.scad").is_ok());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn stale_links_can_be_removed_but_never_followed() {
        let dir = test_dir("entry");
        let root = dir.join("cad");
        std::fs::create_dir_all(dir.join("outside")).unwrap();
        std::fs::write(dir.join("outside/real.scad"), "keep").unwrap();
        std::fs::create_dir(&root).unwrap();
        std::os::unix::fs::symlink("Gone.scad", root.join("alias.scad")).unwrap();
        std::os::unix::fs::symlink("../outside/real.scad", root.join("out.scad")).unwrap();
        let app = test_app(root.clone());
        // removing or renaming acts on the link itself
        assert!(app.safe_entry("alias.scad").is_ok());
        assert!(app.safe_entry("out.scad").is_ok());
        assert!(app.safe_entry("../outside/real.scad").is_err());
        assert!(app.safe_entry("").is_err());
        // reading or writing through them still refuses
        assert!(app.safe("alias.scad").is_err());
        assert!(app.safe("out.scad").is_err());
        assert_eq!(std::fs::read_to_string(dir.join("outside/real.scad")).unwrap(), "keep");
        std::fs::remove_dir_all(dir).unwrap();
    }

    fn query(kv: &[(&str, &str)]) -> Params {
        Query(kv.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect())
    }

    #[tokio::test]
    async fn move_allows_case_only_renames_but_never_clobbers() {
        let root = test_dir("move");
        std::fs::write(root.join("Bracket.scad"), "a").unwrap();
        std::fs::write(root.join("other.scad"), "b").unwrap();
        std::os::unix::fs::symlink("other.scad", root.join("alias.scad")).unwrap();
        let app = test_app(root.clone());
        let mv = |from, to| move_path(State(app.clone()), query(&[("from", from), ("to", to)]));
        assert!(mv("Bracket.scad", "bracket.scad").await.is_ok());
        assert!(std::fs::read_dir(&root).unwrap().any(|e| e.unwrap().file_name() == "bracket.scad"));
        assert!(mv("bracket.scad", "other.scad").await.is_err());
        // stat sees the link's target as the same file; renaming it there would replace the file with the link
        assert!(mv("alias.scad", "other.scad").await.is_err());
        assert_eq!(std::fs::read_to_string(root.join("other.scad")).unwrap(), "b");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn move_and_mkdir_refuse_dangling_links() {
        let dir = test_dir("dangling");
        let root = dir.join("cad");
        std::fs::create_dir_all(dir.join("outside")).unwrap();
        std::fs::create_dir(&root).unwrap();
        std::fs::write(root.join("a.scad"), "a").unwrap();
        std::os::unix::fs::symlink("../outside/gone", root.join("sub")).unwrap();
        let app = test_app(root.clone());
        assert!(move_path(State(app.clone()), query(&[("from", "a.scad"), ("to", "sub/a.scad")])).await.is_err());
        assert!(mkdir(State(app.clone()), query(&[("path", "sub/new")])).await.is_err());
        assert!(std::fs::read_dir(dir.join("outside")).unwrap().next().is_none());
        assert!(root.join("a.scad").exists());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn voice_settings_merge_and_validate() {
        let base: Value = serde_json::from_str(VOICE_AGENT_JSON).unwrap();
        let same = apply_voice_settings(&base, &json!({})).unwrap();
        assert_eq!(config_hash(&same), config_hash(&base)); // no settings: the defaults' agent, no re-sync
        let c = apply_voice_settings(&base, &json!({ "prompt": "be brief", "llm": "claude-opus-5-5", "voiceId": "abc123", "firstMessage": "" })).unwrap();
        assert_eq!(c["conversation_config"]["agent"]["prompt"]["prompt"], "be brief");
        assert_eq!(c["conversation_config"]["agent"]["prompt"]["llm"], "claude-opus-5-5");
        assert_eq!(c["conversation_config"]["tts"]["voice_id"], "abc123");
        assert_eq!(c["conversation_config"]["agent"]["first_message"], base["conversation_config"]["agent"]["first_message"]);
        assert!(apply_voice_settings(&base, &json!({ "voiceId": "../x" })).is_err());
        assert!(apply_voice_settings(&base, &json!({ "prompt": 3 })).is_err());
    }

    #[tokio::test]
    async fn voice_recreates_an_agent_that_vanished() {
        let root = test_dir("voice");
        let app = test_app(root.clone());
        std::fs::write(&app.key_file, r#"{"elevenlabs":"k"}"#).unwrap();
        let hash = config_hash(&Value::Null);
        std::fs::write(&app.voice_file, json!({ "agent_id": "old", "hash": hash }).to_string()).unwrap(); // config unchanged
        // fake ElevenLabs where only the agent it creates exists
        let fake = Router::new()
            .route("/v1/convai/agents/create", post(|| async { Json(json!({ "agent_id": "new" })) }))
            .route("/v1/convai/conversation/get-signed-url", get(|q: Params| async move {
                if param(&q, "agent_id") == "new" { Json(json!({ "signed_url": "wss://ok" })).into_response() } else { StatusCode::NOT_FOUND.into_response() }
            }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(axum::serve(listener, fake).into_future());
        assert_eq!(voice_signed_url(&app, &base, &Value::Null).await.unwrap(), json!({ "signed_url": "wss://ok" }));
        let saved: Value = serde_json::from_str(&std::fs::read_to_string(&app.voice_file).unwrap()).unwrap();
        assert_eq!(saved["agent_id"], "new");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn concurrent_private_writes_stay_whole() {
        let dir = test_dir("private");
        let f = dir.join("c.json");
        let bodies: Vec<String> = (0..8).map(|i| "x".repeat(1000 * (i + 1))).collect();
        std::thread::scope(|s| {
            for b in &bodies {
                let f = &f;
                s.spawn(move || for _ in 0..50 { write_private(f, b.as_bytes()).unwrap() });
            }
        });
        assert!(bodies.contains(&std::fs::read_to_string(&f).unwrap()));
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 1, "temp files left behind");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn rescan_resyncs_pages() {
        let dir = test_dir("rescan");
        let app = test_app(dir.clone());
        let mut rx = app.events.subscribe();
        let ev = notify::Event::new(EventKind::Other).set_flag(notify::event::Flag::Rescan).add_path(dir.clone());
        on_fs_event(&app, ev);
        assert_eq!(rx.try_recv().unwrap(), ("scad:resync", "{}".to_owned()));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn delete_removes_only_empty_folders() {
        let root = test_dir("delete");
        std::fs::create_dir_all(root.join("empty")).unwrap();
        std::fs::write(root.join("empty/.DS_Store"), "").unwrap();
        std::fs::create_dir_all(root.join("full")).unwrap();
        std::fs::write(root.join("full/a.scad"), "a").unwrap();
        let app = test_app(root.clone());
        assert!(delete_path(State(app.clone()), query(&[("path", "empty")])).await.is_ok());
        assert!(!root.join("empty").exists());
        assert!(delete_path(State(app.clone()), query(&[("path", "full")])).await.is_err());
        assert!(root.join("full/a.scad").exists());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn electronics_files_are_project_files() {
        for p in ["a.scad", "b/B.STL", "x.kicad_pcb", "x.kicad_sch", "psu.cir", "psu.SP"] {
            assert!(is_project_file(p), "{p}");
        }
        for p in ["notes.txt", "x.kicad_pro", "psu.cir.bak", "a.csp", "sp", "_autosave-x.kicad_pcb", "b/_autosave-x.kicad_sch"] {
            assert!(!is_project_file(p), "{p}");
        }
        for p in ["chair/project.json", "chair/case/part.json", "part.json"] {
            assert!(is_project_file(p) && is_live_file(p), "{p}");
        }
        for p in ["package.json", "chair/Project.json", "chair/myproject.json", "part.json.bak"] {
            assert!(!is_project_file(p), "{p}");
        }
        let root = test_dir("electronics");
        let app = test_app(root.clone());
        let put = |p| write_file(State(app.clone()), query(&[("path", p), ("create", "1")]), Bytes::from_static(b"x"));
        let mv = |from, to| move_path(State(app.clone()), query(&[("from", from), ("to", to)]));
        let rm = |p| delete_path(State(app.clone()), query(&[("path", p)]));
        assert!(put("psu.cir").await.is_ok());
        assert!(put("main.kicad_sch").await.is_ok());
        assert!(put("psu.cir").await.is_err()); // create=1 won't overwrite
        assert!(put("notes.txt").await.is_err());
        assert!(mv("psu.cir", "sim/psu.sp").await.is_ok());
        assert!(mv("main.kicad_sch", "main.txt").await.is_err());
        let (mut files, mut dirs) = (vec![], vec![]);
        list(&root, &app, &mut files, &mut dirs);
        files.sort();
        assert_eq!(files, ["main.kicad_sch", "sim/psu.sp"]);
        std::fs::write(root.join("notes.txt"), "keep").unwrap();
        assert!(rm("notes.txt").await.is_err());
        assert!(rm("sim/psu.sp").await.is_ok());
        assert!(rm("main.kicad_sch").await.is_ok());
        assert!(root.join("notes.txt").exists());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn schematics_and_netlists_send_file_events_exports_dont() {
        let dir = test_dir("events");
        let app = test_app(dir.clone());
        let mut rx = app.events.subscribe();
        for f in ["a.kicad_sch", "a.cir", "a.sp", "a.stl"] {
            std::fs::write(dir.join(f), "").unwrap();
            on_fs_event(&app, notify::Event::new(EventKind::Modify(ModifyKind::Data(notify::event::DataChange::Content))).add_path(dir.join(f)));
        }
        for f in ["a.kicad_sch", "a.cir", "a.sp"] {
            assert_eq!(rx.try_recv().unwrap(), ("scad:file", json!({ "path": f, "kind": "change" }).to_string()));
        }
        assert!(rx.try_recv().is_err());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn rel_keeps_backslashes_in_names() {
        let root = test_dir("rel");
        let app = test_app(root.clone());
        assert_eq!(app.rel(&root.join("a\\b.scad")).as_deref(), Some("a\\b.scad"));
        assert_eq!(app.rel(&root.join("sub/c.scad")).as_deref(), Some("sub/c.scad"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn only_this_page_passes_the_gate() {
        let app = test_app(PathBuf::from("/p/cad"));
        let h = |kv: &[(&'static str, &'static str)]| kv.iter().map(|(k, v)| (header::HeaderName::from_static(k), HeaderValue::from_static(v))).collect::<HeaderMap>();
        let pass = [
            h(&[("host", "localhost:8080")]), // curl and other tools send no Origin or Sec-Fetch-Site
            h(&[("host", "127.0.0.1:8080"), ("origin", "http://127.0.0.1:8080"), ("sec-fetch-site", "same-origin")]), // the page
            h(&[("host", "localhost:8080"), ("sec-fetch-site", "none")]), // typed into the address bar
        ];
        let refuse = [
            h(&[("host", "evil.example:8080")]), // DNS rebinding
            h(&[("host", "localhost:8080"), ("origin", "http://evil.example")]), // another site's fetch or form post
            h(&[("host", "localhost:8080"), ("origin", "null")]),
            h(&[("host", "localhost:8080"), ("sec-fetch-site", "cross-site")]), // another site's <img>: no Origin
            h(&[("host", "localhost:8080"), ("sec-fetch-site", "same-site")]), // another localhost port
        ];
        for m in &pass { assert!(allowed(&app, m), "{m:?}") }
        for m in &refuse { assert!(!allowed(&app, m), "{m:?}") }
    }

    #[test]
    fn proxy_paths_stay_under_the_provider_base() {
        for p in ["v1/messages", "models", "api/v1/chat/completions", "models/gemini-2.5-pro"] {
            assert!(under_base(p), "{p}");
        }
        // as axum hands them over, decoded once: %2F.. arrives as /.., %252e as %2e
        for p in ["../admin", "v1/../../admin", ".", "v1/./x", "/admin", "%2e%2e/admin", "%2E./admin", "x%2F..%2F..%2Fadmin", "..\\admin", "%5c.."] {
            assert!(!under_base(p), "{p}");
        }
        // what the parser makes of the rest: tabs/newlines dropped, a decoded ? or # ends the path
        let base = "https://api.openai.com/v1";
        assert_eq!(upstream_url(base, "models", Some("x=1")).unwrap().as_str(), "https://api.openai.com/v1/models?x=1");
        for p in [".\t./.\t./admin", ".\n./.\r./admin", "..?x", "..#x", "..%3f", "//evil.example/x"] {
            if let Some(u) = upstream_url(base, p, None) {
                assert!(u.path().starts_with("/v1/") && u.host_str() == Some("api.openai.com"), "{p} -> {u}");
            }
        }
    }

    #[tokio::test]
    async fn keys_are_only_ever_shown_masked() {
        let root = test_dir("keys");
        let table: ProviderTable = serde_json::from_str(PROVIDERS_JSON).unwrap();
        let app = Arc::new(App { providers: table.llm, ..Arc::into_inner(test_app(root.clone())).unwrap() });
        std::fs::write(&app.key_file, r#"{"openai":"sk-secret-openai-1234"}"#).unwrap();
        let Ok(Json(put)) = put_keys(State(app.clone()), Json(KeyUpdate { provider: "anthropic".into(), key: Some("sk-ant-secret-wxyz".into()) })).await else { panic!("put") };
        let Json(got) = get_keys(State(app.clone())).await;
        for v in [&put, &got] {
            let text = v.to_string();
            assert!(!text.contains("secret"), "{text}");
            let hint = |id: &str| v.as_array().unwrap().iter().find(|p| p["id"] == id).unwrap()["hint"].clone();
            assert_eq!((hint("openai"), hint("anthropic")), (json!("…1234"), json!("…wxyz")));
        }
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn voice_hash_matches_node() {
        // JSON.stringify of voice-agent.json, as the Node server hashes it
        let v: Value = serde_json::from_str(VOICE_AGENT_JSON).unwrap();
        let compact = serde_json::to_string(&v).unwrap();
        assert!(compact.starts_with(r#"{"name":"scad-editor brainstorm","conversation_config":{"agent":{"first_message":"#));
    }

    #[tokio::test]
    async fn reads_project_files_and_assets_with_proper_mime() {
        let root = test_dir("read");
        std::fs::create_dir(root.join("parts")).unwrap();
        std::fs::write(root.join("model.scad"), "cube(1);").unwrap();
        std::fs::write(root.join("parts/catalog.csv"), "id,name").unwrap();
        std::fs::write(root.join("notes.txt"), "secret").unwrap();
        std::fs::write(root.join("pic.png"), b"\x89PNG\r\n\x1a\n").unwrap();
        std::fs::write(root.join("diagram.svg"), "<svg/>").unwrap();
        let app = test_app(root.clone());
        // project code stays text
        let r = read_file(State(app.clone()), query(&[("path", "model.scad")])).await.unwrap();
        assert_eq!(r.headers().get(header::CONTENT_TYPE).unwrap().as_bytes(), b"text/plain; charset=utf-8");
        // assets: real MIME, SVG flat as plain text, always nosniff
        let cases = [
            ("parts/catalog.csv", "text/csv; charset=utf-8"),
            ("pic.png", "image/png"),
            ("diagram.svg", "text/plain; charset=utf-8"),
            ("notes.txt", "text/plain; charset=utf-8"),
        ];
        for (p, mime) in cases {
            let r = read_file(State(app.clone()), query(&[("path", p)])).await.unwrap_or_else(|e| panic!("{p}: {e:?}"));
            assert_eq!(r.headers().get(header::CONTENT_TYPE).unwrap().as_bytes(), mime.as_bytes(), "{p}");
            assert_eq!(r.headers().get(header::X_CONTENT_TYPE_OPTIONS).unwrap().as_bytes(), b"nosniff", "{p}");
        }
        // neither a project file nor an asset: refused
        std::fs::write(root.join("notes.exe"), "nope").unwrap();
        let err = read_file(State(app.clone()), query(&[("path", "notes.exe")])).await.err().expect("an .exe is readable");
        assert_eq!((err.0, err.1.as_str()), (StatusCode::BAD_REQUEST, "not a project file"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn files_lists_assets_and_is_writable() {
        let root = test_dir("assets");
        std::fs::create_dir(root.join("parts")).unwrap();
        std::fs::write(root.join("model.scad"), "cube(1);").unwrap();
        std::fs::write(root.join("parts/catalog.csv"), "id,name").unwrap();
        std::fs::write(root.join("readme.md"), "# hi").unwrap();
        std::fs::write(root.join("pic.webp"), b"x").unwrap();
        std::fs::write(root.join("secret.tmp"), "x").unwrap();
        let app = test_app(root.clone());
        let Json(v) = files(State(app.clone())).await.unwrap();
        assert_eq!(v["readOnly"], false);
        assert_eq!(v["files"], json!(["model.scad", "parts/catalog.csv", "pic.webp", "readme.md"]));
        assert_eq!(v["dirs"], json!(["parts"]));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn prefs_json_is_a_project_file_only_at_the_root() {
        let root = test_dir("prefs");
        std::fs::create_dir(root.join("chair")).unwrap();
        let app = test_app(root.clone());
        assert!(write_file(State(app.clone()), query(&[("path", "prefs.json"), ("create", "1")]), Bytes::from_static(b"{}")).await.is_ok());
        assert!(write_file(State(app.clone()), query(&[("path", "chair/prefs.json"), ("create", "1")]), Bytes::from_static(b"{}")).await.is_err());
        let (mut files, mut dirs) = (vec![], vec![]);
        list(&root, &app, &mut files, &mut dirs);
        assert_eq!((files, dirs), (vec!["prefs.json".to_owned()], vec!["chair".to_owned()]));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn rename_no_replace_refuses_a_destination_created_first() {
        let dir = test_dir("noreplace");
        std::fs::write(dir.join("a.scad"), "a").unwrap();
        std::fs::write(dir.join("b.scad"), "b").unwrap();
        let e = rename_no_replace(&dir.join("a.scad"), &dir.join("b.scad"), false).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::AlreadyExists);
        assert_eq!(std::fs::read_to_string(dir.join("b.scad")).unwrap(), "b");
        assert!(dir.join("a.scad").exists());
        // a folder destination is reserved the same way
        std::fs::create_dir(dir.join("sub")).unwrap();
        let e = rename_no_replace(&dir.join("a.scad"), &dir.join("sub"), true).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::AlreadyExists);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[tokio::test]
    async fn the_upstream_client_does_not_follow_redirects() {
        let fake = Router::new().route("/moved", get(|| async { (StatusCode::FOUND, [(header::LOCATION, "http://evil.example/x")]) }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/moved", listener.local_addr().unwrap());
        tokio::spawn(axum::serve(listener, fake).into_future());
        let r = http_client().unwrap().get(url).send().await.unwrap();
        assert_eq!(r.status(), StatusCode::FOUND);
        assert_eq!(r.headers().get(header::LOCATION).unwrap(), "http://evil.example/x");
    }
}
