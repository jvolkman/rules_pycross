"""Shared helpers for `pycross_py_binary`/`pycross_py_test` and `PyExecutableBackendInfo`."""

load("@bazel_skylib//lib:paths.bzl", "paths")

BACKEND_DATA_KIND = "rules_pycross/venv_manifest"
AUTODETECTING_SENTINEL = "/_magic_pyruntime_sentinel_do_not_use"

def runfiles_root_path(workspace_name, short_path):
    """Converts a File.short_path into a runfiles-root-relative POSIX path."""
    if short_path.startswith("../"):
        return short_path[3:]
    return paths.join(workspace_name, short_path)

def encode_target_suffix(name):
    """Encodes a target name into a collision-free suffix for internal outputs."""
    return name.replace("_", "__").replace("/", "_s_")

def sh_quote(value):
    """Single-quotes a string safely for POSIX sh."""
    return "'" + value.replace("'", "'\"'\"'") + "'"

def is_pycross_wheel_symlink(sym, wheel_roots):
    """Returns True if a VenvSymlinkEntry points inside one of the collected pycross wheels.

    Args:
        sym: A `VenvSymlinkEntry` provider instance.
        wheel_roots: Dict mapping pycross wheel runfiles roots to `True`.

    Returns:
        `bool` indicating whether `sym` points inside a collected pycross wheel.
    """
    ltp = getattr(sym, "link_to_path", None)
    if not ltp:
        return False
    if ltp in wheel_roots:
        return True
    parts = ltp.split("/")
    prefix = ""
    for i in range(len(parts) - 1):
        prefix = parts[i] if i == 0 else prefix + "/" + parts[i]
        if prefix in wheel_roots:
            return True
    return False

def register_venv_plan_actions(
        ctx,
        *,
        manifest_entries,
        vp,
        split_mode,
        venv_plan,
        venv_symlinks_tar,
        planner_executable,
        planner_script = None,
        planner_tools = None,
        action_toolchain = None):
    """Registers `PycrossMakeVenvPlan` and lazy `PycrossMakeVenvTar` actions.

    Args:
        ctx: Rule context.
        manifest_entries: List of structs with `(manifest, root, package, version)`.
        vp: Venv path struct (`site_packages_rel`, `bin_dir`, `include_dir`, `venv_root_rf`).
        split_mode: Venv symlink split mode string (`"coarse"` or `"all_so"`).
        venv_plan: Declared output `File` for the venv plan.
        venv_symlinks_tar: Declared output `File` for the lazy OCI symlinks tar.
        planner_executable: Executable `File` or path string (`venv_plan_maker` or Python interpreter).
        planner_script: Optional `File` for `venv_plan_maker.py` when `planner_executable` is a raw Python interpreter.
        planner_tools: Optional `depset[File]` of runtime files backing `planner_executable`.
        action_toolchain: Optional toolchain type `Label` for `ctx.actions.run`.
    """
    plan_args = ctx.actions.args()
    if planner_script != None:
        plan_args.add("-I")
        plan_args.add(planner_script)

    plan_params = ctx.actions.args()
    plan_params.use_param_file("--params-file=%s", use_always = True)
    plan_params.set_param_file_format("multiline")
    plan_params.add("--site-packages-rel", vp.site_packages_rel)
    plan_params.add("--bin-dir", vp.bin_dir)
    plan_params.add("--include-dir", vp.include_dir)
    plan_params.add("--venv-runfiles-root", vp.venv_root_rf)
    plan_params.add("--split-mode", split_mode)
    plan_params.add("--plan-output", venv_plan)

    manifest_inputs = [planner_script] if planner_script != None else []
    for entry in manifest_entries:
        manifest_inputs.append(entry.manifest)
        plan_params.add(
            "--entry={}|{}|{}|{}".format(
                entry.root,
                entry.package,
                entry.version,
                entry.manifest.path,
            ),
        )

    plan_kwargs = {}
    if planner_tools != None:
        plan_kwargs["tools"] = planner_tools
    if action_toolchain != None:
        plan_kwargs["toolchain"] = action_toolchain
    if planner_script != None:
        plan_kwargs["env"] = {
            "PYTHONHASHSEED": "0",
            "PYTHONNOUSERSITE": "1",
            "PYTHONSAFEPATH": "1",
        }

    ctx.actions.run(
        executable = planner_executable,
        arguments = [plan_args, plan_params],
        inputs = depset(manifest_inputs),
        outputs = [venv_plan],
        mnemonic = "PycrossMakeVenvPlan",
        progress_message = "Planning venv symlinks for %{label}",
        **plan_kwargs
    )

    tar_args = ctx.actions.args()
    if planner_script != None:
        tar_args.add("-I")
        tar_args.add(planner_script)
    tar_args.add("--from-plan", venv_plan)
    tar_args.add("--venv-runfiles-root", vp.venv_root_rf)
    tar_args.add("--tar-output", venv_symlinks_tar)
    tar_inputs = [venv_plan, planner_script] if planner_script != None else [venv_plan]

    ctx.actions.run(
        executable = planner_executable,
        arguments = [tar_args],
        inputs = depset(tar_inputs),
        outputs = [venv_symlinks_tar],
        mnemonic = "PycrossMakeVenvTar",
        progress_message = "Building venv symlinks tar for %{label}",
        **plan_kwargs
    )

def build_launch_info_lines(
        ctx,
        *,
        vp,
        venv_plan_rf,
        recreate_venv_at_runtime,
        interpreter_args,
        runtime_venv_symlinks = ()):
    """Builds the key=value lines written to `<exe>.launch_info`.

    Args:
        ctx: Rule context.
        vp: Venv path struct.
        venv_plan_rf: Runfiles-root-relative path to the venv plan file, or `""`.
        recreate_venv_at_runtime: Whether the venv must be recreated at launch time.
        interpreter_args: List of interpreter flags to forward to Python.
        runtime_venv_symlinks: Optional iterable of `ExplicitSymlink` entries for
            non-pycross venv symlinks to replay when recreating the venv at runtime.

    Returns:
        `list[str]` of `key=value` lines.
    """
    lines = [
        "workspace_name={}".format(ctx.workspace_name),
        "target={}".format(ctx.label),
        "stage2_bootstrap={}".format(vp.stage2_rf),
        "python_binary={}".format(vp.python_binary_rf),
        "python_binary_actual={}".format(vp.python_binary_actual),
        "venv_root={}".format(vp.venv_root_rf),
        "venv_rel_site_packages={}".format(vp.site_packages_rel),
        "venv_plan={}".format(venv_plan_rf),
        "recreate_venv_at_runtime={}".format("1" if recreate_venv_at_runtime else "0"),
    ]
    for arg in interpreter_args:
        lines.append("interpreter_arg={}".format(arg))
    for sym in runtime_venv_symlinks:
        lines.append("runtime_venv_symlink={}|{}".format(sym.venv_path, sym.link_to_path))
    return lines

def build_unix_wrapper_script(
        *,
        vp,
        venv_plan_rf,
        recreate_venv_at_runtime,
        launcher_py_rf,
        launch_info_rf,
        interpreter_args):
    """Builds a minimal POSIX sh stage-1 wrapper around `venv_launcher.py`.

    Args:
        vp: Venv path struct.
        venv_plan_rf: Runfiles-root-relative path to the venv plan file, or `""`.
        recreate_venv_at_runtime: Whether the venv must be recreated at launch time.
        launcher_py_rf: Runfiles-root-relative path to `venv_launcher.py`.
        launch_info_rf: Runfiles-root-relative path to `<exe>.launch_info`.
        interpreter_args: List of interpreter flags to forward to Python.

    Returns:
        `str` containing the POSIX sh wrapper script.
    """
    quoted_interp = (
        " " + " ".join([sh_quote(a) for a in interpreter_args]) if interpreter_args else ""
    )

    lines = [
        "#!/bin/sh",
        "set -eu",
        "",
        'SELF="$0"',
        'case "$SELF" in',
        "  */*) ;;",
        '  *) SELF="$(command -v -- "$SELF" 2>/dev/null || printf \'%s\' "$SELF")" ;;',
        "esac",
        "",
        "STAGE2_RF=" + sh_quote(vp.stage2_rf),
        "VENV_ROOT_RF=" + sh_quote(vp.venv_root_rf),
        "PY_BIN_RF=" + sh_quote(vp.python_binary_rf),
        "VENV_PLAN_RF=" + sh_quote(venv_plan_rf),
        "LAUNCHER_RF=" + sh_quote(launcher_py_rf),
        "LAUNCH_INFO_RF=" + sh_quote(launch_info_rf),
        "",
        "_manifest_lookup() {",
        "  while IFS=' ' read -r _k _v; do",
        '    if [ "$_k" = "$2" ]; then',
        '      printf \'%s\\n\' "$_v"',
        "      return 0",
        "    fi",
        '  done < "$1"',
        "  return 1",
        "}",
        "",
        "_find_rf_from_path() {",
        '  _p="$1"',
        '  if [ -f "${_p}.runfiles/${STAGE2_RF}" ]; then',
        '    RF="${_p}.runfiles"',
        "    return 0",
        "  fi",
        '  _d="$(dirname -- "$_p")"',
        '  while [ -n "$_d" ] && [ "$_d" != "/" ] && [ "$_d" != "." ]; do',
        '    case "$_d" in',
        "      *.runfiles)",
        '        if [ -f "${_d}/${STAGE2_RF}" ]; then',
        '          RF="$_d"',
        "          return 0",
        "        fi",
        "        ;;",
        "    esac",
        '    _parent="$(dirname -- "$_d")"',
        '    [ "$_parent" = "$_d" ] && break',
        '    _d="$_parent"',
        "  done",
        "  return 1",
        "}",
        "",
        'RF=""',
        'REAL_SELF="$SELF"',
        'if ! _find_rf_from_path "$SELF"; then',
        '  if [ -n "${RUNFILES_DIR:-}" ] && [ -f "${RUNFILES_DIR}/${STAGE2_RF}" ]; then',
        '    RF="${RUNFILES_DIR}"',
        '  elif [ -n "${TEST_SRCDIR:-}" ] && [ -f "${TEST_SRCDIR}/${STAGE2_RF}" ]; then',
        '    RF="${TEST_SRCDIR}"',
        "  fi",
        "fi",
        'if [ -z "$RF" ] && [ -L "$REAL_SELF" ]; then',
        "  _hops=0",
        '  while [ -L "$REAL_SELF" ] && [ "$_hops" -lt 16 ]; do',
        '    _link="$(readlink "$REAL_SELF" 2>/dev/null || true)"',
        '    [ -z "$_link" ] && break',
        '    case "$_link" in',
        '      /*) REAL_SELF="$_link" ;;',
        '      *) REAL_SELF="$(dirname -- "$REAL_SELF")/$_link" ;;',
        "    esac",
        "    _hops=$((_hops + 1))",
        "  done",
        '  _find_rf_from_path "$REAL_SELF" || true',
        "fi",
        'if [ -z "$RF" ] && [ -n "${RUNFILES_MANIFEST_FILE:-}" ]; then',
        '  case "${RUNFILES_MANIFEST_FILE}" in',
        "    *.runfiles_manifest)",
        '      _cand="${RUNFILES_MANIFEST_FILE%_manifest}"',
        '      [ -f "${_cand}/${STAGE2_RF}" ] && RF="$_cand"',
        "      ;;",
        "    *.runfiles/MANIFEST)",
        '      _cand="${RUNFILES_MANIFEST_FILE%/MANIFEST}"',
        '      [ -f "${_cand}/${STAGE2_RF}" ] && RF="$_cand"',
        "      ;;",
        "  esac",
        "fi",
        'if [ -n "$RF" ]; then',
        '  RF="$(CDPATH= cd -- "$RF" && pwd -P)"',
        "fi",
        "",
        'LAUNCH_INFO="${SELF}.launch_info"',
        'if [ ! -f "$LAUNCH_INFO" ] && [ -f "${REAL_SELF}.launch_info" ]; then',
        '  LAUNCH_INFO="${REAL_SELF}.launch_info"',
        'elif [ ! -f "$LAUNCH_INFO" ] && [ -n "$RF" ] && [ -f "${RF}/${LAUNCH_INFO_RF}" ]; then',
        '  LAUNCH_INFO="${RF}/${LAUNCH_INFO_RF}"',
        "fi",
        "",
    ]

    if not venv_plan_rf and not recreate_venv_at_runtime:
        lines.extend([
            "# Fast path: zero-wheel target with ready build-time venv (no extra Python spawn).",
            'if [ -n "$RF" ] && [ -z "${RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS:-}" ] && [ -x "${RF}/${PY_BIN_RF}" ]; then',
            '  IFS= read -r _py_hdr < "${RF}/${PY_BIN_RF}" 2>/dev/null || _py_hdr=""',
            '  case "$_py_hdr" in',
            "    actual:*) ;;",
            "    *)",
            '      export RUNFILES_DIR="$RF"',
            "      unset RUNFILES_MANIFEST_FILE || true",
            '      export PYTHONSAFEPATH="${PYTHONSAFEPATH-1}"',
            '      if [ -n "${PYCROSS_VENV_PLAN_DEBUG:-}${RULES_PYTHON_VENV_PLAN_DEBUG:-}${RULES_PYTHON_BOOTSTRAP_VERBOSE:-}" ]; then',
            '        printf \'venv_launcher: direct exe=%s\\n\' "${RF}/${PY_BIN_RF}" >&2',
            "      fi",
            '      exec "${RF}/${PY_BIN_RF}"' + quoted_interp + ' "${RF}/${STAGE2_RF}" ${1+"$@"}',
            "      ;;",
            "  esac",
            "fi",
            "",
        ])
    elif venv_plan_rf and not recreate_venv_at_runtime:
        lines.extend([
            "# Fast path: pre-baked venv (e.g. OCI python_venv_symlinks_tar; zero launcher spawn).",
            'if [ -n "$RF" ] && [ -z "${RULES_PYTHON_ADDITIONAL_INTERPRETER_ARGS:-}" ] && [ -f "${RF}/${VENV_PLAN_RF}" ] && [ -x "${RF}/${PY_BIN_RF}" ]; then',
            '  IFS= read -r _py_hdr < "${RF}/${PY_BIN_RF}" 2>/dev/null || _py_hdr=""',
            '  _plan_hash=""',
            '  case "$_py_hdr" in',
            "    actual:*) ;;",
            "    *)",
            "      while IFS= read -r _line; do",
            '        case "$_line" in',
            '          "H "*) _plan_hash="${_line#H }"; break ;;',
            "        esac",
            '      done < "${RF}/${VENV_PLAN_RF}"',
            "      ;;",
            "  esac",
            '  if [ -n "$_plan_hash" ] && [ -f "${RF}/${VENV_ROOT_RF}/.venv_plan_${_plan_hash}" ]; then',
            '    export RUNFILES_DIR="$RF"',
            "    unset RUNFILES_MANIFEST_FILE || true",
            '    export PYTHONSAFEPATH="${PYTHONSAFEPATH-1}"',
            '    if [ -n "${PYCROSS_VENV_PLAN_DEBUG:-}${RULES_PYTHON_VENV_PLAN_DEBUG:-}${RULES_PYTHON_BOOTSTRAP_VERBOSE:-}" ]; then',
            '      printf \'venv_launcher: baked hash=%s venv=%s\\n\' "$_plan_hash" "${RF}/${VENV_ROOT_RF}" >&2',
            "    fi",
            '    exec "${RF}/${PY_BIN_RF}"' + quoted_interp + ' "${RF}/${STAGE2_RF}" ${1+"$@"}',
            "  fi",
            "fi",
            "",
        ])

    lines.extend([
        'LAUNCHER=""',
        'PY_EXE=""',
        'if [ -n "$RF" ]; then',
        '  export RUNFILES_DIR="$RF"',
        "  unset RUNFILES_MANIFEST_FILE || true",
        '  LAUNCHER="${RF}/${LAUNCHER_RF}"',
    ])
    if vp.interpreter_is_runfile:
        lines.append('  PY_EXE="${RF}/"' + sh_quote(vp.python_binary_actual))
    else:
        lines.append("  PY_EXE=" + sh_quote(vp.python_binary_actual))
    lines.extend([
        "else",
        '  MF=""',
        '  for _cand in "${SELF}.runfiles_manifest" "${REAL_SELF}.runfiles_manifest" "${RUNFILES_MANIFEST_FILE:-}" "${SELF}.runfiles/MANIFEST"; do',
        '    if [ -n "$_cand" ] && [ -f "$_cand" ] && _manifest_lookup "$_cand" "$STAGE2_RF" >/dev/null; then',
        '      MF="$_cand"',
        "      break",
        "    fi",
        "  done",
        '  if [ -z "$MF" ]; then',
        '    printf \'venv_launcher: unable to locate runfiles containing %s\\n\' "$STAGE2_RF" >&2',
        "    exit 1",
        "  fi",
        '  export RUNFILES_MANIFEST_FILE="$MF"',
        "  unset RUNFILES_DIR || true",
        '  LAUNCHER="$(_manifest_lookup "$MF" "$LAUNCHER_RF")"',
        '  if [ ! -f "$LAUNCH_INFO" ]; then',
        '    LAUNCH_INFO="$(_manifest_lookup "$MF" "$LAUNCH_INFO_RF")"',
        "  fi",
    ])
    if vp.interpreter_is_runfile:
        lines.append(
            '  PY_EXE="$(_manifest_lookup "$MF" ' + sh_quote(vp.python_binary_actual) + ')"',
        )
    else:
        lines.append("  PY_EXE=" + sh_quote(vp.python_binary_actual))
    lines.extend([
        "fi",
        "",
        'exec "$PY_EXE" -I -S "$LAUNCHER" "$LAUNCH_INFO" ${1+"$@"}',
        "",
    ])
    return "\n".join(lines)

def build_windows_bootstrap_script(*, launcher_py_rf, launch_info_rf, launch_info_basename):
    """Builds a pure-Python Windows bootstrap script invoked by Bazel's native launcher.exe.

    Args:
        launcher_py_rf: Runfiles-root-relative path to `venv_launcher.py`.
        launch_info_rf: Runfiles-root-relative path to `<exe>.launch_info`.
        launch_info_basename: Basename of the sibling `<exe>.launch_info` file.

    Returns:
        `str` containing the Windows bootstrap Python script.
    """
    return """\
import sys

# Bazel's native Windows launcher invokes python.exe without -I/-P, so
# sys.path[0] is the package directory. Drop it before importing stdlib
# modules so package files cannot shadow stdlib during launch.
if (
    not getattr(sys.flags, "safe_path", False)
    and not getattr(sys.flags, "isolated", False)
    and sys.path
):
    sys.path.pop(0)

import importlib.util
import os


def _manifest_lookup(path, key):
    try:
        with open(path, "r", encoding="utf-8") as fp:
            for raw in fp:
                line = raw.rstrip("\\r\\n")
                if " " in line:
                    k, v = line.split(" ", 1)
                    if k == key:
                        return v
    except OSError:
        return None
    return None


def _resolve(rel_path, sibling_name=None):
    if sibling_name:
        cand = os.path.join(os.path.dirname(os.path.abspath(__file__)), sibling_name)
        if os.path.isfile(cand):
            return cand
    rf = os.environ.get("RUNFILES_DIR") or os.environ.get("TEST_SRCDIR")
    if rf:
        cand = os.path.join(rf, *rel_path.split("/"))
        if os.path.isfile(cand):
            return cand
    mf = os.environ.get("RUNFILES_MANIFEST_FILE")
    if mf:
        found = _manifest_lookup(mf, rel_path)
        if found:
            return found
    base = os.path.abspath(__file__)
    for root_cand in (base + ".exe.runfiles", base + ".runfiles"):
        cand = os.path.join(root_cand, *rel_path.split("/"))
        if os.path.isfile(cand):
            os.environ["RUNFILES_DIR"] = root_cand
            os.environ.pop("RUNFILES_MANIFEST_FILE", None)
            return cand
    for mf_cand in (
        base + ".exe.runfiles_manifest",
        base + ".runfiles_manifest",
        os.path.join(base + ".exe.runfiles", "MANIFEST"),
        os.path.join(base + ".runfiles", "MANIFEST"),
    ):
        found = _manifest_lookup(mf_cand, rel_path)
        if found:
            os.environ["RUNFILES_MANIFEST_FILE"] = mf_cand
            os.environ.pop("RUNFILES_DIR", None)
            return found
    raise RuntimeError("venv_launcher: unable to locate " + rel_path)


def _main():
    launcher_path = _resolve({launcher_py_rf})
    info_path = _resolve({launch_info_rf}, {launch_info_basename})
    spec = importlib.util.spec_from_file_location("_pycross_venv_launcher", launcher_path)
    if spec is None or spec.loader is None:
        raise RuntimeError("venv_launcher: failed to load " + launcher_path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    raise SystemExit(mod.main([info_path] + sys.argv[1:]))


if __name__ == "__main__":
    _main()
""".format(
        launcher_py_rf = repr(launcher_py_rf),
        launch_info_rf = repr(launch_info_rf),
        launch_info_basename = repr(launch_info_basename),
    )
