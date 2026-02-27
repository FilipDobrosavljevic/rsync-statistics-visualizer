#!/usr/bin/env bash
#
# scripts/rsync_normalize.sh
#
# Normalizes rsync logs (from rsync_runner.sh) into JSON lines with .jsonl extension.
# Output: <outdir>/norm_rsync_<timestamp>.jsonl
#
# Requires runner timestamps. If missing -> exits with error.
# Supports input: logfile, directory (latest), or "-" (stdin).
#
# LLM has been used for debug and finalize this script. All changes were reviewed by the authors.
#
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONF_FILE="$SCRIPT_DIR/rsync.conf"

# shellcheck disable=SC1090
[[ -f "$CONF_FILE" ]] && source "$CONF_FILE"

DEFAULT_LOG_SOURCE_DIR="$REPO_ROOT/rsync_runner_logs"
DEFAULT_JSON_OUT_DIR="$REPO_ROOT/data"

RSYNC_LOG_DIR="${RSYNC_LOG_DIR:-rsync_runner_logs}"
NORMALIZED_OUTPUT_DIR="${NORMALIZED_OUTPUT_DIR:-data}"
MODE="${NORMALIZE_MODE:-latest}"

usage() {
  cat <<EOF
rsync_normalize.sh - normalize rsync logs to JSON (.jsonl)

Usage:
  scripts/rsync_normalize.sh [<logfile|directory|->] [<output_directory>]

Options:
  -m, --mode <latest|all>   	    Normalize latest log (default) or all logs in a directory
  -h, --help                        Show this help

Defaults:
  source = <repo-root>/$RSYNC_LOG_DIR
  outdir = <repo-root>/$NORMALIZED_OUTPUT_DIR

Examples:
  scripts/rsync_normalize.sh
  scripts/rsync_normalize.sh rsync_runner_logs/run_rsync_2026-01-04T18-00-00Z.log data
  scripts/rsync_normalize.sh -m all
  scripts/rsync_runner.sh ./src ./dst | scripts/rsync_normalize.sh -
EOF
}

MODE_ARG=""

# read arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -m|--mode)
      [[ $# -ge 2 ]] || { echo "ERROR: --mode requires a value" >&2; exit 2; }
      MODE_ARG="$2"
      shift 2
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "ERROR: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done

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

pick_latest_log() {
  local dir="$1"
  ls -1t "$dir"/run_rsync_*.log 2>/dev/null | head -n 1
}

SOURCE="${1:-$DEFAULT_LOG_SOURCE_DIR}"
OUTDIR="${2:-$DEFAULT_JSON_OUT_DIR}"

SOURCE="$(resolve_root_path "$SOURCE")"
OUTDIR="$(resolve_root_path "$OUTDIR")"
mkdir -p "$OUTDIR"

RSYNC_TRANSFER_DEST="${RSYNC_TRANSFER_DEST:-}"

prepare_json() {
  local tmp_out="$1"; shift
  local outcome="$1"; shift
  local source_host="$1"; shift
  local ts="$1" path="$2" size="$3" percent="$4" rate="$5" xfr="$6" total="$7"

  local name="${path##*/}"
  local duration=0

  printf '%s\n' \
    "{\"@timestamp\":\"$ts\",\"event\":{\"dataset\":\"rsync\",\"category\":[\"file\"],\"type\":[\"change\"],\"outcome\":\"$outcome\",\"duration\":$duration},\"file\":{\"path\":\"$path\",\"name\":\"$name\",\"size\":$size},\"rsync\":{\"transfer\":{\"percent\":$percent,\"rate_bytes_per_sec\":$rate},\"integrity\":{\"current\":$xfr,\"total\":$total}},\"host\":{\"name\":\"$source_host\"}}" \
    >> "$tmp_out"
}

# check if a error message exists for a file
detect_run_marker_outcome() {
  local logfile="$1"
  local marker
  marker="$(grep -E 'RSYNC_RUN_RESULT exit_code=' "$logfile" | tail -n 1 || true)"

  if [[ -n "$marker" && "$marker" =~ exit_code=([0-9]+) ]]; then
    local code="${BASH_REMATCH[1]}"
    if [[ "$code" -ne 0 ]]; then
      echo "failed"
      return 0
    fi
    echo "success"
    return 0
  fi

  echo ""
}

# get file name
strip_dest_prefix() {
  local p="$1"
  if [[ -n "$RSYNC_TRANSFER_DEST" ]]; then
    p="${p#${RSYNC_TRANSFER_DEST%/}/}"
    p="${p#${RSYNC_TRANSFER_DEST%/}}"
  fi
  p="${p#./}"
  p="${p#/}"
  printf "%s" "$p"
}

# get path to file
normalize_tmp_path_to_relfile() {
  local p="$1"
  p="$(strip_dest_prefix "$p")"
  local dir base
  dir="$(dirname "$p")"
  base="$(basename "$p")"

  if [[ "$base" =~ ^\.(.+)\.[A-Za-z0-9]{3,}$ ]]; then
    local inner="${BASH_REMATCH[1]}"
    printf "%s/%s" "$dir" "$inner" | sed 's#^\./##'
    return 0
  fi
  printf "%s" "$p" | sed 's#^\./##'
}

normalize_dir_prefix() {
  local p="$1"
  p="$(strip_dest_prefix "$p")"
  p="${p%/}/"
  printf "%s" "$p"
}

# check if timestamp is given in the valid format
require_timestamps_file() {
  local logfile="$1"
  if ! grep -qE '^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\]' "$logfile"; then
    echo "ERROR: Log file is not ready to be normalized: no timestamps found." >&2
    echo "       Please generate the log using scripts/rsync_runner.sh." >&2
    exit 2
  fi
  if grep -nEv '^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\]' "$logfile" | head -n 1 | grep -q .; then
    echo "ERROR: Log file is not ready to be normalized: found line(s) without runner timestamps." >&2
    echo "       First offending line(s):" >&2
    grep -nEv '^\[[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\]' "$logfile" | head -n 5 >&2
    exit 2
  fi
}

derive_run_ts_from_logfile() {
  local logfile="$1"
  local base
  base="$(basename "$logfile")"
  if [[ "$base" =~ ^run_rsync_([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}-[0-9]{2}-[0-9]{2}Z)\.log$ ]]; then
    printf "%s" "${BASH_REMATCH[1]}"
    return 0
  fi
  return 1
}

# read source_host
extract_source_host() {
  local log="$1"

  grep -m1 'source_host=' "$log" \
    | sed -E 's/.*source_host=([^[:space:]]+).*/\1/'
}

# go trough the file, skip obsolete lines and collect data for JSON
normalize_logfile() {
  local logfile="$1"
  local outdir="$2"
  local run_ts="$3"

  local out_file="$outdir/norm_rsync_${run_ts}.jsonl"
  local out_base_noext="norm_rsync_${run_ts}"
  local tmp_out
  tmp_out="$(mktemp "$outdir/.tmp.${out_base_noext}.XXXXXX")"
  local published="false"
  trap 'rm -f "$tmp_out"' RETURN

  echo "[$(date -u +'%Y-%m-%dT%H:%M:%SZ')] Starting rsync normalization..."
  echo "  Input source : $logfile"
  echo "  Output file  : $out_file"
  echo

  local marker_outcome
  marker_outcome="$(detect_run_marker_outcome "$logfile")"

  local source_host
  source_host="$(extract_source_host "$logfile")"

  declare -a file_paths=()
  declare -A file_ts=()
  declare -A file_size=()
  declare -A file_percent=()
  declare -A file_rate=()
  declare -A file_xfr=()
  declare -A file_total=()

  declare -A failed_files=()
  declare -A failed_dirs=()
  local fail_all="false"

  local current_file="" current_ts=""
  local line ts rest

  while IFS= read -r line; do
    line=${line%$'\r'}
    [[ -z "$line" ]] && continue

    if [[ "$line" =~ ^\[([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z)\][[:space:]](.*)$ ]]; then
      ts="${BASH_REMATCH[1]}"
      rest="${BASH_REMATCH[2]}"
    else
      continue
    fi

    # filter all special lines, not needed in the normalized file
    case "$rest" in
      "sending incremental file list") continue ;;
      "created directory "*) continue ;;
      "Number of files:"*|"Number of created files:"*|"Number of deleted files:"*) continue ;;
      "Number of regular files transferred:"*|"Total file size:"*|"Total transferred file size:"*) continue ;;
      "Literal data:"*|"Matched data:"*|"File list size:"*|"File list generation time:"*) continue ;;
      "File list transfer time:"*|"Total bytes sent:"*|"Total bytes received:"*) continue ;;
      "sent "*|"total size is "*) continue ;;
      "RSYNC_RUN_RESULT exit_code="*) continue ;;
    esac

    if [[ "$rest" =~ ^rsync\ error: ]]; then
      fail_all="true"
      continue
    fi

    if [[ "$rest" =~ ^rsync:.*\"([^\"]+)\".*(failed:|Permission\ denied|Operation\ not\ permitted) ]]; then
      qpath="${BASH_REMATCH[1]}"
      if [[ "$rest" == *"mkstemp "* || "$qpath" == */.* ]]; then
        rel_file="$(normalize_tmp_path_to_relfile "$qpath")"
        [[ -n "$rel_file" ]] && failed_files["$rel_file"]=1 || fail_all="true"
      else
        rel_dir="$(normalize_dir_prefix "$qpath")"
        failed_dirs["$rel_dir"]=1
      fi
      continue
    fi

    if [[ "$rest" =~ ^rsync:.*failed: ]]; then
      fail_all="true"
      continue
    fi

    if [[ ! "$rest" =~ ^[[:space:]] ]]; then
      current_file="${rest#./}"
      current_ts="$ts"
      continue
    fi

    if [[ "$rest" =~ ^[[:space:]]+([0-9,]+)[[:space:]]+([0-9]+)%[[:space:]]+([0-9.]+)([A-Za-z]*)B/s[[:space:]]+[0-9:]+[[:space:]]+\(xfr#([0-9]+),[[:space:]]*to-chk=([0-9]+)/([0-9]+)\) ]]; then
      size="${BASH_REMATCH[1]}"
      size="${size//,/}"
      percent="${BASH_REMATCH[2]}"
      rate_val="${BASH_REMATCH[3]}"
      rate_unit="${BASH_REMATCH[4]}"
      xfr="${BASH_REMATCH[5]}"
      total="${BASH_REMATCH[7]}"

      rate_bps=$(awk -v v="$rate_val" -v u="$rate_unit" 'BEGIN{
        m=1;
        if(u=="k" || u=="K") m=1024;
        else if(u=="M") m=1024*1024;
        else if(u=="G") m=1024*1024*1024;
        printf "%.2f", v*m;
      }')

      if [[ -n "$current_file" ]]; then
        if [[ -z "${file_ts[$current_file]+x}" ]]; then
          file_paths+=("$current_file")
        fi
        file_ts["$current_file"]="$current_ts"
        file_size["$current_file"]="$size"
        file_percent["$current_file"]="$percent"
        file_rate["$current_file"]="$rate_bps"
        file_xfr["$current_file"]="$xfr"
        file_total["$current_file"]="$total"
      fi
    fi
  done < "$logfile"

  : > "$tmp_out"
  for path in "${file_paths[@]}"; do
    outcome="success"
    [[ -n "$marker_outcome" ]] && outcome="$marker_outcome"
    [[ "$fail_all" == "true" ]] && outcome="failed"
    [[ -n "${failed_files[$path]+x}" ]] && outcome="failed"
    for d in "${!failed_dirs[@]}"; do
      [[ "$path" == "$d"* ]] && outcome="failed"
    done

    prepare_json "$tmp_out" "$outcome" "$source_host"\
      "${file_ts[$path]}" \
      "$path" \
      "${file_size[$path]:-0}" \
      "${file_percent[$path]:-0}" \
      "${file_rate[$path]:-0}" \
      "${file_xfr[$path]:-0}" \
      "${file_total[$path]:-0}"
  done

  mv -f "$tmp_out" "$out_file"
  published="true"
  echo "Normalized output written: $out_file"
}



# main logic
if [[ "$SOURCE" == "-" ]]; then
  run_ts="$(date -u +'%Y-%m-%dT%H-%M-%SZ')"
  tmp_log="$(mktemp "$OUTDIR/.tmp.run_rsync_stdin.${run_ts}.XXXXXX.log")"
  trap 'rm -f "$tmp_log"' RETURN
  cat > "$tmp_log"
  require_timestamps_file "$tmp_log"
  normalize_logfile "$tmp_log" "$OUTDIR" "$run_ts"
  exit 0
fi


LOG_FILE="$SOURCE"

# normalize .log files depending on the selected mode
if [[ -d "$SOURCE" ]]; then
  shopt -s nullglob #change default globing behaviour to avoid common errors
  logs=( "$SOURCE"/run_rsync_*.log )
  shopt -u nullglob #change back

  [[ ${#logs[@]} -eq 0 ]] && { echo "ERROR: no run_rsync_*.log found in: $SOURCE" >&2; exit 1; }

  if [[ "$MODE" == "latest" ]]; then
    # newest only
    IFS=$'\n' sorted=( $(printf '%s\n' "${logs[@]}" | sort) )
    unset IFS
    LOG_FILE="${sorted[-1]}"
  else
    # all logs in directory (oldest -> newest)
    IFS=$'\n' sorted=( $(printf '%s\n' "${logs[@]}" | sort) )
    unset IFS

    numOfFailedLogFiles=0
    numOfLogFiles=0

    for LOG_FILE in "${sorted[@]}"; do
      numOfLogFiles=$((numOfLogFiles+1))

      if ! require_timestamps_file "$LOG_FILE"; then
        echo "ERROR: log file is not ready to be normalized (missing timestamps): $LOG_FILE" >&2
        numOfFailedLogFiles=$((numOfFailedLogFiles+1))
        continue
      fi

      run_ts="$(derive_run_ts_from_logfile "$LOG_FILE" || true)"
      if [[ -z "$run_ts" ]]; then
        echo "ERROR: logfile name must match run_rsync_<timestamp>.log so output can be named norm_rsync_<timestamp>.jsonl" >&2
        echo "       Got: $(basename "$LOG_FILE")" >&2
        numOfFailedLogFiles=$((numOfFailedLogFiles+1))
        continue
      fi

      normalize_logfile "$LOG_FILE" "$OUTDIR" "$run_ts" || numOfFailedLogFiles=$((numOfFailedLogFiles+1))
      echo
    done

    if [[ "$numOfFailedLogFiles" -ne 0 ]]; then
      echo "Finished with errors: $numOfFailedLogFiles / $numOfLogFiles logs failed." >&2
      exit 1
    fi

    echo "Finished: normalized $numOfLogFiles logs."
    exit 0
  fi
fi

[[ ! -f "$LOG_FILE" ]] && { echo "ERROR: logfile not found: $LOG_FILE" >&2; exit 1; }

require_timestamps_file "$LOG_FILE"

run_ts="$(derive_run_ts_from_logfile "$LOG_FILE" || true)"
if [[ -z "$run_ts" ]]; then
  echo "ERROR: logfile name must match run_rsync_<timestamp>.log so output can be named norm_rsync_<timestamp>.jsonl" >&2
  echo "       Got: $(basename "$LOG_FILE")" >&2
  exit 2
fi

normalize_logfile "$LOG_FILE" "$OUTDIR" "$run_ts"
