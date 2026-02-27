#!/usr/bin/env bash
#
# scripts/rsync_runner.sh
#
# Runs rsync with fixed default options and writes timestamped logs under:
#   <repo-root>/rsync_runner_logs/run_rsync_<timestamp>.log
#
# Optionally runs rsync_normalize.sh afterwards on the generated logfile(s).
#
# IMPORTANT:
# - No environment variables are used.
# - Defaults come from scripts/rsync.conf and can be overridden via CLI flags.
# - rsync always uses RSYNC_OPTS_DEFAULT="-aHvP --stats" (cannot be overridden),
#   but you may append extra rsync args after `--`.
#
# LLM has been used for debug and finalize this script. All changes were reviewed by the authors.
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONF_FILE="$SCRIPT_DIR/rsync.conf"

# shellcheck disable=SC1090
[[ -f "$CONF_FILE" ]] && source "$CONF_FILE"

# Fixed defaults (do not override)
RSYNC_OPTS_DEFAULT="-aHvP --stats"

# Root-relative defaults (may be overridden by config/CLI)
RSYNC_MODE="${RSYNC_MODE:-normalize}"
RSYNC_LOG_DIR="${RSYNC_LOG_DIR:-rsync_runner_logs}"
NORMALIZED_OUTPUT_DIR="${NORMALIZED_OUTPUT_DIR:-data}"

usage() {
  cat <<EOF
rsync_runner.sh - runs rsync and writes timestamped logs

Usage:
  scripts/rsync_runner.sh [options] <source> <destination> [-- <extra_rsync_args...>]

Options:
  -m, --mode <normalize|log_only>   Default: $RSYNC_MODE
  -l, --log-dir <dir>               Default: $RSYNC_LOG_DIR  (relative to repo root or absolute)
  -o, --out-dir <dir>               Default: $NORMALIZED_OUTPUT_DIR (relative to repo root or absolute)
  -h, --help                        Show this help

Notes:
  - rsync options are fixed: $RSYNC_OPTS_DEFAULT
  - You can append additional rsync args after -- (e.g. --delete, --exclude, ...)

Examples:
  scripts/rsync_runner.sh ./data/source ./data/destination
  scripts/rsync_runner.sh -m normalize ./data/source ./data/destination
  scripts/rsync_runner.sh ./data/source ./data/destination -- --delete
EOF
}


# prefix each rsync output line with current UTC timestamp.
# filter intermediate rsync -P progress lines that do NOT contain "(xfr#...)"
timestampify() {
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue

    if [[ "$line" =~ ^[[:space:]]+[0-9,]+[[:space:]]+[0-9]+%[[:space:]] && "$line" != *"xfr#"* ]]; then
      continue
    fi

    printf "[%s] %s\n" "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$line"
  done
}

# if the path is relative, make sure it is relative to the root dir
resolve_root_path() {
  local p="$1"
  if [[ -z "$p" ]]; then
    echo ""
  elif [[ "$p" = /* ]]; then
    echo "$p"
  else
    echo "$REPO_ROOT/$p"
  fi
}

# get host name of the source machine
infer_rsync_source_host() {
  local src="$1"

  # rsync daemon syntax: host::module/path
  if [[ "$src" =~ ^([^/:]+)::.+$ ]]; then
    printf "%s" "${BASH_REMATCH[1]}"
    return 0
  fi

  # rsync URL syntax: rsync://host/module/path
  if [[ "$src" =~ ^rsync://([^/]+)/.+$ ]]; then
    printf "%s" "${BASH_REMATCH[1]}"
    return 0
  fi

  # ssh remote syntax: [user@]host:/path
  # (does NOT match local absolute paths like /tmp/foo)
  if [[ "$src" =~ ^([^@/:]+@)?([^/:]+):.+$ ]]; then
    printf "%s" "${BASH_REMATCH[2]}"
    return 0
  fi

  # local source
  printf "%s" "$(hostname -f 2>/dev/null || hostname 2>/dev/null || echo unknown)"
}


MODE_ARG=""
LOG_DIR_ARG=""
OUT_DIR_ARG=""
EXTRA_RSYNC_ARGS=()

# read arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -m|--mode) MODE_ARG="$2"; shift 2 ;;
    -l|--log-dir) LOG_DIR_ARG="$2"; shift 2 ;;
    -o|--out-dir) OUT_DIR_ARG="$2"; shift 2 ;;
    --) shift; EXTRA_RSYNC_ARGS+=("$@"); break ;;
    *) break ;;
  esac
done

SOURCE="${1:-}"
DEST="${2:-}"
[[ $# -gt 0 ]] && shift || true
[[ $# -gt 0 ]] && shift || true

# allow defaults from config if args omitted
if [[ -z "$SOURCE" ]]; then SOURCE="${RSYNC_SOURCE:-}"; fi
if [[ -z "$DEST" ]]; then DEST="${RSYNC_DEST:-}"; fi

if [[ -z "$SOURCE" || -z "$DEST" ]]; then
  echo "ERROR: source and destination must be provided (CLI args or set in scripts/rsync.conf)." >&2
  usage >&2
  exit 2
fi

RSYNC_MODE="${MODE_ARG:-$RSYNC_MODE}"
LOG_DIR="$(resolve_root_path "${LOG_DIR_ARG:-$RSYNC_LOG_DIR}")"
OUT_DIR="$(resolve_root_path "${OUT_DIR_ARG:-$NORMALIZED_OUTPUT_DIR}")"

mkdir -p "$LOG_DIR"

run_ts="$(date -u +'%Y-%m-%dT%H-%M-%SZ')"
log_file="$LOG_DIR/run_rsync_${run_ts}.log"

SOURCE_HOST="$(infer_rsync_source_host $SOURCE)"

echo "[$(date -u +'%Y-%m-%dT%H:%M:%SZ')] Starting rsync..."
echo "  Source:      $SOURCE"
echo "  Destination: $DEST"
echo "  Log file:    $log_file"
echo "  Mode:        $RSYNC_MODE"
echo "  rsync opts:  $RSYNC_OPTS_DEFAULT ${EXTRA_RSYNC_ARGS[*]:-}"
echo "  source_host: ${SOURCE_HOST}"
echo

# prepare rsync command
rsync_cmd=(rsync $RSYNC_OPTS_DEFAULT "${EXTRA_RSYNC_ARGS[@]}" "$SOURCE" "$DEST")

set +e #disable exit on error
# pipeline for rsync output combined with timestamp
"${rsync_cmd[@]}" 2>&1 \
  | tr '\r' '\n' \
  | timestampify \
  | tee "$log_file"
rsync_exit=${PIPESTATUS[0]}
set -e #enable exit on error

outcome="success"
if [[ "$rsync_exit" -ne 0 ]]; then
  outcome="failed"
fi

printf "[%s] RSYNC_RUN_RESULT exit_code=%s outcome=%s source_host=%s\n" \
  "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" \
  "$rsync_exit" \
  "$outcome" \
  "$SOURCE_HOST" \
  | tee -a "$log_file" >/dev/null

echo
echo "[$(date -u +'%Y-%m-%dT%H:%M:%SZ')] rsync finished with exit code $rsync_exit"


if [[ "$RSYNC_MODE" == "normalize" ]]; then
  NORMALIZE_SCRIPT="$SCRIPT_DIR/rsync_normalize.sh"
  if [[ ! -x "$NORMALIZE_SCRIPT" ]]; then
    echo "ERROR: normalize script not executable: $NORMALIZE_SCRIPT" >&2
    exit 1
  fi

  mkdir -p "$OUT_DIR"
  RSYNC_TRANSFER_DEST="$DEST" "$NORMALIZE_SCRIPT" "$log_file" "$OUT_DIR"
fi

exit "$rsync_exit"
