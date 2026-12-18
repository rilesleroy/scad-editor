//! Project lifecycle API: POST /api/project (create / rename / duplicate / archive).
//!
//! Mirrors the Node server's contract (server/projects.ts) exactly: one JSON body, failures
//! are 400 text, success is 200 `{"dir": "<dir>"}`. The shared template texts are compiled in
//! from server/project-templates.json (worker A owns that file) with `include_str!`, and the
//! `__NAME__` token is replaced with the slugified folder name — never the raw display name.
//!
//! Security properties maintained here: dirs are exact top-level segments (no empty/root/
//! absolute/../slashes/backslashes/symlink), destinations collide case-insensitively against
//! any existing top-level entry, manifest writes are atomic and never follow symlinks,
//! duplication stages into a hidden dir and publishes with no-clobber, and any symlink /
//! special entry, file-count or size bound in the source aborts the whole duplicate.

use super::{App, Shared, ApiError, StatusCode};
use axum::body::Bytes;
use axum::extract::State;
use axum::response::Json;
use serde::Deserialize;
use serde_json::{Value, json};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};

const TEMPLATES_JSON: &str = include_str!("../../server/project-templates.json");

const MAX_NAME: usize = 120;
const MAX_DESCRIPTION: usize = 2000;
const MAX_FILES: u64 = 10_000;
const MAX_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "lowercase", deny_unknown_fields)]
enum ProjectAction {
    Create {
        name: String,
        #[serde(default)]
        description: Option<String>,
        #[serde(default)]
        template: Option<String>,
    },
    Rename { dir: String, name: String },
    Duplicate { dir: String, name: String },
    Archive { dir: String, archived: bool },
}

struct Templates {
    blank: String,
    starter: String,
}

fn load_templates() -> Result<Templates, String> {
    let v: Value = serde_json::from_str(TEMPLATES_JSON).map_err(|e| format!("project-templates.json: {e}"))?;
    let scad = |k: &str| {
        v.get(k)
            .and_then(|o| o.get("scad"))
            .and_then(Value::as_str)
            .ok_or_else(|| format!("project-templates.json: no string {k}.scad"))
    };
    Ok(Templates { blank: scad("blank")?.into(), starter: scad("starter")?.into() })
}

fn templates() -> Result<&'static Templates, &'static str> {
    static T: OnceLock<Result<Templates, String>> = OnceLock::new();
    match T.get_or_init(load_templates) {
        Ok(t) => Ok(t),
        Err(e) => Err(e.as_str()),
    }
}

fn bad(msg: impl Into<String>) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, msg.into())
}

fn io_bad(e: std::io::Error) -> ApiError {
    bad(e.to_string())
}

/// `POST /api/project`
pub async fn project_api(State(app): State<Shared>, body: Bytes) -> Result<Json<Value>, ApiError> {
    let action: ProjectAction = serde_json::from_slice(&body)
        .map_err(|e| bad(format!("invalid project request: {e}")))?;
    let dir = match action {
        ProjectAction::Create { name, description, template } => create(&app, &name, description.as_deref(), template.as_deref())?,
        ProjectAction::Rename { dir, name } => rename(&app, &dir, &name)?,
        ProjectAction::Duplicate { dir, name } => duplicate(&app, &dir, &name)?,
        ProjectAction::Archive { dir, archived } => archive(&app, &dir, archived)?,
    };
    Ok(Json(json!({ "dir": dir })))
}

// --- validation -------------------------------------------------------------------

/// A single top-level folder segment: no empty/root/absolute/`..`/slashes/backslashes,
/// no leading dot (hidden), first char alphanumeric or underscore.
fn valid_dir_seg(s: &str) -> bool {
    let mut cs = s.chars();
    !s.is_empty()
        && s != "."
        && s != ".."
        && !s.contains(['/', '\\'])
        && cs.next().is_some_and(|c| c.is_ascii_alphanumeric() || c == '_')
        && cs.all(|c| c.is_ascii_alphanumeric() || c == '_' || " .()+-".contains(c))
}

fn validate_name(name: &str) -> Result<String, ApiError> {
    let t = name.trim();
    if t.is_empty() || t.chars().count() > MAX_NAME {
        return Err(bad(format!("name must be 1-{MAX_NAME} characters")));
    }
    Ok(t.to_owned())
}

/// lowercase ASCII snake-underscore slug from the trimmed display name; must keep at least
/// one ASCII letter or digit (pure punctuation names are rejected).
fn make_slug(name: &str) -> Result<String, ApiError> {
    let mut out = String::new();
    let mut pending = false;
    for ch in name.trim().chars() {
        if ch.is_ascii_alphanumeric() {
            if pending && !out.is_empty() {
                out.push('_');
            }
            pending = false;
            out.push(ch.to_ascii_lowercase());
        } else {
            pending = true;
        }
    }
    if !out.chars().any(|c| c.is_ascii_alphanumeric()) {
        return Err(bad("invalid name: no slug can be made from it"));
    }
    Ok(out)
}

/// Any top-level entry whose name equals `slug`, ignoring case — including non-project dirs,
/// so a collision is rejected before any mutation.
fn check_dest_free(app: &App, slug: &str) -> Result<(), ApiError> {
    let rd = std::fs::read_dir(&app.root).map_err(io_bad)?;
    for e in rd.flatten() {
        if e.file_name().to_string_lossy().eq_ignore_ascii_case(slug) {
            return Err(bad(format!("{slug} already exists")));
        }
    }
    Ok(())
}

/// Validate that `dir` is a project: a real top-level folder (not a symlink) holding a
/// `project.json` that is a JSON object (never a symlink).
fn project_dir(app: &App, dir: &str) -> Result<PathBuf, ApiError> {
    if !valid_dir_seg(dir) {
        return Err(bad(format!("invalid project dir: {dir}")));
    }
    let abs = app.safe_entry(dir).map_err(|e| bad(e.to_string()))?;
    let md = std::fs::symlink_metadata(&abs).map_err(|_| bad(format!("not a project: {dir}")))?;
    if md.file_type().is_symlink() || !md.is_dir() {
        return Err(bad(format!("not a project: {dir}")));
    }
    read_manifest(&abs.join("project.json")).map_err(|_| bad(format!("not a project: {dir}")))?;
    Ok(abs)
}

/// Read a project manifest: an object, never through a symlink.
fn read_manifest(path: &Path) -> Result<Value, ApiError> {
    let md = std::fs::symlink_metadata(path).map_err(|_| bad("not a project"))?;
    if md.file_type().is_symlink() {
        return Err(bad("not a project"));
    }
    let text = std::fs::read_to_string(path).map_err(|_| bad("not a project"))?;
    let v: Value = serde_json::from_str(&text).map_err(|_| bad("not a project"))?;
    if !v.is_object() {
        return Err(bad("not a project"));
    }
    Ok(v)
}

/// Atomic manifest write: temp file + rename, so a crash never truncates a project.json.
fn write_atomic(path: &Path, data: &[u8]) -> Result<(), ApiError> {
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let tmp = path.with_extension(format!("{}.{}.tmp", std::process::id(), SEQ.fetch_add(1, Ordering::Relaxed)));
    {
        let mut f = std::fs::File::create(&tmp).map_err(io_bad)?;
        use std::io::Write;
        f.write_all(data).map_err(io_bad)?;
        f.sync_all().map_err(io_bad)?;
    }
    std::fs::rename(&tmp, path).map_err(io_bad)?;
    Ok(())
}

/// A hidden staging dir inside the root (dot-prefixed: skipped by listing and the watcher).
fn stage_dir(app: &App, kind: &str) -> Result<PathBuf, ApiError> {
    static SEQ: AtomicU64 = AtomicU64::new(0);
    let p = app.root.join(format!(".scad-{kind}-{}-{}", std::process::id(), SEQ.fetch_add(1, Ordering::Relaxed)));
    std::fs::create_dir(&p).map_err(io_bad)?;
    Ok(p)
}

/// Publish `stage` as a new top-level folder in one atomic rename: the whole tree
/// appears as `dest` at once, so a crash or concurrent reader never sees a half-published
/// project. A friendly precheck reports an existing destination early, but the real
/// no-clobber guard is the exclusive reservation in `rename_no_replace`: rename(2) alone
/// would silently replace an *empty* destination, so the destination is created with
/// `mkdir` first — a racer loses with EEXIST instead of being clobbered.
fn publish_atomic(app: &App, stage: &Path, slug: &str) -> Result<(), ApiError> {
    let dest = app.root.join(slug);
    match std::fs::symlink_metadata(&dest) {
        Ok(_) => return Err(bad(format!("{slug} already exists"))),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(io_bad(e)),
    }
    super::rename_no_replace(stage, &dest, true).map_err(|e| match e.kind() {
        std::io::ErrorKind::AlreadyExists => bad(format!("{slug} already exists")),
        _ => io_bad(e),
    })
}

fn normalize_rel(base: &str, rel: &str) -> Option<String> {
    let mut comps: Vec<&str> = vec![];
    let joined = format!("{base}/{rel}");
    for part in joined.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if comps.pop().is_none() {
                    return None;
                }
            }
            p => comps.push(p),
        }
    }
    Some(comps.join("/"))
}

// --- create ----------------------------------------------------------------------

fn create(app: &App, name: &str, description: Option<&str>, template: Option<&str>) -> Result<String, ApiError> {
    let name = validate_name(name)?;
    let slug = make_slug(&name)?;
    let description = match description {
        Some(d) if d.chars().count() > MAX_DESCRIPTION => return Err(bad(format!("description must be under {MAX_DESCRIPTION} characters"))),
        Some(d) => d.to_owned(),
        None => String::new(),
    };
    let tpl = match template.unwrap_or("blank") {
        "blank" => &templates().map_err(bad)?.blank,
        "starter" => &templates().map_err(bad)?.starter,
        other => return Err(bad(format!("unknown template: {other}"))),
    };
    let scad = tpl.replace("__NAME__", &slug);
    check_dest_free(app, &slug)?;

    let stage = stage_dir(app, "new")?;
    let res = (|| -> Result<(), ApiError> {
        let mf = json!({ "name": name, "description": description, "models": ["."], "lib": [] });
        write_atomic(&stage.join("project.json"), serde_json::to_vec_pretty(&mf).unwrap().as_slice())?;
        std::fs::write(stage.join(format!("{slug}.scad")), scad).map_err(io_bad)?;
        publish_atomic(app, &stage, &slug)
    })();
    if res.is_err() {
        let _ = std::fs::remove_dir_all(&stage);
    }
    res?;
    Ok(slug)
}

// --- rename / archive --------------------------------------------------------------

/// Rename only touches the manifest's `name`; the folder never moves.
fn rename(app: &App, dir: &str, name: &str) -> Result<String, ApiError> {
    let p = project_dir(app, dir)?;
    let name = validate_name(name)?;
    let mut o = read_manifest(&p.join("project.json"))?.as_object().cloned().unwrap();
    o.insert("name".into(), json!(name));
    write_atomic(&p.join("project.json"), serde_json::to_vec_pretty(&Value::Object(o)).unwrap().as_slice())?;
    Ok(dir.to_owned())
}

/// Archive only toggles `archived`; the folder never moves or disappears.
fn archive(app: &App, dir: &str, archived: bool) -> Result<String, ApiError> {
    let p = project_dir(app, dir)?;
    let mut o = read_manifest(&p.join("project.json"))?.as_object().cloned().unwrap();
    o.insert("archived".into(), json!(archived));
    write_atomic(&p.join("project.json"), serde_json::to_vec_pretty(&Value::Object(o)).unwrap().as_slice())?;
    Ok(dir.to_owned())
}

// --- duplicate ----------------------------------------------------------------------

struct CopyState {
    files: u64,
    bytes: u64,
}

fn copy_tree(src: &Path, dst: &Path, rel: &str, st: &mut CopyState) -> Result<(), ApiError> {
    let rd = std::fs::read_dir(src).map_err(io_bad)?;
    for e in rd {
        let e = e.map_err(io_bad)?;
        let name = e.file_name().to_string_lossy().into_owned();
        let sub = if rel.is_empty() { name.clone() } else { format!("{rel}/{name}") };
        if name.starts_with('.') || name == "node_modules" {
            continue;
        }
        let ft = e.file_type().map_err(io_bad)?;
        if ft.is_symlink() {
            return Err(bad(format!("cannot duplicate: symlink {sub}")));
        }
        if ft.is_dir() {
            let d = dst.join(&name);
            std::fs::create_dir(&d).map_err(io_bad)?;
            copy_tree(&e.path(), &d, &sub, st)?;
        } else if ft.is_file() {
            st.files += 1;
            if st.files > MAX_FILES {
                return Err(bad(format!("too many files to duplicate (> {MAX_FILES})")));
            }
            let len = std::fs::metadata(e.path()).map_err(io_bad)?.len();
            st.bytes += len;
            if st.bytes > MAX_BYTES {
                return Err(bad("project too large to duplicate (> 512 MiB)"));
            }
            std::fs::copy(e.path(), dst.join(&name)).map_err(io_bad)?;
        } else {
            return Err(bad(format!("cannot duplicate: special file {sub}")));
        }
    }
    Ok(())
}

/// Rebase the copied manifest: new name, `archived: false`, and every models/lib/electronics
/// path that resolves inside the source tree rewritten to point inside the copy. External
/// (shared) paths stay exactly as they were. Unknown JSON fields are preserved.
fn rebase_manifest(mf: &Value, src_dir: &str, name: &str, _slug: &str) -> Result<Value, ApiError> {
    let mut out = mf.clone();
    let o = out.as_object_mut().ok_or_else(|| bad("not a project"))?;
    o.insert("name".into(), json!(name));
    o.insert("archived".into(), json!(false));
    for key in ["models", "lib", "electronics"] {
        let Some(arr) = o.get(key).and_then(Value::as_array) else { continue };
        let mut new_arr = Vec::with_capacity(arr.len());
        for v in arr {
            let s = v.as_str().ok_or_else(|| bad(format!("{key} entries must be strings")))?;
            // the path as stored is relative to the source project's folder
            let owned = normalize_rel(src_dir, s)
                .map(|r| r == src_dir || r.starts_with(&format!("{src_dir}/")))
                .unwrap_or(false);
            if owned {
                let rest = s.strip_prefix("./").unwrap_or(s);
                let stripped = match normalize_rel(src_dir, s) {
                    Some(r) if r == src_dir => String::new(),
                    Some(r) => r[src_dir.len() + 1..].to_owned(),
                    None => rest.to_owned(),
                };
                new_arr.push(json!(if stripped.is_empty() { ".".to_string() } else { stripped }));
            } else {
                new_arr.push(v.clone());
            }
        }
        o.insert(key.into(), json!(new_arr));
    }
    Ok(out)
}

/// OpenSCAD resolves `include <p>` / `use <p>` file-relative first, then against the library
/// search paths (CAD_ROOT and the standard library). We never rewrite source text on
/// duplication — so a reference that the COPY would resolve back into the original project's
/// folder is unsupported: it silently links the original via the CAD_ROOT fallback. Such a
/// reference aborts the duplicate with an actionable error instead. References that resolve
/// outside the project (e.g. `../lib/…` shared libraries) are left alone.
///
/// Only real directives count: `//` comments, `/* */` comments and quoted strings are
/// skipped, so commented-out or echoed references never trigger a (safe) rejection.

/// Lexically normalize a slash-joined path onto `base`: collapse `.` and `..` components.
/// A `..` that climbs above `base` is kept as a residual component, so the caller can see
/// the escape (filesystem access resolves it normally).
fn join_norm(base: &Path, rel: &str) -> PathBuf {
    let mut out = base.to_path_buf();
    for part in rel.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if !out.pop() {
                    out.push("..");
                }
            }
            s => out.push(s),
        }
    }
    out
}

/// Scan `text` for `include …` / `use …` directives, ignoring `//` and `/* */` comments and
/// quoted strings. Returns the raw referenced paths (outer quotes stripped) in source order.
fn scan_directives(text: &str) -> Vec<String> {
    let b = text.as_bytes();
    let n = b.len();
    let mut out = Vec::new();
    let mut i = 0usize;
    while i < n {
        let c = b[i];
        if c.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        if c == b'/' && i + 1 < n {
            if b[i + 1] == b'/' {
                // line comment: skip to end of line
                i += 2;
                while i < n && b[i] != b'\n' {
                    i += 1;
                }
                continue;
            }
            if b[i + 1] == b'*' {
                // block comment
                i += 2;
                let mut closed = false;
                while i + 1 < n {
                    if b[i] == b'*' && b[i + 1] == b'/' {
                        i += 2;
                        closed = true;
                        break;
                    }
                    i += 1;
                }
                if !closed {
                    break; // rest of the file is a comment
                }
                continue;
            }
        }
        if c == b'"' {
            // quoted string (with \ escapes)
            i += 1;
            while i < n {
                if b[i] == b'\\' && i + 1 < n {
                    i += 2;
                } else if b[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            continue;
        }
        let rest = &b[i..];
        let klen = if rest.len() >= 7 && rest[..7].eq_ignore_ascii_case(b"include") {
            7
        } else if rest.len() >= 3 && rest[..3].eq_ignore_ascii_case(b"use") {
            3
        } else {
            i += text[i..].chars().next().map(|ch| ch.len_utf8()).unwrap_or(1);
            continue;
        };
        // must not be the tail of an identifier (e.g. `includes`, `user`)
        if i > 0 && (b[i - 1].is_ascii_alphanumeric() || b[i - 1] == b'_') {
            i += 1;
            continue;
        }
        let mut j = i + klen;
        while j < n && b[j].is_ascii_whitespace() {
            j += 1;
        }
        let (_, close) = match b.get(j) {
            Some(b'<') => (b'<', b'>'),
            Some(b'(') => (b'(', b')'),
            _ => {
                i += 1;
                continue;
            }
        };
        let mut k = j + 1;
        let mut inq = false;
        while k < n {
            match b[k] {
                b'"' => inq = !inq,
                c2 if c2 == close && !inq => break,
                _ => {}
            }
            k += 1;
        }
        if k >= n {
            break; // unterminated directive
        }
        let inner = text[j + 1..k].trim();
        let path = inner.strip_prefix('"').and_then(|s| s.strip_suffix('"')).unwrap_or(inner).trim();
        if !path.is_empty() && !path.starts_with('/') {
            out.push(path.to_owned());
        }
        i = k + 1;
    }
    out
}

/// Decide whether one directive path in a copied file would, after duplication, link back
/// into the original project. Resolution mirrors OpenSCAD: file-relative first — if that
/// hits a real entry inside the copy it stays self-contained and is safe; a miss falls back
/// to the root library search path, and landing in the source project's folder is the danger.
fn self_ref_target(root: &Path, stage: &Path, file_dir: &Path, src_dir: &str, p: &str) -> bool {
    let src = root.join(src_dir);
    // file-relative first: a real entry inside the copy keeps the copy self-contained
    let fr = join_norm(file_dir, p);
    if std::fs::symlink_metadata(&fr).is_ok() {
        return fr.strip_prefix(stage).is_err() && fr.strip_prefix(&src).is_ok();
    }
    // miss → root fallback: landing in the original project links it
    let rb = join_norm(root, p);
    rb.strip_prefix(&src).is_ok()
}

/// First dangerous include/use path in `text`, if any (see `self_ref_target`). `relfile` is
/// the file's path relative to the copied project root, used for file-relative resolution.
fn find_self_ref(text: &str, root: &Path, stage: &Path, relfile: &str, src_dir: &str) -> Option<String> {
    let file_dir = match Path::new(relfile).parent() {
        Some(p) if !p.as_os_str().is_empty() && p.as_os_str() != "." => stage.join(p),
        _ => stage.to_path_buf(),
    };
    for p in scan_directives(text) {
        if self_ref_target(root, stage, &file_dir, src_dir, &p) {
            return Some(p);
        }
    }
    None
}

/// Scan every copied `.scad` for a self-reference into the source project and abort if one is
/// found (see `find_self_ref`). Errors name the file and the offending path. `stage` is the
/// copied project root (the boundary a self-contained reference must stay inside); `scan` is
/// the directory currently being walked, which may be a subdirectory of `stage`.
fn reject_self_refs(root: &Path, stage: &Path, scan: &Path, src_dir: &str) -> Result<(), ApiError> {
    let rd = std::fs::read_dir(scan).map_err(io_bad)?;
    for e in rd {
        let e = e.map_err(io_bad)?;
        let name = e.file_name().to_string_lossy().into_owned();
        let ft = e.file_type().map_err(io_bad)?;
        if ft.is_dir() {
            reject_self_refs(root, stage, &e.path(), src_dir)?;
        } else if ft.is_file() && name.to_ascii_lowercase().ends_with(".scad") {
            let rel = e.path().strip_prefix(stage).map(|p| p.to_string_lossy().into_owned()).unwrap_or(name);
            let text = std::fs::read_to_string(e.path()).map_err(io_bad)?;
            if let Some(p) = find_self_ref(&text, root, stage, &rel, src_dir) {
                return Err(bad(format!(
                    "cannot duplicate safely: root-relative self-reference \"{p}\" in {rel} \
                     would resolve back to the original project; open it and make the include/use \
                     file-relative (./ or ../), or move the shared file into a lib folder"
                )));
            }
        }
    }
    Ok(())
}

/// If the copy would not have a discoverable root model entry (no `<slug>.scad` and not exactly
/// one root .scad), add a tiny `<slug>.scad` include-wrapper pointing at the copied original
/// entry. Never rename/delete source filenames; refuse rather than overwrite a colliding name.
fn ensure_entry_wrapper(stage: &Path, src_dir: &str, slug: &str) -> Result<(), ApiError> {
    let rd = std::fs::read_dir(stage).map_err(io_bad)?;
    let mut root_scads: Vec<String> = vec![];
    for e in rd.flatten() {
        let name = e.file_name().to_string_lossy().into_owned();
        if name.to_ascii_lowercase().ends_with(".scad")
            && e.file_type().map(|t| t.is_file()).unwrap_or(false)
        {
            root_scads.push(name);
        }
    }
    let exact = root_scads.iter().any(|n| n.eq_ignore_ascii_case(&format!("{slug}.scad")));
    if exact || root_scads.len() == 1 {
        return Ok(());
    }
    let src_entry = root_scads.iter().find(|n| n.eq_ignore_ascii_case(&format!("{src_dir}.scad")))
        .cloned();
    let Some(entry) = src_entry else { return Ok(()) };
    let wrapper = format!("{slug}.scad");
    if root_scads.iter().any(|n| n.eq_ignore_ascii_case(&wrapper)) {
        return Err(bad(format!("cannot create entry wrapper {wrapper}: a file of that name already exists")));
    }
    let content = format!("// entry wrapper for the duplicated project\ninclude(\"{entry}\");\n");
    std::fs::write(stage.join(wrapper), content).map_err(io_bad)?;
    Ok(())
}

fn duplicate(app: &App, dir: &str, name: &str) -> Result<String, ApiError> {
    let src_path = project_dir(app, dir)?;
    let name = validate_name(name)?;
    let slug = make_slug(&name)?;
    check_dest_free(app, &slug)?;

    let stage = stage_dir(app, "dupe")?;
    let res = (|| -> Result<(), ApiError> {
        let mut st = CopyState { files: 0, bytes: 0 };
        copy_tree(&src_path, &stage, "", &mut st)?;
        let mf = read_manifest(&src_path.join("project.json"))?;
        let new_mf = rebase_manifest(&mf, dir, &name, &slug)?;
        write_atomic(&stage.join("project.json"), serde_json::to_vec_pretty(&new_mf).unwrap().as_slice())?;
        reject_self_refs(&app.root, &stage, &stage, dir)?;
        ensure_entry_wrapper(&stage, dir, &slug)?;
        publish_atomic(app, &stage, &slug)
    })();
    if res.is_err() {
        let _ = std::fs::remove_dir_all(&stage);
    }
    res?;
    Ok(slug)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    fn test_root(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("scad-proj-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::canonicalize(dir).unwrap()
    }

    fn app(root: PathBuf) -> Shared {
        Arc::new(App {
            root_str: root.to_string_lossy().into_owned(),
            root: root.clone(),
            key_file: root.join("keys.json"),
            chat_dir: root.join("chats"),
            voice_file: root.join("voice.json"),
            providers: vec![],
            voice: crate::Provider { id: "elevenlabs".into(), label: String::new(), kind: "voice".into(), base: String::new(), env: String::new(), needs_key: false },
            voice_agent: Value::Null,
            allowed_hosts: vec![],
            http: crate::http_client().unwrap(),
            events: tokio::sync::broadcast::channel(16).0,
            tree_pending: std::sync::atomic::AtomicBool::new(false),
            keys_lock: std::sync::Mutex::new(()),
            metrics: crate::metrics::Metrics::new(),
            stopping: tokio::sync::watch::channel(false).0,
        })
    }

    fn write_project(root: &Path, dir: &str, mf: Value) {
        let d = root.join(dir);
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(d.join("project.json"), serde_json::to_vec_pretty(&mf).unwrap()).unwrap();
    }

    fn call(app: &Shared, body: Value) -> Result<Json<Value>, ApiError> {
        tokio::runtime::Runtime::new().unwrap().block_on(project_api(
            State(app.clone()),
            Bytes::from(serde_json::to_vec(&body).unwrap()),
        ))
    }

    #[test]
    fn slug_and_name_rules() {
        assert_eq!(make_slug("My New Box").unwrap(), "my_new_box");
        assert_eq!(make_slug("  Alpha 2! ").unwrap(), "alpha_2");
        assert_eq!(make_slug("Über-ding").unwrap(), "ber_ding");
        assert!(make_slug("- -").is_err());
        assert!(make_slug("").is_err());
        assert!(validate_name("   ").is_err());
        assert!(validate_name(&"x".repeat(121)).is_err());
        assert_eq!(validate_name("  okay  ").unwrap(), "okay");
    }

    #[test]
    fn normalize_rel_works() {
        assert_eq!(normalize_rel("chair", ".").unwrap(), "chair");
        assert_eq!(normalize_rel("chair", "../lib").unwrap(), "lib");
        assert_eq!(normalize_rel("chair", "../chair/board.kicad_pro").unwrap(), "chair/board.kicad_pro");
        assert!(normalize_rel("chair", "../../etc").is_none());
    }

    #[test]
    fn templates_compile_and_have_tokens() {
        let t = templates().expect("shared templates parse");
        assert!(t.blank.contains("__NAME__"));
        assert!(t.starter.contains("__NAME__"));
    }

    #[test]
    fn create_publishes_manifest_and_scad() {
        let root = test_root("create");
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "create", "name": "My New Box", "template": "starter", "description": "boxes" })).unwrap();
        assert_eq!(res["dir"], "my_new_box");
        let mf: Value = serde_json::from_str(&std::fs::read_to_string(root.join("my_new_box/project.json")).unwrap()).unwrap();
        assert_eq!(mf["name"], "My New Box");
        assert_eq!(mf["description"], "boxes");
        assert_eq!(mf["models"], json!(["."]));
        assert_eq!(mf["lib"], json!([]));
        assert!(root.join("my_new_box/my_new_box.scad").exists());
        assert!(std::fs::read_to_string(root.join("my_new_box/my_new_box.scad")).unwrap().contains("box_w"));
        // no staging leftovers
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn create_collisions_are_case_insensitive() {
        let root = test_root("collide");
        let app = app(root.clone());
        let _ = call(&app, json!({ "action": "create", "name": "Box" })).unwrap();
        // exact
        assert!(call(&app, json!({ "action": "create", "name": "Box" })).is_err());
        // case differs
        assert!(call(&app, json!({ "action": "create", "name": "BOX" })).is_err());
        // non-project top-level dir blocks too
        std::fs::create_dir(root.join("other")).unwrap();
        assert!(call(&app, json!({ "action": "create", "name": "Other" })).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn create_rejects_bad_requests_before_mutation() {
        let root = test_root("badcreate");
        let app = app(root.clone());
        assert!(call(&app, json!({ "action": "create", "name": "X", "template": "bogus" })).is_err());
        assert!(call(&app, json!({ "action": "create", "name": "X", "archived": true })).is_err()); // wrong variant field
        assert!(call(&app, json!({ "action": "frobnicate", "name": "X" })).is_err());
        assert!(call(&app, json!({ "action": "create", "name": "X", "description": &"d".repeat(2001) })).is_err());
        assert!(!root.join("x").exists());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn rename_and_archive_preserve_unknown_fields() {
        let root = test_root("rename");
        write_project(&root, "alpha", json!({ "name": "Alpha", "custom": { "keep": 1 }, "models": ["."], "lib": ["../lib"] }));
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "rename", "dir": "alpha", "name": "Alpha Renamed" })).unwrap();
        assert_eq!(res["dir"], "alpha");
        let mf: Value = serde_json::from_str(&std::fs::read_to_string(root.join("alpha/project.json")).unwrap()).unwrap();
        assert_eq!(mf["name"], "Alpha Renamed");
        assert_eq!(mf["custom"], json!({ "keep": 1 }));
        assert_eq!(mf["models"], json!(["."]));
        // rename never moves the folder
        assert!(root.join("alpha").is_dir());
        assert!(!root.join("alpha_renamed").exists());

        let Json(_) = call(&app, json!({ "action": "archive", "dir": "alpha", "archived": true })).unwrap();
        let mf: Value = serde_json::from_str(&std::fs::read_to_string(root.join("alpha/project.json")).unwrap()).unwrap();
        assert_eq!(mf["archived"], true);
        assert_eq!(mf["name"], "Alpha Renamed");
        assert!(root.join("alpha").is_dir());

        let Json(_) = call(&app, json!({ "action": "archive", "dir": "alpha", "archived": false })).unwrap();
        let mf: Value = serde_json::from_str(&std::fs::read_to_string(root.join("alpha/project.json")).unwrap()).unwrap();
        assert_eq!(mf["archived"], false);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_copies_bytes_and_rebases_manifest() {
        let root = test_root("dupe");
        write_project(&root, "alpha", json!({
            "name": "Alpha", "archived": true, "note": "kept",
            "models": ["."], "lib": ["../lib"], "electronics": ["../alpha/board.kicad_pro"],
        }));
        std::fs::write(root.join("alpha/alpha.scad"), "include <part.scad>\ninclude <../lib/print_lib.scad>\n").unwrap();
        std::fs::write(root.join("alpha/part.scad"), "module part() {}\n").unwrap();
        std::fs::write(root.join("alpha/board.kicad_pro"), "\u{1}\u{2}\u{3}").unwrap(); // binary bytes
        std::fs::create_dir_all(root.join("lib")).unwrap();
        std::fs::write(root.join("lib/print_lib.scad"), "module plib() {}\n").unwrap();

        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Alpha Clone" })).unwrap();
        assert_eq!(res["dir"], "alpha_clone");

        // byte-identical copy
        for f in ["alpha.scad", "part.scad", "board.kicad_pro"] {
            let src = std::fs::read(root.join("alpha").join(f)).unwrap();
            let dst = std::fs::read(root.join("alpha_clone").join(f)).unwrap();
            assert_eq!(src, dst, "{f}");
        }
        // source untouched
        assert_eq!(std::fs::read_to_string(root.join("alpha/project.json")).unwrap().contains("archived"), true);

        let mf: Value = serde_json::from_str(&std::fs::read_to_string(root.join("alpha_clone/project.json")).unwrap()).unwrap();
        assert_eq!(mf["name"], "Alpha Clone");
        assert_eq!(mf["archived"], false);
        assert_eq!(mf["note"], "kept");
        assert_eq!(mf["models"], json!(["."]));
        assert_eq!(mf["lib"], json!(["../lib"]));
        assert_eq!(mf["electronics"], json!(["board.kicad_pro"]));
        // no staging leftovers
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_rejects_root_relative_self_references() {
        let root = test_root("rewrite");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::write(root.join("alpha/alpha.scad"),
            "include <alpha/parts/lid.scad>\nuse(\"alpha/tools.scad\");\ninclude <../lib/print_lib.scad>\n").unwrap();
        std::fs::create_dir_all(root.join("alpha/parts")).unwrap();
        std::fs::write(root.join("alpha/parts/lid.scad"), "module lid() {}\n").unwrap();
        std::fs::write(root.join("alpha/tools.scad"), "module tools() {}\n").unwrap();
        std::fs::create_dir_all(root.join("lib")).unwrap();
        std::fs::write(root.join("lib/print_lib.scad"), "// shared\n").unwrap();

        let app = app(root.clone());
        let err = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap_err();
        assert!(err.1.contains("root-relative self-reference"), "{}", err.1);
        assert!(!root.join("clone").exists());
        // source untouched: no rewriting ever happens
        assert_eq!(std::fs::read_to_string(root.join("alpha/alpha.scad")).unwrap(),
            "include <alpha/parts/lid.scad>\nuse(\"alpha/tools.scad\");\ninclude <../lib/print_lib.scad>\n");
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_errors_on_unsupported_self_reference() {
        let root = test_root("unref");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::write(root.join("alpha/alpha.scad"), "include <alpha/generated.scad>\n").unwrap(); // target missing
        let app = app(root.clone());
        assert!(call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).is_err());
        assert!(!root.join("clone").exists());
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_rejects_symlinks_and_leaves_source_alone() {
        let root = test_root("symlink");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::write(root.join("alpha/alpha.scad"), "cube(1);\n").unwrap();
        std::os::unix::fs::symlink("../lib/secret.scad", root.join("alpha/leak.scad")).unwrap();
        let app = app(root.clone());
        assert!(call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).is_err());
        assert!(!root.join("clone").exists());
        assert!(std::fs::symlink_metadata(root.join("alpha/leak.scad")).unwrap().file_type().is_symlink()); // source link untouched
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_adds_entry_wrapper_when_needed() {
        let root = test_root("wrapper");
        write_project(&root, "multi", json!({ "name": "Multi", "models": ["."], "lib": [] }));
        // two root scads, canonical basename is multi.scad
        std::fs::write(root.join("multi/multi.scad"), "include <second.scad>\n").unwrap();
        std::fs::write(root.join("multi/second.scad"), "// second\n").unwrap();
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "duplicate", "dir": "multi", "name": "Copy" })).unwrap();
        assert_eq!(res["dir"], "copy");
        let wrapped = std::fs::read_to_string(root.join("copy/copy.scad")).unwrap();
        assert!(wrapped.contains("include(\"multi.scad\")"), "{wrapped}");
        assert!(root.join("copy/multi.scad").exists()); // never renamed
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn bad_dirs_and_manifest_rejected() {
        let root = test_root("baddir");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::create_dir(root.join("empty")).unwrap();
        std::fs::write(root.join("alpha/project.json"), "not json").unwrap();
        let app = app(root.clone());
        for d in ["", ".", "..", "../etc", "a/b", "alpha/../alpha", "empty", ".hidden", "alpha"] {
            assert!(call(&app, json!({ "action": "archive", "dir": d, "archived": true })).is_err(), "dir {d:?} accepted");
        }
        assert!(call(&app, json!({ "action": "archive", "dir": "alpha", "archived": "yes" })).is_err()); // wrong type
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_rejects_nested_escape_to_source() {
        let root = test_root("nestedref");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::create_dir_all(root.join("alpha/parts")).unwrap();
        std::fs::write(root.join("alpha/alpha.scad"), "include <parts/lid.scad>\n").unwrap();
        std::fs::write(root.join("alpha/parts/lid.scad"), "include <../../alpha/helper.scad>\n").unwrap();
        std::fs::write(root.join("alpha/helper.scad"), "module helper() {}\n").unwrap();
        let app = app(root.clone());
        let err = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap_err();
        assert!(err.1.contains("root-relative self-reference"), "{}", err.1);
        assert!(!root.join("clone").exists());
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn publish_atomic_no_clobber_keeps_existing_empty_dir() {
        let root = test_root("noclobber");
        let app = app(root.clone());

        // (a) precheck path: an existing destination is refused and left untouched
        let stage = stage_dir(&app, "dupe").unwrap();
        std::fs::write(stage.join("project.json"), "{}").unwrap();
        std::fs::create_dir(root.join("box")).unwrap();
        let err = publish_atomic(&app, &stage, "box").unwrap_err();
        assert!(err.1.contains("already exists"), "{}", err.1);
        assert!(root.join("box").is_dir());
        assert_eq!(std::fs::read_dir(root.join("box")).unwrap().count(), 0, "empty dir must survive");

        // (b) the reservation path rename POSIX rename(2) would replace an existing EMPTY dir;
        // the exclusive create (mkdir → EEXIST) must refuse it instead. Exercised directly to
        // cover the window after the precheck.
        std::fs::remove_dir_all(&stage).unwrap();
        let stage2 = stage_dir(&app, "dupe").unwrap();
        std::fs::write(stage2.join("other.txt"), "x").unwrap();
        let e = crate::rename_no_replace(&stage2, &root.join("box"), true).unwrap_err();
        assert_eq!(e.kind(), std::io::ErrorKind::AlreadyExists);
        assert_eq!(std::fs::read_dir(root.join("box")).unwrap().count(), 0, "empty dir must survive");
        std::fs::remove_dir_all(&stage2).unwrap();
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_rejects_parent_relative_self_reference() {
        let root = test_root("parref");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::write(root.join("alpha/alpha.scad"),
            "include <../alpha/helper.scad>\n").unwrap();
        std::fs::write(root.join("alpha/helper.scad"), "module helper() {}\n").unwrap();
        let app = app(root.clone());
        let err = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap_err();
        assert!(err.1.contains("root-relative self-reference"), "{}", err.1);
        assert!(!root.join("clone").exists()); // no partially created target
        assert_eq!(std::fs::read_to_string(root.join("alpha/alpha.scad")).unwrap(),
            "include <../alpha/helper.scad>\n"); // source untouched
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_rejects_dot_relative_self_reference() {
        let root = test_root("dotref");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::write(root.join("alpha/alpha.scad"),
            "use(\"./alpha/tools.scad\");\n").unwrap();
        std::fs::write(root.join("alpha/tools.scad"), "module tools() {}\n").unwrap();
        let app = app(root.clone());
        let err = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap_err();
        assert!(err.1.contains("root-relative self-reference"), "{}", err.1);
        assert!(!root.join("clone").exists());
        assert!(std::fs::read_dir(&root).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".scad-")));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_allows_comments_and_strings_mentioning_self_refs() {
        let root = test_root("comment");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        let src = concat!(
            "// include <alpha/fake.scad> in a line comment\n",
            "/* block: use <alpha/fake.scad> */\n",
            "/* multi\n   line use <alpha/lines.scad> */\n",
            "echo(\"include <alpha/fake.scad>\");\n",
            "part();\n",
        );
        std::fs::write(root.join("alpha/alpha.scad"), src).unwrap();
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap();
        assert_eq!(res["dir"], "clone");
        assert_eq!(std::fs::read_to_string(root.join("clone/alpha.scad")).unwrap(), src); // unchanged
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_allows_shared_library_references() {
        let root = test_root("shared");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": ["../lib"] }));
        std::fs::create_dir_all(root.join("lib")).unwrap();
        std::fs::write(root.join("lib/print_lib.scad"), "module plib() {}\n").unwrap();
        std::fs::write(root.join("lib/shared_lib.scad"), "module slib() {}\n").unwrap();
        std::fs::write(root.join("alpha/alpha.scad"),
            "include <../lib/print_lib.scad>\ninclude <lib/shared_lib.scad>\n").unwrap();
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap();
        assert_eq!(res["dir"], "clone");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn duplicate_allows_intra_project_file_relative_refs() {
        let root = test_root("intra");
        write_project(&root, "alpha", json!({ "name": "Alpha", "models": ["."], "lib": [] }));
        std::fs::create_dir_all(root.join("alpha/parts")).unwrap();
        std::fs::write(root.join("alpha/alpha.scad"), "include <parts/lid.scad>\n").unwrap();
        std::fs::write(root.join("alpha/parts/lid.scad"), "include <../common.scad>\nmodule lid() {}\n").unwrap();
        std::fs::write(root.join("alpha/common.scad"), "module common() {}\n").unwrap();
        let app = app(root.clone());
        let Json(res) = call(&app, json!({ "action": "duplicate", "dir": "alpha", "name": "Clone" })).unwrap();
        assert_eq!(res["dir"], "clone");
        assert!(root.join("clone/parts/lid.scad").exists());
        std::fs::remove_dir_all(root).unwrap();
    }
}
