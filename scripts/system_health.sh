#!/usr/bin/env bash
# Checks CPU, memory, disk and load, logs the result and reports it by exit code.
set -euo pipefail
export LC_ALL=C

cpu_limit=90
mem_limit=85
disk_limit=80
critical=95
log_file="health_log.txt"
max_size_kb=1024
keep=5
json=false

usage() {
  cat <<EOF
Usage: ${0##*/} [options]

  --cpu N          warn when CPU usage is above N%     (default $cpu_limit)
  --mem N          warn when memory usage is above N%  (default $mem_limit)
  --disk N         warn when any disk is above N%      (default $disk_limit)
  --critical N     above N%, any of them is critical   (default $critical)
  --json           print and log one JSON line instead of text
  --log-file PATH  log file                            (default $log_file)
  --max-size KB    rotate the log above this size      (default $max_size_kb)
  --keep N         number of rotated logs to keep      (default $keep)
  --help           show this help

Environment:
  HEALTH_WEBHOOK_URL  optional Slack webhook for warnings
                      (for Discord, add /slack to the webhook URL)

Exit codes: 0 healthy, 1 warning, 2 critical, 3 the check could not run
EOF
}

die() {
  echo "Error: $*" >&2
  exit 3
}

while (($#)); do
  case "$1" in
    --help | -h) usage; exit 0 ;;
    --json) json=true; shift; continue ;;
    --cpu | --mem | --disk | --critical | --max-size | --keep | --log-file) ;;
    *) die "unknown option '$1' (see --help)" ;;
  esac

  # Every option that reaches this point needs a value.
  [[ -n "${2:-}" ]] || die "$1 needs a value"
  if [[ "$1" != --log-file ]]; then
    [[ "$2" =~ ^(0|[1-9][0-9]{0,8})$ ]] || die "$1 needs a whole number, got '$2'"
  fi
  case "$1" in
    --cpu | --mem | --disk | --critical) (($2 <= 100)) || die "$1 must be 0-100, got '$2'" ;;
    --max-size | --keep) (($2 >= 1)) || die "$1 must be at least 1" ;;
  esac
  case "$1" in
    --cpu) cpu_limit=$2 ;;
    --mem) mem_limit=$2 ;;
    --disk) disk_limit=$2 ;;
    --critical) critical=$2 ;;
    --max-size) max_size_kb=$2 ;;
    --keep) keep=$2 ;;
    --log-file) log_file=$2 ;;
  esac
  shift 2
done

# --- Collect -----------------------------------------------------------------

# Prints "<busy> <total>" CPU ticks since boot.
cpu_ticks() {
  awk '/^cpu / { for (i = 2; i <= 9; i++) total += $i; print total - $5 - $6, total }' /proc/stat
}

read -r busy1 total1 < <(cpu_ticks)
sleep 1
read -r busy2 total2 < <(cpu_ticks)
cpu=$((total2 > total1 ? 100 * (busy2 - busy1) / (total2 - total1) : 0))

# MemAvailable already counts cache that can be freed.
mem=$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { printf "%d", 100 * (t - a) / t }' /proc/meminfo)
read -r load1 load5 load15 _ < /proc/loadavg

# One "<used %> <mount point>" line per real filesystem. df returns an error when
# it may not read one mount; the others are still valid, so that is ignored.
disks=$({ df -P -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null || true; } |
  awk 'NR > 1 && $5 ~ /%$/ { used = $5 + 0; sub(/^([^ ]+ +){5}/, ""); print used, $0 }')
[[ -n "$disks" ]] || die "df returned no filesystems"

# One "<pid> <mem %> <command>" line per process.
processes=$(ps -eo pid=,pmem=,comm= --sort=-rss | awk 'NR <= 5 { $1 = $1; print }')

# --- Evaluate ----------------------------------------------------------------

exit_code=0
warnings=()

check() { # name, value, warning limit
  if (($2 > critical)); then
    exit_code=2
    warnings+=("$1 usage is $2% (critical limit $critical%)")
  elif (($2 > $3)); then
    ((exit_code == 2)) || exit_code=1
    warnings+=("$1 usage is $2% (limit $3%)")
  fi
}

check CPU "$cpu" "$cpu_limit"
check Memory "$mem" "$mem_limit"
while read -r used mount; do
  check "Disk $mount" "$used" "$disk_limit"
done <<< "$disks"

states=(healthy warning critical)
state=${states[exit_code]}

# --- Report ------------------------------------------------------------------

escape() { # make a string safe inside JSON quotes
  local s=${1//\\/\\\\}
  s=${s//\"/\\\"}
  printf '%s' "${s//[[:cntrl:]]/ }"
}

json_report() {
  local sep used mount pid pmem name w
  printf '{"timestamp":"%s","host":"%s","status":"%s","cpu_percent":%d,"memory_percent":%d,"load":[%s,%s,%s],"disks":[' \
    "$timestamp" "$(escape "$HOSTNAME")" "$state" "$cpu" "$mem" "$load1" "$load5" "$load15"
  sep=""
  while read -r used mount; do
    printf '%s{"mount":"%s","used_percent":%d}' "$sep" "$(escape "$mount")" "$used"
    sep=","
  done <<< "$disks"
  printf '],"top_processes":['
  sep=""
  while read -r pid pmem name; do
    printf '%s{"pid":%d,"memory_percent":%s,"command":"%s"}' "$sep" "$pid" "$pmem" "$(escape "$name")"
    sep=","
  done <<< "$processes"
  printf '],"warnings":['
  sep=""
  for w in "${warnings[@]}"; do
    printf '%s"%s"' "$sep" "$(escape "$w")"
    sep=","
  done
  printf ']}\n'
}

text_report() {
  local used mount pid pmem name w
  echo "=== $timestamp $HOSTNAME: $state ==="
  echo "CPU: $cpu%  Memory: $mem%  Load: $load1 $load5 $load15"
  while read -r used mount; do echo "Disk: $used% $mount"; done <<< "$disks"
  echo "Top 5 processes by memory:"
  while read -r pid pmem name; do echo "  $pmem% $name (pid $pid)"; done <<< "$processes"
  for w in "${warnings[@]}"; do echo "[WARNING] $w"; done
}

# health_log.txt -> .1 -> .2 ... and the oldest one is overwritten.
rotate_log() {
  [[ -f "$log_file" ]] || return 0
  (($(stat -c %s "$log_file") > max_size_kb * 1024)) || return 0
  local i
  for ((i = keep - 1; i >= 1; i--)); do
    if [[ -f "$log_file.$i" ]]; then mv -f "$log_file.$i" "$log_file.$((i + 1))"; fi
  done
  mv -f "$log_file" "$log_file.1"
}

timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
if $json; then report=$(json_report); else report=$(text_report); fi

echo "$report"
if $json; then # keep stdout pure JSON
  for w in "${warnings[@]}"; do echo "[WARNING] $w" >&2; done
fi

rotate_log || die "cannot rotate $log_file"
{ echo "$report" >> "$log_file"; } 2>/dev/null || die "cannot write to $log_file"

if ((exit_code > 0)) && [[ -n "${HEALTH_WEBHOOK_URL:-}" ]]; then
  message="$HOSTNAME is $state:$(printf ' %s.' "${warnings[@]}")"
  # The URL is a secret: passing it through stdin keeps it out of the process list.
  printf 'url = "%s"\n' "$HEALTH_WEBHOOK_URL" |
    curl --config - --silent --show-error --fail --max-time 10 --output /dev/null \
      --header 'Content-Type: application/json' --data "{\"text\":\"$(escape "$message")\"}" ||
    echo "Could not send the webhook alert" >&2
fi

exit "$exit_code"
