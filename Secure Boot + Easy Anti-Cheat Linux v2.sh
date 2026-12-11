#!/usr/bin/env bash

set -Eeuo pipefail
export PATH="/run/wrappers/bin:/run/current-system/sw/bin:/usr/sbin:/sbin:$PATH"

detect_system_lang() {
    local sys_lang="${LC_ALL:-${LC_MESSAGES:-${LANG:-}}}"
    sys_lang="${sys_lang//\"/}"
    sys_lang="${sys_lang//\'/}"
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

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
NIXOS_DIR="/etc/nixos"
CONFIG="$NIXOS_DIR/configuration.nix"
MODULE="$NIXOS_DIR/secureboot.nix"
EAC_MODULE="$NIXOS_DIR/eac.nix"
FLAKE="$NIXOS_DIR/flake.nix"
FLAKE_LOCK="$NIXOS_DIR/flake.lock"
LANZABOOTE_REF="v1.0.0"
EAC_NIX_URL="github:d1shburn/eac-nix"
PKI_BUNDLE="/var/lib/sbctl"
EAC_CA_DEST="$PKI_BUNDLE/keys/custom/db/cachyos-eac-ca.pem"
EAC_CA_SHA256="2D:EC:B6:43:0E:3A:D1:22:1A:4E:6F:D3:20:00:29:7F:13:BE:51:DC:76:AB:76:F4:1F:26:FE:44:C5:E8:36:AD"

WITH_EAC=""
WITH_NVIDIA=""
BOOT_EAC=0
USE_MICROSOFT=1
FIRMWARE_BUILTIN="auto"
NO_FIRMWARE_SETUP=0

MODULE_CREATED=0
EAC_MODULE_CREATED=0
FLAKE_CREATED=0
SUDO_KEEPALIVE_PID=""
DO_REBOOT=0
REBOOT_TO_FIRMWARE=0

cleanup_on_exit() {
    local exit_code=$?
    trap - ERR
    if [ "$exit_code" -ne 0 ]; then
        if [ "$FLAKE_CREATED" = "1" ]; then
            sudo rm -f "$FLAKE" "$FLAKE_LOCK" 2>/dev/null || true
        fi
        if [ "$MODULE_CREATED" = "1" ]; then
            sudo rm -f "$MODULE" 2>/dev/null || true
        fi
        if [ "$EAC_MODULE_CREATED" = "1" ]; then
            sudo rm -f "$EAC_MODULE" 2>/dev/null || true
        fi
    fi
    if [ -n "${SUDO_KEEPALIVE_PID:-}" ]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
        wait "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    if [ "$exit_code" -ne 0 ]; then
        sudo -k 2>/dev/null || true
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            echo -e "${ERR}✘ Wystąpił błąd (kod: $exit_code).${NC}" >&2
        else
            echo -e "${ERR}✘ An error occurred (code: $exit_code).${NC}" >&2
        fi
    elif [ "$DO_REBOOT" = "1" ]; then
        if [ "$REBOOT_TO_FIRMWARE" = "1" ]; then
            sudo systemctl reboot --firmware-setup || sudo systemctl reboot
        else
            sudo systemctl reboot
        fi
    else
        sudo -k 2>/dev/null || true
    fi
}
trap cleanup_on_exit EXIT

_pick_msg() { [[ "$SCRIPT_LANG" == "pl" ]] && echo "$1" || echo "$2"; }
log_info()  { local m; m="$(_pick_msg "$1" "$2")"; echo -e "${INFO}==> $m${NC}"; }
log_ok()    { local m; m="$(_pick_msg "$1" "$2")"; echo -e "${SUCCESS}✔ $m${NC}"; }
log_err()   { local m; m="$(_pick_msg "$1" "$2")"; echo -e "${ERR}✘ ERROR: $m${NC}" >&2; }
log_warn()  { local m; m="$(_pick_msg "$1" "$2")"; echo -e "${WARN}⚠ WARN: $m${NC}"; }

trap 'log_err "Błąd w linii $LINENO. Polecenie: $BASH_COMMAND" "Error at line $LINENO. Command: $BASH_COMMAND"' ERR

usage() {
    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        cat <<EOF
Użycie: $0 [opcje]
  --eac                    instaluj Secure Boot (Lanzaboote) + Easy Anti-Cheat (bez pytania)
  --no-eac                 instaluj tylko Secure Boot (Lanzaboote) (bez pytania)
  --nvidia                 włącz obsługę NVIDIA w eac-nix (Turing / GTX 16 / RTX 20+)
  --no-nvidia              wyłącz obsługę NVIDIA w eac-nix
  --boot-eac               jednorazowy restart do wpisu Easy Anti-Cheat
  --no-microsoft           nie dodawaj kluczy Microsoft przy rejestracji
  --no-firmware-builtin    nie używaj --firmware-builtin
  --firmware-builtin       wymuś --firmware-builtin
  --no-firmware-setup      zamiast restartu do UEFI wykonaj zwykły restart
  -h, --help               pomoc
EOF
    else
        cat <<EOF
Usage: $0 [options]
  --eac                    install Secure Boot (Lanzaboote) + Easy Anti-Cheat (skip prompt)
  --no-eac                 install Secure Boot (Lanzaboote) only (skip prompt)
  --nvidia                 enable NVIDIA support in eac-nix (Turing / GTX 16 / RTX 20+)
  --no-nvidia              disable NVIDIA support in eac-nix
  --boot-eac               one-shot reboot into the Easy Anti-Cheat entry
  --no-microsoft           do not enroll Microsoft keys
  --no-firmware-builtin    do not use --firmware-builtin
  --firmware-builtin       force --firmware-builtin
  --no-firmware-setup      perform a regular reboot instead of rebooting into UEFI
  -h, --help               help
EOF
    fi
}

for arg in "$@"; do
    case "$arg" in
        --eac) WITH_EAC=1 ;;
        --no-eac) WITH_EAC=0 ;;
        --nvidia) WITH_NVIDIA=1 ;;
        --no-nvidia) WITH_NVIDIA=0 ;;
        --boot-eac) BOOT_EAC=1 ;;
        --no-microsoft) USE_MICROSOFT=0 ;;
        --no-firmware-builtin) FIRMWARE_BUILTIN="no" ;;
        --firmware-builtin) FIRMWARE_BUILTIN="yes" ;;
        --no-firmware-setup) NO_FIRMWARE_SETUP=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage; log_err "Nieznana opcja: $arg" "Unknown option: $arg"; exit 1 ;;
    esac
done

ask_yes_no() {
    local prompt_pl="$1" prompt_en="$2" choice=""
    echo -en "${INFO}==> $(_pick_msg "$prompt_pl" "$prompt_en")${NC}"
    if [[ -r /dev/tty ]]; then
        read -r choice < /dev/tty || return 1
    else
        read -r choice || return 1
    fi
    case "$choice" in
        [YyTt]*) return 0 ;;
        *) return 1 ;;
    esac
}

ask_eac_mode() {
    local choice=""
    while true; do
        if [[ "$SCRIPT_LANG" == "pl" ]]; then
            echo -e "${INFO}==> Wybierz tryb konfiguracji:${NC}"
            echo "  1) Tylko Secure Boot (Lanzaboote)"
            echo "  2) Secure Boot (Lanzaboote) + Easy Anti-Cheat (Linux v2 - eac-nix)"
            echo -en "${INFO}==> Wybór [1/2]: ${NC}"
        else
            echo -e "${INFO}==> Choose setup mode:${NC}"
            echo "  1) Secure Boot only (Lanzaboote)"
            echo "  2) Secure Boot (Lanzaboote) + Easy Anti-Cheat (Linux v2 - eac-nix)"
            echo -en "${INFO}==> Choice [1/2]: ${NC}"
        fi
        if [[ -r /dev/tty ]]; then
            read -r choice < /dev/tty || { log_err "Przerwano wybór trybu." "Mode selection aborted."; exit 1; }
        else
            read -r choice || { log_err "Przerwano wybór trybu." "Mode selection aborted."; exit 1; }
        fi
        case "$choice" in
            1)
                WITH_EAC=0
                log_ok "Wybrano: tylko Secure Boot (Lanzaboote)." "Selected: Secure Boot only (Lanzaboote)."
                return 0
                ;;
            2)
                WITH_EAC=1
                log_ok "Wybrano: Secure Boot + Easy Anti-Cheat (Linux v2)." "Selected: Secure Boot + Easy Anti-Cheat (Linux v2)."
                return 0
                ;;
            *)
                log_warn "Wpisz 1 lub 2." "Enter 1 or 2."
                ;;
        esac
    done
}

if [[ "$EUID" -eq 0 ]]; then
    log_err "Nie uruchamiaj skryptu jako root. Uruchom jako zwykły użytkownik z sudo." "Do not run this script as root. Run it as a regular user with sudo."
    exit 1
fi

command -v sudo >/dev/null 2>&1 || { log_err "Brak polecenia sudo." "sudo command not found."; exit 1; }
[ -d /sys/firmware/efi ] || { log_err "System nie działa w trybie UEFI." "The system is not running in UEFI mode."; exit 1; }
[ -f "$CONFIG" ] || { log_err "Brak pliku $CONFIG" "File $CONFIG not found"; exit 1; }
command -v nixos-rebuild >/dev/null 2>&1 || { log_err "To nie jest system NixOS." "This is not a NixOS system."; exit 1; }

detect_board_vendor() {
    local v=""
    if [[ -r /sys/devices/virtual/dmi/id/board_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/board_vendor 2>/dev/null || true)"
    fi
    if [[ -z "$v" && -r /sys/devices/virtual/dmi/id/sys_vendor ]]; then
        v="$(cat /sys/devices/virtual/dmi/id/sys_vendor 2>/dev/null || true)"
    fi
    echo "$v"
}

is_steam_deck() {
    local p=""
    if [[ -r /sys/devices/virtual/dmi/id/product_name ]]; then
        p="$(cat /sys/devices/virtual/dmi/id/product_name 2>/dev/null || true)"
    fi
    grep -qiE '^(Jupiter|Galileo|Steam Deck)$' <<< "$p"
}

if is_steam_deck; then
    log_err "Steam Deck nie ma standardowego przełącznika Secure Boot w UEFI - przerywam ze względów bezpieczeństwa." \
            "Steam Deck has no standard Secure Boot toggle in UEFI - aborting for safety."
    exit 1
fi

BOARD_VENDOR="$(detect_board_vendor)"
IS_ASUS=0
IS_GIGABYTE=0
IS_MSI=0
if grep -qiE 'asus|asustek' <<< "$BOARD_VENDOR"; then
    IS_ASUS=1
elif grep -qi 'gigabyte' <<< "$BOARD_VENDOR"; then
    IS_GIGABYTE=1
elif grep -qiE 'msi|micro-star' <<< "$BOARD_VENDOR"; then
    IS_MSI=1
fi

print_uefi_setup_mode_hints() {
    if [[ $IS_ASUS -eq 1 ]]; then
        log_warn "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables." \
                 "ASUS: Boot -> Secure Boot -> Secure Boot Mode: Custom -> Key Management -> Delete all Secure Boot Variables."
    elif [[ $IS_MSI -eq 1 ]]; then
        log_warn "MSI: Secure Boot Mode: Custom, kompatybilność: Maximum Security, następnie usuń klucze w Key Management." \
                 "MSI: Secure Boot Mode: Custom, compatibility: Maximum Security, then delete keys in Key Management."
    elif [[ $IS_GIGABYTE -eq 1 ]]; then
        log_warn "Gigabyte: wybierz Reset to Setup Mode, odrzuć 'Reset without saving', zapisz (Save & Exit) i wybierz bootloader w Boot Override." \
                 "Gigabyte: select Reset to Setup Mode, reject 'Reset without saving', Save & Exit and pick your bootloader in Boot Override."
    else
        log_warn "W UEFI przełącz Secure Boot w tryb Setup Mode (Reset to Setup Mode / wyczyść klucze) i pozostaw Secure Boot wyłączony." \
                 "In UEFI switch Secure Boot to Setup Mode (Reset to Setup Mode / clear keys) and keep Secure Boot disabled."
    fi
}

print_uefi_enable_hints() {
    if [[ $IS_ASUS -eq 1 ]]; then
        log_warn "ASUS: aby włączyć Secure Boot ustaw Boot -> Secure Boot -> OS Type: Windows UEFI Mode oraz Secure Boot Mode: Custom." \
                 "ASUS: to enable Secure Boot set Boot -> Secure Boot -> OS Type: Windows UEFI Mode and Secure Boot Mode: Custom."
    elif [[ $IS_MSI -eq 1 ]]; then
        log_warn "MSI: ustaw Secure Boot Mode: Custom, Maximum Security i włącz Secure Boot." \
                 "MSI: set Secure Boot Mode: Custom, Maximum Security and enable Secure Boot."
    fi
}

if [[ "$BOOT_EAC" -eq 0 && -z "$WITH_EAC" ]]; then
    ask_eac_mode
fi

sudo -v

(
    set +e
    trap - ERR
    while kill -0 "$$" 2>/dev/null; do
        sleep 50
        kill -0 "$$" 2>/dev/null || exit 0
        sudo -n -v 2>/dev/null || exit 0
    done
) </dev/null >/dev/null 2>&1 &
SUDO_KEEPALIVE_PID=$!

if [[ "$BOOT_EAC" -eq 1 ]]; then
    if command -v eac-nix-boot-next >/dev/null 2>&1; then
        log_info "Uruchamianie eac-nix-boot-next..." "Running eac-nix-boot-next..."
        sudo eac-nix-boot-next
        exit 0
    fi
    if command -v efibootmgr >/dev/null 2>&1; then
        BOOT_NUM="$({ efibootmgr -v 2>/dev/null || true; } | awk 'tolower($0) ~ /(nixos eac|eac gaming|cachyos eac)/ { sub(/^Boot/, "", $1); sub(/\*$/, "", $1); print $1; exit }')"
        if [[ -n "$BOOT_NUM" ]]; then
            log_info "Ustawianie UEFI BootNext na Boot$BOOT_NUM..." "Setting UEFI BootNext to Boot$BOOT_NUM..."
            sudo efibootmgr --bootnext "$BOOT_NUM" >/dev/null
            DO_REBOOT=1
            REBOOT_TO_FIRMWARE=0
            log_ok "Restart do wpisu Easy Anti-Cheat..." "Rebooting into Easy Anti-Cheat entry..."
            exit 0
        fi
    fi
    log_err "Nie znaleziono eac-nix-boot-next ani wpisu UEFI dla NixOS EAC Gaming. Uruchom najpierw konfigurację." \
            "Neither eac-nix-boot-next nor a NixOS EAC Gaming UEFI entry was found. Run setup first."
    exit 1
fi

NIXOS_VERSION="$(nixos-version)"
case "$NIXOS_VERSION" in
    *pre*) NIXPKGS_REF="nixos-unstable" ;;
    *) NIXPKGS_REF="nixos-$(echo "$NIXOS_VERSION" | cut -d. -f1,2)" ;;
esac

case "$(uname -m)" in
    x86_64)  SYSTEM_ARCH="x86_64-linux" ;;
    aarch64) SYSTEM_ARCH="aarch64-linux" ;;
    *)       SYSTEM_ARCH="$(uname -m)-linux" ;;
esac
HOST_NAME="$(hostname)"

export NIX_CONFIG="experimental-features = nix-command flakes"
SUDO_NIX=(sudo env "NIX_CONFIG=$NIX_CONFIG")

run_openssl() {
    if command -v openssl >/dev/null 2>&1; then
        sudo openssl "$@"
    else
        "${SUDO_NIX[@]}" nix shell "github:NixOS/nixpkgs/$NIXPKGS_REF#openssl" --command openssl "$@"
    fi
}

detect_nvidia_gpu() {
    if [[ -d /proc/driver/nvidia ]]; then
        return 0
    fi
    local f vendor
    for f in /sys/bus/pci/devices/*/vendor; do
        [[ -r "$f" ]] || continue
        vendor="$(cat "$f" 2>/dev/null || true)"
        if [[ "$vendor" == "0x10de" ]]; then
            return 0
        fi
    done
    return 1
}

if [[ "$WITH_EAC" -eq 1 ]]; then
    if [[ "$SYSTEM_ARCH" != "x86_64-linux" ]]; then
        log_err "Easy Anti-Cheat (eac-nix) obsługuje wyłącznie x86_64-linux (wykryto: $SYSTEM_ARCH)." \
                "Easy Anti-Cheat (eac-nix) supports x86_64-linux only (detected: $SYSTEM_ARCH)."
        exit 1
    fi

    TPM_VER=""
    if [[ -r /sys/class/tpm/tpm0/tpm_version_major ]]; then
        TPM_VER="$(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null || true)"
    fi
    if [[ "$TPM_VER" != "2" && ! -e /dev/tpmrm0 ]]; then
        log_err "Brak TPM 2.0 - Easy Anti-Cheat wymaga włączonego TPM 2.0 (AMD fTPM / Intel PTT) w UEFI." \
                "TPM 2.0 not found - Easy Anti-Cheat requires TPM 2.0 (AMD fTPM / Intel PTT) enabled in UEFI."
        exit 1
    fi

    if [[ ! -e /sys/firmware/acpi/tables/DMAR && ! -e /sys/firmware/acpi/tables/IVRS ]] \
        && ! compgen -G "/sys/kernel/iommu_groups/*" >/dev/null 2>&1; then
        log_err "Brak aktywnego IOMMU - Easy Anti-Cheat wymaga włączonego IOMMU (AMD-Vi / Intel VT-d) w UEFI." \
                "Active IOMMU not found - Easy Anti-Cheat requires IOMMU (AMD-Vi / Intel VT-d) enabled in UEFI."
        exit 1
    fi

    if [[ "$NIXPKGS_REF" != "nixos-unstable" && "$NIXPKGS_REF" != "nixos-26.11" ]]; then
        log_warn "d1shburn/eac-nix wymaga NixOS 26.11 lub nixos-unstable (wykryto: $NIXPKGS_REF)." \
                 "d1shburn/eac-nix requires NixOS 26.11 or nixos-unstable (detected: $NIXPKGS_REF)."
    fi

    if [[ -z "$WITH_NVIDIA" ]]; then
        if detect_nvidia_gpu; then
            if ask_yes_no "Wykryto kartę NVIDIA. Włączyć programs.eac-nix.nvidia.enable (dla Turing / GTX 16 / RTX 20+, akceptuje licencję NVIDIA)? [T/N]: " \
                          "NVIDIA GPU detected. Enable programs.eac-nix.nvidia.enable (Turing / GTX 16 / RTX 20+, accepts NVIDIA license)? [Y/N]: "; then
                WITH_NVIDIA=1
            else
                WITH_NVIDIA=0
            fi
        else
            WITH_NVIDIA=0
        fi
    fi

    log_warn "Uwaga: zmiana kluczy Secure Boot zmienia pomiary TPM. Upewnij się, że masz klucz odzyskiwania BitLocker / hasło LUKS." \
             "Note: changing Secure Boot keys alters TPM measurements. Ensure you have your BitLocker recovery key / LUKS passphrase."
fi

if [ ! -f "$MODULE" ]; then
    log_info "Tworzenie modułu $MODULE..." "Creating module $MODULE..."
    if [ -f "$SCRIPT_DIR/secureboot.nix" ]; then
        sudo install -m 0644 -o root -g root "$SCRIPT_DIR/secureboot.nix" "$MODULE"
    else
        sudo tee "$MODULE" > /dev/null <<EOF
{ config, lib, pkgs, ... }:
{
  environment.systemPackages = [ pkgs.sbctl pkgs.efibootmgr ];

  nix.settings.experimental-features = lib.mkDefault [ "nix-command" "flakes" ];

  boot.loader.systemd-boot.enable = lib.mkForce false;
  boot.loader.grub.enable = lib.mkForce false;
  boot.loader.efi.canTouchEfiVariables = lib.mkDefault true;

  boot.lanzaboote = {
    enable = true;
    pkiBundle = "$PKI_BUNDLE";
    configurationLimit = lib.mkDefault config.boot.loader.systemd-boot.configurationLimit;
  };
}
EOF
    fi
    MODULE_CREATED=1
fi

if [[ "$WITH_EAC" -eq 1 && ! -f "$EAC_MODULE" ]]; then
    log_info "Tworzenie modułu $EAC_MODULE..." "Creating module $EAC_MODULE..."
    if [ -f "$SCRIPT_DIR/eac.nix" ]; then
        sudo install -m 0644 -o root -g root "$SCRIPT_DIR/eac.nix" "$EAC_MODULE"
    elif [[ "$WITH_NVIDIA" -eq 1 ]]; then
        sudo tee "$EAC_MODULE" > /dev/null <<EOF
{ lib, pkgs, ... }:
{
  environment.systemPackages = [ pkgs.sbctl pkgs.efibootmgr ];

  nix.settings.experimental-features = lib.mkDefault [ "nix-command" "flakes" ];

  nixpkgs.config.allowUnfree = lib.mkDefault true;

  programs.eac-nix = {
    enable = true;
    nvidia.enable = true;
  };
}
EOF
    else
        sudo tee "$EAC_MODULE" > /dev/null <<EOF
{ lib, pkgs, ... }:
{
  environment.systemPackages = [ pkgs.sbctl pkgs.efibootmgr ];

  nix.settings.experimental-features = lib.mkDefault [ "nix-command" "flakes" ];

  programs.eac-nix = {
    enable = true;
  };
}
EOF
    fi
    EAC_MODULE_CREATED=1
fi

if ! sudo test -f "$PKI_BUNDLE/keys/PK/PK.key" || ! sudo test -f "$PKI_BUNDLE/keys/db/db.key"; then
    log_info "Generowanie kluczy Secure Boot..." "Generating Secure Boot keys..."
    if "${SUDO_NIX[@]}" nix shell "github:NixOS/nixpkgs/$NIXPKGS_REF#sbctl" --command sbctl create-keys --help 2>&1 | grep -q -- '--database-path'; then
        "${SUDO_NIX[@]}" nix shell "github:NixOS/nixpkgs/$NIXPKGS_REF#sbctl" --command sbctl create-keys --database-path "$PKI_BUNDLE" --export "$PKI_BUNDLE/keys"
    else
        "${SUDO_NIX[@]}" nix shell "github:NixOS/nixpkgs/$NIXPKGS_REF#sbctl" --command sbctl create-keys
    fi
    if ! sudo test -f "$PKI_BUNDLE/keys/PK/PK.key" || ! sudo test -f "$PKI_BUNDLE/keys/db/db.key"; then
        log_err "Klucze nie zostały utworzone w $PKI_BUNDLE/keys." "Keys were not created in $PKI_BUNDLE/keys."
        exit 1
    fi
fi

if [ ! -f "$FLAKE" ]; then
    log_info "Tworzenie stałego pliku $FLAKE..." "Creating permanent $FLAKE..."
    if [[ "$WITH_EAC" -eq 1 ]]; then
        sudo tee "$FLAKE" > /dev/null <<EOF
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/$NIXPKGS_REF";
    lanzaboote = {
      url = "github:nix-community/lanzaboote/$LANZABOOTE_REF";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    eac-nix = {
      url = "$EAC_NIX_URL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, lanzaboote, eac-nix, ... }:
    let
      commonModules = [
        { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "$SYSTEM_ARCH"; }
        ./configuration.nix
      ];
    in
    {
      nixosConfigurations."$HOST_NAME" = nixpkgs.lib.nixosSystem {
        modules = commonModules ++ [
          lanzaboote.nixosModules.lanzaboote
          ./secureboot.nix
        ];
      };

      nixosConfigurations.nixos-eac = nixpkgs.lib.nixosSystem {
        modules = commonModules ++ [
          eac-nix.nixosModules.default
          ./eac.nix
        ];
      };
    };
}
EOF
    else
        sudo tee "$FLAKE" > /dev/null <<EOF
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/$NIXPKGS_REF";
    lanzaboote = {
      url = "github:nix-community/lanzaboote/$LANZABOOTE_REF";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { nixpkgs, lanzaboote, ... }: {
    nixosConfigurations."$HOST_NAME" = nixpkgs.lib.nixosSystem {
      modules = [
        { nixpkgs.hostPlatform = nixpkgs.lib.mkDefault "$SYSTEM_ARCH"; }
        ./configuration.nix
        lanzaboote.nixosModules.lanzaboote
        ./secureboot.nix
      ];
    };
  };
}
EOF
    fi
    FLAKE_CREATED=1
else
    FLAKE_MISSING=0
    if ! grep -q 'lanzaboote' "$FLAKE" || ! grep -q 'secureboot\.nix' "$FLAKE"; then
        FLAKE_MISSING=1
        log_warn "Wykryto istniejący plik $FLAKE bez konfiguracji lanzaboote / secureboot.nix." \
                 "Found an existing $FLAKE without lanzaboote / secureboot.nix configuration."
    fi
    if [[ "$WITH_EAC" -eq 1 ]] && { ! grep -q 'eac-nix' "$FLAKE" || ! grep -q 'nixos-eac' "$FLAKE"; }; then
        FLAKE_MISSING=1
        log_warn "Wykryto istniejący plik $FLAKE bez konfiguracji eac-nix / nixos-eac." \
                 "Found an existing $FLAKE without eac-nix / nixos-eac configuration."
    fi
    if [[ "$FLAKE_MISSING" -eq 1 ]]; then
        MODULE_CREATED=0
        EAC_MODULE_CREATED=0
        if [[ "$WITH_EAC" -eq 1 ]]; then
            log_info "Utworzono $MODULE oraz $EAC_MODULE i wygenerowano klucze w $PKI_BUNDLE. Dodaj ręcznie do $FLAKE wejścia 'lanzaboote' i 'eac-nix' ($EAC_NIX_URL), moduły './secureboot.nix' dla '$HOST_NAME' oraz konfigurację 'nixos-eac' z 'eac-nix.nixosModules.default' i './eac.nix', a następnie uruchom skrypt ponownie." \
                     "Created $MODULE and $EAC_MODULE and generated keys in $PKI_BUNDLE. Manually add 'lanzaboote' and 'eac-nix' ($EAC_NIX_URL) inputs, './secureboot.nix' for '$HOST_NAME', and 'nixos-eac' with 'eac-nix.nixosModules.default' and './eac.nix' to $FLAKE, then run this script again."
        else
            log_info "Utworzono $MODULE i wygenerowano klucze w $PKI_BUNDLE. Dodaj ręcznie wejście 'lanzaboote' oraz moduły 'lanzaboote.nixosModules.lanzaboote' i './secureboot.nix' do $FLAKE, a następnie uruchom skrypt ponownie." \
                     "Created $MODULE and generated keys in $PKI_BUNDLE. Manually add the 'lanzaboote' input along with 'lanzaboote.nixosModules.lanzaboote' and './secureboot.nix' to $FLAKE, then run this script again."
        fi
        exit 0
    fi
fi

install_cachyos_eac_ca() {
    local eac_toplevel store_path cert_file subj fp found_cert=""

    if sudo test -f "$EAC_CA_DEST"; then
        log_ok "Certyfikat CachyOS EAC CA jest już obecny w $EAC_CA_DEST." \
               "CachyOS EAC CA certificate is already present at $EAC_CA_DEST."
        return 0
    fi

    log_info "Wyszukiwanie zweryfikowanego certyfikatu CachyOS EAC CA w paczce eac-nix..." \
             "Locating verified CachyOS EAC CA certificate in the eac-nix closure..."
    eac_toplevel="$("${SUDO_NIX[@]}" nix build --no-link --print-out-paths "$NIXOS_DIR#nixosConfigurations.nixos-eac.config.system.build.toplevel")"

    while IFS= read -r store_path; do
        [[ -d "$store_path" || -f "$store_path" ]] || continue
        while IFS= read -r cert_file; do
            [[ -f "$cert_file" ]] || continue
            subj="$(run_openssl x509 -in "$cert_file" -noout -subject 2>/dev/null || \
                    run_openssl x509 -inform DER -in "$cert_file" -noout -subject 2>/dev/null || true)"
            if grep -qi 'CachyOS EAC CA' <<< "$subj"; then
                found_cert="$cert_file"
                break 2
            fi
        done < <(find "$store_path" -maxdepth 4 -type f \( -iname '*cachyos*eac*.crt' -o -iname '*cachyos*eac*.pem' -o -iname '*cachyos*eac*.der' -o -iname '*cachyos*eac*.cer' \) 2>/dev/null || true)
    done < <(nix-store -qR "$eac_toplevel" 2>/dev/null | grep -iE 'eac|cachyos|signing|cert|key' || true)

    if [[ -z "$found_cert" ]]; then
        log_warn "Nie udało się automatycznie wyodrębnić certyfikatu CachyOS EAC CA z closure eac-nix. Sprawdź DEPLOYMENT.md w $EAC_NIX_URL i umieść certyfikat ręcznie w $EAC_CA_DEST." \
                 "Could not automatically extract the CachyOS EAC CA certificate from the eac-nix closure. Check DEPLOYMENT.md in $EAC_NIX_URL and place the certificate manually in $EAC_CA_DEST."
        return 1
    fi

    sudo install -d -m 0755 "$PKI_BUNDLE/keys/custom/db"
    if ! run_openssl x509 -in "$found_cert" -outform PEM -out "$EAC_CA_DEST" 2>/dev/null; then
        run_openssl x509 -inform DER -in "$found_cert" -outform PEM -out "$EAC_CA_DEST"
    fi
    sudo chmod 0644 "$EAC_CA_DEST"

    fp="$(run_openssl x509 -in "$EAC_CA_DEST" -noout -fingerprint -sha256 | cut -d= -f2)"
    if [[ "$fp" != "$EAC_CA_SHA256" ]]; then
        log_warn "Odcisk SHA-256 certyfikatu CachyOS EAC CA ($fp) różni się od oczekiwanego ($EAC_CA_SHA256)." \
                 "CachyOS EAC CA SHA-256 fingerprint ($fp) differs from expected ($EAC_CA_SHA256)."
    else
        log_ok "Zweryfikowano i zapisano certyfikat CachyOS EAC CA w $EAC_CA_DEST." \
               "Verified and installed CachyOS EAC CA certificate at $EAC_CA_DEST."
    fi
    return 0
}

log_info "Przebudowa normalnego systemu ($HOST_NAME) z flake $FLAKE..." \
         "Rebuilding normal system ($HOST_NAME) with flake $FLAKE..."
"${SUDO_NIX[@]}" nixos-rebuild switch --flake "$NIXOS_DIR#$HOST_NAME"
MODULE_CREATED=0
FLAKE_CREATED=0

EAC_CA_READY=0
if [[ "$WITH_EAC" -eq 1 ]]; then
    log_info "Budowanie i wdrażanie wpisu rozruchowego Easy Anti-Cheat (nixos-eac)..." \
             "Building and deploying Easy Anti-Cheat boot entry (nixos-eac)..."
    "${SUDO_NIX[@]}" nixos-rebuild boot --flake "$NIXOS_DIR#nixos-eac"
    EAC_MODULE_CREATED=0
    if install_cachyos_eac_ca; then
        EAC_CA_READY=1
    fi
fi

log_info "Weryfikacja podpisów..." "Verifying signatures..."
sudo sbctl verify || true
if [[ "$WITH_EAC" -eq 1 ]]; then
    log_warn "Uwaga: pliki jądra i systemd-boot podpisane przez CachyOS dla nixos-eac widoczne jako niepodpisane przez sbctl są oczekiwane - NIE podpisuj ich ręcznie." \
             "Note: CachyOS-signed kernel and systemd-boot files for nixos-eac shown as unsigned by sbctl are expected - do NOT sign them manually."
fi

read_sbctl_status() {
    SB_STATUS="$(sudo env LC_ALL=C sbctl status 2>/dev/null || true)"
    IS_INSTALLED=0
    IS_SETUP=0
    IS_SECURE_BOOT=0
    if grep -i 'Installed:' <<< "$SB_STATUS" | grep -qi 'sbctl is installed'; then
        IS_INSTALLED=1
    fi
    if grep -i 'Setup Mode:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
        IS_SETUP=1
    fi
    if grep -i 'Secure Boot:' <<< "$SB_STATUS" | grep -qi 'enabled'; then
        IS_SECURE_BOOT=1
    fi
}

read_sbctl_status

if grep -i 'Vendor Keys:' <<< "$SB_STATUS" | grep -qE 'builtin-db.*builtin-db'; then
    log_warn "Wykryto zduplikowane wpisy builtin-db w Vendor Keys! Na płytach ASUS/Gigabyte powoduje to Secure Boot Violation." \
             "Duplicate builtin-db entries detected in Vendor Keys! On ASUS/Gigabyte boards this causes a Secure Boot Violation."
fi

ENROLL_ARGS=()
if [[ "$USE_MICROSOFT" -eq 1 ]]; then
    ENROLL_ARGS+=(--microsoft)
fi

USE_BUILTIN=0
case "$FIRMWARE_BUILTIN" in
    yes) USE_BUILTIN=1 ;;
    no)  USE_BUILTIN=0 ;;
    auto)
        if [[ "$IS_ASUS" -eq 1 || "$IS_GIGABYTE" -eq 1 ]]; then
            USE_BUILTIN=0
            log_warn "Wykryto płytę główną ASUS/Gigabyte - pomijam --firmware-builtin, aby uniknąć błędu Secure Boot Violation." \
                     "ASUS/Gigabyte motherboard detected - omitting --firmware-builtin to avoid Secure Boot Violation."
        else
            USE_BUILTIN=1
        fi
        ;;
esac

if [[ "$USE_BUILTIN" -eq 1 ]]; then
    ENROLL_ARGS+=(--firmware-builtin)
fi
if [[ "$WITH_EAC" -eq 1 && "$EAC_CA_READY" -eq 1 ]]; then
    ENROLL_ARGS+=(--custom)
fi

eac_ca_enrolled() {
    sudo env LC_ALL=C sbctl list-enrolled-keys 2>/dev/null | grep -qi 'CachyOS EAC CA'
}

if [[ "$IS_SETUP" -eq 1 ]]; then
    if ask_yes_no "Tryb Setup Mode jest aktywny. Zarejestrować klucze (${ENROLL_ARGS[*]:-bez dodatkowych flag})? [T/N]: " \
                  "Setup Mode is active. Enroll keys (${ENROLL_ARGS[*]:-no extra flags})? [Y/N]: "; then
        if ! sudo sbctl enroll-keys "${ENROLL_ARGS[@]}"; then
            if [[ "$USE_BUILTIN" -eq 1 ]]; then
                log_warn "Firmware nie obsługuje --firmware-builtin - ponawiam rejestrację bez tej flagi..." \
                         "Firmware does not support --firmware-builtin - retrying without it..."
                FALLBACK_ARGS=()
                for a in "${ENROLL_ARGS[@]}"; do
                    [[ "$a" == "--firmware-builtin" ]] || FALLBACK_ARGS+=("$a")
                done
                sudo sbctl enroll-keys "${FALLBACK_ARGS[@]}"
            else
                log_err "Nie udało się zarejestrować kluczy Secure Boot." "Failed to enroll Secure Boot keys."
                exit 1
            fi
        fi
    fi
elif [[ "$IS_INSTALLED" -eq 1 ]]; then
    if [[ "$WITH_EAC" -eq 1 && "$EAC_CA_READY" -eq 1 ]]; then
        if eac_ca_enrolled; then
            log_ok "Certyfikat CachyOS EAC CA jest już zarejestrowany w bazie db." \
                   "CachyOS EAC CA certificate is already enrolled in db."
        else
            if ask_yes_no "Dodać certyfikat CachyOS EAC CA do istniejącej bazy Secure Boot (db) bez Setup Mode? [T/N]: " \
                          "Append CachyOS EAC CA certificate to existing Secure Boot db without Setup Mode? [Y/N]: "; then
                sudo sbctl enroll-keys --append --partial db --custom --ignore-immutable
            fi
        fi
    else
        log_ok "Klucze sbctl są już zarejestrowane - pomijam rejestrację." \
               "sbctl keys are already enrolled - skipping key enrollment."
    fi
else
    log_warn "Tryb Setup Mode jest wyłączony, a klucze sbctl nie zostały jeszcze zarejestrowane." \
             "Setup Mode is disabled and sbctl keys have not been enrolled yet."
    print_uefi_setup_mode_hints
fi

sudo sbctl status || true
read_sbctl_status

log_ok "KONFIGURACJA ZAKOŃCZONA SUKCESEM!" "CONFIGURATION COMPLETED SUCCESSFULLY!"

if [[ "$IS_SECURE_BOOT" -eq 0 ]]; then
    if [[ "$IS_INSTALLED" -eq 1 ]]; then
        log_info "Zrestartuj komputer do UEFI i włącz Secure Boot." "Reboot into UEFI and enable Secure Boot."
        print_uefi_enable_hints
    else
        log_info "Zrestartuj komputer do UEFI, włącz Setup Mode i uruchom ten skrypt ponownie." \
                 "Reboot into UEFI, enable Setup Mode and run this script again."
    fi
fi

if [[ "$WITH_EAC" -eq 1 ]]; then
    if [[ "$SCRIPT_LANG" == "pl" ]]; then
        echo "  Jednorazowy start do gry z EAC: $0 --boot-eac (lub wybierz wpis 'NixOS EAC Gaming' w menu UEFI)"
        echo "  Aktualizacja wpisu EAC po zmianach w konfiguracji: sudo nixos-rebuild boot --flake $NIXOS_DIR#nixos-eac"
        echo "  Pamiętaj o zainstalowaniu usługi Epic EAC oficjalnym instalatorem."
    else
        echo "  One-shot boot for EAC games: $0 --boot-eac (or pick 'NixOS EAC Gaming' from the UEFI boot menu)"
        echo "  Update EAC entry after config changes: sudo nixos-rebuild boot --flake $NIXOS_DIR#nixos-eac"
        echo "  Remember to install Epic's EAC service with its official installer."
    fi
fi

if [[ "$IS_SECURE_BOOT" -eq 0 && "$NO_FIRMWARE_SETUP" -eq 0 ]]; then
    if ask_yes_no "Czy chcesz teraz zrestartować system do ustawień UEFI? [T/N]: " \
                  "Do you want to reboot into UEFI firmware settings now? [Y/N]: "; then
        DO_REBOOT=1
        REBOOT_TO_FIRMWARE=1
    fi
else
    if ask_yes_no "Czy chcesz teraz zrestartować system? [T/N]: " \
                  "Do you want to restart the system now? [Y/N]: "; then
        DO_REBOOT=1
        REBOOT_TO_FIRMWARE=0
    fi
fi
exit 0