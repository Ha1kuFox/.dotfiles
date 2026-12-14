#!/usr/bin/env bash
# ============================================================
# stress_test.sh -- universal CPU / RAM / GPU stress test
#
# Utilities are provided by nix-shell, so the script itself does
# not need anything pre-installed except Nix.
#
#   ./Tools/stress_test.sh --preset fast
#   ./Tools/stress_test.sh --preset medium --yes
#   ./Tools/stress_test.sh --preset heavy --no-gpu
#
# Results are written to Tools/result/ as a readable .txt report
# plus the raw sensor samples as .csv.
#
# The test is deliberately best-effort: missing sensors, missing
# GPUs or missing optional tools never abort the whole run.  Every
# limitation is recorded in the report.
# ============================================================
set -uo pipefail

SCRIPT_VERSION="1.0.0"
SCRIPT_PATH="$(readlink -f -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname -- "$SCRIPT_PATH")"
DEFAULT_OUT_DIR="$SCRIPT_DIR/result"

# ------------------------------------------------------------
# colours / logging
# ------------------------------------------------------------
if [[ -t 1 ]] && [[ "${TERM:-dumb}" != "dumb" ]]; then
    C_RESET=$'\033[0m'
    C_RED=$'\033[31m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_CYAN=$'\033[36m'
else
    C_RESET=''
    C_RED=''
    C_YELLOW=''
    C_BLUE=''
    C_CYAN=''
fi

log() {
    printf '%s[%s]%s %s\n' "$C_BLUE" "$(date '+%H:%M:%S')" "$C_RESET" "$*"
}

info() {
    printf '%s[%s]%s %s\n' "$C_CYAN" "$(date '+%H:%M:%S')" "$C_RESET" "$*"
}

warn() {
    printf '%s[%s] WARN:%s %s\n' "$C_YELLOW" "$(date '+%H:%M:%S')" "$C_RESET" "$*" >&2
}

err() {
    printf '%s[%s] ERROR:%s %s\n' "$C_RED" "$(date '+%H:%M:%S')" "$C_RESET" "$*" >&2
}

die() {
    err "$*"
    exit 1
}

trim() {
    local s="${1:-}"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

usage() {
    cat <<'EOF'
Universal CPU / RAM / GPU stress test with full sensor logging.

Usage:
  Tools/stress_test.sh [options]

Presets:
  fast      short smoke test (about 2 minutes)
  medium    normal test (about 6 minutes) [default]
  heavy     long soak test (about 15 minutes)

Options:
  -p, --preset NAME       fast | medium | heavy
  -y, --yes               do not ask for confirmation
      --no-cpu            skip the CPU stage
      --no-mem            skip the memory stage
      --no-gpu            skip the GPU stage
      --gpu-backend NAME  auto | glmark2 | glmark2-wayland | vkmark | clpeak | none
      --scale FACTOR      multiply all stage durations (for example 0.5 or 2.0)
      --interval SEC      sensor sampling interval in seconds
      --label NAME        label this run, for example "open case" or "closed case"
  -o, --output DIR        result directory (default: Tools/result)
      --temp-warn C       generic temperature warning threshold (default: 90)
      --temp-crit C       generic temperature critical threshold (default: 100)
      --list-presets      print preset details and exit
  -h, --help              show this help
      --version           show script version

Environment:
  STRESS_TEST_GPU_ENV     override GPU selection environment, for example
                          "DRI_PRIME=1" or
                          "__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia"
  STRESS_TEST_KEEP_TMP=1  keep temporary logs after the run

Notes:
  * Run the script from the graphical user session (not via sudo) if you
    want the GPU test to use the real display.
  * Utilities are downloaded by nix-shell on the first run.
  * The result directory is ignored by git in this repository.
EOF
}

list_presets() {
    cat <<'EOF'
Preset details (durations are before --scale):

  fast
    CPU 45 s | RAM 30 s | GPU 45 s | cooldown 5 s | sample every 1 s
    RAM target 40% of MemAvailable, GPU window 800x600

  medium
    CPU 120 s | RAM 90 s | GPU 120 s | cooldown 10 s | sample every 2 s
    RAM target 60% of MemAvailable, GPU window 1280x720

  heavy
    CPU 300 s | RAM 240 s | GPU 300 s | cooldown 20 s | sample every 3 s
    RAM target 75% of MemAvailable, GPU window 1600x900

Every stage is followed by a cooldown.  Sensors are sampled during the
whole run, including cooldowns, so peak and recovery temperatures are
both visible in the report.
EOF
}

# Handle the cheap informational flags before entering nix-shell.
for arg in "$@"; do
    case "$arg" in
        -h|--help)
            usage
            exit 0
            ;;
        --list-presets)
            list_presets
            exit 0
            ;;
        --version)
            printf 'stress_test.sh %s\n' "$SCRIPT_VERSION"
            exit 0
            ;;
    esac
done

# ------------------------------------------------------------
# nix-shell bootstrap
# ------------------------------------------------------------
NIX_PKGS=(
    bash
    coreutils
    findutils
    gnugrep
    gnused
    gawk
    procps
    util-linux
    pciutils
    usbutils
    lm_sensors
    smartmontools
    nvme-cli
    stress-ng
    glmark2
    vkmark
    vulkan-tools
    mesa-demos
    clinfo
    clpeak
    libva-utils
    vdpauinfo
    xrandr
    xdpyinfo
    inxi
    lshw
    dmidecode
    python3
)

if [[ "${STRESS_TEST_IN_NIX:-0}" != "1" ]]; then
    command -v nix-shell >/dev/null 2>&1 \
        || die "nix-shell was not found. Install Nix first."

    info "Entering nix-shell (missing utilities are downloaded on the first run)..."
    quoted_args="$(printf '%q ' "$SCRIPT_PATH" "$@")"
    exec nix-shell -p "${NIX_PKGS[@]}" --run "STRESS_TEST_IN_NIX=1 exec $quoted_args"
fi

for required in stress-ng python3 date awk sed grep flock; do
    command -v "$required" >/dev/null 2>&1 \
        || die "Required utility '$required' is not available inside nix-shell."
done

# ------------------------------------------------------------
# defaults and argument parsing
# ------------------------------------------------------------
PRESET="medium"
ASSUME_YES=0
DO_CPU=1
DO_MEM=1
DO_GPU=1
GPU_BACKEND="auto"
SCALE="1"
INTERVAL_OVERRIDE=""
LABEL=""
OUT_DIR="$DEFAULT_OUT_DIR"
TEMP_WARN="90"
TEMP_CRIT="100"

parse_args() {
    while (($#)); do
        case "$1" in
            -p|--preset)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                PRESET="$2"
                shift 2
                ;;
            --preset=*)
                PRESET="${1#*=}"
                shift
                ;;
            -y|--yes)
                ASSUME_YES=1
                shift
                ;;
            --no-cpu)
                DO_CPU=0
                shift
                ;;
            --no-mem)
                DO_MEM=0
                shift
                ;;
            --no-gpu)
                DO_GPU=0
                shift
                ;;
            --gpu-backend)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                GPU_BACKEND="$2"
                shift 2
                ;;
            --gpu-backend=*)
                GPU_BACKEND="${1#*=}"
                shift
                ;;
            --scale)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                SCALE="$2"
                shift 2
                ;;
            --scale=*)
                SCALE="${1#*=}"
                shift
                ;;
            --interval)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                INTERVAL_OVERRIDE="$2"
                shift 2
                ;;
            --interval=*)
                INTERVAL_OVERRIDE="${1#*=}"
                shift
                ;;
            --label)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                LABEL="$2"
                shift 2
                ;;
            --label=*)
                LABEL="${1#*=}"
                shift
                ;;
            -o|--output)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                OUT_DIR="$2"
                shift 2
                ;;
            --output=*)
                OUT_DIR="${1#*=}"
                shift
                ;;
            --temp-warn)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                TEMP_WARN="$2"
                shift 2
                ;;
            --temp-crit)
                [[ $# -ge 2 ]] || die "Missing value for $1"
                TEMP_CRIT="$2"
                shift 2
                ;;
            --)
                shift
                break
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            --list-presets)
                list_presets
                exit 0
                ;;
            --version)
                printf 'stress_test.sh %s\n' "$SCRIPT_VERSION"
                exit 0
                ;;
            -*)
                die "Unknown option: $1"
                ;;
            *)
                die "Unexpected argument: $1"
                ;;
        esac
    done
}

parse_args "$@"

case "$PRESET" in
    fast)
        CPU_TIME=45
        MEM_TIME=30
        GPU_TIME=45
        COOLDOWN=5
        SAMPLE_INTERVAL=1
        MEM_PERCENT=40
        GPU_SIZE="800x600"
        ;;
    medium)
        CPU_TIME=120
        MEM_TIME=90
        GPU_TIME=120
        COOLDOWN=10
        SAMPLE_INTERVAL=2
        MEM_PERCENT=60
        GPU_SIZE="1280x720"
        ;;
    heavy)
        CPU_TIME=300
        MEM_TIME=240
        GPU_TIME=300
        COOLDOWN=20
        SAMPLE_INTERVAL=3
        MEM_PERCENT=75
        GPU_SIZE="1600x900"
        ;;
    *)
        die "Unknown preset '$PRESET'. Use fast, medium or heavy."
        ;;
esac

case "$GPU_BACKEND" in
    auto|glmark2|glmark2-wayland|vkmark|clpeak|none) ;;
    *) die "Unknown GPU backend '$GPU_BACKEND'." ;;
esac

[[ "$SCALE" =~ ^[0-9]+([.][0-9]+)?$ ]] \
    || die "--scale must be a positive number."
awk -v s="$SCALE" 'BEGIN { exit !(s > 0) }' \
    || die "--scale must be greater than zero."

if [[ -n "$INTERVAL_OVERRIDE" ]]; then
    if [[ ! "$INTERVAL_OVERRIDE" =~ ^[0-9]+$ ]] || (( INTERVAL_OVERRIDE <= 0 )); then
        die "--interval must be a positive integer."
    fi
    SAMPLE_INTERVAL="$INTERVAL_OVERRIDE"
fi

[[ "$TEMP_WARN" =~ ^[0-9]+$ ]] || die "--temp-warn must be an integer."
[[ "$TEMP_CRIT" =~ ^[0-9]+$ ]] || die "--temp-crit must be an integer."
(( TEMP_CRIT > TEMP_WARN )) || die "--temp-crit must be greater than --temp-warn."

scale_seconds() {
    awk -v d="$1" -v s="$SCALE" 'BEGIN {
        r = int(d * s + 0.5)
        if (r < 1) r = 1
        print r
    }'
}

CPU_TIME="$(scale_seconds "$CPU_TIME")"
MEM_TIME="$(scale_seconds "$MEM_TIME")"
GPU_TIME="$(scale_seconds "$GPU_TIME")"
COOLDOWN="$(scale_seconds "$COOLDOWN")"

# Expand a leading ~ manually because the path arrives from argv.
# shellcheck disable=SC2088
case "$OUT_DIR" in
    "~") OUT_DIR="$HOME" ;;
    "~/"*) OUT_DIR="$HOME/${OUT_DIR#\~/}" ;;
esac
mkdir -p -- "$OUT_DIR" || die "Cannot create result directory: $OUT_DIR"
OUT_DIR="$(cd -- "$OUT_DIR" && pwd -P)"

# Keep Unicode letters in the label (for example "открытый") but make it
# safe for a filename: no slashes, spaces or control characters.
LABEL_SAFE=""
if [[ -n "$LABEL" ]]; then
    LABEL_SAFE="$(printf '%s' "$LABEL" \
        | sed -E 's#[/[:space:][:cntrl:]]+#_#g; s#^_+##; s#_+$##')"
    [[ -n "$LABEL_SAFE" ]] || die "Invalid --label: no usable characters."
fi

HOST="$(uname -n 2>/dev/null || echo unknown)"
HOST_SAFE="$(printf '%s' "$HOST" | tr -c 'A-Za-z0-9._-' '_')"
START_EPOCH="$(date +%s)"
START_ISO="$(date -Is)"
START_HUMAN="$(date '+%Y-%m-%d %H:%M:%S %Z')"
RUN_ID="stress_test_${HOST_SAFE}_${PRESET}_${LABEL_SAFE:+${LABEL_SAFE}_}$(date '+%Y%m%d-%H%M%S')"
REPORT="$OUT_DIR/${RUN_ID}.txt"
CSV_OUT="$OUT_DIR/${RUN_ID}.csv"

# ------------------------------------------------------------
# temporary workspace, traps, notes
# ------------------------------------------------------------
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stress-test.XXXXXX")" \
    || die "Cannot create a temporary directory."
LOGS_DIR="$TMP_DIR/logs"
mkdir -p -- "$LOGS_DIR"

STAGE_FILE="$TMP_DIR/stage"
STOP_FILE="$TMP_DIR/stop"
NOTES_FILE="$TMP_DIR/notes.tsv"
META_TMP="$TMP_DIR/sensors.tsv"
CSV_TMP="$TMP_DIR/samples.csv"
SYSINFO_TMP="$TMP_DIR/system.txt"
STORAGE_START_TMP="$TMP_DIR/storage_start.txt"
STORAGE_END_TMP="$TMP_DIR/storage_end.txt"
STAGES_TMP="$TMP_DIR/stages.tsv"
CONFIG_TMP="$TMP_DIR/config.tsv"
CSV_LOCK="$TMP_DIR/samples.lock"

: > "$NOTES_FILE"
printf 'startup\n' > "$STAGE_FILE"

note() {
    local level="${1:-INFO}"
    shift || true
    printf '%s\t%s\n' "$level" "$*" >> "$NOTES_FILE" 2>/dev/null || true
}

note_warn() {
    warn "$*"
    note WARN "$*"
}

note_info() {
    info "$*"
    note INFO "$*"
}

SAMPLER_PID=""
STRESS_PID=""
INTERRUPTED=0
SIGNAL_COUNT=0

on_signal() {
    SIGNAL_COUNT=$((SIGNAL_COUNT + 1))
    if (( SIGNAL_COUNT > 1 )); then
        warn "Second signal received, forcing exit."
        exit 130
    fi
    INTERRUPTED=1
    warn "Interrupt received. Stopping the current stressor and writing a partial report..."
    note WARN "The test was interrupted by a signal."
    if [[ -n "${STRESS_PID:-}" ]]; then
        kill "$STRESS_PID" 2>/dev/null || true
    fi
}

cleanup() {
    local rc=$?
    trap - EXIT INT TERM HUP
    if [[ -n "${SAMPLER_PID:-}" ]]; then
        touch "$STOP_FILE" 2>/dev/null || true
        kill "$SAMPLER_PID" 2>/dev/null || true
        wait "$SAMPLER_PID" 2>/dev/null || true
    fi
    if [[ -n "${STRESS_PID:-}" ]]; then
        kill "$STRESS_PID" 2>/dev/null || true
    fi
    if [[ "${STRESS_TEST_KEEP_TMP:-0}" == "1" ]]; then
        printf 'Temporary files kept: %s\n' "$TMP_DIR" >&2
    else
        rm -rf -- "$TMP_DIR"
    fi
    exit "$rc"
}

trap cleanup EXIT
trap on_signal INT TERM HUP

# ------------------------------------------------------------
# privilege helpers (only optional SMART / DMI data needs root)
# ------------------------------------------------------------
IS_ROOT=0
(( EUID == 0 )) && IS_ROOT=1

SUDO_CMD=()
if (( ! IS_ROOT )) && command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    SUDO_CMD=(sudo -n)
fi

if (( IS_ROOT )); then
    note_warn "Running as root: GUI/GPU tests may be skipped because the display belongs to another user."
fi

if (( ! IS_ROOT )) && ((${#SUDO_CMD[@]} == 0)); then
    note_info "Passwordless sudo is unavailable; SMART disk temperatures and dmidecode data may be missing."
fi

# ------------------------------------------------------------
# system information
# ------------------------------------------------------------
append_section() {
    printf '\n### %s\n' "$*" >> "$SYSINFO_TMP"
}

append_text() {
    printf '%s\n' "$*" >> "$SYSINFO_TMP"
}

run_info() {
    local title="$1"
    shift
    append_section "$title"
    if ! "$@" >> "$SYSINFO_TMP" 2>&1; then
        append_text "(command failed: $*)"
    fi
}

run_shell_info() {
    local title="$1"
    local command="$2"
    append_section "$title"
    if ! bash -c "$command" >> "$SYSINFO_TMP" 2>&1; then
        append_text "(command failed)"
    fi
}

read_sys() {
    local path="$1"
    [[ -r "$path" ]] && cat "$path" 2>/dev/null
}

collect_system_info() {
    local item

    : > "$SYSINFO_TMP"

    append_section "Identity"
    append_text "Hostname: $HOST"
    append_text "Report id: $RUN_ID"
    append_text "Date: $START_HUMAN"
    append_text "Kernel: $(uname -srmo 2>/dev/null || uname -a)"
    append_text "User: ${USER:-unknown} (uid $(id -u))"
    append_text "Root: $([[ $IS_ROOT -eq 1 ]] && echo yes || echo no)"
    append_text "Working directory: $PWD"
    append_text "Session: DISPLAY=${DISPLAY:-<unset>} WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-<unset>} XDG_SESSION_TYPE=${XDG_SESSION_TYPE:-<unset>}"
    if [[ -r /etc/os-release ]]; then
        local os_pretty os_name os_version os_id
        # Read os-release in a subshell so it cannot clobber script globals.
        os_pretty="$(unset PRETTY_NAME; . /etc/os-release; printf '%s' "${PRETTY_NAME:-unknown}")"
        os_name="$(unset NAME; . /etc/os-release; printf '%s' "${NAME:-unknown}")"
        os_version="$(. /etc/os-release; printf '%s' "${VERSION:-unknown}")"
        os_id="$(unset ID; . /etc/os-release; printf '%s' "${ID:-unknown}")"
        append_section "Operating system"
        append_text "PRETTY_NAME: $os_pretty"
        append_text "NAME: $os_name"
        append_text "VERSION: $os_version"
        append_text "ID: $os_id"
    fi
    if command -v nixos-version >/dev/null 2>&1; then
        append_section "NixOS"
        run_info "nixos-version" nixos-version
    fi
    if command -v inxi >/dev/null 2>&1; then
        append_section "inxi summary"
        run_info "inxi -c 0 -Fxxxz" timeout 30 inxi -c 0 -Fxxxz
    fi
    append_section "Uptime"
    run_info "uptime" uptime
    if [[ -r /proc/loadavg ]]; then
        append_text "Load average: $(cat /proc/loadavg)"
    fi

    append_section "CPU"
    run_info "lscpu" lscpu
    append_text "nproc: $(nproc 2>/dev/null || echo unknown)"
    append_text "model name: $(grep -m1 '^model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2- | xargs 2>/dev/null || echo unknown)"
    append_text "scaling driver: $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver || echo unknown)"
    append_text "scaling governor: $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor || echo unknown)"
    append_text "cpuinfo max kHz: $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq || echo unknown)"
    append_text "cpuinfo min kHz: $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq || echo unknown)"
    append_text "base kHz (sysfs): $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/base_frequency || echo unknown)"
    append_text "current kHz: $(read_sys /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq || echo unknown)"

    append_section "Memory"
    run_info "free -h" free -h
    run_shell_info "meminfo" "grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapTotal|SwapFree|Dirty):' /proc/meminfo"

    append_section "Motherboard / firmware"
    for item in sys_vendor product_name product_version board_name board_version \
                bios_vendor bios_version bios_date chassis_type; do
        if [[ -r "/sys/class/dmi/id/$item" ]]; then
            append_text "$item: $(cat "/sys/class/dmi/id/$item" 2>/dev/null)"
        fi
    done
    if (( ${#SUDO_CMD[@]} > 0 )); then
        run_info "dmidecode system" "${SUDO_CMD[@]}" dmidecode -t system
        run_info "dmidecode baseboard" "${SUDO_CMD[@]}" dmidecode -t baseboard
        run_info "dmidecode bios" "${SUDO_CMD[@]}" dmidecode -t bios
    fi

    append_section "GPUs / display"
    run_shell_info "PCI display devices" \
        "lspci -nnk 2>/dev/null | grep -A4 -Ei 'VGA compatible controller|3D controller|Display controller'"
    run_shell_info "DRM devices" "ls -l /dev/dri 2>/dev/null"
    if command -v glxinfo >/dev/null 2>&1; then
        run_info "OpenGL (default GPU)" glxinfo -B
        run_info "OpenGL (DRI_PRIME=1)" env DRI_PRIME=1 glxinfo -B
    fi
    if command -v vulkaninfo >/dev/null 2>&1; then
        run_shell_info "Vulkan summary" \
            "vulkaninfo --summary 2>&1 | sed -n '/^Devices:/,\$p' | head -100"
    fi
    if command -v vkmark >/dev/null 2>&1; then
        run_info "Vulkan devices (vkmark)" vkmark -L
    fi
    if command -v nvidia-smi >/dev/null 2>&1; then
        run_info "NVIDIA GPUs" nvidia-smi -L
        run_shell_info "NVIDIA details" \
            "nvidia-smi --query-gpu=index,name,driver_version,memory.total,power.limit --format=csv"
    fi
    if command -v rocm-smi >/dev/null 2>&1; then
        run_info "AMD ROCm" rocm-smi --showproductname --showtemp --showfan --showpower
    fi
    if command -v clinfo >/dev/null 2>&1; then
        run_info "OpenCL platforms" clinfo -l
    fi
    if command -v vainfo >/dev/null 2>&1; then
        run_info "VA-API" vainfo
    fi
    if command -v vdpauinfo >/dev/null 2>&1; then
        run_info "VDPAU" vdpauinfo
    fi
    run_info "lshw display" lshw -C display
    run_shell_info "GPU frequency nodes" \
        "for f in /sys/class/drm/card*/device/pp_dpm_sclk /sys/class/drm/card*/gt_cur_freq_mhz /sys/class/drm/card*/gt_max_freq_mhz; do [ -r \"\$f\" ] && { echo \"--- \$f\"; cat \"\$f\"; }; done"
    if command -v xrandr >/dev/null 2>&1; then
        run_info "X displays" xrandr --query
    fi
    if command -v xdpyinfo >/dev/null 2>&1; then
        run_shell_info "X display info" "xdpyinfo 2>&1 | head -40"
    fi

    append_section "Storage"
    run_info "Block devices" lsblk -o NAME,PATH,TYPE,MODEL,SERIAL,SIZE,ROTA,TRAN,MOUNTPOINT
    run_shell_info "Filesystems" "df -hT -x tmpfs -x devtmpfs -x efivarfs 2>/dev/null"
    if command -v nvme >/dev/null 2>&1; then
        run_info "NVMe list" nvme list
    fi
    if command -v lsusb >/dev/null 2>&1; then
        run_info "USB devices" lsusb
    fi

    append_section "Sensors snapshot"
    if command -v sensors >/dev/null 2>&1; then
        run_info "lm-sensors" sensors
    else
        append_text "sensors command is unavailable."
    fi

    append_section "Power / battery"
    for item in /sys/class/power_supply/*; do
        [[ -e "$item" ]] || continue
        append_text "$(basename "$item"): type=$(read_sys "$item/type" || echo -) status=$(read_sys "$item/status" || echo -) capacity=$(read_sys "$item/capacity" || echo -) temp=$(read_sys "$item/temp" || echo -)"
    done
}

CPU_MAX_MHZ="0"
CPU_MIN_MHZ="0"
CPU_BASE_MHZ="0"
collect_cpu_limits() {
    local base_khz model

    CPU_MAX_MHZ="$(lscpu 2>/dev/null | awk -F: '/^CPU max MHz/ {gsub(/[[:space:]]/, "", $2); printf "%.0f", $2}')"
    CPU_MIN_MHZ="$(lscpu 2>/dev/null | awk -F: '/^CPU min MHz/ {gsub(/[[:space:]]/, "", $2); printf "%.0f", $2}')"
    [[ -n "$CPU_MAX_MHZ" ]] || CPU_MAX_MHZ=0
    [[ -n "$CPU_MIN_MHZ" ]] || CPU_MIN_MHZ=0

    # Rated (base) frequency: prefer the cpufreq sysfs attribute, then fall
    # back to the "@ 2.80GHz" part of the model name.  Base frequency is a
    # fairer reference than max turbo for sustained all-core load.
    CPU_BASE_MHZ=0
    base_khz="$(read_sys /sys/devices/system/cpu/cpu0/cpufreq/base_frequency)"
    if [[ "$base_khz" =~ ^[0-9]+$ ]] && (( base_khz > 0 )); then
        CPU_BASE_MHZ=$((base_khz / 1000))
    else
        model="$(grep -m1 '^model name' /proc/cpuinfo 2>/dev/null || true)"
        CPU_BASE_MHZ="$(printf '%s\n' "$model" \
            | sed -nE 's/.*@[[:space:]]*([0-9]+([.][0-9]+)?)[[:space:]]*GHz.*/\1/p' \
            | awk 'NR == 1 { printf "%.0f", $1 * 1000 }')"
    fi
    [[ -n "$CPU_BASE_MHZ" ]] || CPU_BASE_MHZ=0
}

GPU_MAX_SCLK_MHZ="0"
collect_gpu_limits() {
    local f value
    GPU_MAX_SCLK_MHZ=0
    for f in /sys/class/drm/card*/device/pp_dpm_sclk; do
        [[ -r "$f" ]] || continue
        value="$(sed -nE 's/.*[[:space:]]([0-9]+)[[:space:]]*[Mm][Hh]z.*/\1/p' "$f" 2>/dev/null | sort -n | tail -1)"
        [[ -n "$value" ]] && (( value > GPU_MAX_SCLK_MHZ )) && GPU_MAX_SCLK_MHZ="$value"
    done
}

# ------------------------------------------------------------
# storage temperature snapshots (SMART)
# ------------------------------------------------------------
collect_storage_temps() {
    local phase="$1"
    local outfile="$2"
    local name type model size rota tran dev output

    {
        printf 'Storage temperature snapshot: %s (%s)\n\n' "$phase" "$(date '+%Y-%m-%d %H:%M:%S')"

        if ! command -v lsblk >/dev/null 2>&1; then
            printf 'lsblk is unavailable.\n'
            return 0
        fi

        # Query each field separately: TRAN may be empty, and MODEL may
        # contain spaces, so column-based parsing is not reliable.
        while read -r name; do
            [[ -n "$name" ]] || continue
            type="$(lsblk -dno TYPE "/dev/$name" 2>/dev/null)"
            [[ "$type" == "disk" ]] || continue
            dev="/dev/$name"
            model="$(lsblk -dno MODEL "$dev" 2>/dev/null | sed 's/[[:space:]]*$//')"
            size="$(lsblk -dno SIZE "$dev" 2>/dev/null)"
            rota="$(lsblk -dno ROTA "$dev" 2>/dev/null)"
            tran="$(lsblk -dno TRAN "$dev" 2>/dev/null)"
            printf -- '--- %s (%s, %s, rota=%s, %s) ---\n' "$dev" "${model:-unknown model}" "${size:-?}" "${rota:-?}" "${tran:-?}"

            if command -v smartctl >/dev/null 2>&1; then
                if output="$(smartctl -A "$dev" 2>&1)"; then
                    printf '%s\n' "$output" \
                        | grep -iE 'Model|Serial|Firmware|Capacity|Rotation|Temperature|Airflow|Percentage Used|Power_On|Power On|Health Status|Media and Data Integrity' \
                        || printf '%s\n' "$output" | tail -20
                elif [[ "$output" == *"Permission denied"* || "$output" == *"Operation not permitted"* || "$output" == *"requires root"* ]]; then
                    if ((${#SUDO_CMD[@]} > 0)); then
                        if output="$("${SUDO_CMD[@]}" smartctl -A "$dev" 2>&1)"; then
                            printf '%s\n' "$output" \
                                | grep -iE 'Model|Serial|Firmware|Capacity|Rotation|Temperature|Airflow|Percentage Used|Power_On|Power On|Health Status|Media and Data Integrity' \
                                || printf '%s\n' "$output" | tail -20
                        else
                            printf 'smartctl failed: %s\n' "$(printf '%s' "$output" | head -2)"
                        fi
                    else
                        printf 'SMART needs root (no passwordless sudo available).\n'
                    fi
                else
                    printf 'smartctl: %s\n' "$(printf '%s' "$output" | head -2)"
                fi
            else
                printf 'smartctl is unavailable.\n'
            fi

            if command -v nvme >/dev/null 2>&1 && [[ "$name" == nvme* ]]; then
                if output="$(nvme smart-log "$dev" 2>&1)"; then
                    printf '%s\n' "$output" | grep -iE 'temperature|percentage used|data units|critical warning|media errors'
                elif ((${#SUDO_CMD[@]} > 0)); then
                    if output="$("${SUDO_CMD[@]}" nvme smart-log "$dev" 2>&1)"; then
                        printf '%s\n' "$output" | grep -iE 'temperature|percentage used|data units|critical warning|media errors'
                    fi
                fi
            fi
            printf '\n'
        done < <(lsblk -dno NAME 2>/dev/null)
    } > "$outfile" 2>&1
}

# ------------------------------------------------------------
# sensor discovery
# ------------------------------------------------------------
declare -a SENSOR_KEYS=()
declare -a SENSOR_DISPLAY=()
declare -a SENSOR_UNIT=()
declare -a SENSOR_DIV=()
declare -a SENSOR_KIND=()
declare -a SENSOR_SOURCE=()
declare -a SENSOR_PATHARR=()
declare -A SENSOR_USED=()
declare -A DYN=()

NVIDIA_PRESENT=0

sanitize_key() {
    local s="${1:-sensor}"
    s="${s//[^A-Za-z0-9_.+-]/_}"
    s="$(printf '%s' "$s" | sed -E 's/_+/_/g; s/^_+//; s/_+$//')"
    printf '%s' "${s:-sensor}"
}

sanitize_display() {
    printf '%s' "${1:-sensor}" | tr '\t\n' '  '
}

add_sensor() {
    local key="$1"
    local display="$2"
    local unit="$3"
    local div="$4"
    local kind="$5"
    local source="$6"
    local path="$7"
    local base="$key"
    local n=2

    key="$(sanitize_key "$key")"
    base="$key"
    while [[ -n "${SENSOR_USED[$key]:-}" ]]; do
        key="${base}_${n}"
        n=$((n + 1))
    done
    SENSOR_USED["$key"]=1

    SENSOR_KEYS+=("$key")
    SENSOR_DISPLAY+=("$(sanitize_display "$display")")
    SENSOR_UNIT+=("$unit")
    SENSOR_DIV+=("$div")
    SENSOR_KIND+=("$kind")
    SENSOR_SOURCE+=("$source")
    SENSOR_PATHARR+=("$path")
}

build_sensor_inventory() {
    local hw chip chip_safe hwbase f base label value z ztype b thr cf gpu_lines line idx gpu_name

    for hw in /sys/class/hwmon/hwmon*; do
        [[ -d "$hw" ]] || continue
        chip="$(cat "$hw/name" 2>/dev/null || echo unknown)"
        chip_safe="$(sanitize_key "$chip")"
        hwbase="$(basename "$hw")"

        for f in "$hw"/temp*_input; do
            [[ -e "$f" ]] || continue
            base="$(basename "$f" _input)"
            label="$(cat "$hw/${base}_label" 2>/dev/null || echo "$base")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${label}" "C" "1000" "temp" "sysfs" "$f"
        done

        for f in "$hw"/fan*_input; do
            [[ -e "$f" ]] || continue
            base="$(basename "$f" _input)"
            label="$(cat "$hw/${base}_label" 2>/dev/null || echo "$base")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${label}" "RPM" "1" "fan" "sysfs" "$f"
        done

        for f in "$hw"/power*_input; do
            [[ -e "$f" ]] || continue
            base="$(basename "$f" _input)"
            label="$(cat "$hw/${base}_label" 2>/dev/null || echo "$base")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${label}" "W" "1000000" "power" "sysfs" "$f"
        done

        for f in "$hw"/freq*_input; do
            [[ -e "$f" ]] || continue
            base="$(basename "$f" _input)"
            label="$(cat "$hw/${base}_label" 2>/dev/null || echo "$base")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${label}" "MHz" "1000000" "freq" "sysfs" "$f"
        done

        for f in "$hw"/curr*_input; do
            [[ -e "$f" ]] || continue
            base="$(basename "$f" _input)"
            label="$(cat "$hw/${base}_label" 2>/dev/null || echo "$base")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${label}" "A" "1000" "current" "sysfs" "$f"
        done

        for f in "$hw"/pwm[0-9]*; do
            [[ -e "$f" ]] || continue
            [[ "$f" =~ /pwm[0-9]+$ ]] || continue
            base="$(basename "$f")"
            add_sensor "hwmon_${chip_safe}_${hwbase}_${base}" \
                "${chip} [${hwbase}] / ${base} duty" "%" "2.55" "pwm" "sysfs" "$f"
        done
    done

    for z in /sys/class/thermal/thermal_zone*; do
        [[ -e "$z/temp" ]] || continue
        ztype="$(cat "$z/type" 2>/dev/null || echo thermal)"
        add_sensor "thermal_${ztype}_$(basename "$z")" \
            "thermal [$(basename "$z")] / ${ztype}" "C" "1000" "temp" "sysfs" "$z/temp"
    done

    for b in /sys/class/power_supply/BAT*; do
        [[ -e "$b/temp" ]] || continue
        add_sensor "power_${b##*/}_temp" \
            "${b##*/} / temperature" "C" "10" "temp" "sysfs" "$b/temp"
    done

    add_sensor "cpu_freq_avg" "CPU / average frequency" "MHz" "1" "freq" "dyn" "cpu_freq_avg"

    thr="/sys/devices/system/cpu/cpu0/thermal_throttle"
    for cf in "$thr"/*_count "$thr"/*_total_time_ms; do
        [[ -e "$cf" ]] || continue
        base="$(basename "$cf")"
        add_sensor "cpu0_${base}" "CPU0 / ${base}" "" "1" "counter" "sysfs" "$cf"
    done

    if command -v nvidia-smi >/dev/null 2>&1; then
        mapfile -t gpu_lines < <(nvidia-smi --query-gpu=index,name --format=csv,noheader 2>/dev/null)
        if ((${#gpu_lines[@]} > 0)); then
            NVIDIA_PRESENT=1
            for line in "${gpu_lines[@]}"; do
                idx="$(trim "${line%%,*}")"
                gpu_name="$(trim "${line#*,}")"
                [[ -n "$idx" ]] || continue
                add_sensor "nvidia${idx}_temp" "NVIDIA ${idx} (${gpu_name}) / temperature" "C" "1" "temp" "dyn" "nvidia_${idx}_temp"
                add_sensor "nvidia${idx}_fan" "NVIDIA ${idx} (${gpu_name}) / fan" "%" "1" "fan" "dyn" "nvidia_${idx}_fan"
                add_sensor "nvidia${idx}_util" "NVIDIA ${idx} (${gpu_name}) / utilization" "%" "1" "util" "dyn" "nvidia_${idx}_util"
                add_sensor "nvidia${idx}_power" "NVIDIA ${idx} (${gpu_name}) / power" "W" "1" "power" "dyn" "nvidia_${idx}_power"
                add_sensor "nvidia${idx}_clock" "NVIDIA ${idx} (${gpu_name}) / SM clock" "MHz" "1" "freq" "dyn" "nvidia_${idx}_clock"
            done
        fi
    fi
}

write_sensor_meta() {
    local i
    : > "$META_TMP"
    for i in "${!SENSOR_KEYS[@]}"; do
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "${SENSOR_KEYS[$i]}" \
            "${SENSOR_DISPLAY[$i]}" \
            "${SENSOR_UNIT[$i]}" \
            "${SENSOR_DIV[$i]}" \
            "${SENSOR_KIND[$i]}" \
            "${SENSOR_SOURCE[$i]}" \
            "${SENSOR_PATHARR[$i]}" >> "$META_TMP"
    done
}

write_csv_header() {
    local key
    {
        printf 'epoch,iso,stage'
        for key in "${SENSOR_KEYS[@]}"; do
            printf ',%s' "$key"
        done
        printf '\n'
    } > "$CSV_TMP"
}

norm_num() {
    local v="${1:-}"
    v="${v//[[:space:]]/}"
    if [[ "$v" =~ ^-?[0-9]+([.][0-9]+)?$ ]]; then
        printf '%s' "$v"
    else
        printf '%s' '-'
    fi
}

refresh_dynamic_sensors() {
    local v line idx temp fan util power clock

    DYN=()

    v="$(awk -F: '/^cpu MHz/ {gsub(/[[:space:]]/, "", $2); s += $2; n++} END {
        if (n > 0) printf "%.0f", s / n
        else printf "-"
    }' /proc/cpuinfo 2>/dev/null)"
    DYN[cpu_freq_avg]="${v:--}"

    if (( NVIDIA_PRESENT )); then
        while IFS=, read -r idx temp fan util power clock; do
            idx="$(trim "$idx")"
            [[ -n "$idx" ]] || continue
            DYN["nvidia_${idx}_temp"]="$(norm_num "$temp")"
            DYN["nvidia_${idx}_fan"]="$(norm_num "$fan")"
            DYN["nvidia_${idx}_util"]="$(norm_num "$util")"
            DYN["nvidia_${idx}_power"]="$(norm_num "$power")"
            DYN["nvidia_${idx}_clock"]="$(norm_num "$clock")"
        done < <(nvidia-smi --query-gpu=index,temperature.gpu,fan.speed,utilization.gpu,power.draw,clocks.sm \
                    --format=csv,noheader,nounits 2>/dev/null)
    fi
}

read_sensor() {
    local source="$1"
    local path="$2"
    local raw

    if [[ "$source" == "dyn" ]]; then
        printf '%s' "${DYN[$path]:--}"
        return 0
    fi

    if raw="$(cat "$path" 2>/dev/null)"; then
        raw="${raw//[[:space:]]/}"
        printf '%s' "${raw:--}"
    else
        printf '%s' '-'
    fi
}

sample_once() {
    local stage ts epoch line i val

    stage="$(cat "$STAGE_FILE" 2>/dev/null || echo unknown)"
    [[ -n "$stage" ]] || stage="unknown"
    epoch="$(date +%s)"
    ts="$(date '+%Y-%m-%dT%H:%M:%S%z')"

    refresh_dynamic_sensors

    line="$epoch,$ts,$stage"
    for i in "${!SENSOR_KEYS[@]}"; do
        val="$(read_sensor "${SENSOR_SOURCE[$i]}" "${SENSOR_PATHARR[$i]}")"
        [[ -n "$val" ]] || val="-"
        line+=",$val"
    done

    # The sampler and the main loop both take snapshots (for example at
    # stage borders), so serialise the append to keep CSV rows intact.
    exec 9>"$CSV_LOCK"
    if ! flock -x -w 5 9; then
        exec 9>&-
        return 1
    fi
    printf '%s\n' "$line" >> "$CSV_TMP"
    flock -u 9 2>/dev/null || true
    exec 9>&-
}

sampler_loop() {
    trap 'exit 0' TERM INT
    while [[ ! -e "$STOP_FILE" ]]; do
        sample_once
        sleep "$SAMPLE_INTERVAL"
    done
}

start_sampler() {
    rm -f -- "$STOP_FILE"
    # stderr is discarded: killing the loop's foreground sleep otherwise
    # makes bash print a harmless "Terminated sleep" job message.
    sampler_loop 2>/dev/null &
    SAMPLER_PID=$!
}

stop_sampler() {
    if [[ -n "${SAMPLER_PID:-}" ]]; then
        touch "$STOP_FILE" 2>/dev/null || true
        kill "$SAMPLER_PID" 2>/dev/null || true
        wait "$SAMPLER_PID" 2>/dev/null || true
        SAMPLER_PID=""
    fi
}

set_stage() {
    printf '%s\n' "$1" > "$STAGE_FILE" 2>/dev/null || true
    log "Stage: $1"
}

# ------------------------------------------------------------
# stress stages
# ------------------------------------------------------------
declare -A STAGE_STATUS=()
declare -A STAGE_CMD=()
declare -A STAGE_NOTE=()

run_managed() {
    local logfile="$1"
    shift
    "$@" >"$logfile" 2>&1 &
    STRESS_PID=$!
    local st=0
    wait "$STRESS_PID" || st=$?
    STRESS_PID=""
    return "$st"
}

sleep_cooldown() {
    local after="${1:-stage}"
    (( COOLDOWN > 0 )) || return 0
    (( INTERRUPTED == 0 )) || return 0
    set_stage "cooldown_${after}"
    sample_once
    sleep "$COOLDOWN" &
    local sp=$!
    wait "$sp" 2>/dev/null || true
    sample_once
}

run_cpu_stage() {
    if (( DO_CPU == 0 )); then
        STAGE_STATUS[cpu]="skipped"
        STAGE_NOTE[cpu]="disabled by --no-cpu"
        note_info "CPU stage skipped (--no-cpu)."
        return 0
    fi
    if (( INTERRUPTED )); then
        STAGE_STATUS[cpu]="interrupted"
        STAGE_NOTE[cpu]="not started because the run was interrupted"
        return 0
    fi

    set_stage "cpu"
    local workers log st
    workers="$(nproc 2>/dev/null || echo 1)"
    log="$LOGS_DIR/cpu.log"
    local cmd=(stress-ng --cpu "$workers" --cpu-load 100 --cpu-method all --timeout "${CPU_TIME}s" --metrics-brief --verify)
    STAGE_CMD[cpu]="${cmd[*]}"
    note_info "CPU stage: ${CPU_TIME}s with ${workers} workers."

    log "CPU stress: ${cmd[*]}"
    st=0
    run_managed "$log" "${cmd[@]}" || st=$?
    STAGE_STATUS[cpu]="$st"

    if (( INTERRUPTED )); then
        STAGE_STATUS[cpu]="interrupted"
        STAGE_NOTE[cpu]="interrupted (exit status $st)"
    elif (( st == 0 )); then
        log "CPU stage completed."
        STAGE_NOTE[cpu]="completed"
    else
        warn "CPU stage exited with status $st."
        STAGE_NOTE[cpu]="exit status $st"
        note_warn "CPU stage exited with status $st (see report log)."
    fi

    sleep_cooldown cpu
}

run_mem_stage() {
    if (( DO_MEM == 0 )); then
        STAGE_STATUS[memory]="skipped"
        STAGE_NOTE[memory]="disabled by --no-mem"
        note_info "Memory stage skipped (--no-mem)."
        return 0
    fi
    if (( INTERRUPTED )); then
        STAGE_STATUS[memory]="interrupted"
        STAGE_NOTE[memory]="not started because the run was interrupted"
        return 0
    fi

    set_stage "memory"
    local avail_kb workers mb max_mb log st
    avail_kb="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)"
    [[ "$avail_kb" =~ ^[0-9]+$ ]] || avail_kb=0

    if (( avail_kb <= 0 )); then
        STAGE_STATUS[memory]="skipped"
        STAGE_NOTE[memory]="MemAvailable is unavailable"
        note_warn "Memory stage skipped: cannot read MemAvailable."
        return 0
    fi

    workers="$(nproc 2>/dev/null || echo 1)"
    (( workers > 4 )) && workers=4
    (( workers < 1 )) && workers=1

    mb=$((avail_kb * MEM_PERCENT / 100 / 1024 / workers))
    max_mb=$((avail_kb * 90 / 100 / 1024 / workers))
    if (( max_mb < 64 )); then
        STAGE_STATUS[memory]="skipped"
        STAGE_NOTE[memory]="not enough available memory (${max_mb} MiB per worker)"
        note_warn "Memory stage skipped: only ${max_mb} MiB available per worker."
        return 0
    fi
    (( mb < 128 )) && mb=128
    (( mb > max_mb )) && mb="$max_mb"

    log="$LOGS_DIR/memory.log"
    local cmd=(stress-ng --vm "$workers" --vm-bytes "${mb}M" --vm-method all --vm-keep --timeout "${MEM_TIME}s" --metrics-brief --verify)
    STAGE_CMD[memory]="${cmd[*]}"
    note_info "Memory stage: ${MEM_TIME}s, ${workers} workers x ${mb} MiB (${MEM_PERCENT}% of MemAvailable)."

    log "Memory stress: ${cmd[*]}"
    st=0
    run_managed "$log" "${cmd[@]}" || st=$?
    STAGE_STATUS[memory]="$st"

    if (( INTERRUPTED )); then
        STAGE_STATUS[memory]="interrupted"
        STAGE_NOTE[memory]="interrupted (exit status $st)"
    elif (( st == 0 )); then
        log "Memory stage completed."
        STAGE_NOTE[memory]="completed"
    else
        warn "Memory stage exited with status $st."
        STAGE_NOTE[memory]="exit status $st"
        note_warn "Memory stage exited with status $st (see report log)."
    fi

    sleep_cooldown memory
}

HAS_X=0
HAS_WAYLAND=0
GPU_ENV=()
GPU_ENV_DESC="default GPU selection"
GPU_RENDERER=""
GPU_VENDOR=""
GPU_FPS=""

detect_display() {
    HAS_X=0
    HAS_WAYLAND=0

    if [[ -n "${DISPLAY:-}" ]] && command -v xdpyinfo >/dev/null 2>&1; then
        if xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then
            HAS_X=1
        fi
    fi

    if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
        local runtime="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        local socket
        if [[ "$WAYLAND_DISPLAY" == /* ]]; then
            socket="$WAYLAND_DISPLAY"
        else
            socket="$runtime/$WAYLAND_DISPLAY"
        fi
        [[ -S "$socket" ]] && HAS_WAYLAND=1
    fi
}

setup_gpu_env() {
    GPU_ENV=()
    GPU_ENV_DESC="default GPU selection"

    if [[ -n "${STRESS_TEST_GPU_ENV:-}" && "${STRESS_TEST_GPU_ENV}" != "auto" ]]; then
        read -r -a GPU_ENV <<< "$STRESS_TEST_GPU_ENV"
        GPU_ENV_DESC="$STRESS_TEST_GPU_ENV"
        return 0
    fi

    local gpu_lines nvidia amd intel total old_ld
    gpu_lines="$(lspci -nn 2>/dev/null | grep -Ei 'VGA compatible controller|3D controller|Display controller' || true)"
    nvidia="$(grep -ciE '\[10de:' <<< "$gpu_lines" || true)"
    amd="$(grep -ciE '\[1002:' <<< "$gpu_lines" || true)"
    intel="$(grep -ciE '\[8086:' <<< "$gpu_lines" || true)"
    total=$((nvidia + amd + intel))

    if (( total > 1 )); then
        if (( nvidia > 0 )) && command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1; then
            GPU_ENV=(__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia)
            GPU_ENV_DESC="NVIDIA PRIME render offload"
        elif (( amd > 0 )); then
            GPU_ENV=(DRI_PRIME=1)
            GPU_ENV_DESC="DRI_PRIME=1 (discrete AMD GPU)"
        fi
    fi

    # On NixOS, nix-shell binaries otherwise use Mesa from their own
    # closure.  Point them at the active system GL driver for NVIDIA.
    if (( nvidia > 0 )) && [[ -d /run/opengl-driver/lib ]]; then
        old_ld="${LD_LIBRARY_PATH:-}"
        GPU_ENV+=("LD_LIBRARY_PATH=/run/opengl-driver/lib${old_ld:+:$old_ld}")
        GPU_ENV_DESC+=" + system GL libraries"
    fi
    if (( nvidia > 0 )) && [[ -f /run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json ]]; then
        GPU_ENV+=("VK_ICD_FILENAMES=/run/opengl-driver/share/vulkan/icd.d/nvidia_icd.json")
    fi
}

opencl_gpu_available() {
    command -v clpeak >/dev/null 2>&1 || return 1
    local output
    output="$(clpeak --list-devices 2>/dev/null)" || return 1
    awk '
        /=== OpenCL backend ===/ { in_ocl = 1; next }
        /=== CPU backend ===/    { in_ocl = 0 }
        in_ocl && /Device/ {
            line = tolower($0)
            if (line !~ /cpu/ && line !~ /pocl/ && line !~ /llvmpipe/) found = 1
        }
        END { exit !found }
    ' <<< "$output"
}

choose_gpu_backend() {
    case "$GPU_BACKEND" in
        none)
            printf 'none'
            return 0
            ;;
        glmark2)
            if command -v glmark2 >/dev/null 2>&1 && (( HAS_X )); then
                printf 'glmark2'
                return 0
            fi
            note_warn "Requested GPU backend glmark2 is unavailable (no X display or no binary); falling back to auto."
            ;;
        glmark2-wayland)
            if command -v glmark2-wayland >/dev/null 2>&1 && (( HAS_WAYLAND )); then
                printf 'glmark2-wayland'
                return 0
            fi
            note_warn "Requested GPU backend glmark2-wayland is unavailable; falling back to auto."
            ;;
        vkmark)
            if command -v vkmark >/dev/null 2>&1 && (( HAS_X || HAS_WAYLAND )); then
                printf 'vkmark'
                return 0
            fi
            note_warn "Requested GPU backend vkmark is unavailable (no display or no binary); falling back to auto."
            ;;
        clpeak)
            if opencl_gpu_available; then
                printf 'clpeak'
                return 0
            fi
            note_warn "Requested GPU backend clpeak is unavailable (no OpenCL GPU); falling back to auto."
            ;;
    esac

    if command -v glmark2 >/dev/null 2>&1 && (( HAS_X )); then
        printf 'glmark2'
    elif command -v glmark2-wayland >/dev/null 2>&1 && (( HAS_WAYLAND )); then
        printf 'glmark2-wayland'
    elif command -v vkmark >/dev/null 2>&1 && (( HAS_X || HAS_WAYLAND )); then
        printf 'vkmark'
    elif opencl_gpu_available; then
        printf 'clpeak'
    else
        printf 'none'
    fi
}

run_gpu_glmark2() {
    local bin="$1"
    local log="$2"
    local st=0
    local args=(--run-forever --swap-mode immediate --size "$GPU_SIZE" -b "terrain:duration=5")

    run_managed "$log" env "${GPU_ENV[@]}" timeout --signal=INT --kill-after=5 "$GPU_TIME" "$bin" "${args[@]}" || st=$?

    # A broken PRIME/DRI selection is common on hybrid laptops.  Retry
    # with the default GPU before giving up.
    if (( st != 0 && st != 124 && st != 130 && ${#GPU_ENV[@]} > 0 )); then
        note_warn "GPU benchmark failed with '${GPU_ENV_DESC}', retrying with default GPU selection."
        local retry_log="${log}.retry"
        st=0
        run_managed "$retry_log" timeout --signal=INT --kill-after=5 "$GPU_TIME" "$bin" "${args[@]}" || st=$?
        if (( st == 0 || st == 124 )); then
            cat "$retry_log" >> "$log"
        fi
    fi
    return "$st"
}

run_gpu_vkmark() {
    local log="$1"
    local winsys="xcb"
    local st=0
    (( HAS_X )) || winsys="wayland"
    local args=(--run-forever --present-mode immediate --winsys "$winsys" --size "$GPU_SIZE" -b vertex)

    run_managed "$log" env "${GPU_ENV[@]}" timeout --signal=INT --kill-after=5 "$GPU_TIME" vkmark "${args[@]}" || st=$?
    return "$st"
}

run_gpu_clpeak() {
    local log="$1"
    local st=0
    run_managed "$log" timeout --signal=INT --kill-after=5 "$GPU_TIME" \
        bash -c 'while :; do clpeak --opencl --single-precision-compute --max-time 1000 || exit $?; done' || st=$?
    return "$st"
}

run_gpu_stage() {
    if (( DO_GPU == 0 )); then
        STAGE_STATUS[gpu]="skipped"
        STAGE_NOTE[gpu]="disabled by --no-gpu"
        note_info "GPU stage skipped (--no-gpu)."
        return 0
    fi
    if (( INTERRUPTED )); then
        STAGE_STATUS[gpu]="interrupted"
        STAGE_NOTE[gpu]="not started because the run was interrupted"
        return 0
    fi

    detect_display
    local backend log st
    backend="$(choose_gpu_backend)"
    STAGE_CMD[gpu]="backend=$backend"

    if [[ "$backend" == "none" ]]; then
        STAGE_STATUS[gpu]="skipped"
        STAGE_NOTE[gpu]="no usable GPU benchmark backend"
        note_warn "GPU stage skipped: no usable display/OpenGL/Vulkan/OpenCL GPU backend was found."
        return 0
    fi

    set_stage "gpu"
    log="$LOGS_DIR/gpu.log"
    note_info "GPU stage: ${GPU_TIME}s using ${backend} (${GPU_ENV_DESC}), ${GPU_SIZE}."

    case "$backend" in
        glmark2|glmark2-wayland)
            STAGE_CMD[gpu]="${backend} --run-forever --swap-mode immediate --size ${GPU_SIZE} -b terrain:duration=5"
            log "GPU stress: ${STAGE_CMD[gpu]} (${GPU_ENV_DESC})"
            st=0
            run_gpu_glmark2 "$backend" "$log" || st=$?
            ;;
        vkmark)
            STAGE_CMD[gpu]="vkmark --run-forever --present-mode immediate --size ${GPU_SIZE} -b vertex"
            log "GPU stress: ${STAGE_CMD[gpu]} (${GPU_ENV_DESC})"
            st=0
            run_gpu_vkmark "$log" || st=$?
            ;;
        clpeak)
            STAGE_CMD[gpu]="clpeak --opencl --single-precision-compute (loop)"
            log "GPU stress: ${STAGE_CMD[gpu]} (${GPU_ENV_DESC})"
            st=0
            run_gpu_clpeak "$log" || st=$?
            ;;
        *)
            st=127
            ;;
    esac

    STAGE_STATUS[gpu]="$st"

    if (( st == 0 || st == 124 )); then
        log "GPU stage completed."
        STAGE_NOTE[gpu]="completed (ran for ${GPU_TIME}s)"
    elif (( INTERRUPTED )); then
        STAGE_STATUS[gpu]="interrupted"
        STAGE_NOTE[gpu]="interrupted"
    else
        warn "GPU stage exited with status $st."
        STAGE_NOTE[gpu]="exit status $st"
        note_warn "GPU stage exited with status $st (see report log)."
    fi

    # Extract human-readable details from the backend log.
    GPU_RENDERER="$(grep -m1 'GL_RENDERER' "$log" 2>/dev/null | sed 's/.*GL_RENDERER:[[:space:]]*//')"
    GPU_VENDOR="$(grep -m1 'GL_VENDOR' "$log" 2>/dev/null | sed 's/.*GL_VENDOR:[[:space:]]*//')"
    if [[ -z "$GPU_RENDERER" ]]; then
        GPU_RENDERER="$(grep -m1 'Device Name:' "$log" 2>/dev/null | sed 's/.*Device Name:[[:space:]]*//')"
    fi
    if [[ -z "$GPU_VENDOR" ]]; then
        GPU_VENDOR="$(grep -m1 'Device Name:' "$log" 2>/dev/null | sed 's/.*Device Name:[[:space:]]*//' | cut -d' ' -f1-2)"
    fi
    GPU_FPS="$(grep -oE 'FPS:[[:space:]]*[0-9.]+' "$log" 2>/dev/null | awk '{print $2}' | sort -n | tail -1)"

    sleep_cooldown gpu
}

# ------------------------------------------------------------
# report metadata
# ------------------------------------------------------------
write_stages_meta() {
    local stage
    : > "$STAGES_TMP"
    for stage in cpu memory gpu; do
        printf '%s\t%s\t%s\t%s\n' \
            "$stage" \
            "${STAGE_STATUS[$stage]:-not-run}" \
            "${STAGE_CMD[$stage]:-}" \
            "${STAGE_NOTE[$stage]:-}" >> "$STAGES_TMP"
    done
}

write_config_meta() {
    local end_epoch
    end_epoch="$(date +%s)"
    {
        printf 'preset\t%s\n' "$PRESET"
        printf 'label\t%s\n' "$LABEL"
        printf 'scale\t%s\n' "$SCALE"
        printf 'cpu_time\t%s\n' "$CPU_TIME"
        printf 'mem_time\t%s\n' "$MEM_TIME"
        printf 'gpu_time\t%s\n' "$GPU_TIME"
        printf 'cooldown\t%s\n' "$COOLDOWN"
        printf 'sample_interval\t%s\n' "$SAMPLE_INTERVAL"
        printf 'mem_percent\t%s\n' "$MEM_PERCENT"
        printf 'gpu_size\t%s\n' "$GPU_SIZE"
        printf 'gpu_backend\t%s\n' "$GPU_BACKEND"
        printf 'gpu_env\t%s\n' "$GPU_ENV_DESC"
        printf 'gpu_renderer\t%s\n' "$GPU_RENDERER"
        printf 'gpu_vendor\t%s\n' "$GPU_VENDOR"
        printf 'gpu_fps_max\t%s\n' "$GPU_FPS"
        printf 'cpu_max_mhz\t%s\n' "$CPU_MAX_MHZ"
        printf 'cpu_min_mhz\t%s\n' "$CPU_MIN_MHZ"
        printf 'cpu_base_mhz\t%s\n' "$CPU_BASE_MHZ"
        printf 'gpu_max_sclk_mhz\t%s\n' "$GPU_MAX_SCLK_MHZ"
        printf 'temp_warn\t%s\n' "$TEMP_WARN"
        printf 'temp_crit\t%s\n' "$TEMP_CRIT"
        printf 'interrupted\t%s\n' "$INTERRUPTED"
        printf 'host\t%s\n' "$HOST"
        printf 'started\t%s\n' "$START_HUMAN"
        printf 'finished\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        printf 'duration_sec\t%s\n' "$((end_epoch - START_EPOCH))"
        printf 'sensors\t%s\n' "${#SENSOR_KEYS[@]}"
        printf 'report\t%s\n' "$REPORT"
        printf 'csv\t%s\n' "$CSV_OUT"
    } > "$CONFIG_TMP"
}

describe_stage_status() {
    local st="$1"
    case "$st" in
        0)           printf 'completed (exit 0)' ;;
        124)         printf 'completed (ran for the requested duration)' ;;
        130|143)     printf 'interrupted' ;;
        interrupted) printf 'interrupted' ;;
        skipped)     printf 'skipped' ;;
        not-run) printf 'not run' ;;
        *)       printf 'failed (exit %s)' "$st" ;;
    esac
}

generate_report() {
    local end_epoch duration dur_human report_tmp i kind
    end_epoch="$(date +%s)"
    duration=$((end_epoch - START_EPOCH))
    dur_human="$(printf '%dm %02ds' $((duration / 60)) $((duration % 60)))"
    report_tmp="$TMP_DIR/report.txt"

    write_stages_meta
    write_config_meta

    {
        printf '================================================================================\n'
        printf ' UNIVERSAL HARDWARE STRESS TEST REPORT\n'
        printf '================================================================================\n'
        printf ' Host ............ %s\n' "$HOST"
        printf ' Preset .......... %s (time scale %s)\n' "$PRESET" "$SCALE"
        printf ' Condition ....... %s\n' "${LABEL:-not specified}"
        printf ' Started ......... %s\n' "$START_HUMAN"
        printf ' Started (ISO) ... %s\n' "$START_ISO"
        printf ' Finished ........ %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        printf ' Duration ........ %s\n' "$dur_human"
        printf ' User ............ %s (uid %s)\n' "${USER:-unknown}" "$(id -u)"
        printf ' Kernel .......... %s\n' "$(uname -srmo 2>/dev/null || uname -a)"
        printf ' Status .......... %s\n' "$([[ $INTERRUPTED -eq 1 ]] && echo interrupted || echo completed)"
        printf ' Report .......... %s\n' "$REPORT"
        printf ' Raw samples ..... %s\n' "$CSV_OUT"
        printf ' Sensors ......... %s\n' "${#SENSOR_KEYS[@]}"
        printf '\n'

        printf ' TEST PLAN\n'
        printf ' ---------\n'
        printf ' CPU stage ....... %s s%s\n' "$CPU_TIME" "$([[ $DO_CPU -eq 1 ]] && echo '' || echo ' (disabled)')"
        printf ' Memory stage .... %s s%s, %s%% of MemAvailable\n' "$MEM_TIME" "$([[ $DO_MEM -eq 1 ]] && echo '' || echo ' (disabled)')" "$MEM_PERCENT"
        printf ' GPU stage ....... %s s%s, backend %s, %s\n' "$GPU_TIME" "$([[ $DO_GPU -eq 1 ]] && echo '' || echo ' (disabled)')" "$GPU_BACKEND" "$GPU_SIZE"
        printf ' GPU selection ... %s\n' "$GPU_ENV_DESC"
        if [[ -n "$GPU_RENDERER" ]]; then
            printf ' GPU renderer .... %s%s\n' "$GPU_RENDERER" \
                "${GPU_VENDOR:+ ($GPU_VENDOR)}"
        fi
        if [[ -n "$GPU_FPS" ]]; then
            printf ' GPU peak FPS .... %s\n' "$GPU_FPS"
        fi
        printf ' Cooldown ........ %s s after each stage\n' "$COOLDOWN"
        printf ' Sampling ........ every %s s\n' "$SAMPLE_INTERVAL"
        printf ' Temp limits ..... warning %s C, critical %s C (category-specific limits are lower)\n' "$TEMP_WARN" "$TEMP_CRIT"
        printf '\n'

        printf '================================================================================\n'
        printf ' SYSTEM INFORMATION\n'
        printf '================================================================================\n'
    } > "$report_tmp"

    cat "$SYSINFO_TMP" >> "$report_tmp"

    {
        printf '\n================================================================================\n'
        printf ' SENSOR INVENTORY (%s sensors)\n' "${#SENSOR_KEYS[@]}"
        printf '================================================================================\n'
        printf ' %-4s %-8s %-5s %-7s %s\n' '#' 'TYPE' 'UNIT' 'SOURCE' 'SENSOR'
        for i in "${!SENSOR_KEYS[@]}"; do
            printf ' %-4s %-8s %-5s %-7s %s\n' \
                "$((i + 1))" \
                "${SENSOR_KIND[$i]}" \
                "${SENSOR_UNIT[$i]:--}" \
                "${SENSOR_SOURCE[$i]}" \
                "${SENSOR_DISPLAY[$i]}"
        done
        printf '\n Temperature sensors: %s, fan sensors: %s, other sensors: %s\n' \
            "$(for kind in "${SENSOR_KIND[@]}"; do [[ "$kind" == temp ]] && echo x; done | wc -l)" \
            "$(for kind in "${SENSOR_KIND[@]}"; do [[ "$kind" == fan ]] && echo x; done | wc -l)" \
            "$(for kind in "${SENSOR_KIND[@]}"; do [[ "$kind" != temp && "$kind" != fan ]] && echo x; done | wc -l)"

        printf '\n================================================================================\n'
        printf ' STORAGE TEMPERATURES (SMART)\n'
        printf '================================================================================\n'
        printf '\n[Start of test]\n'
        cat "$STORAGE_START_TMP" 2>/dev/null || printf '(no data)\n'
        printf '\n[End of test]\n'
        cat "$STORAGE_END_TMP" 2>/dev/null || printf '(no data)\n'

        printf '\n================================================================================\n'
        printf ' STRESS STAGE RESULTS\n'
        printf '================================================================================\n'
    } >> "$report_tmp"

    local stage logfile
    for stage in cpu memory gpu; do
        {
            printf '\n --- %s ---\n' "${stage^^}"
            printf ' command: %s\n' "${STAGE_CMD[$stage]:-n/a}"
            printf ' status:  %s\n' "$(describe_stage_status "${STAGE_STATUS[$stage]:-not-run}")"
            if [[ -n "${STAGE_NOTE[$stage]:-}" ]]; then
                printf ' note:    %s\n' "${STAGE_NOTE[$stage]}"
            fi
            logfile="$LOGS_DIR/${stage}.log"
            if [[ -s "$logfile" ]]; then
                printf ' log (last 160 lines):\n'
                tail -n 160 "$logfile" | sed 's/^/   /'
            else
                printf ' (no log output)\n'
            fi
        } >> "$report_tmp"
    done

    {
        printf '\n================================================================================\n'
        printf ' NOTES / WARNINGS\n'
        printf '================================================================================\n'
    } >> "$report_tmp"
    if [[ -s "$NOTES_FILE" ]]; then
        sed 's/\t/: /' "$NOTES_FILE" >> "$report_tmp"
    else
        printf ' (none)\n' >> "$report_tmp"
    fi

    printf '\n' >> "$report_tmp"

    if ! python3 - "$META_TMP" "$CSV_TMP" "$NOTES_FILE" "$STAGES_TMP" "$CONFIG_TMP" "$report_tmp" <<'PY'
import csv
import math
import os
import re
import sys
import textwrap
from collections import OrderedDict

meta_path, csv_path, notes_path, stages_path, config_path, report_path = sys.argv[1:7]


def read_kv(path, sep="\t"):
    data = OrderedDict()
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                line = line.rstrip("\n")
                if not line or sep not in line:
                    continue
                key, value = line.split(sep, 1)
                data[key] = value
    except FileNotFoundError:
        pass
    return data


def read_stages(path):
    stages = OrderedDict()
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 4:
                    continue
                stages[parts[0]] = {
                    "status": parts[1],
                    "command": parts[2],
                    "note": parts[3],
                }
    except FileNotFoundError:
        pass
    return stages


def add_unique(items, value):
    if value not in items:
        items.append(value)


cfg = read_kv(config_path)
stages = read_stages(stages_path)
notes = []

try:
    with open(notes_path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line:
                continue
            if "\t" in line:
                level, message = line.split("\t", 1)
            else:
                level, message = "INFO", line
            notes.append((level, message))
except FileNotFoundError:
    pass

meta = OrderedDict()
try:
    with open(meta_path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 5:
                continue
            key, display, unit, div, kind = parts[:5]
            try:
                divisor = float(div) if div else 1.0
            except ValueError:
                divisor = 1.0
            meta[key] = {
                "display": display,
                "unit": unit or "-",
                "div": divisor,
                "kind": kind,
            }
except FileNotFoundError:
    pass

header = None
keys = []
rows = []
try:
    with open(csv_path, newline="", encoding="utf-8", errors="replace") as handle:
        reader = csv.reader(handle)
        header = next(reader, None)
        if header and len(header) >= 3:
            keys = header[3:]
            for row in reader:
                if not row:
                    continue
                if len(row) < len(header):
                    row = row + ["-"] * (len(header) - len(row))
                elif len(row) > len(header):
                    row = row[: len(header)]
                rows.append(row)
except FileNotFoundError:
    pass


def sensor_value(row, index):
    if index + 3 >= len(row):
        return None
    raw = row[index + 3]
    if raw in ("", "-", "N/A", "[N/A]", "n/a"):
        return None
    try:
        value = float(raw)
    except ValueError:
        return None
    info = meta.get(keys[index], {"div": 1.0})
    divisor = info.get("div", 1.0) or 1.0
    return value / divisor


kind_order = {
    "temp": 0,
    "fan": 1,
    "power": 2,
    "freq": 3,
    "pwm": 4,
    "current": 5,
    "util": 6,
    "counter": 7,
}

stats = OrderedDict()
for index, key in enumerate(keys):
    info = meta.get(key, {"display": key, "unit": "-", "kind": "unknown", "div": 1.0})
    values = []
    for row in rows:
        value = sensor_value(row, index)
        if value is not None:
            values.append((row, value))
    if not values:
        stats[key] = None
        continue

    numbers = [value for _, value in values]
    max_row, max_value = max(values, key=lambda item: item[1])
    min_row, min_value = min(values, key=lambda item: item[1])
    stage_max = OrderedDict()
    for row, value in values:
        stage = row[2] or "unknown"
        stage_max[stage] = max(stage_max.get(stage, -math.inf), value)

    stats[key] = {
        "info": info,
        "n": len(numbers),
        "min": min_value,
        "avg": sum(numbers) / len(numbers),
        "max": max_value,
        "max_stage": max_row[2] or "unknown",
        "min_stage": min_row[2] or "unknown",
        "first": values[0][1],
        "last": values[-1][1],
        "stage_max": stage_max,
    }


def strip_hwmon(display):
    return re.sub(r"\s*\[hwmon\d+\]", "", display)


def short_display(key, info, limit=52):
    display = strip_hwmon(info.get("display", key))
    if len(display) > limit:
        display = display[: limit - 1] + "…"
    return display


def fnum(value, kind):
    if value is None:
        return "-"
    if kind in ("temp", "power"):
        return f"{value:.1f}"
    if kind in ("fan", "freq", "pwm", "util"):
        return f"{value:.0f}"
    if kind == "current":
        return f"{value:.2f}"
    if kind == "counter":
        return f"{value:.0f}"
    return f"{value:.1f}"


def funit(value, kind, unit):
    if value is None:
        return ""
    if kind == "temp":
        return "°C"
    if kind == "fan":
        return unit if unit not in ("-", "") else "RPM"
    if kind == "power":
        return "W"
    if kind == "freq":
        return "MHz"
    if kind in ("pwm", "util"):
        return "%"
    if kind == "current":
        return "A"
    return unit if unit not in ("-", "") else ""


def fvalue(value, kind, unit):
    if value is None:
        return "-"
    return f"{fnum(value, kind)}{funit(value, kind, unit)}"


def add_alert(level, message):
    if level == "CRITICAL":
        add_unique(critical_alerts, message)
    else:
        add_unique(warnings, message)


errors = []
warnings = []
infos = []
critical_alerts = []

for level, message in notes:
    if level == "ERROR":
        add_unique(errors, message)
    elif level == "WARN":
        add_unique(warnings, message)
    elif level == "INFO":
        add_unique(infos, message)

# Stage outcomes
for stage_name, stage in stages.items():
    status = stage["status"]
    note = stage["note"]
    if status == "interrupted":
        add_unique(infos, f"{stage_name} stage interrupted")
    elif status == "skipped":
        if note.startswith("disabled by --no-"):
            add_unique(infos, f"{stage_name} stage disabled by the user ({note})")
        else:
            add_unique(warnings, f"{stage_name} stage skipped: {note or 'reason not recorded'}")
    elif stage_name in ("cpu", "memory"):
        if status not in ("0", "skipped"):
            add_unique(errors, f"{stage_name} stage did not complete successfully (status {status}): {note}")
    elif stage_name == "gpu":
        if status not in ("0", "124", "skipped"):
            add_unique(warnings, f"gpu stage did not complete successfully (status {status}): {note}")

if not rows:
    add_unique(errors, "No sensor samples were collected.")
elif not any(sensor_value(row, i) is not None for row in rows for i in range(len(keys))):
    add_unique(warnings, "Sensor samples were collected, but all values were unavailable.")

# Temperature alerts
temp_stats = [(key, stat) for key, stat in stats.items()
              if stat is not None and stat["info"].get("kind") == "temp"]

try:
    generic_warn = float(cfg.get("temp_warn", "90"))
    generic_crit = float(cfg.get("temp_crit", "100"))
except ValueError:
    generic_warn, generic_crit = 90.0, 100.0

for key, stat in temp_stats:
    info = stat["info"]
    low = (key + " " + info.get("display", "")).lower()
    if "nvme" in low or "composite" in low:
        warn_at, crit_at = min(70.0, generic_warn), min(80.0, generic_crit)
    elif "battery" in low or key.startswith("power_") or "bat" in low:
        warn_at, crit_at = 45.0, 60.0
    elif "gpu" in low or "amdgpu" in low or "nvidia" in low or "radeon" in low:
        warn_at, crit_at = min(85.0, generic_warn), min(100.0, generic_crit)
    elif "cpu" in low or "coretemp" in low or "k10temp" in low or "package" in low or "core " in low:
        warn_at, crit_at = generic_warn, generic_crit
    else:
        warn_at, crit_at = min(80.0, generic_warn), min(95.0, generic_crit)

    label = short_display(key, info)
    if stat["max"] >= crit_at:
        add_alert(
            "CRITICAL",
            f"{label} reached {stat['max']:.1f}°C (critical threshold {crit_at:.0f}°C, stage {stat['max_stage']}).",
        )
    elif stat["max"] >= warn_at:
        add_alert(
            "WARNING",
            f"{label} reached {stat['max']:.1f}°C (warning threshold {warn_at:.0f}°C, stage {stat['max_stage']}).",
        )

if not temp_stats:
    add_unique(warnings, "No temperature sensors were found on this system.")

# Fan summary / diagnostics
fan_stats = [(key, stat) for key, stat in stats.items()
             if stat is not None and stat["info"].get("kind") == "fan"]
fan_zero = [short_display(key, stat["info"]) for key, stat in fan_stats if stat["max"] <= 0]
max_cpu_temp = max(
    (stat["max"] for key, stat in temp_stats if "cpu" in (key + stat["info"].get("display", "")).lower()),
    default=None,
)
if fan_zero and max_cpu_temp is not None and max_cpu_temp > 60:
    add_unique(
        warnings,
        "Some fan sensors reported 0 RPM while the CPU was hot: " + ", ".join(fan_zero) + ".",
    )
if not fan_stats and not any(s["info"].get("kind") == "pwm" for s in stats.values() if s):
    add_unique(warnings, "No fan RPM/PWM sensors were found; fan speed could not be monitored.")

# Throttling counters
counter_stats = [(key, stat) for key, stat in stats.items()
                 if stat is not None and stat["info"].get("kind") == "counter"]
throttle_delta_found = False
for key, stat in counter_stats:
    delta = stat["last"] - stat["first"]
    if delta > 0:
        throttle_delta_found = True
        add_unique(
            warnings,
            f"Throttling counter {short_display(key, stat['info'])} increased by {delta:.0f} during the test.",
        )

cpu_freq_vals = [
    (row, sensor_value(row, keys.index("cpu_freq_avg")))
    for row in rows
] if "cpu_freq_avg" in keys else []
cpu_stage_freqs = [value for row, value in cpu_freq_vals
                   if value is not None and row[2] == "cpu"]
cpu_stage_freq_max = max(cpu_stage_freqs) if cpu_stage_freqs else None
try:
    cpu_max_mhz = float(cfg.get("cpu_max_mhz", "0") or 0)
except ValueError:
    cpu_max_mhz = 0.0
try:
    cpu_base_mhz = float(cfg.get("cpu_base_mhz", "0") or 0)
except ValueError:
    cpu_base_mhz = 0.0
cpu_ref_mhz = cpu_base_mhz if cpu_base_mhz > 0 else cpu_max_mhz
if cpu_stage_freq_max is not None and cpu_ref_mhz > 0 and cpu_stage_freq_max < cpu_ref_mhz * 0.80:
    add_unique(
        warnings,
        f"CPU frequency during the CPU stage peaked at {cpu_stage_freq_max:.0f} MHz, "
        f"below 80% of the rated frequency ({cpu_ref_mhz:.0f} MHz); "
        "the CPU may be power/thermal limited.",
    )

gpu_sclk_stats = [
    (key, stat) for key, stat in stats.items()
    if stat is not None
    and stat["info"].get("kind") == "freq"
    and "sclk" in (key + stat["info"].get("display", "")).lower()
]
try:
    gpu_max_sclk = float(cfg.get("gpu_max_sclk_mhz", "0") or 0)
except ValueError:
    gpu_max_sclk = 0.0
if gpu_sclk_stats and gpu_max_sclk > 0:
    key, stat = max(gpu_sclk_stats, key=lambda item: item[1]["max"])
    if stat["max"] < gpu_max_sclk * 0.80:
        add_unique(
            warnings,
            f"GPU shader clock peaked at {stat['max']:.0f} MHz, below 80% of the "
            f"maximum supported {gpu_max_sclk:.0f} MHz; the GPU may be throttling.",
        )

# ---------------- report sections ----------------
out = open(report_path, "a", encoding="utf-8")

out.write("\n" + "=" * 80 + "\n")
out.write(" SENSOR SUMMARY (all recorded values)\n")
out.write("=" * 80 + "\n")

if not rows:
    out.write(" No samples were collected.\n")
else:
    ordered = sorted(
        stats.items(),
        key=lambda item: (
            kind_order.get(item[1]["info"].get("kind", "unknown") if item[1] else "unknown", 9),
            item[0],
        ),
    )
    header_line = f" {'Sensor':<52} {'Unit':<6} {'Min':>9} {'Avg':>9} {'Max':>9} {'Max@stage':<11} {'N':>5}\n"
    out.write(header_line)
    out.write(" " + "-" * (len(header_line.rstrip("\n")) - 1) + "\n")
    for key, stat in ordered:
        if stat is None:
            continue
        info = stat["info"]
        kind = info.get("kind", "unknown")
        if kind == "counter":
            continue
        unit = info.get("unit", "-")
        display = short_display(key, info)
        out.write(
            f" {display:<52} {unit:<6} {fnum(stat['min'], kind):>9} {fnum(stat['avg'], kind):>9} "
            f"{fnum(stat['max'], kind):>9} {stat['max_stage']:<11} {stat['n']:>5}\n"
        )

    out.write("\n Temperature peaks (sorted):\n")
    for key, stat in sorted(temp_stats, key=lambda item: item[1]["max"], reverse=True):
        info = stat["info"]
        out.write(
            f"   {short_display(key, info, 58):<58} {fvalue(stat['max'], 'temp', info.get('unit')):>10} "
            f"at {stat['max_stage']}\n"
        )

out.write("\n" + "=" * 80 + "\n")
out.write(" FAN SPEED SUMMARY\n")
out.write("=" * 80 + "\n")
if fan_stats:
    for key, stat in fan_stats:
        info = stat["info"]
        out.write(
            f" {short_display(key, info, 52):<52} "
            f"min {fvalue(stat['min'], 'fan', info.get('unit')):>8}  "
            f"avg {fvalue(stat['avg'], 'fan', info.get('unit')):>8}  "
            f"max {fvalue(stat['max'], 'fan', info.get('unit')):>8}  "
            f"at {stat['max_stage']}\n"
        )
    cpu_fans = [
        (key, stat) for key, stat in fan_stats
        if "cpu" in (key + stat["info"].get("display", "")).lower()
        or "processor" in (key + stat["info"].get("display", "")).lower()
    ]
    if cpu_fans:
        out.write("\n CPU/processor fan sources: " + ", ".join(short_display(k, s["info"]) for k, s in cpu_fans) + "\n")
    out.write("\n Note: fan speed is reported by the firmware/hwmon drivers.  A 0 RPM value can be\n")
    out.write(" normal at idle, but sustained 0 RPM under load should be investigated.\n")
else:
    out.write(" No fan RPM sensors were exposed.\n")

out.write("\n" + "=" * 80 + "\n")
out.write(" THROTTLING / LIMITS\n")
out.write("=" * 80 + "\n")
if counter_stats:
    for key, stat in counter_stats:
        delta = stat["last"] - stat["first"]
        marker = "  <-- increased" if delta > 0 else ""
        out.write(
            f" {short_display(key, stat['info'], 52):<52} "
            f"{stat['first']:.0f} -> {stat['last']:.0f}  (delta {delta:.0f}){marker}\n"
        )
    if not throttle_delta_found:
        out.write("\n No thermal throttle events were recorded by the CPU counters.\n")
else:
    out.write(" No CPU thermal-throttle counters were exposed by this kernel.\n")

if cpu_stage_freq_max is not None:
    out.write(f"\n CPU average frequency during the CPU stage: max {cpu_stage_freq_max:.0f} MHz")
    if cpu_ref_mhz > 0:
        reference = "rated" if cpu_base_mhz > 0 else "reported max"
        out.write(
            f" ({cpu_stage_freq_max / cpu_ref_mhz * 100:.0f}% of {reference} "
            f"{cpu_ref_mhz:.0f} MHz)"
        )
    out.write(".\n")
if gpu_sclk_stats:
    key, stat = max(gpu_sclk_stats, key=lambda item: item[1]["max"])
    out.write(f" GPU shader clock: max {stat['max']:.0f} MHz during {stat['max_stage']}")
    if gpu_max_sclk > 0:
        out.write(f" ({stat['max'] / gpu_max_sclk * 100:.0f}% of max {gpu_max_sclk:.0f} MHz)")
    out.write(".\n")

# Timeseries of temperatures and fans
ts_keys = [key for key in keys if meta.get(key, {}).get("kind") in ("temp", "fan")]
out.write("\n" + "=" * 80 + "\n")
out.write(" TEMPERATURE / FAN TIMESERIES\n")
out.write("=" * 80 + "\n")

if rows:
    timeline = OrderedDict()
    for row in rows:
        stage = row[2] or "unknown"
        stamp = row[1][11:19] if len(row[1]) >= 19 else row[1]
        if stage not in timeline:
            timeline[stage] = [stamp, stamp, 0]
        timeline[stage][1] = stamp
        timeline[stage][2] += 1
    out.write("\n Stage timeline:\n")
    for stage, (first, last, count) in timeline.items():
        out.write(f"   {stage:<10} {first} .. {last}  ({count} samples)\n")
    out.write("\n")

    for row in rows:
        stamp = row[1][11:19] if len(row[1]) >= 19 else row[1]
        stage = row[2] or "unknown"
        parts = []
        for index, key in enumerate(keys):
            if key not in ts_keys:
                continue
            info = meta.get(key, {"display": key, "unit": "-", "kind": "unknown"})
            value = sensor_value(row, index)
            if value is None:
                continue
            parts.append(
                f"{short_display(key, info, 44)}={fvalue(value, info.get('kind', 'unknown'), info.get('unit'))}"
            )
        line = f" {stamp} [{stage:<8}] " + "  ".join(parts)
        for wrapped in textwrap.wrap(
            line,
            width=118,
            subsequent_indent=" " * 12,
            break_long_words=False,
            break_on_hyphens=False,
        ):
            out.write(wrapped + "\n")
else:
    out.write(" No samples were collected.\n")

# Verdict
verdict = "PASS"
if cfg.get("interrupted") == "1":
    verdict = "INCOMPLETE"
elif critical_alerts or errors:
    verdict = "COMPLETED WITH ERRORS"
elif warnings:
    verdict = "COMPLETED WITH WARNINGS"

out.write("\n" + "=" * 80 + "\n")
out.write(" VERDICT\n")
out.write("=" * 80 + "\n")
out.write(f" Status: {verdict}\n")
out.write(f" Stages: " + ", ".join(
    f"{name}={stage['status']}" for name, stage in stages.items()
) + "\n")
if critical_alerts:
    out.write("\n Critical:\n")
    for message in critical_alerts:
        out.write(f"   ! {message}\n")
if errors:
    out.write("\n Errors:\n")
    for message in errors:
        out.write(f"   x {message}\n")
if warnings:
    out.write("\n Warnings:\n")
    for message in warnings:
        out.write(f"   - {message}\n")
if infos:
    out.write("\n Info:\n")
    for message in infos:
        out.write(f"   i {message}\n")
if not (critical_alerts or errors or warnings or infos):
    out.write("\n No issues detected.\n")

out.write("\n" + "=" * 80 + "\n")
out.write(" END OF REPORT\n")
out.write("=" * 80 + "\n")
out.close()

# Console summary
print()
print(f"{'=' * 64}")
print(f" VERDICT: {verdict}")
print(f"{'=' * 64}")
for key, stat in sorted(temp_stats, key=lambda item: item[1]["max"], reverse=True)[:4]:
    info = stat["info"]
    print(f" Peak {short_display(key, info, 46):<46} {fvalue(stat['max'], 'temp', info.get('unit')):>9}  ({stat['max_stage']})")
if fan_stats:
    key, stat = max(fan_stats, key=lambda item: item[1]["max"])
    print(f" Max fan {short_display(key, stat['info'], 45):<45} {fvalue(stat['max'], 'fan', stat['info'].get('unit')):>9}")
if critical_alerts:
    print(f" Critical alerts: {len(critical_alerts)}")
if errors:
    print(f" Errors: {len(errors)}")
if warnings:
    print(f" Warnings: {len(warnings)}")
PY
    then
        printf '\nANALYSIS FAILED: python3 exited with an error.\n' >> "$report_tmp"
        err "Report analysis failed."
    fi

    {
        printf '\n================================================================================\n'
        printf ' FILES\n'
        printf '================================================================================\n'
        printf ' Report (this file): %s\n' "$REPORT"
        printf ' Raw sensor CSV:    %s\n' "$CSV_OUT"
        printf ' Stage logs:        embedded above (temporary files are removed unless STRESS_TEST_KEEP_TMP=1)\n'
        printf '\n Tested with stress_test.sh %s\n' "$SCRIPT_VERSION"
    } >> "$report_tmp"

    cp -- "$report_tmp" "$REPORT" || die "Cannot write report: $REPORT"
    cp -- "$CSV_TMP" "$CSV_OUT" || die "Cannot write raw samples: $CSV_OUT"
    chmod 0644 "$REPORT" "$CSV_OUT" 2>/dev/null || true

    log "Report written: $REPORT"
    log "Raw samples:    $CSV_OUT"
}

# ------------------------------------------------------------
# main
# ------------------------------------------------------------
log "Host: $HOST | preset: $PRESET | scale: $SCALE | label: ${LABEL:-none} | result dir: $OUT_DIR"
if (( ASSUME_YES == 0 )) && [[ -t 0 ]]; then
    printf 'This will stress CPU, RAM and GPU and can heat the machine. Continue? [y/N] '
    read -r answer
    if [[ ! "$answer" =~ ^[Yy]$ ]]; then
        info "Aborted."
        exit 0
    fi
elif (( ASSUME_YES == 0 )); then
    info "Non-interactive shell: continuing without confirmation (use -y to silence this note)."
fi

collect_system_info
collect_cpu_limits
collect_gpu_limits
collect_storage_temps "start" "$STORAGE_START_TMP"
build_sensor_inventory
write_sensor_meta
write_csv_header

info "Discovered ${#SENSOR_KEYS[@]} sensors."
if ((${#SENSOR_KEYS[@]} == 0)); then
    note_warn "No sensors were discovered; the report will contain stress results only."
fi

setup_gpu_env
detect_display
if (( DO_GPU == 1 )) && (( HAS_X == 0 && HAS_WAYLAND == 0 )); then
    note_warn "No graphical session detected; GPU test may fall back to OpenCL or be skipped."
fi

start_sampler

run_cpu_stage
run_mem_stage
run_gpu_stage

set_stage "finished"
sample_once
stop_sampler

collect_storage_temps "end" "$STORAGE_END_TMP"
generate_report

if (( INTERRUPTED == 1 )); then
    warn "Run was interrupted; the report contains partial results."
    exit 130
fi

info "Done."
