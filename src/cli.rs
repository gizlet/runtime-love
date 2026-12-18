//! CLI parsing, path validation, and launch planning for `launch`.

use std::collections::HashMap;
use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};

pub const DEFAULT_RUNTIME_1: &str = "/data/device/runtime/1";
pub const RUNTIME_1_CANDIDATES: [&str; 3] = [
    "/run/gizlet-ota-runtime",
    "/data/device/runtime/1-current",
    DEFAULT_RUNTIME_1,
];

pub const USAGE: &str = "\
usage: launch run --dir=<dir> --entry=<relpath> --save=<save_dir> \
[--gptk=<relpath>] [-- [--gptk=<relpath>] <love_args...>]";

/// Relevant environment inputs captured for deterministic testing.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct EnvConfig {
    pub app_dir: Option<PathBuf>,
    pub save_dir: Option<PathBuf>,
    pub runtime_1: Option<PathBuf>,
    pub runner_root: Option<PathBuf>,
    pub payload_root: Option<PathBuf>,
    pub ld_library_path: Option<OsString>,
    pub ld_preload: Option<OsString>,
    pub openssl_modules: Option<OsString>,
}

/// Validated Gizlet Launcher invocation (`launch run --dir=... --entry=... --save=...`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RunConfig {
    pub dir: PathBuf,
    pub entry: String,
    pub save: PathBuf,
    pub gptk: Option<String>,
    pub args: Vec<OsString>,
    pub env: EnvConfig,
}

/// Writable per-app directory layout created under canonical `--save`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WritableDirs {
    pub save_root: PathBuf,
    pub home: PathBuf,
    pub tmp: PathBuf,
    pub cache: PathBuf,
    pub mesa_cache: PathBuf,
    pub config: PathBuf,
    pub data: PathBuf,
}

/// Resolved executable + arguments to invoke a Runtime 1-linked binary.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LoaderInvocation {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub openssl_modules: Option<PathBuf>,
}

/// Planned subprocess execution (program, argv, environment overrides, cwd).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LaunchSpec {
    pub program: PathBuf,
    pub args: Vec<OsString>,
    pub env: Vec<(String, OsString)>,
    pub current_dir: PathBuf,
}

fn non_empty_os(map: &HashMap<String, OsString>, key: &str) -> Option<OsString> {
    map.get(key).filter(|v| !v.is_empty()).cloned()
}

fn non_empty_path(map: &HashMap<String, OsString>, key: &str) -> Option<PathBuf> {
    non_empty_os(map, key).map(PathBuf::from)
}

pub fn env_config_from_map(map: &HashMap<String, OsString>) -> EnvConfig {
    EnvConfig {
        app_dir: non_empty_path(map, "GIZLET_APP_DIR"),
        save_dir: non_empty_path(map, "GIZLET_SAVE_DIR"),
        runtime_1: non_empty_path(map, "GIZLET_RUNTIME_1"),
        runner_root: non_empty_path(map, "GIZLET_RUNNER_ROOT"),
        payload_root: non_empty_path(map, "GIZLET_PAYLOAD_ROOT"),
        ld_library_path: non_empty_os(map, "LD_LIBRARY_PATH"),
        ld_preload: non_empty_os(map, "LD_PRELOAD"),
        openssl_modules: non_empty_os(map, "OPENSSL_MODULES"),
    }
}

pub fn env_config_from_process() -> EnvConfig {
    let map: HashMap<String, OsString> = std::env::vars_os()
        .filter_map(|(k, v)| k.into_string().ok().map(|ks| (ks, v)))
        .collect();
    env_config_from_map(&map)
}

fn strip_flag_prefix<'a>(arg: &'a OsStr, prefix: &str) -> Option<&'a OsStr> {
    arg.as_bytes()
        .strip_prefix(prefix.as_bytes())
        .map(OsStr::from_bytes)
}

fn require_utf8(flag: &str, val: &OsStr) -> Result<String, String> {
    val.to_str()
        .map(ToOwned::to_owned)
        .ok_or_else(|| format!("{flag} must be valid UTF-8"))
}

/// Validates a relative POSIX file path with no leading `/`, `\`, `\0`, `:`,
/// empty segments, `.`, or `..`.
pub fn validate_relpath(flag: &str, value: &str) -> Result<String, String> {
    if value.is_empty() {
        return Err(format!("{flag} must not be empty"));
    }
    if value.starts_with('/') || value.contains(['\\', '\0', ':']) {
        return Err(format!("{flag} {value:?} must be a relative POSIX path"));
    }
    for seg in value.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." {
            return Err(format!(
                "{flag} {value:?} must not contain empty, '.' or '..' segments"
            ));
        }
    }
    Ok(value.to_string())
}

/// Validates a LÖVE `--entry` relative POSIX path.
///
/// LÖVE accepts both `.love` files and game directories, including `"."` (when
/// `--dir` itself contains `main.lua`) and directory paths with a single
/// trailing `/` (such as `"game/"` or `"./"`). Strips one trailing `/` before
/// validating and rejects empty values, leading `/`, `\`, `\0`, `:`, empty
/// middle segments (`//`), multiple trailing slashes, `.` in a subpath, and `..`.
pub fn validate_entry_relpath(value: &str) -> Result<String, String> {
    if value.is_empty() {
        return Err("--entry must not be empty".into());
    }
    if value.starts_with('/') || value.contains(['\\', '\0', ':']) {
        return Err(format!("--entry {value:?} must be a relative POSIX path"));
    }
    let stripped = value.strip_suffix('/').unwrap_or(value);
    if stripped == "." {
        return Ok(".".to_string());
    }
    validate_relpath("--entry", stripped)
}

/// Parses `argv[1..]` for `launch`.
///
/// The runner option `--gptk` is accepted both before `--` and as a leading
/// option after `--` (stopping at a second `--`, which is consumed, or at the
/// first unrecognized argument, which is forwarded verbatim with all trailing args).
pub fn parse_args(args: &[OsString], env: EnvConfig) -> Result<RunConfig, String> {
    if args.first().map(|a| a.as_bytes()) != Some(b"run") {
        return Err(format!("expected 'run' subcommand\n{USAGE}"));
    }

    let mut dir: Option<PathBuf> = None;
    let mut entry: Option<String> = None;
    let mut save: Option<PathBuf> = None;
    let mut gptk: Option<String> = None;
    let mut pass_args: Vec<OsString> = Vec::new();

    let rest = &args[1..];
    let mut i = 0;
    while i < rest.len() {
        let arg = &rest[i];
        if arg.as_bytes() == b"--" {
            let tail = &rest[i + 1..];
            let mut j = 0;
            while j < tail.len() {
                let targ = &tail[j];
                if targ.as_bytes() == b"--" {
                    j += 1;
                    break;
                }
                if let Some(val) = strip_flag_prefix(targ, "--gptk=") {
                    gptk = Some(require_utf8("--gptk", val)?);
                } else if targ.as_bytes() == b"--gptk" {
                    j += 1;
                    let val = tail.get(j).ok_or("--gptk requires a value")?;
                    gptk = Some(require_utf8("--gptk", val)?);
                } else {
                    break;
                }
                j += 1;
            }
            pass_args.extend(tail[j..].iter().cloned());
            break;
        }

        if let Some(val) = strip_flag_prefix(arg, "--dir=") {
            if val.is_empty() {
                return Err("--dir must not be empty".into());
            }
            dir = Some(PathBuf::from(val));
        } else if arg.as_bytes() == b"--dir" {
            i += 1;
            let val = rest.get(i).ok_or("--dir requires a value")?;
            if val.is_empty() {
                return Err("--dir must not be empty".into());
            }
            dir = Some(PathBuf::from(val));
        } else if let Some(val) = strip_flag_prefix(arg, "--entry=") {
            entry = Some(require_utf8("--entry", val)?);
        } else if arg.as_bytes() == b"--entry" {
            i += 1;
            let val = rest.get(i).ok_or("--entry requires a value")?;
            entry = Some(require_utf8("--entry", val)?);
        } else if let Some(val) = strip_flag_prefix(arg, "--save=") {
            if val.is_empty() {
                return Err("--save must not be empty".into());
            }
            save = Some(PathBuf::from(val));
        } else if arg.as_bytes() == b"--save" {
            i += 1;
            let val = rest.get(i).ok_or("--save requires a value")?;
            if val.is_empty() {
                return Err("--save must not be empty".into());
            }
            save = Some(PathBuf::from(val));
        } else if let Some(val) = strip_flag_prefix(arg, "--gptk=") {
            gptk = Some(require_utf8("--gptk", val)?);
        } else if arg.as_bytes() == b"--gptk" {
            i += 1;
            let val = rest.get(i).ok_or("--gptk requires a value")?;
            gptk = Some(require_utf8("--gptk", val)?);
        } else {
            return Err(format!("unexpected argument {arg:?}\n{USAGE}"));
        }
        i += 1;
    }

    let dir = dir
        .or_else(|| env.payload_root.clone())
        .or_else(|| env.app_dir.clone())
        .filter(|p| !p.as_os_str().is_empty())
        .ok_or_else(|| {
            format!("missing --dir (or GIZLET_PAYLOAD_ROOT / GIZLET_APP_DIR)\n{USAGE}")
        })?;
    let entry_raw = entry.ok_or_else(|| format!("missing --entry\n{USAGE}"))?;
    let entry = validate_entry_relpath(&entry_raw)?;
    let gptk = match gptk {
        Some(raw) => Some(validate_relpath("--gptk", &raw)?),
        None => None,
    };
    let save = save
        .or_else(|| env.save_dir.clone())
        .filter(|p| !p.as_os_str().is_empty())
        .ok_or_else(|| format!("missing --save (or GIZLET_SAVE_DIR)\n{USAGE}"))?;

    Ok(RunConfig {
        dir,
        entry,
        save,
        gptk,
        args: pass_args,
        env,
    })
}

/// Resolves the active Gizlet OS Runtime 1 root.
/// When `GIZLET_RUNTIME_1` is set, uses it strictly; otherwise probes the
/// standard Gizlet OS Runtime 1 mount points in priority order.
pub fn resolve_runtime_1<F>(env_rt1: Option<&Path>, is_exec: F) -> PathBuf
where
    F: Fn(&Path) -> bool,
{
    if let Some(rt) = env_rt1.filter(|p| !p.as_os_str().is_empty()) {
        return rt.to_path_buf();
    }
    for cand in RUNTIME_1_CANDIDATES {
        let root = Path::new(cand);
        if is_exec(&root.join("bin/gizlet-run"))
            || is_exec(&root.join("lib/ld-linux-aarch64.so.1"))
        {
            return root.to_path_buf();
        }
    }
    PathBuf::from(DEFAULT_RUNTIME_1)
}

/// Locates the underlying `lib/love.bin` ELF (never the `bin/love` POSIX wrapper)
/// from `GIZLET_RUNNER_ROOT` (mounted `runtime.sqfs`) or alongside `self_exe`
/// (`/proc/self/exe`), returning `(runner_root, love_bin)`.
pub fn resolve_love_bin<F>(
    runner_root: Option<&Path>,
    self_exe: Option<&Path>,
    is_exec: F,
) -> Result<(PathBuf, PathBuf), String>
where
    F: Fn(&Path) -> bool,
{
    let mut roots = Vec::new();
    if let Some(root) = runner_root.filter(|p| !p.as_os_str().is_empty()) {
        roots.push(root.to_path_buf());
    }
    if let Some(exe_dir) = self_exe.and_then(Path::parent) {
        if exe_dir.file_name().and_then(OsStr::to_str) == Some("bin") {
            if let Some(parent) = exe_dir.parent()
                && !parent.as_os_str().is_empty()
                && !roots.iter().any(|r| r == parent)
            {
                roots.push(parent.to_path_buf());
            }
        } else if !exe_dir.as_os_str().is_empty() && !roots.iter().any(|r| r == exe_dir) {
            roots.push(exe_dir.to_path_buf());
        }
    }

    let mut tried = Vec::new();
    for root in roots {
        let cand = root.join("lib/love.bin");
        if is_exec(&cand) {
            return Ok((root, cand));
        }
        tried.push(cand);
    }

    let list = tried
        .iter()
        .map(|p| p.display().to_string())
        .collect::<Vec<_>>()
        .join(", ");
    Err(format!(
        "could not locate lib/love.bin binary (checked: {list}); set GIZLET_RUNNER_ROOT to the mounted runtime.sqfs root"
    ))
}

fn trim_colons(val: &OsStr) -> &OsStr {
    let mut bytes = val.as_bytes();
    while let Some(rest) = bytes.strip_prefix(b":") {
        bytes = rest;
    }
    while let Some(rest) = bytes.strip_suffix(b":") {
        bytes = rest;
    }
    OsStr::from_bytes(bytes)
}

/// Prepends `entry` to a colon-separated environment variable unless already first.
pub fn prepend_colon_path(entry: &Path, existing: Option<&OsStr>) -> OsString {
    let mut out = entry.as_os_str().to_os_string();
    if let Some(prev) = existing.map(trim_colons).filter(|v| !v.is_empty()) {
        let eb = entry.as_os_str().as_bytes();
        let pb = prev.as_bytes();
        if pb == eb || pb.strip_prefix(eb).is_some_and(|rest| rest.starts_with(b":")) {
            return prev.to_os_string();
        }
        out.push(":");
        out.push(prev);
    }
    out
}

/// Plans how to execute `target_bin` against `runtime_1`: prefers `bin/gizlet-run`
/// when executable, otherwise invokes `lib/ld-linux-aarch64.so.1 --library-path ...`.
pub fn build_loader_invocation<F>(
    runtime_1: &Path,
    extra_lib_path: Option<&OsStr>,
    target_bin: &Path,
    target_args: &[OsString],
    is_exec: F,
) -> Result<LoaderInvocation, String>
where
    F: Fn(&Path) -> bool,
{
    let gizlet_run = runtime_1.join("bin/gizlet-run");
    if is_exec(&gizlet_run) {
        let mut args = Vec::with_capacity(1 + target_args.len());
        args.push(target_bin.as_os_str().to_os_string());
        args.extend(target_args.iter().cloned());
        return Ok(LoaderInvocation {
            program: gizlet_run,
            args,
            openssl_modules: None,
        });
    }

    let loader = runtime_1.join("lib/ld-linux-aarch64.so.1");
    if is_exec(&loader) {
        let lib_path = prepend_colon_path(&runtime_1.join("lib"), extra_lib_path);
        let mut args = Vec::with_capacity(3 + target_args.len());
        args.push(OsString::from("--library-path"));
        args.push(lib_path);
        args.push(target_bin.as_os_str().to_os_string());
        args.extend(target_args.iter().cloned());
        return Ok(LoaderInvocation {
            program: loader,
            args,
            openssl_modules: Some(runtime_1.join("lib/ossl-modules")),
        });
    }

    Err(format!(
        "Runtime 1 at {} has neither bin/gizlet-run nor lib/ld-linux-aarch64.so.1",
        runtime_1.display()
    ))
}

fn push_common_env<FD>(
    env: &mut Vec<(String, OsString)>,
    cfg: &RunConfig,
    canon_dir: &Path,
    dirs: &WritableDirs,
    runtime_1: &Path,
    loader: &LoaderInvocation,
    is_dir: &FD,
) where
    FD: Fn(&Path) -> bool,
{
    env.push((
        "GIZLET_RUNTIME_1".into(),
        runtime_1.as_os_str().to_os_string(),
    ));
    env.push(("HOME".into(), dirs.home.as_os_str().to_os_string()));
    env.push(("TMPDIR".into(), dirs.tmp.as_os_str().to_os_string()));
    env.push((
        "XDG_CACHE_HOME".into(),
        dirs.cache.as_os_str().to_os_string(),
    ));
    env.push((
        "XDG_CONFIG_HOME".into(),
        dirs.config.as_os_str().to_os_string(),
    ));
    env.push(("XDG_DATA_HOME".into(), dirs.data.as_os_str().to_os_string()));
    env.push((
        "GIZLET_SAVE_DIR".into(),
        dirs.save_root.as_os_str().to_os_string(),
    ));
    env.push((
        "MESA_SHADER_CACHE_DIR".into(),
        dirs.mesa_cache.as_os_str().to_os_string(),
    ));
    if cfg.env.app_dir.is_none() {
        env.push(("GIZLET_APP_DIR".into(), canon_dir.as_os_str().to_os_string()));
    }
    if let Some(ossl_dir) = &loader.openssl_modules
        && cfg.env.openssl_modules.is_none()
        && is_dir(ossl_dir)
    {
        env.push((
            "OPENSSL_MODULES".into(),
            ossl_dir.as_os_str().to_os_string(),
        ));
    }
}

/// Plans direct LÖVE execution via Gizlet OS Runtime 1 (`gizlet-run` or `ld.so`).
#[allow(clippy::too_many_arguments)]
pub fn plan_engine_launch<FE, FD>(
    cfg: &RunConfig,
    canon_dir: &Path,
    canon_entry: &Path,
    dirs: &WritableDirs,
    runtime_1: &Path,
    runner_root: &Path,
    love_bin: &Path,
    is_exec: FE,
    is_dir: FD,
) -> Result<LaunchSpec, String>
where
    FE: Fn(&Path) -> bool,
    FD: Fn(&Path) -> bool,
{
    let mut love_args = Vec::with_capacity(1 + cfg.args.len());
    love_args.push(canon_entry.as_os_str().to_os_string());
    love_args.extend(cfg.args.iter().cloned());

    let runner_lib = runner_root.join("lib");
    let ld_library_path = prepend_colon_path(&runner_lib, cfg.env.ld_library_path.as_deref());
    let loader = build_loader_invocation(
        runtime_1,
        Some(ld_library_path.as_os_str()),
        love_bin,
        &love_args,
        is_exec,
    )?;

    let mut env = Vec::new();
    push_common_env(&mut env, cfg, canon_dir, dirs, runtime_1, &loader, &is_dir);
    env.push((
        "GIZLET_RUNNER_ROOT".into(),
        runner_root.as_os_str().to_os_string(),
    ));
    env.push(("LD_LIBRARY_PATH".into(), ld_library_path));

    Ok(LaunchSpec {
        program: loader.program,
        args: loader.args,
        env,
        current_dir: canon_dir.to_path_buf(),
    })
}

/// Plans the optional `gptokeyb2` companion child command.
#[allow(clippy::too_many_arguments)]
pub fn plan_gptokeyb_launch<FE, FF, FD>(
    cfg: &RunConfig,
    canon_dir: &Path,
    canon_gptk: &Path,
    dirs: &WritableDirs,
    runtime_1: &Path,
    is_exec: FE,
    is_file: FF,
    is_dir: FD,
) -> Result<LaunchSpec, String>
where
    FE: Fn(&Path) -> bool,
    FF: Fn(&Path) -> bool,
    FD: Fn(&Path) -> bool,
{
    let gptokeyb = runtime_1.join("bin/gptokeyb2");
    if !is_exec(&gptokeyb) {
        return Err(format!(
            "Runtime 1 at {} lacks executable bin/gptokeyb2 (required by --gptk)",
            runtime_1.display()
        ));
    }

    let target_args = vec![
        OsString::from("love.bin"),
        OsString::from("-c"),
        canon_gptk.as_os_str().to_os_string(),
    ];
    let loader = build_loader_invocation(runtime_1, None, &gptokeyb, &target_args, is_exec)?;

    let mut env = Vec::new();
    push_common_env(&mut env, cfg, canon_dir, dirs, runtime_1, &loader, &is_dir);

    let interpose = runtime_1.join("lib/libinterpose.aarch64.so");
    if is_file(&interpose) {
        env.push((
            "LD_PRELOAD".into(),
            prepend_colon_path(&interpose, cfg.env.ld_preload.as_deref()),
        ));
    }

    Ok(LaunchSpec {
        program: loader.program,
        args: loader.args,
        env,
        current_dir: canon_dir.to_path_buf(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn os(items: &[&str]) -> Vec<OsString> {
        items.iter().map(OsString::from).collect()
    }

    fn sample_dirs() -> WritableDirs {
        WritableDirs {
            save_root: PathBuf::from("/save"),
            home: PathBuf::from("/save/home"),
            tmp: PathBuf::from("/save/tmp"),
            cache: PathBuf::from("/save/cache"),
            mesa_cache: PathBuf::from("/save/cache/mesa"),
            config: PathBuf::from("/save/config"),
            data: PathBuf::from("/save/data"),
        }
    }

    fn env_lookup<'a>(spec: &'a LaunchSpec, key: &str) -> Option<&'a OsStr> {
        spec.env
            .iter()
            .rev()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_os_str())
    }

    #[test]
    fn parses_equals_and_space_flags_before_and_after_dash() {
        let cfg = parse_args(
            &os(&[
                "run",
                "--dir=/data/apps/demo",
                "--entry",
                "game/main.love",
                "--save",
                "/data/saves/demo",
                "--",
                "--gptk=controls.gptk",
                "--fused",
                "--",
                "--user-flag",
            ]),
            EnvConfig::default(),
        )
        .unwrap();

        assert_eq!(cfg.dir, PathBuf::from("/data/apps/demo"));
        assert_eq!(cfg.entry, "game/main.love");
        assert_eq!(cfg.save, PathBuf::from("/data/saves/demo"));
        assert_eq!(cfg.gptk.as_deref(), Some("controls.gptk"));
        assert_eq!(cfg.args, os(&["--fused", "--", "--user-flag"]));
    }

    #[test]
    fn parses_gptk_space_form_and_stops_at_second_dash() {
        let cfg = parse_args(
            &os(&[
                "run",
                "--dir=/app",
                "--entry=game/",
                "--save=/save",
                "--gptk",
                "input/pad.gptk",
                "--",
                "--",
                "--gptk=forwarded.gptk",
                "--extra",
            ]),
            EnvConfig::default(),
        )
        .unwrap();

        assert_eq!(cfg.entry, "game");
        assert_eq!(cfg.gptk.as_deref(), Some("input/pad.gptk"));
        assert_eq!(cfg.args, os(&["--gptk=forwarded.gptk", "--extra"]));

        let cfg2 = parse_args(
            &os(&[
                "run",
                "--dir=/app",
                "--entry=.",
                "--save=/save",
                "--",
                "--gptk",
                "pad.gptk",
                "level1",
            ]),
            EnvConfig::default(),
        )
        .unwrap();
        assert_eq!(cfg2.entry, ".");
        assert_eq!(cfg2.gptk.as_deref(), Some("pad.gptk"));
        assert_eq!(cfg2.args, os(&["level1"]));
    }

    #[test]
    fn stops_consuming_runner_options_after_first_unknown_flag() {
        let cfg = parse_args(
            &os(&[
                "run",
                "--dir=/app",
                "--entry=game.love",
                "--save=/save",
                "--",
                "--fullscreen",
                "--gptk=not-runner.gptk",
            ]),
            EnvConfig::default(),
        )
        .unwrap();

        assert_eq!(cfg.gptk, None);
        assert_eq!(cfg.args, os(&["--fullscreen", "--gptk=not-runner.gptk"]));
    }

    #[test]
    fn env_fallbacks_work() {
        let mut map = HashMap::new();
        map.insert("GIZLET_PAYLOAD_ROOT".into(), "/run/gizlet/payload".into());
        map.insert("GIZLET_APP_DIR".into(), "/data/apps/demo".into());
        map.insert("GIZLET_SAVE_DIR".into(), "/data/saves/demo".into());
        let env = env_config_from_map(&map);

        let cfg = parse_args(&os(&["run", "--entry=game.love"]), env).unwrap();
        assert_eq!(cfg.dir, PathBuf::from("/run/gizlet/payload"));
        assert_eq!(cfg.save, PathBuf::from("/data/saves/demo"));

        map.remove("GIZLET_PAYLOAD_ROOT");
        let cfg2 = parse_args(
            &os(&["run", "--entry=game.love"]),
            env_config_from_map(&map),
        )
        .unwrap();
        assert_eq!(cfg2.dir, PathBuf::from("/data/apps/demo"));
    }

    #[test]
    fn rejects_invalid_subcommand_missing_or_unknown_flags() {
        let env = EnvConfig::default();
        assert!(parse_args(&[], env.clone()).is_err());
        assert!(parse_args(&os(&["--version"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--save=/s"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--entry=g.love", "--save=/s"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--entry=g.love"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=", "--entry=g.love", "--save=/s"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--entry=g.love", "--save="]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--entry=g.love", "--save=/s", "--gptk"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--entry=g.love", "--save=/s", "--", "--gptk"]), env.clone()).is_err());
        assert!(parse_args(&os(&["run", "--dir=/a", "--entry=g.love", "--save=/s", "--unknown"]), env).is_err());
    }

    #[test]
    fn validates_entry_and_gptk_relpaths() {
        for (input, expected) in [
            ("game.love", "game.love"),
            ("sub/my game.love", "sub/my game.love"),
            ("game", "game"),
            ("game/", "game"),
            ("sub/game/", "sub/game"),
            (".", "."),
            ("./", "."),
        ] {
            assert_eq!(validate_entry_relpath(input).unwrap(), expected, "{input:?}");
        }

        for bad in [
            "",
            "/",
            "//",
            "/etc/passwd",
            "..",
            "../",
            "../escape.love",
            "a/../b.love",
            "a/..",
            "./game.love",
            "./.",
            ".//",
            "a/./b",
            "a/.",
            "a/./",
            "a//b.love",
            "game//",
            "a\\b.love",
            "C:game.love",
            "bad\0.love",
        ] {
            assert!(validate_entry_relpath(bad).is_err(), "entry should reject {bad:?}");
            assert!(
                parse_args(
                    &os(&["run", "--dir=/a", &format!("--entry={bad}"), "--save=/s"]),
                    EnvConfig::default()
                )
                .is_err(),
                "parse_args should reject entry {bad:?}"
            );
        }

        // --gptk stays strictly a file path (no ".", no trailing "/").
        for bad_gptk in [
            "",
            ".",
            "./",
            "cfg/",
            "/",
            "/etc/passwd",
            "../escape.gptk",
            "a/../b.gptk",
            "./pad.gptk",
            "a/./b.gptk",
            "a//b.gptk",
            "a\\b.gptk",
            "C:pad.gptk",
            "bad\0.gptk",
        ] {
            assert!(validate_relpath("--gptk", bad_gptk).is_err(), "gptk should reject {bad_gptk:?}");
            assert!(
                parse_args(
                    &os(&[
                        "run",
                        "--dir=/a",
                        "--entry=game.love",
                        "--save=/s",
                        "--",
                        &format!("--gptk={bad_gptk}"),
                    ]),
                    EnvConfig::default()
                )
                .is_err(),
                "parse_args should reject gptk {bad_gptk:?}"
            );
        }
        assert_eq!(
            validate_relpath("--gptk", "cfg/my pad.gptk").unwrap(),
            "cfg/my pad.gptk"
        );
    }

    #[test]
    fn resolves_love_bin_only_and_never_wrapper() {
        let (root, bin) = resolve_love_bin(
            Some(Path::new("/mnt/love")),
            Some(Path::new("/pkg/bin/launch")),
            |p| p == Path::new("/mnt/love/lib/love.bin") || p == Path::new("/mnt/love/bin/love"),
        )
        .unwrap();
        assert_eq!(root, PathBuf::from("/mnt/love"));
        assert_eq!(bin, PathBuf::from("/mnt/love/lib/love.bin"));

        // Falls back alongside self_exe (stripping bin/).
        let (root2, bin2) = resolve_love_bin(
            None,
            Some(Path::new("/mnt/love/bin/launch")),
            |p| p == Path::new("/mnt/love/lib/love.bin"),
        )
        .unwrap();
        assert_eq!(root2, PathBuf::from("/mnt/love"));
        assert_eq!(bin2, PathBuf::from("/mnt/love/lib/love.bin"));

        // Only bin/love present must NOT satisfy resolution.
        let err = resolve_love_bin(
            Some(Path::new("/mnt/love")),
            Some(Path::new("/pkg/bin/launch")),
            |p| p == Path::new("/mnt/love/bin/love"),
        )
        .unwrap_err();
        assert!(err.contains("lib/love.bin"), "{err}");
    }

    #[test]
    fn plans_gizlet_run_and_ldso_invocations_with_ld_library_path() {
        let dirs = sample_dirs();
        let env_with_ld = EnvConfig {
            ld_library_path: Some(OsString::from("/extra/ld")),
            ..EnvConfig::default()
        };

        // 1. gizlet-run preferred when present, prepending runner_root/lib to LD_LIBRARY_PATH.
        let cfg = parse_args(
            &os(&[
                "run",
                "--dir=/app",
                "--entry=game.love",
                "--save=/save",
                "--",
                "--arg1",
            ]),
            env_with_ld.clone(),
        )
        .unwrap();
        let spec = plan_engine_launch(
            &cfg,
            Path::new("/app"),
            Path::new("/app/game.love"),
            &dirs,
            Path::new("/rt1"),
            Path::new("/mnt/love"),
            Path::new("/mnt/love/lib/love.bin"),
            |p| p == Path::new("/rt1/bin/gizlet-run"),
            |_| false,
        )
        .unwrap();
        assert_eq!(spec.program, PathBuf::from("/rt1/bin/gizlet-run"));
        assert_eq!(
            spec.args,
            os(&["/mnt/love/lib/love.bin", "/app/game.love", "--arg1"])
        );
        assert_eq!(spec.current_dir, PathBuf::from("/app"));
        assert_eq!(
            env_lookup(&spec, "LD_LIBRARY_PATH"),
            Some(OsStr::new("/mnt/love/lib:/extra/ld"))
        );
        assert_eq!(
            env_lookup(&spec, "GIZLET_RUNNER_ROOT"),
            Some(OsStr::new("/mnt/love"))
        );
        assert_eq!(env_lookup(&spec, "GIZLET_RUNTIME_1"), Some(OsStr::new("/rt1")));
        assert_eq!(env_lookup(&spec, "HOME"), Some(OsStr::new("/save/home")));
        assert_eq!(env_lookup(&spec, "TMPDIR"), Some(OsStr::new("/save/tmp")));
        assert_eq!(
            env_lookup(&spec, "XDG_CACHE_HOME"),
            Some(OsStr::new("/save/cache"))
        );
        assert_eq!(
            env_lookup(&spec, "XDG_CONFIG_HOME"),
            Some(OsStr::new("/save/config"))
        );
        assert_eq!(
            env_lookup(&spec, "XDG_DATA_HOME"),
            Some(OsStr::new("/save/data"))
        );
        assert_eq!(
            env_lookup(&spec, "MESA_SHADER_CACHE_DIR"),
            Some(OsStr::new("/save/cache/mesa"))
        );
        assert_eq!(
            env_lookup(&spec, "GIZLET_SAVE_DIR"),
            Some(OsStr::new("/save"))
        );
        assert_eq!(env_lookup(&spec, "GIZLET_APP_DIR"), Some(OsStr::new("/app")));
        assert_eq!(env_lookup(&spec, "LD_PRELOAD"), None);

        // 2. ld-linux-aarch64.so.1 fallback includes rt1/lib:runner_root/lib:existing.
        let spec_ld = plan_engine_launch(
            &cfg,
            Path::new("/app"),
            Path::new("/app/game.love"),
            &dirs,
            Path::new("/rt1"),
            Path::new("/mnt/love"),
            Path::new("/mnt/love/lib/love.bin"),
            |p| p == Path::new("/rt1/lib/ld-linux-aarch64.so.1"),
            |p| p == Path::new("/rt1/lib/ossl-modules"),
        )
        .unwrap();
        assert_eq!(
            spec_ld.program,
            PathBuf::from("/rt1/lib/ld-linux-aarch64.so.1")
        );
        assert_eq!(
            spec_ld.args,
            os(&[
                "--library-path",
                "/rt1/lib:/mnt/love/lib:/extra/ld",
                "/mnt/love/lib/love.bin",
                "/app/game.love",
                "--arg1",
            ])
        );
        assert_eq!(
            env_lookup(&spec_ld, "LD_LIBRARY_PATH"),
            Some(OsStr::new("/mnt/love/lib:/extra/ld"))
        );
        assert_eq!(
            env_lookup(&spec_ld, "OPENSSL_MODULES"),
            Some(OsStr::new("/rt1/lib/ossl-modules"))
        );

        // 3. ld-linux-aarch64.so.1 fallback with no existing LD_LIBRARY_PATH and directory entry.
        let cfg_plain = parse_args(
            &os(&["run", "--dir=/app", "--entry=.", "--save=/save"]),
            EnvConfig::default(),
        )
        .unwrap();
        let spec_plain = plan_engine_launch(
            &cfg_plain,
            Path::new("/app"),
            Path::new("/app"),
            &dirs,
            Path::new("/rt1"),
            Path::new("/mnt/love"),
            Path::new("/mnt/love/lib/love.bin"),
            |p| p == Path::new("/rt1/lib/ld-linux-aarch64.so.1"),
            |_| false,
        )
        .unwrap();
        assert_eq!(
            spec_plain.args,
            os(&[
                "--library-path",
                "/rt1/lib:/mnt/love/lib",
                "/mnt/love/lib/love.bin",
                "/app",
            ])
        );
        assert_eq!(
            env_lookup(&spec_plain, "LD_LIBRARY_PATH"),
            Some(OsStr::new("/mnt/love/lib"))
        );
    }

    #[test]
    fn plans_gptokeyb_with_interpose_preload_and_ldso_fallback() {
        let dirs = sample_dirs();
        let env = EnvConfig {
            ld_preload: Some(OsString::from("/other/preload.so")),
            ..EnvConfig::default()
        };
        let cfg = parse_args(
            &os(&["run", "--dir=/app", "--entry=game.love", "--save=/save"]),
            env,
        )
        .unwrap();

        let spec = plan_gptokeyb_launch(
            &cfg,
            Path::new("/app"),
            Path::new("/app/controls.gptk"),
            &dirs,
            Path::new("/rt1"),
            |p| {
                p == Path::new("/rt1/bin/gptokeyb2")
                    || p == Path::new("/rt1/lib/ld-linux-aarch64.so.1")
            },
            |p| p == Path::new("/rt1/lib/libinterpose.aarch64.so"),
            |_| false,
        )
        .unwrap();

        assert_eq!(
            spec.program,
            PathBuf::from("/rt1/lib/ld-linux-aarch64.so.1")
        );
        assert_eq!(
            spec.args,
            os(&[
                "--library-path",
                "/rt1/lib",
                "/rt1/bin/gptokeyb2",
                "love.bin",
                "-c",
                "/app/controls.gptk",
            ])
        );
        assert_eq!(
            env_lookup(&spec, "LD_PRELOAD"),
            Some(OsStr::new(
                "/rt1/lib/libinterpose.aarch64.so:/other/preload.so"
            ))
        );
        assert_eq!(env_lookup(&spec, "LD_LIBRARY_PATH"), None);

        let err = plan_gptokeyb_launch(
            &cfg,
            Path::new("/app"),
            Path::new("/app/controls.gptk"),
            &dirs,
            Path::new("/rt1"),
            |_| false,
            |_| false,
            |_| false,
        )
        .unwrap_err();
        assert!(err.contains("gptokeyb2"), "{err}");
    }

    #[test]
    fn resolves_runtime1_and_prepend_colon_path_edges() {
        assert_eq!(
            resolve_runtime_1(Some(Path::new("/custom/rt1")), |_| false),
            PathBuf::from("/custom/rt1")
        );
        assert_eq!(
            resolve_runtime_1(None, |p| {
                p == Path::new("/run/gizlet-ota-runtime/bin/gizlet-run")
            }),
            PathBuf::from("/run/gizlet-ota-runtime")
        );
        assert_eq!(
            resolve_runtime_1(None, |p| {
                p == Path::new("/data/device/runtime/1-current/lib/ld-linux-aarch64.so.1")
            }),
            PathBuf::from("/data/device/runtime/1-current")
        );
        assert_eq!(
            resolve_runtime_1(None, |_| false),
            PathBuf::from(DEFAULT_RUNTIME_1)
        );
        assert_eq!(
            prepend_colon_path(Path::new("/a/lib"), Some(OsStr::new("/a/lib:/b/lib"))),
            OsString::from("/a/lib:/b/lib")
        );
        assert_eq!(
            prepend_colon_path(Path::new("/a/lib"), Some(OsStr::new(":/b/lib:"))),
            OsString::from("/a/lib:/b/lib")
        );
        assert_eq!(
            prepend_colon_path(Path::new("/a/lib"), Some(OsStr::new("::"))),
            OsString::from("/a/lib")
        );
    }
}
