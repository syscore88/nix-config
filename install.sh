#!/usr/bin/env bash
# ========================================
# KOMPLEKSOWY SKRYPT KONFIGURACYJNY NixOS
# ========================================

set -Eeuo pipefail
export PATH="/run/wrappers/bin:/run/current-system/sw/bin:$PATH"

detect_system_lang() {
    local sys_lang="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    if [[ "$sys_lang" == pl* ]]; then
        echo "pl"
    else
        echo "en"
    fi
}
SCRIPT_LANG="$(detect_system_lang)"

INFO='\033[0;34m'
SUCCESS='\033[0;32m'
WARN='\033[0;33m'
ERR='\033[0;31m'
NC='\033[0m'

TMP_LOG="$(mktemp /tmp/kde-install-log.XXXXXX)"
LOG_FILE="$HOME/install_error_$(date +%Y%m%d_%H%M%S).log"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CURRENT_USER=$(whoami)
NIXOS_DIR="/etc/nixos"
CONF="$NIXOS_DIR/configuration.nix"
MODULES_DIR="$NIXOS_DIR/modules"

QUIET_WARNS=0
SUDO_KEEPALIVE_PID=""
DO_REBOOT=0
RESTORE_CONF=0
CONF_REAL=""
BACKUP=""
MODULES_BACKUP=""
MODULES_HAD=0
NIX_KEYS_TMP=""
NIX_CONF_TMP=""

exec 3>&1
exec >>"$TMP_LOG" 2>&1

restore_config() {
    if [ -n "$CONF_REAL" ] && [ -n "$BACKUP" ]; then
        sudo -n cp -p "$BACKUP" "$CONF_REAL" || true
    fi
    if [ "$MODULES_HAD" = "1" ] && [ -n "$MODULES_BACKUP" ]; then
        sudo -n rm -rf "$MODULES_DIR" || true
        sudo -n cp -a "$MODULES_BACKUP" "$MODULES_DIR" || true
    else
        sudo -n rm -rf "$MODULES_DIR" || true
    fi
}

cleanup_on_exit() {
    local exit_code=$?
    trap '' INT TERM HUP
    trap - ERR
    set +e

    if [ "$RESTORE_CONF" = "1" ]; then
        restore_config
        RESTORE_CONF=0
    fi

    if [ -n "$SUDO_KEEPALIVE_PID" ]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null
        pkill -P "$SUDO_KEEPALIVE_PID" 2>/dev/null
    fi

    if [ "$exit_code" -ne 0 ] || [ "$QUIET_WARNS" -gt 0 ]; then
        cp -f "$TMP_LOG" "$LOG_FILE" 2>/dev/null
    else
        rm -f "$HOME"/install_error_*.log
    fi

    {
        printf '\033[?7h'
        if [ "$exit_code" -ne 0 ]; then
            echo -e "\n"
            if [[ "$SCRIPT_LANG" == "pl" ]]; then
                echo -e "${ERR}[X] Wystąpił błąd (kod: $exit_code). Szczegółowy log zapisano w: $LOG_FILE${NC}"
            else
                echo -e "${ERR}[X] An error occurred (code: $exit_code). Detailed log saved to: $LOG_FILE${NC}"
            fi
        fi
    } >&3 2>/dev/null

    rm -f "$TMP_LOG" "$NIX_KEYS_TMP" "$NIX_CONF_TMP"

    if [ "$exit_code" -eq 0 ] && [ "$DO_REBOOT" = "1" ]; then
        sudo -n systemctl reboot
    fi
}
trap cleanup_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

_pick_msg() { [[ "$SCRIPT_LANG" == "pl" ]] && echo "$1" || echo "$2"; }
_log_write() {
    printf "\r\033[K" >&3 2>/dev/null || true
    echo -e "$1"
    echo -e "$1" >&3 2>/dev/null || true
    cp -f "$TMP_LOG" "$LOG_FILE" 2>/dev/null || true
}
log_info()  { local m; m="$(_pick_msg "$1" "$2")"; _log_write "${INFO}==> $m${NC}"; }
log_ok()    { local m; m="$(_pick_msg "$1" "$2")"; _log_write "${SUCCESS}[OK] $m${NC}"; }
log_err()   { local m; m="$(_pick_msg "$1" "$2")"; _log_write "${ERR}[X] ERROR: $m${NC}"; }
log_warn()  { local m; m="$(_pick_msg "$1" "$2")"; _log_write "${WARN}[!] WARN: $m${NC}"; }
log_quiet() { local m; m="$(_pick_msg "$1" "$2")"; echo "[!] WARN: $m"; QUIET_WARNS=$(( QUIET_WARNS + 1 )); }

trap 'log_err "Błąd w linii $LINENO. Polecenie: $BASH_COMMAND" "Error at line $LINENO. Command: $BASH_COMMAND"' ERR

show_progress() {
    local step=$1
    local total=$2
    local msg=$3
    local percent=$(( step * 100 / total ))

    local cols
    cols=$(stty size </dev/tty 2>/dev/null || true)
    cols="${cols##* }"
    [[ "$cols" =~ ^[0-9]+$ ]] && (( cols > 0 )) || cols=80

    local bar_width=50
    local reserved=14
    if (( cols - reserved < bar_width )); then
        bar_width=$(( cols - reserved ))
        (( bar_width < 10 )) && bar_width=10
    fi

    local overhead=$(( bar_width + reserved ))
    local avail=$(( cols - overhead ))
    if (( avail < 5 )); then avail=5; fi
    if (( ${#msg} > avail )); then
        msg="${msg:0:$((avail - 3))}..."
    fi

    local filled=$(( percent * bar_width / 100 ))
    local empty=$(( bar_width - filled ))

    local bar_filled=""
    local bar_empty=""
    if [ $filled -gt 0 ]; then printf -v bar_filled '%*s' "$filled" ''; bar_filled="${bar_filled// /#}"; fi
    if [ $empty -gt 0 ]; then printf -v bar_empty '%*s' "$empty" ''; bar_empty="${bar_empty// /-}"; fi

    printf "\r\033[K[\033[1;32m%s\033[0;90m%s\033[0m] %3d%% | \033[1;36m%s\033[0m" "$bar_filled" "$bar_empty" "$percent" "$msg" >&3 2>/dev/null || true
}

if [[ "$SCRIPT_LANG" == "pl" ]]; then
    MSG_PREP="Przygotowywanie..."
    MSG_COPY="Kopiowanie plików..."
    MSG_CONFIG="Konfiguracja NixOS..."
    MSG_REBUILD="Przebudowa systemu (to może potrwać)..."
    MSG_OPTIMIZE="Optymalizacja..."
    MSG_FINALIZE="Finalizowanie..."
else
    MSG_PREP="Preparing..."
    MSG_COPY="Copying files..."
    MSG_CONFIG="Configuring NixOS..."
    MSG_REBUILD="Rebuilding system (this may take a while)..."
    MSG_OPTIMIZE="Optimization..."
    MSG_FINALIZE="Finalizing..."
fi

TOTAL_STEPS=5

if [[ "$EUID" -eq 0 ]]; then
    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo -e "${ERR}[X] Nie uruchamiaj skryptu jako root. Uruchom jako zwykły użytkownik z sudo.${NC}" >&3 2>/dev/null || true
    else
        echo -e "${ERR}[X] Do not run this script as root. Run as a normal user with sudo.${NC}" >&3 2>/dev/null || true
    fi
    exit 1
fi

# ==========================================================
# 1. WSTĘPNE SPRAWDZENIA I UPRAWNIENIA
# ==========================================================
printf '\033[?7h' >&3 2>/dev/null || true

if ! grep -qx 'ID=nixos' /etc/os-release 2>/dev/null; then
    log_err "Ten skrypt działa tylko na NixOS." "This script works on NixOS only."
    exit 1
fi

if [[ ! -f "$CONF" ]]; then
    log_err "Nie znaleziono $CONF." "Could not find $CONF."
    exit 1
fi

sudo -v

(
    set +e
    trap - ERR
    while true; do
        sudo -n true
        sleep 60
        kill -0 "$$" 2>/dev/null || exit
    done
) &
SUDO_KEEPALIVE_PID=$!

printf '\033[?7l' >&3 2>/dev/null || true

show_progress 0 $TOTAL_STEPS "$MSG_PREP"
show_progress 1 $TOTAL_STEPS "$MSG_PREP"

if [ -f "$SCRIPT_DIR/.update.sh" ]; then
    cp -af "$SCRIPT_DIR/.update.sh" ~/.update.sh
    chmod +x ~/.update.sh
fi

if [ -d "$SCRIPT_DIR/.local" ]; then
    mkdir -p ~/.local
    cp -afT "$SCRIPT_DIR/.local" ~/.local
fi

if [ -d "$SCRIPT_DIR/.config" ]; then
    mkdir -p ~/.config
    cp -afT "$SCRIPT_DIR/.config" ~/.config
fi

if [ -f ~/.config/kwalletrc ]; then
    cat > ~/.config/kwalletrc << 'EOF'
[Wallet]
Close When Idle=false
Close on Screensaver=false
Default Wallet=kdewallet
Enabled=false
First Use=false
Idle Timeout=10
Launch Manager=false
Leave Manager Open=false
Leave Open=true
Prompt on Open=false
Use One Wallet=true

[org.freedesktop.secrets]
apiEnabled=false
EOF
fi

# ==========================================================
# 2. USTAWIENIA DO configuration.nix
# ==========================================================
show_progress 2 $TOTAL_STEPS "$MSG_CONFIG"

GPU_VENDORS=()
GPU_MODULES=()
ALL_GPU_MODULES=(nvidia amd intel nonamegpu)
GPU_INFO=""
if command -v lspci &>/dev/null; then
    GPU_INFO=$(lspci | grep -i -E "vga|3d|display" || true)
else
    for GPU_VENDOR_FILE in /sys/class/drm/card*/device/vendor; do
        [[ -r "$GPU_VENDOR_FILE" ]] && GPU_INFO+="$(cat "$GPU_VENDOR_FILE") "
    done
fi

grep -qi -E "nvidia|0x10de" <<< "$GPU_INFO" && GPU_VENDORS+=("nvidia")
grep -qi -E "\b(amd|ati)\b|advanced micro devices|radeon|0x1002" <<< "$GPU_INFO" && GPU_VENDORS+=("amd")
grep -qi -E "intel|0x8086" <<< "$GPU_INFO" && GPU_VENDORS+=("intel")

if [ "${#GPU_VENDORS[@]}" -eq 0 ]; then
    GPU_MODULES=("nonamegpu")
else
    GPU_MODULES=("${GPU_VENDORS[@]}")
fi

if [ "${#GPU_VENDORS[@]}" -ge 2 ]; then
    GPU_TYPE="$(IFS=+; echo "${GPU_VENDORS[*]}")"
    _pick_msg "Wykryto hybrydowy układ graficzny: $GPU_TYPE" "Detected a hybrid GPU setup: $GPU_TYPE"
fi

MODULES=(boot kernel headers memory hardware cdemu network nix system flatpak gaming virtualisation security shell desktop "${GPU_MODULES[@]}" packages)

FOUND_MODULES=()
for MODULE in "${MODULES[@]}"; do
    if [[ -f "$SCRIPT_DIR/$MODULE.nix" ]]; then
        FOUND_MODULES+=("$MODULE")
    else
        echo "Skipping missing file $MODULE.nix."
    fi
done

if [ "${#FOUND_MODULES[@]}" -eq 0 ]; then
    log_err "Nie znaleziono żadnych plików modułów .nix w $SCRIPT_DIR." \
            "No module .nix files found in $SCRIPT_DIR."
    exit 1
fi

CONF_REAL="$(sudo readlink -f "$CONF" || true)"
[ -n "$CONF_REAL" ] || CONF_REAL="$CONF"

if ! sudo grep -q 'hardware-configuration\.nix' "$CONF_REAL"; then
    log_err "Nie znaleziono listy imports w $CONF." \
            "Could not find the imports list in $CONF."
    exit 1
fi

BACKUP="$CONF_REAL.bak-$(date +%Y%m%d_%H%M%S)"
sudo cp -p "$CONF_REAL" "$BACKUP"
if [ -d "$MODULES_DIR" ]; then
    MODULES_BACKUP="$NIXOS_DIR/modules.bak-$(date +%Y%m%d_%H%M%S)"
    sudo cp -a "$MODULES_DIR" "$MODULES_BACKUP"
    MODULES_HAD=1
fi
RESTORE_CONF=1

sudo mkdir -p "$MODULES_DIR"
for MODULE in "${FOUND_MODULES[@]}"; do
    sed "s/__INSTALL_USER__/$CURRENT_USER/g" "$SCRIPT_DIR/$MODULE.nix" | sudo tee "$MODULES_DIR/$MODULE.nix" > /dev/null
    sudo chmod 644 "$MODULES_DIR/$MODULE.nix"
done

if sudo grep -q 'install\.sh: BEGIN' "$CONF_REAL" && sudo grep -q 'install\.sh: END' "$CONF_REAL"; then
    sudo sed -i '/install\.sh: BEGIN/,/install\.sh: END/d' "$CONF_REAL" || true
elif sudo grep -q 'install\.sh: BEGIN' "$CONF_REAL"; then
    log_quiet "Znacznik install.sh: BEGIN bez END w $CONF – pominięto usuwanie bloku." \
              "install.sh: BEGIN marker without END in $CONF - block removal skipped."
fi
NIX_KEYS_TMP="$(mktemp)"
NIX_CONF_TMP="$(mktemp)"
(for MODULE in "${FOUND_MODULES[@]}"; do cat "$MODULES_DIR/$MODULE.nix"; done) \
    | grep -E '^  [A-Za-z0-9_.-]+ =' \
    | sed -E 's/^  ([A-Za-z0-9_.-]+) =.*/\1/' \
    | grep -vx 'imports' \
    | sort -u > "$NIX_KEYS_TMP" || true
if [ -s "$NIX_KEYS_TMP" ]; then
    sudo awk '
        function count_chars(str, ch,    tmp) { tmp = str; return gsub(ch, "", tmp) }
        NR == FNR { if ($0 != "") keys[$0] = 1; next }
        {
            line = $0
            if (skip) {
                s = line; sub(/#.*/, "", s)
                depth += count_chars(s, "\{") - count_chars(s, "\}")
                depth += count_chars(s, "\[") - count_chars(s, "\]")
                if (depth <= 0 && s ~ /;[[:space:]]*$/) { skip = 0; depth = 0 }
                next
            }
            if (match(line, /^[[:space:]]*[A-Za-z0-9_.-]+[[:space:]]*=/)) {
                k = substr(line, RSTART, RLENGTH)
                sub(/^[[:space:]]*/, "", k)
                sub(/[[:space:]]*=$/, "", k)
                if (k in keys) {
                    s = line; sub(/#.*/, "", s)
                    depth = count_chars(s, "\{") - count_chars(s, "\}") + count_chars(s, "\[") - count_chars(s, "\]")
                    if (depth > 0 || s !~ /;[[:space:]]*$/) { skip = 1 } else { depth = 0 }
                    next
                }
            }
            print line
        }
    ' "$NIX_KEYS_TMP" "$CONF_REAL" > "$NIX_CONF_TMP" && sudo cp -f "$NIX_CONF_TMP" "$CONF_REAL"
fi
rm -f "$NIX_KEYS_TMP" "$NIX_CONF_TMP"
NIX_KEYS_TMP=""
NIX_CONF_TMP=""

for MODULE in "${FOUND_MODULES[@]}"; do
    CONF_ACTIVE="$(sudo grep -v '^[[:space:]]*#' "$CONF_REAL" || true)"
    if ! grep -qF "./modules/$MODULE.nix" <<< "$CONF_ACTIVE"; then
        sudo sed -i "0,/hardware-configuration\.nix/s|hardware-configuration\.nix|&\n    ./modules/$MODULE.nix|" "$CONF_REAL" || true
    fi
done

for GPU_MODULE in "${ALL_GPU_MODULES[@]}"; do
    if [[ " ${GPU_MODULES[*]} " != *" $GPU_MODULE "* ]]; then
        sudo sed -i -E "\|^[[:space:]]*\./modules/$GPU_MODULE\.nix[[:space:]]*$|d" "$CONF_REAL" || true
        sudo rm -f "$MODULES_DIR/$GPU_MODULE.nix"
    fi
done

# ==========================================================
# 3. PRZEBUDOWA SYSTEMU
# ==========================================================
show_progress 3 $TOTAL_STEPS "$MSG_REBUILD"

if ! sudo nixos-rebuild switch; then
    restore_config
    RESTORE_CONF=0
    log_err "Przebudowa systemu nie powiodła się. Przywrócono configuration.nix z kopii: $BACKUP" \
            "System rebuild failed. configuration.nix restored from backup: $BACKUP"
    exit 1
fi
RESTORE_CONF=0
if [ -n "$BACKUP" ]; then
    sudo rm -f "$BACKUP" || true
fi
if [ -n "$MODULES_BACKUP" ]; then
    sudo rm -rf "$MODULES_BACKUP" || true
fi

if command -v nix-index &>/dev/null; then
    nix-index || log_quiet "Nie udało się zbudować bazy nix-index." "Failed to build the nix-index database."
fi

setup_cdemu_context_menu() {
    local bin_dir="$HOME/.local/bin"
    local helper="$bin_dir/cdemu-helper.sh"
    local mime_type="application/x-cdemu-image"
    local ext_list_noiso="bin cue nrg mds mdf ccd cdi b6t b5t isz img"
    local mime_type_iso="application/x-cd-image"
    local ext_list_iso="iso"
    local ext_list="${ext_list_iso} ${ext_list_noiso}"
    local ext_glob_semi=""
    local e
    for e in $ext_list; do ext_glob_semi="${ext_glob_semi}*.${e};"; done

    mkdir -p "$bin_dir" "$HOME/.local/share/mime/packages"

    cat > "$HOME/.local/share/mime/packages/cdemu-images.xml" << XMLEOF
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="${mime_type}">
    <comment>CD/DVD disc image (CDEmu)</comment>
    <comment xml:lang="pl">Obraz płyty CD/DVD (CDEmu)</comment>
$(for e in $ext_list_noiso; do echo "    <glob pattern=\"*.${e}\" weight=\"100\"/>"; done)
  </mime-type>
</mime-info>
XMLEOF

    if command -v update-mime-database >/dev/null 2>&1; then
        update-mime-database "$HOME/.local/share/mime" >/dev/null 2>&1 || true
    fi

    cat > "$helper" << 'HELPEREOF'
#!/usr/bin/env bash

set -uo pipefail
export PATH="/run/wrappers/bin:/run/current-system/sw/bin:$HOME/.nix-profile/bin:$PATH"

sys_lang="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
if [[ "$sys_lang" == pl* ]]; then
    HELPER_LANG="pl"
else
    HELPER_LANG="en"
fi

msg() { [[ "$HELPER_LANG" == "pl" ]] && echo "$1" || echo "$2"; }

ACTION="${1:-}"
shift || true

notify() {
    if have_notify=$(command -v notify-send 2>/dev/null); then
        "$have_notify" -i media-optical "CDEmu" "$1"
    else
        echo "$1"
    fi
}

if ! command -v cdemu >/dev/null 2>&1; then
    notify "$(msg "Nie znaleziono polecenia 'cdemu'. Włącz programs.cdemu lub zainstaluj cdemu-daemon i cdemu-client." "Command 'cdemu' not found. Enable programs.cdemu or install cdemu-daemon and cdemu-client.")"
    exit 1
fi

if [ "$#" -eq 0 ]; then
    msg "Nie podano pliku obrazu." "No image file specified." >&2
    exit 1
fi

case "$ACTION" in
    mount)
        for IMAGE in "$@"; do
            DEV=$(cdemu status 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $2=="False" {print $1; exit}')
            if [ -z "$DEV" ]; then
                notify "$(msg "Brak wolnych napędów CDEmu. Dodaj napęd: cdemu add-device" "No free CDEmu devices available. Add a device: cdemu add-device")"
                exit 1
            fi
            if cdemu load "$DEV" "$IMAGE"; then
                notify "$(msg "Zamontowano: $(basename "$IMAGE") (napęd $DEV)" "Mounted: $(basename "$IMAGE") (device $DEV)")"
            else
                notify "$(msg "Błąd montowania: $(basename "$IMAGE")" "Failed to mount: $(basename "$IMAGE")")"
            fi
        done
        ;;
    unmount)
        for IMAGE in "$@"; do
            BASE=$(basename "$IMAGE")
            DEV=$(cdemu status 2>/dev/null | awk -v b="$BASE" '$1 ~ /^[0-9]+$/ && $2=="True" && index($0,b) {print $1; exit}')
            if [ -z "$DEV" ]; then
                DEV=$(cdemu status 2>/dev/null | awk '$1 ~ /^[0-9]+$/ && $2=="True" {print $1}')
                DEV=$(echo "$DEV" | head -n1)
            fi
            if [ -z "$DEV" ]; then
                notify "$(msg "Nie znaleziono zamontowanego obrazu: $BASE" "No mounted image found: $BASE")"
                continue
            fi
            if cdemu unload "$DEV"; then
                notify "$(msg "Odmontowano: $BASE (napęd $DEV)" "Unmounted: $BASE (device $DEV)")"
            else
                notify "$(msg "Błąd odmontowania: $BASE" "Failed to unmount: $BASE")"
            fi
        done
        ;;
    *)
        msg "Użycie: $0 {mount|unmount} plik_obrazu [plik_obrazu ...]" "Usage: $0 {mount|unmount} image_file [image_file ...]" >&2
        exit 1
        ;;
esac
HELPEREOF
    chmod +x "$helper"

    local native_integration=false

    if command -v dolphin >/dev/null 2>&1; then
        local kde_dir="$HOME/.local/share/kio/servicemenus"
        mkdir -p "$kde_dir"
        cat > "$kde_dir/cdemu.desktop" << KDEEOF
[Desktop Entry]
Type=Service
X-KDE-ServiceTypes=KonqPopupMenu/Plugin,FileManager/ServiceMenu
MimeType=${mime_type};
Actions=cdemuMount;cdemuUnmount;
X-KDE-Priority=TopLevel
X-KDE-Submenu=CDEmu

[Desktop Action cdemuMount]
Name=Mount image in CDEmu
Name[pl]=Zamontuj obraz w CDEmu
Icon=media-optical
Exec=${helper} mount %F

[Desktop Action cdemuUnmount]
Name=Unmount image from CDEmu
Name[pl]=Odmontuj obraz z CDEmu
Icon=media-eject
Exec=${helper} unmount %F
KDEEOF
        chmod +x "$kde_dir/cdemu.desktop"
        native_integration=true
    fi

    if command -v thunar >/dev/null 2>&1; then
        local uca="$HOME/.config/Thunar/uca.xml"
        local thunar_mount_name
        local thunar_unmount_name
        thunar_mount_name="$(_pick_msg "Zamontuj obraz w CDEmu" "Mount image in CDEmu")"
        thunar_unmount_name="$(_pick_msg "Odmontuj obraz z CDEmu" "Unmount image from CDEmu")"
        mkdir -p "$HOME/.config/Thunar"
        if [ ! -f "$uca" ]; then
            cat > "$uca" << 'UCABASEEOF'
<?xml version="1.0" encoding="UTF-8"?>
<actions>
</actions>
UCABASEEOF
        fi
        if ! grep -q "cdemu-helper.sh" "$uca" 2>/dev/null; then
            awk -v h="$helper" -v p="$ext_glob_semi" -v mn="$thunar_mount_name" -v un="$thunar_unmount_name" '
            /<\/actions>/ && !done {
                print "  <action>"
                print "    <icon>media-optical</icon>"
                print "    <name>" mn "</name>"
                print "    <unique-id>cdemu-mount-1</unique-id>"
                print "    <command>" h " mount %F</command>"
                print "    <patterns>" p "</patterns>"
                print "    <startup-notify/>"
                print "    <directories/>"
                print "    <audio-files/>"
                print "    <image-files/>"
                print "    <other-files/>"
                print "    <text-files/>"
                print "    <video-files/>"
                print "  </action>"
                print "  <action>"
                print "    <icon>media-eject</icon>"
                print "    <name>" un "</name>"
                print "    <unique-id>cdemu-unmount-1</unique-id>"
                print "    <command>" h " unmount %F</command>"
                print "    <patterns>" p "</patterns>"
                print "    <startup-notify/>"
                print "    <directories/>"
                print "    <audio-files/>"
                print "    <image-files/>"
                print "    <other-files/>"
                print "    <text-files/>"
                print "    <video-files/>"
                print "  </action>"
                done=1
            }
            { print }
            ' "$uca" > "${uca}.tmp" && mv -f "${uca}.tmp" "$uca" || rm -f "${uca}.tmp"
        fi
        native_integration=true
    fi

    if command -v nemo >/dev/null 2>&1; then
        local nemo_dir="$HOME/.local/share/nemo/actions"
        local nemo_ext="${ext_list// /;};"
        mkdir -p "$nemo_dir"
        cat > "$nemo_dir/cdemu-mount.nemo_action" << NEMOEOF
[Nemo Action]
Name=Mount image in CDEmu
Name[pl]=Zamontuj obraz w CDEmu
Comment=Mount selected disc image in a CDEmu virtual drive
Comment[pl]=Montuje wybrany obraz płyty w wirtualnym napędzie CDEmu
Exec=${helper} mount %F
Icon-Name=media-optical
Selection=NotNone
Extensions=${nemo_ext}
NEMOEOF
        cat > "$nemo_dir/cdemu-unmount.nemo_action" << NEMOEOF2
[Nemo Action]
Name=Unmount image from CDEmu
Name[pl]=Odmontuj obraz z CDEmu
Comment=Unmount selected disc image from CDEmu
Comment[pl]=Odmontowuje wybrany obraz płyty z CDEmu
Exec=${helper} unmount %F
Icon-Name=media-eject
Selection=NotNone
Extensions=${nemo_ext}
NEMOEOF2
        chmod +x "$nemo_dir/cdemu-mount.nemo_action" "$nemo_dir/cdemu-unmount.nemo_action"
        native_integration=true
    fi

    if command -v pcmanfm-qt >/dev/null 2>&1; then
        local lxqt_dir="$HOME/.local/share/file-manager/actions"
        mkdir -p "$lxqt_dir"
        cat > "$lxqt_dir/cdemu-mount.desktop" << LXQTEOF
[Desktop Entry]
Type=Action
Name=Mount image in CDEmu
Name[pl]=Zamontuj obraz w CDEmu
Icon=media-optical
Profiles=cdemuMountProfile;

[X-Action-Profile cdemuMountProfile]
MimeTypes=${mime_type};${mime_type_iso};
Exec=${helper} mount %F
LXQTEOF
        cat > "$lxqt_dir/cdemu-unmount.desktop" << LXQTEOF2
[Desktop Entry]
Type=Action
Name=Unmount image from CDEmu
Name[pl]=Odmontuj obraz z CDEmu
Icon=media-eject
Profiles=cdemuUnmountProfile;

[X-Action-Profile cdemuUnmountProfile]
MimeTypes=${mime_type};${mime_type_iso};
Exec=${helper} unmount %F
LXQTEOF2
        chmod +x "$lxqt_dir/cdemu-mount.desktop" "$lxqt_dir/cdemu-unmount.desktop"
        native_integration=true
    fi

    local app_dir="$HOME/.local/share/applications"
    if [ "$native_integration" = false ]; then
        mkdir -p "$app_dir"
        cat > "$app_dir/cdemu-mount.desktop" << APPEOF
[Desktop Entry]
Type=Application
Name=CDEmu — Mount image
Name[pl]=CDEmu — zamontuj obraz
Comment=Mount disc image in a CDEmu virtual drive
Comment[pl]=Montuje obraz płyty w wirtualnym napędzie CDEmu
Icon=media-optical
Exec=${helper} mount %F
Terminal=false
NoDisplay=true
MimeType=${mime_type};${mime_type_iso};
Categories=Utility;
APPEOF
        cat > "$app_dir/cdemu-unmount.desktop" << APPEOF2
[Desktop Entry]
Type=Application
Name=CDEmu — Unmount image
Name[pl]=CDEmu — odmontuj obraz
Comment=Unmount disc image from CDEmu
Comment[pl]=Odmontowuje obraz płyty z CDEmu
Icon=media-eject
Exec=${helper} unmount %F
Terminal=false
NoDisplay=true
MimeType=${mime_type};${mime_type_iso};
Categories=Utility;
APPEOF2
        chmod +x "$app_dir/cdemu-mount.desktop" "$app_dir/cdemu-unmount.desktop"
        if command -v update-desktop-database >/dev/null 2>&1; then
            update-desktop-database "$app_dir" >/dev/null 2>&1 || true
        fi
    else
        if [ -f "$app_dir/cdemu-mount.desktop" ] || [ -f "$app_dir/cdemu-unmount.desktop" ]; then
            rm -f "$app_dir/cdemu-mount.desktop" "$app_dir/cdemu-unmount.desktop"
            if command -v update-desktop-database >/dev/null 2>&1; then
                update-desktop-database "$app_dir" >/dev/null 2>&1 || true
            fi
        fi
    fi
}
setup_cdemu_context_menu

show_progress 4 $TOTAL_STEPS "$MSG_REBUILD"

# ==========================================================
# 4. ZAKOŃCZENIE
# ==========================================================
show_progress 5 $TOTAL_STEPS "$MSG_FINALIZE"
printf '\n\n' >&3 2>/dev/null || true

if [[ "$SCRIPT_LANG" == "pl" ]]; then
    echo -e "${SUCCESS}[OK] KONFIGURACJA ZAKOŃCZONA SUKCESEM!${NC}" >&3 2>/dev/null || true
else
    echo -e "${SUCCESS}[OK] CONFIGURATION COMPLETED SUCCESSFULLY!${NC}" >&3 2>/dev/null || true
fi

# =============================================================
#  RESTART SYSTEMU
# =============================================================
if [[ "$SCRIPT_LANG" == "pl" ]]; then
    RESTART_PROMPT="Czy chcesz teraz zrestartować system? [T/N]: "
else
    RESTART_PROMPT="Do you want to restart the system now? [Y/N]: "
fi
echo -en "${INFO}==> ${RESTART_PROMPT}${NC}" >&3 2>/dev/null || true
RESTART_CHOICE=""
read -r RESTART_CHOICE < /dev/tty || RESTART_CHOICE=""
case "$RESTART_CHOICE" in
    [YyTt]*)
        DO_REBOOT=1
        ;;
esac
exit 0
