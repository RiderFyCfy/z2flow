#!/bin/sh
# z2flow v2.8 - Flowseal zapret-discord-youtube -> OpenWrt zapret2 (1andrevich) Manager & Hybrid Builder
# Works on OpenWrt BusyBox ash (apk & opkg), zero GitHub API rate-limit issues, no Python/jq required.

set -u

Z2FLOW_VERSION="2.8"
Z2FLOW_SELF_URL="https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/z2flow.sh"
USER_EXCLUDE_URL="https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/zapret-hosts-user-exclude.txt"

FLOWSEAL_REPO="Flowseal/zapret-discord-youtube"
FLOWSEAL_BRANCH="main"
FLOWSEAL_RAW="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/${FLOWSEAL_BRANCH}"
FLOWSEAL_TARBALL="https://codeload.github.com/${FLOWSEAL_REPO}/tar.gz/refs/heads/${FLOWSEAL_BRANCH}"

ZAPRET2_LATEST_URL="https://github.com/1andrevich/zapret2-openwrt/releases/latest"
ZAPRET2_API="https://api.github.com/repos/1andrevich/zapret2-openwrt/releases/latest"

Z2_DIR="/opt/zapret2"
Z2_LUA="${Z2_DIR}/lua"
Z2_FAKE="${Z2_DIR}/files/fake/flowseal"
Z2_IPSET="${Z2_DIR}/ipset"
Z2_LISTS="${Z2_IPSET}/flowseal"

# Standard OpenWrt zapret2 user list paths (shared with LuCI)
USER_HOSTS_FILE="${Z2_IPSET}/zapret-hosts-user.txt"
USER_HOSTS_EXCL_FILE="${Z2_IPSET}/zapret-hosts-user-exclude.txt"
USER_IP_FILE="${Z2_IPSET}/zapret-ip-user.txt"
USER_IP_EXCL_FILE="${Z2_IPSET}/zapret-ip-user-exclude.txt"
Z2_UCI="/etc/config/zapret2"
Z2_DBG_LOG="/tmp/zapret2+nfqws2+1+config.log"

STATE_DIR="/etc/z2flow"
STATE_CFG="${STATE_DIR}/settings.conf"
CACHE_DIR="/tmp/z2flow_cache"
STRAT_CACHE_FLASH="${STATE_DIR}/strategies"
STRAT_CACHE_RAM="${CACHE_DIR}/strategies"
BACKUP_DIR="/root/z2flow_backups"
HYBRID_STRAT_NAME="custom (HYBRID BEST).bat"

# Colors
C_RESET="\033[0m"
C_BOLD="\033[1m"
C_RED="\033[31m"
C_GREEN="\033[32m"
C_YELLOW="\033[33m"
C_CYAN="\033[36m"
C_GRAY="\033[90m"

# Default converter settings
GAME_FILTER_MODE="tcp"          # disabled | tcp | udp | all
GAME_TCP_RANGE="1024-65535"
GAME_UDP_RANGE="1024-65535"
GAME_UDP_STRATEGY="stun_d2"     # stun_d2 (stun.bin + -d2) | flowseal (default .bat)
IPSET_MODE="any"                # any | loaded | none
YOUTUBE_WS_MODE="hostfakesplit" # disabled | hostfakesplit | ws-disorder | ws-disorder2 | ws-fake
TTL_MODE="ttl5"                 # ttl5 | autottl | custom | off
TTL_CUSTOM="5"
ACTIVE_STRATEGY=""

# ==============================================================================
# CORE HELPERS & SYSTEM STATE
# ==============================================================================
clear_screen() {
    printf "\033[2J\033[H"
}

ask_input() {
    local _val=""
    if [ -r /dev/tty ]; then
        IFS= read -r _val </dev/tty || true
    else
        IFS= read -r _val || true
    fi
    _val=$(printf '%s' "$_val" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    eval "$1=\"\$_val\""
}

is_yes() {
    case "${1:-}" in
        y|Y|yes|YES|д|Д|да|ДА) return 0 ;;
        *) return 1 ;;
    esac
}

is_no() {
    case "${1:-}" in
        n|N|no|NO|н|Н|нет|НЕТ) return 0 ;;
        *) return 1 ;;
    esac
}

pause() {
    printf "\n${C_GRAY}Нажмите Enter для продолжения...${C_RESET}"
    ask_input _dummy
}

overlay_free_kb() {
    local kb
    kb=$(df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}')
    [ -n "$kb" ] && echo "$kb" || echo "99999"
}

is_low_flash() {
    [ "$(overlay_free_kb)" -lt 3072 ] 2>/dev/null
}

strat_dir() {
    local d="$STRAT_CACHE_FLASH"
    is_low_flash && d="$STRAT_CACHE_RAM"
    mkdir -p "$d"
    echo "$d"
}

ipset_loaded_path() {
    if is_low_flash; then
        echo "${CACHE_DIR}/ipset-all.loaded.txt"
    else
        echo "${Z2_LISTS}/ipset-all.loaded.txt"
    fi
}

init_dirs() {
    mkdir -p "$STATE_DIR" "$CACHE_DIR"
    is_low_flash || mkdir -p "$BACKUP_DIR"
    [ -d "$Z2_DIR" ] && mkdir -p "$Z2_LUA" "$Z2_FAKE" "$Z2_IPSET" "$Z2_LISTS"
}

load_settings() {
    AUTO_TTL5=""
    if [ -f "$STATE_CFG" ]; then
        # shellcheck disable=SC1090
        . "$STATE_CFG"
    fi
    if [ -n "${AUTO_TTL5:-}" ] && ! grep -q '^TTL_MODE=' "$STATE_CFG" 2>/dev/null; then
        if [ "$AUTO_TTL5" = "1" ]; then TTL_MODE="ttl5"; else TTL_MODE="off"; fi
    fi
}

save_settings() {
    mkdir -p "$STATE_DIR"
    cat > "$STATE_CFG" <<EOF
GAME_FILTER_MODE='${GAME_FILTER_MODE}'
GAME_TCP_RANGE='${GAME_TCP_RANGE}'
GAME_UDP_RANGE='${GAME_UDP_RANGE}'
GAME_UDP_STRATEGY='${GAME_UDP_STRATEGY}'
IPSET_MODE='${IPSET_MODE}'
YOUTUBE_WS_MODE='${YOUTUBE_WS_MODE}'
TTL_MODE='${TTL_MODE}'
TTL_CUSTOM='${TTL_CUSTOM}'
ACTIVE_STRATEGY='${ACTIVE_STRATEGY}'
EOF
}

pkg_mgr() {
    if command -v apk >/dev/null 2>&1; then
        echo "apk"
    elif command -v opkg >/dev/null 2>&1; then
        echo "opkg"
    else
        echo "unknown"
    fi
}

get_arch() {
    local arch=""
    if [ -f /etc/openwrt_release ]; then
        arch=$(sed -n "s/^DISTRIB_ARCH=['\"]\([^'\"]*\)['\"].*/\1/p" /etc/openwrt_release | head -n 1)
    fi
    [ -z "$arch" ] && arch=$(uname -m)
    echo "$arch"
}

is_zapret2_installed() {
    [ -x "${Z2_DIR}/nfq2/nfqws2" ] && [ -f /etc/init.d/zapret2 ]
}

get_zapret2_version() {
    local pm ver=""
    pm=$(pkg_mgr)
    if [ "$pm" = "apk" ]; then
        ver=$(apk list -I zapret2 2>/dev/null | head -n 1 | awk '{print $1}')
    elif command -v opkg >/dev/null 2>&1; then
        ver=$(opkg list-installed zapret2 2>/dev/null | head -n 1)
    fi
    [ -n "$ver" ] && echo "$ver" || echo "установлен"
}

is_zapret2_running() {
    ps | grep -v grep | grep -q "nfqws2"
}

get_current_strategy() {
    if [ -n "$ACTIVE_STRATEGY" ]; then
        echo "$ACTIVE_STRATEGY"
        return
    fi
    if [ -f "$Z2_UCI" ]; then
        local c
        c=$(sed -n 's/^--comment=//p' "$Z2_UCI" | head -n 1)
        [ -n "$c" ] && echo "$c" && return
    fi
    echo "не задана"
}

get_flowoffload_status() {
    local zf fw_sw fw_hw
    zf=$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo "none")
    fw_sw=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "0")
    fw_hw=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "0")
    echo "zapret2=${zf}, fw4=${fw_sw}/${fw_hw}"
}

get_debug_log_enabled() {
    uci -q get zapret2.config.DAEMON_LOG_ENABLE 2>/dev/null || echo "0"
}

get_ttl_label() {
    case "$TTL_MODE" in
        autottl) echo "autottl(-2,3-20)" ;;
        ttl5)    echo "ip_ttl=5" ;;
        custom)  echo "ip_ttl=${TTL_CUSTOM}" ;;
        off)     echo "off (чистый Flowseal)" ;;
        *)       echo "$TTL_MODE" ;;
    esac
}

http_get() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 --max-time 90 -H "User-Agent: z2flow-openwrt" -o "$out" "$url"
    else
        wget -q -T 45 -O "$out" "$url"
    fi
}

http_stream() {
    local url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 --max-time 90 -H "User-Agent: z2flow-openwrt" "$url"
    else
        wget -q -T 45 -O - "$url"
    fi
}

url_encode_name() {
    printf "%s" "$1" | sed -e 's/ /%20/g' -e 's/(/%28/g' -e 's/)/%29/g'
}

resolve_ipv4() {
    local host="$1" server="${2:-}" ip="" out
    if [ -n "$server" ]; then
        out=$(nslookup "$host" "$server" 2>/dev/null || true)
    else
        out=$(nslookup "$host" 2>/dev/null || true)
    fi
    ip=$(printf "%s\n" "$out" | awk '
        /^Name:/ { in_ans = 1; next }
        in_ans && /^Address/ {
            for (i = 2; i <= NF; i++) {
                if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }
            }
        }
    ')
    if [ -z "$ip" ]; then
        ip=$(printf "%s\n" "$out" | sed -n 's/^Address[0-9 ]*:[[:space:]]*\([0-9][0-9.]*\)$/\1/p' | grep -v '^127\.' | head -n 1)
    fi
    echo "$ip"
}

restore_zapret2_uci() {
    local saved_uci="$1" was_running="${2:-1}"
    if [ -f "$saved_uci" ]; then
        cp -f "$saved_uci" "$Z2_UCI"
        rm -f "$saved_uci"
        /opt/zapret2/sync_config.sh >/dev/null 2>&1 || true
    fi
    if [ "$was_running" = "1" ]; then
        /etc/init.d/zapret2 restart >/dev/null 2>&1 || true
    else
        /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    fi
}

apply_flow_offloading() {
    local mode="$1" do_restart="${2:-1}"
    uci set firewall.@defaults[0].flow_offloading='0'
    uci set firewall.@defaults[0].flow_offloading_hw='0'
    uci commit firewall
    /etc/init.d/firewall reload >/dev/null 2>&1 || true

    if is_zapret2_installed; then
        uci set zapret2.config.FLOWOFFLOAD="$mode"
        uci commit zapret2
        if [ "$do_restart" = "1" ]; then
            /opt/zapret2/sync_config.sh >/dev/null 2>&1 || true
            /etc/init.d/zapret2 restart >/dev/null 2>&1 || true
        fi
    fi
}

require_zapret2_installed() {
    is_zapret2_installed && return 0
    printf "${C_YELLOW}[!] Пакет zapret2 ещё не установлен.${C_RESET}\n"
    printf "Установить последнюю версию 1andrevich/zapret2-openwrt сейчас? [Y/n]: "
    local yn=""
    ask_input yn
    is_no "$yn" && return 1
    install_zapret2_latest
}

get_latest_zapret2_tag() {
    local eff_url tag=""
    if command -v curl >/dev/null 2>&1; then
        eff_url=$(curl -fsSLI --connect-timeout 8 --max-time 15 -o /dev/null -w '%{url_effective}' "$ZAPRET2_LATEST_URL" 2>/dev/null || true)
        tag=$(printf "%s" "$eff_url" | sed -n 's|.*/releases/tag/\([^/?#]*\).*|\1|p' | head -n 1)
    fi
    if [ -z "$tag" ]; then
        local tag_json="${CACHE_DIR}/z2_release.json"
        if http_get "$ZAPRET2_API" "$tag_json" 2>/dev/null; then
            tag=$(tr ',' '\n' < "$tag_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
        fi
    fi
    echo "$tag"
}

# ==============================================================================
# CONFLICT & HEALTH DIAGNOSTICS
# ==============================================================================
check_fakeip_conflict() {
    local ip1 ip2
    ip1=$(resolve_ipv4 "www.youtube.com" "127.0.0.1")
    ip2=$(resolve_ipv4 "discord.com" "127.0.0.1")
    printf "%s %s" "$ip1" "$ip2" | grep -qE '198\.1[89]\.'
}

print_quick_warnings() {
    local fw_sw fw_hw
    fw_sw=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "0")
    fw_hw=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "0")
    if [ "$fw_sw" = "1" ] || [ "$fw_hw" = "1" ]; then
        printf "  ${C_YELLOW}[!] ВНИМАНИЕ: В fw4 включён глобальный Flow Offloading — отключите в «Настройки -> Flow Offloading»!${C_RESET}\n"
    fi
    if check_fakeip_conflict; then
        printf "  ${C_YELLOW}[!] ВНИМАНИЕ: YouTube/Discord резолвятся в FakeIP (198.18.x.x)! Трафик перехватывает VPN/TProxy.${C_RESET}\n"
    fi
    if is_low_flash; then
        printf "  ${C_YELLOW}[!] Мало места в /overlay (%s КБ свободно) — тяжёлый кэш перенесён в /tmp (RAM).${C_RESET}\n" "$(overlay_free_kb)"
    fi
}

run_diagnostics() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== ДИАГНОСТИКА РОУТЕРА И СОВМЕСТИМОСТИ ===${C_RESET}\n\n"

    printf "${C_BOLD}1. Система и память:${C_RESET}\n"
    printf "   Архитектура: %s | Пакеты: %s\n" "$(get_arch)" "$(pkg_mgr)"
    printf "   Свободно в /overlay: %s КБ | в /tmp (RAM): %s КБ\n" \
        "$(overlay_free_kb)" "$(df -k /tmp 2>/dev/null | awk 'NR==2 {print $4}')"

    printf "\n${C_BOLD}2. Служба zapret2 и nftables:${C_RESET}\n"
    if is_zapret2_installed; then
        printf "   Пакет: ${C_GREEN}%s${C_RESET}\n" "$(get_zapret2_version)"
        if is_zapret2_running; then
            printf "   Процесс nfqws2: ${C_GREEN}ЗАПУЩЕН${C_RESET}\n"
        else
            printf "   Процесс nfqws2: ${C_RED}НЕ ЗАПУЩЕН${C_RESET}\n"
        fi
        if nft list table inet zapret2 >/dev/null 2>&1; then
            printf "   Таблица inet zapret2: ${C_GREEN}АКТИВНА${C_RESET}\n"
            if nft list table inet zapret2 2>/dev/null | grep -q "flowtable ft"; then
                printf "   Flowtable ft (zapret2): ${C_GREEN}АКТИВЕН${C_RESET}\n"
            else
                printf "   Flowtable ft (zapret2): ${C_GRAY}выключен${C_RESET}\n"
            fi
        else
            printf "   Таблица inet zapret2: ${C_RED}ОТСУТСТВУЕТ${C_RESET}\n"
        fi
        if [ "$(get_debug_log_enabled)" = "1" ]; then
            printf "   Debug-лог nfqws2: ${C_YELLOW}ВКЛЮЧЁН (%s)${C_RESET}\n" "$Z2_DBG_LOG"
        else
            printf "   Debug-лог nfqws2: ${C_GRAY}выключен (экономия RAM/CPU)${C_RESET}\n"
        fi
    else
        printf "   zapret2: ${C_RED}НЕ УСТАНОВЛЕН${C_RESET}\n"
    fi

    local fw_sw fw_hw
    fw_sw=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "0")
    fw_hw=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "0")
    printf "\n${C_BOLD}3. Проверка Flow Offloading:${C_RESET}\n"
    if [ "$fw_sw" = "0" ] && [ "$fw_hw" = "0" ]; then
        printf "   Глобальный fw4 offload: ${C_GREEN}Выключен (0/0) — отлично${C_RESET}\n"
    else
        printf "   Глобальный fw4 offload: ${C_RED}ВКЛЮЧЁН (%s/%s) — КОНФЛИКТ! Исправьте в «Настройки -> Flow Offloading»${C_RESET}\n" "$fw_sw" "$fw_hw"
    fi
    printf "   Внутренний zapret2 FLOWOFFLOAD: ${C_CYAN}%s${C_RESET}\n" "$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo none)"

    printf "\n${C_BOLD}4. Проверка перехвата трафика (FakeIP / VPN / Конфликты):${C_RESET}\n"
    if check_fakeip_conflict; then
        printf "   DNS YouTube/Discord: ${C_RED}FAKE-IP (198.18.x.x)!${C_RESET}\n"
        printf "   ${C_YELLOW}Отключите списки YouTube/Discord в VPN/TProxy-клиенте, иначе трафик идёт мимо zapret2.${C_RESET}\n"
    else
        printf "   DNS YouTube/Discord: ${C_GREEN}Реальные IP (FakeIP не мешает)${C_RESET}\n"
    fi

    local rivals="" p
    for p in nfqws tpws byedpi ciadpi sing-box tachyon-core xray mihomo; do
        if ps | grep -v grep | grep -v nfqws2 | grep -qw "$p"; then
            rivals="${rivals}${p} "
        fi
    done
    if [ -n "$rivals" ]; then
        printf "   Параллельные сетевые демоны: ${C_CYAN}%s${C_RESET}\n" "$rivals"
    else
        printf "   Параллельные сетевые демоны: нет\n"
    fi
}

# ==============================================================================
# INSTALL / REMOVE zapret2
# ==============================================================================
install_zapret2_latest() {
    local pm arch ext tag z2_pkg luci_pkg url_base
    pm=$(pkg_mgr)
    arch=$(get_arch)
    [ "$pm" = "apk" ] && ext="apk" || ext="ipk"

    if [ "$(overlay_free_kb)" -lt 1500 ] 2>/dev/null; then
        printf "${C_RED}[!] Критически мало места в /overlay (%s КБ). Освободите минимум 1.5 МБ.${C_RESET}\n" "$(overlay_free_kb)"
        return 1
    fi

    printf "${C_CYAN}[*] Проверяю последний релиз 1andrevich/zapret2-openwrt...${C_RESET}\n"
    tag=$(get_latest_zapret2_tag)
    if [ -z "$tag" ]; then
        printf "${C_RED}[!] Не удалось определить версию последнего релиза с GitHub.${C_RESET}\n"
        return 1
    fi
    printf "${C_GREEN}[+] Версия: %s (архитектура: %s, формат: .%s)${C_RESET}\n" "$tag" "$arch" "$ext"

    z2_pkg="zapret2_${arch}.${ext}"
    luci_pkg="luci-app-zapret2.${ext}"
    url_base="https://github.com/1andrevich/zapret2-openwrt/releases/download/${tag}"

    printf "${C_CYAN}[*] Скачиваю %s в /tmp...${C_RESET}\n" "$z2_pkg"
    if ! http_get "${url_base}/${z2_pkg}" "/tmp/${z2_pkg}"; then
        printf "${C_RED}[!] Ошибка скачивания %s (проверьте архитектуру %s).${C_RESET}\n" "$z2_pkg" "$arch"
        return 1
    fi
    printf "${C_CYAN}[*] Скачиваю %s...${C_RESET}\n" "$luci_pkg"
    http_get "${url_base}/${luci_pkg}" "/tmp/${luci_pkg}" || true

    printf "${C_CYAN}[*] Устанавливаю пакеты...${C_RESET}\n"
    if [ "$pm" = "apk" ]; then
        apk add --allow-untrusted "/tmp/${z2_pkg}" "/tmp/${luci_pkg}" || apk add --allow-untrusted "/tmp/${z2_pkg}"
    else
        opkg update >/dev/null 2>&1 || true
        opkg install "/tmp/${z2_pkg}" "/tmp/${luci_pkg}" || opkg install "/tmp/${z2_pkg}"
    fi
    rm -f "/tmp/${z2_pkg}" "/tmp/${luci_pkg}"

    if is_zapret2_installed; then
        init_dirs
        printf "${C_GREEN}[OK] zapret2 %s успешно установлен!${C_RESET}\n" "$tag"
    else
        printf "${C_RED}[!] Установка не завершилась успешно.${C_RESET}\n"
        return 1
    fi
}

remove_zapret2() {
    local pm
    pm=$(pkg_mgr)
    printf "${C_YELLOW}[*] Останавливаю и удаляю zapret2...${C_RESET}\n"
    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 disable >/dev/null 2>&1 || true
    if [ "$pm" = "apk" ]; then
        apk del luci-app-zapret2 zapret2 2>&1 || true
    else
        opkg remove luci-app-zapret2 zapret2 2>&1 || true
    fi
    ACTIVE_STRATEGY=""
    save_settings
    printf "${C_GREEN}[OK] zapret2 удалён.${C_RESET}\n"
}

menu_install_remove_zapret2() {
    clear_screen
    local pm arch
    pm=$(pkg_mgr)
    arch=$(get_arch)
    if is_zapret2_installed; then
        printf "${C_GREEN}zapret2 установлен:${C_RESET} %s (arch: %s, pkg: %s)\n\n" "$(get_zapret2_version)" "$arch" "$pm"
        echo "  1. Обновить / Переустановить последнюю версию с GitHub"
        echo "  2. Удалить zapret2 и luci-app-zapret2"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) clear_screen; install_zapret2_latest; pause ;;
            2) clear_screen; remove_zapret2; pause ;;
        esac
    else
        printf "${C_YELLOW}zapret2 НЕ установлен.${C_RESET} (arch: %s, pkg: %s)\n" "$arch" "$pm"
        printf "Установить последнюю версию 1andrevich/zapret2-openwrt? [Y/n]: "
        local yn=""
        ask_input yn
        if ! is_no "$yn"; then
            clear_screen
            install_zapret2_latest
            pause
        fi
    fi
}

# ==============================================================================
# USER LISTS, CONFLICT RESOLUTION & TARBALL SYNC
# ==============================================================================
migrate_legacy_user_list() {
    # $1 = legacy_path, $2 = new_path, $3 = placeholder
    local old_f="$1" new_f="$2" ph="$3"
    if [ ! -e "$new_f" ]; then
        if [ -f "$old_f" ]; then
            awk -v ph="$ph" '
                { gsub(/\r/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "") }
                $0 == "" || $0 ~ /^#/ || $0 == ph { next }
                { print }
            ' "$old_f" > "$new_f"
        else
            : > "$new_f"
        fi
    fi
}

ensure_user_lists() {
    mkdir -p "$Z2_IPSET" "$Z2_LISTS"
    migrate_legacy_user_list "${Z2_LISTS}/list-general-user.txt"  "$USER_HOSTS_FILE"      "domain.example.abc"
    migrate_legacy_user_list "${Z2_LISTS}/list-exclude-user.txt"  "$USER_HOSTS_EXCL_FILE" "domain.example.abc"
    migrate_legacy_user_list "${Z2_LISTS}/ipset-general-user.txt" "$USER_IP_FILE"         "203.0.113.113/32"
    migrate_legacy_user_list "${Z2_LISTS}/ipset-exclude-user.txt" "$USER_IP_EXCL_FILE"    "203.0.113.113/32"
}

list_has_real_entries() {
    # $1 = file, $2 = placeholder
    local file="$1" ph="$2"
    [ -f "$file" ] || return 1
    awk -v ph="$ph" '
        /^[ \t]*$/ || /^[ \t]*#/ { next }
        $0 == ph { next }
        { found = 1; exit }
        END { exit(found ? 0 : 1) }
    ' "$file"
}

apply_ipset_mode_file() {
    mkdir -p "$Z2_LISTS"
    local loaded_ipset
    loaded_ipset=$(ipset_loaded_path)
    case "$IPSET_MODE" in
        any)
            : > "${Z2_LISTS}/ipset-all.txt"
            ;;
        none)
            printf "203.0.113.113/32\n" > "${Z2_LISTS}/ipset-all.txt"
            ;;
        loaded)
            if [ -s "$loaded_ipset" ]; then
                cp -f "$loaded_ipset" "${Z2_LISTS}/ipset-all.txt"
            else
                : > "${Z2_LISTS}/ipset-all.txt"
            fi
            ;;
    esac
}

build_sorted_strategy_list() {
    local sdir list_file="${CACHE_DIR}/strategies.list"
    sdir=$(strat_dir)
    mkdir -p "$CACHE_DIR"

    ls -1 "$sdir" 2>/dev/null | grep -E '^(custom|general).*\.bat$' | awk '
    {
        name = $0
        key = name
        sub(/\.bat$/, "", key)
        if (name ~ /^custom/) {
            printf "0000_0000|%s\n", name
            next
        }
        if (key == "general") {
            printf "0001_0000|%s\n", name
            next
        }
        sub(/^general \(/, "", key)
        sub(/\)$/, "", key)
        if (key ~ /^ALT$/) {
            printf "0100_0001|%s\n", name
        } else if (key ~ /^ALT[0-9]+$/) {
            n = key; sub(/^ALT/, "", n)
            printf "0100_%04d|%s\n", n + 0, name
        } else if (key == "EXP") {
            printf "0200_0000|%s\n", name
        } else if (key ~ / ALT[0-9]+$/) {
            base = key; sub(/ ALT[0-9]+$/, "", base)
            n = key; sub(/^.* ALT/, "", n)
            printf "0300_%s_%04d|%s\n", base, n + 0, name
        } else if (key ~ / ALT$/) {
            base = key; sub(/ ALT$/, "", base)
            printf "0300_%s_0001|%s\n", base, name
        } else {
            printf "0300_%s_0000|%s\n", key, name
        }
    }
    ' | sort | cut -d'|' -f2 > "$list_file"
    [ -s "$list_file" ]
}

update_exclude_from_repo() {
    mkdir -p "$Z2_IPSET"
    local tmp_ex="${CACHE_DIR}/repo_exclude.txt"
    if http_get "$USER_EXCLUDE_URL" "$tmp_ex" 2>/dev/null && [ -s "$tmp_ex" ]; then
        tr -d '\r' < "$tmp_ex" | sed -e 's/^[[:space:]]*//;s/[[:space:]]*$//' -e '/^$/d' > "$USER_HOSTS_EXCL_FILE"
        rm -f "$tmp_ex"
        printf "  ${C_GREEN}OK${C_RESET} %s (%s строк) <- GitHub\n" "$USER_HOSTS_EXCL_FILE" "$(wc -l < "$USER_HOSTS_EXCL_FILE")"
        return 0
    fi
    rm -f "$tmp_ex"
    printf "  ${C_YELLOW}[!] Не удалось скачать %s${C_RESET}\n" "$USER_EXCLUDE_URL"
    return 1
}

update_flowseal_assets() {
    require_zapret2_installed || return 1
    init_dirs

    local tmp_extract="/tmp/z2flow_tar_$$"
    local sdir
    sdir=$(strat_dir)
    rm -rf "$tmp_extract"
    mkdir -p "$tmp_extract"

    cat > "${tmp_extract}/ex.txt" <<'EOF'
*/*.exe
*/*.dll
*/*.sys
*/*.ps1
*/utils/*
EOF

    printf "${C_CYAN}[*] Скачиваю архив Flowseal одним потоком (без лимитов GitHub API)...${C_RESET}\n"
    local ok_tar=0
    if http_stream "$FLOWSEAL_TARBALL" | tar -xzf - -C "$tmp_extract" -X "${tmp_extract}/ex.txt" 2>/dev/null; then
        ok_tar=1
    fi

    local src_root="" d
    for d in "${tmp_extract}"/zapret-discord-youtube-*; do
        [ -d "$d" ] && src_root="$d" && break
    done

    if [ "$ok_tar" != "1" ] || [ -z "$src_root" ]; then
        rm -rf "$tmp_extract"
        printf "${C_RED}[!] Ошибка загрузки архива Flowseal с codeload.github.com.${C_RESET}\n"
        return 1
    fi

    # Update general*.bat while preserving any user custom*.bat (such as custom (HYBRID BEST).bat)
    rm -f "${sdir}"/general*.bat 2>/dev/null || true
    local bat_count=0 bf
    for bf in "${src_root}"/general*.bat; do
        [ -f "$bf" ] || continue
        cp -f "$bf" "${sdir}/$(basename "$bf")"
        bat_count=$((bat_count + 1))
    done
    printf "  ${C_GREEN}OK${C_RESET} Стратегии .bat: %d шт.\n" "$bat_count"

    local lua_count=0 lf base_lf
    for lf in "${src_root}"/lua/*.lua; do
        [ -f "$lf" ] || continue
        base_lf=$(basename "$lf")
        case "$base_lf" in
            zapret-*.lua) continue ;;
            blobs.lua)
                tr -d '\r' < "$lf" | \
                    sed 's|local folders = { "", "bin/" }|local folders = { "/opt/zapret2/files/fake/flowseal/", "/opt/zapret2/files/fake/" }|' \
                    > "${Z2_LUA}/flowseal-blobs.lua"
                lua_count=$((lua_count + 1))
                ;;
            *)
                tr -d '\r' < "$lf" > "${Z2_LUA}/${base_lf}"
                lua_count=$((lua_count + 1))
                ;;
        esac
    done
    printf "  ${C_GREEN}OK${C_RESET} Lua-скрипты: %d шт.\n" "$lua_count"

    local bin_count=0 binf
    for binf in "${src_root}"/bin/*.bin; do
        [ -f "$binf" ] || continue
        cp -f "$binf" "${Z2_FAKE}/$(basename "$binf")"
        bin_count=$((bin_count + 1))
    done
    printf "  ${C_GREEN}OK${C_RESET} Фейковые .bin: %d шт.\n" "$bin_count"

    local lst
    for lst in list-general.txt list-google.txt ipset-exclude.txt; do
        if [ -f "${src_root}/lists/${lst}" ]; then
            tr -d '\r' < "${src_root}/lists/${lst}" > "${Z2_LISTS}/${lst}"
            printf "  ${C_GREEN}OK${C_RESET} lists/%s (%s строк)\n" "$lst" "$(wc -l < "${Z2_LISTS}/${lst}")"
        fi
    done

    # Prefer curated exclude list from z2flow GitHub repository -> /opt/zapret2/ipset/zapret-hosts-user-exclude.txt
    if ! update_exclude_from_repo; then
        if [ ! -s "$USER_HOSTS_EXCL_FILE" ] && [ -f "${src_root}/lists/list-exclude.txt" ]; then
            tr -d '\r' < "${src_root}/lists/list-exclude.txt" > "$USER_HOSTS_EXCL_FILE"
            printf "  ${C_YELLOW}FALLBACK${C_RESET} %s (%s строк) из Flowseal\n" "$USER_HOSTS_EXCL_FILE" "$(wc -l < "$USER_HOSTS_EXCL_FILE")"
        fi
    fi

    local loaded_ipset
    loaded_ipset=$(ipset_loaded_path)
    if [ -f "${src_root}/lists/ipset-all.txt" ]; then
        tr -d '\r' < "${src_root}/lists/ipset-all.txt" > "$loaded_ipset"
    fi

    rm -rf "$tmp_extract"

    ensure_user_lists
    build_sorted_strategy_list
    apply_ipset_mode_file

    printf "${C_GREEN}[OK] Все стратегии, листы, фейки и Lua-скрипты синхронизированы!${C_RESET}\n"
}

ensure_assets_present() {
    local sdir
    sdir=$(strat_dir)
    if [ ! -f "${Z2_LUA}/flowseal-blobs.lua" ] || \
       [ ! -f "${Z2_LUA}/wssize-retry.lua" ] || \
       [ ! -f "${Z2_LISTS}/list-general.txt" ] || \
       [ ! -f "${Z2_FAKE}/ACTIVE_DISCORD_UDP.bin" ] || \
       ! ls "${sdir}"/general*.bat >/dev/null 2>&1
    then
        printf "${C_YELLOW}[*] Файлы и стратегии Flowseal ещё не синхронизированы — загружаю...${C_RESET}\n"
        update_flowseal_assets || return 1
    fi
    ensure_user_lists
    build_sorted_strategy_list
}

silent_reapply_zapret2() {
    save_settings
    apply_ipset_mode_file
    is_zapret2_installed || return 0

    local sdir
    sdir=$(strat_dir)
    if [ -n "$ACTIVE_STRATEGY" ] && [ -s "${sdir}/${ACTIVE_STRATEGY}" ]; then
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
    else
        /opt/zapret2/sync_config.sh >/dev/null 2>&1 || true
        /etc/init.d/zapret2 restart >/dev/null 2>&1 || true
    fi
}

# ==============================================================================
# CONVERT .BAT -> OPENWRT ZAPRET2 & APPLY (WITH USER PRIORITY & EXCLUSIONS)
# ==============================================================================
convert_and_apply_bat() {
    local strat_name="$1"
    local quiet="${2:-0}"
    local sdir bat_file out_opt
    sdir=$(strat_dir)
    bat_file="${sdir}/${strat_name}"
    out_opt="${CACHE_DIR}/converted_opt.txt"

    if [ ! -s "$bat_file" ]; then
        case "$strat_name" in
            custom*)
                [ "$quiet" = "0" ] && printf "${C_RED}[!] Гибридная стратегия ещё не собрана.${C_RESET}\n"
                return 1
                ;;
        esac
        local enc_name
        enc_name=$(url_encode_name "$strat_name")
        if ! http_get "${FLOWSEAL_RAW}/${enc_name}" "$bat_file"; then
            [ "$quiet" = "0" ] && printf "${C_RED}[!] Не удалось найти или скачать %s${C_RESET}\n" "$strat_name"
            return 1
        fi
    fi

    ensure_user_lists
    apply_ipset_mode_file

    local has_user_dom=0 has_user_ip=0
    list_has_real_entries "$USER_HOSTS_FILE" "domain.example.abc" && has_user_dom=1
    list_has_real_entries "$USER_IP_FILE" "203.0.113.113/32" && has_user_ip=1

    local gf_tcp="12" gf_udp="12" ports_tcp="80,443,2053,2083,2087,2096,8443" ports_udp="443,19294-19344,50000-50100"
    case "$GAME_FILTER_MODE" in
        all)
            gf_tcp="$GAME_TCP_RANGE"; gf_udp="$GAME_UDP_RANGE"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
        tcp)
            gf_tcp="$GAME_TCP_RANGE"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ;;
        udp)
            gf_udp="$GAME_UDP_RANGE"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
    esac

    local yws_opts="" yws_profile="" yws_extra_init="" yws_fixer="--lua-desync=wssize_fixer:wsize=1:scale=1"
    if ! grep -q "wssize_fixer" "${Z2_LUA}/wssize-retry.lua" 2>/dev/null && [ -f "${Z2_LUA}/wssize-compensate.lua" ]; then
        yws_extra_init="--lua-init=@${Z2_LUA}/wssize-compensate.lua
"
        yws_fixer="--in-range=-s1
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1"
    fi

    local u_excl="--hostlist-exclude=${USER_HOSTS_EXCL_FILE}
--ipset-exclude=${USER_IP_EXCL_FILE}"

    case "$YOUTUBE_WS_MODE" in
        hostfakesplit)
            # Dedicated *.googlevideo.com PAWS profile (works on 3-hop local GGC + remote CDN) while preserving .bat Youtube block
            yws_profile="--name=Googlevideo_HFS
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--new"
            ;;
        ws-disorder|ws-disorder2|ws-fake)
            local ws_tail="" ws_blob=""
            case "$YOUTUBE_WS_MODE" in
                ws-disorder)
                    ws_tail="--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero"
                    ;;
                ws-disorder2)
                    ws_tail="--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero"
                    ;;
                ws-fake)
                    ws_blob="--blob=gz:0x00000000
"
                    ws_tail="--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5
--lua-desync=multidisorder:pos=1,midsld:ip_id=zero"
                    ;;
            esac
            yws_opts="--ipcache-hostname=1
${ws_blob}${yws_extra_init}--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=all
--lua-desync=wssize_first_retry
${yws_fixer}
--payload=tls_client_hello
${ws_tail}
--new"
            ;;
    esac

    local safe_comment
    safe_comment=$(printf "Flowseal_%s" "$strat_name" | sed -e 's/\.bat$//' -e 's/[^A-Za-z0-9_.-]/_/g')

    awk \
        -v comment="$safe_comment" \
        -v z2_lists="${Z2_LISTS}/" \
        -v u_hosts="$USER_HOSTS_FILE" \
        -v u_hosts_excl="$USER_HOSTS_EXCL_FILE" \
        -v u_ip="$USER_IP_FILE" \
        -v u_ip_excl="$USER_IP_EXCL_FILE" \
        -v z2_fake="${Z2_FAKE}/" \
        -v z2_lua="${Z2_LUA}/" \
        -v gf_tcp="$gf_tcp" \
        -v gf_udp="$gf_udp" \
        -v game_udp_strat="${GAME_UDP_STRATEGY:-stun_d2}" \
        -v ipset_mode="$IPSET_MODE" \
        -v yws_mode="$YOUTUBE_WS_MODE" \
        -v yws_opts="$yws_opts" \
        -v yws_profile="$yws_profile" \
        -v ttl_mode="$TTL_MODE" \
        -v ttl_custom="$TTL_CUSTOM" \
        -v has_user_dom="$has_user_dom" \
        -v has_user_ip="$has_user_ip" \
    '
    function emit_line(ln,    n, i, parts, tok) {
        n = split(ln, parts, /[ \t]+/)
        for (i = 1; i <= n; i++) {
            tok = parts[i]
            if (tok == "") continue
            if (tok == "--hostlist-exclude=" u_hosts_excl || tok == "--ipset-exclude=" u_ip_excl) {
                if (seen_excl[tok]++) continue
            }
            print tok
        }
    }
    function reset_profile_state() {
        proto = "tcp"
        cur_name = ""
        delete seen_excl
    }
    function flush_buffered_domain_tls(    j) {
        # Emit high-priority User_Bypass profiles BEFORE Domain_TLS so user entries in zapret-hosts-user.txt
        # override zone exclusions (e.g. "ru") in zapret-hosts-user-exclude.txt; z2flow --add-exclude automatically
        # removes exact conflicts from zapret-hosts-user.txt.
        if (has_user_dom == 1 && dtls_desync_n > 0) {
            print "--name=User_Bypass_Domains"
            print "--filter-tcp=80,443"
            print "--hostlist=" u_hosts
            print "--ipset-exclude=" z2_lists "ipset-exclude.txt"
            print "--ipset-exclude=" u_ip_excl
            for (j = 1; j <= dtls_desync_n; j++) print dtls_desync[j]
            print "--new"
        }
        if (has_user_ip == 1 && dtls_desync_n > 0) {
            print "--name=User_Bypass_IPs"
            print "--filter-tcp=80,443,8443"
            print "--ipset=" u_ip
            print "--hostlist-exclude=" u_hosts_excl
            print "--ipset-exclude=" z2_lists "ipset-exclude.txt"
            print "--ipset-exclude=" u_ip_excl
            for (j = 1; j <= dtls_desync_n; j++) print dtls_desync[j]
            print "--new"
        }
        for (j = 1; j <= dtls_all_n; j++) print dtls_all[j]
        dtls_all_n = 0
        dtls_desync_n = 0
        in_dtls = 0
    }
    BEGIN {
        started = 0
        proto = "tcp"
        skip_mode = ""
        cur_name = ""
        in_dtls = 0
        dtls_all_n = 0
        dtls_desync_n = 0
        print "--comment=" comment
        if (yws_opts != "") print yws_opts
    }
    {
        gsub(/\r/, "")
        if (!started) {
            if ($0 ~ /winws2\.exe/) started = 1
            next
        }
        sub(/^[ \t]+/, "")
        sub(/[ \t]*\^[ \t]*$/, "")
        sub(/[ \t]+$/, "")
        if ($0 == "") next

        if (skip_mode != "") {
            if ($0 == "--new") {
                if (skip_mode == "emit_new") print "--new"
                skip_mode = ""
                reset_profile_state()
            }
            next
        }

        if ($0 == "%YoutubeWSProfile%") {
            if (yws_profile != "") print yws_profile
            reset_profile_state()
            next
        }

        gsub(/%LISTS%list-general-user\.txt/, u_hosts)
        gsub(/%LISTS%list-exclude-user\.txt/, u_hosts_excl)
        gsub(/%LISTS%list-exclude\.txt/, u_hosts_excl)
        gsub(/%LISTS%ipset-general-user\.txt/, u_ip)
        gsub(/%LISTS%ipset-exclude-user\.txt/, u_ip_excl)
        gsub(/%LISTS%/, z2_lists)
        gsub(/%BIN%/, z2_fake)
        gsub(/%LUA%/, z2_lua)
        gsub(/%GameFilterTCP%/, gf_tcp)
        gsub(/%GameFilterUDP%/, gf_udp)

        if ($0 ~ /zapret-lib\.lua/ || $0 ~ /zapret-antidpi\.lua/ || $0 ~ /zapret-auto\.lua/) next

        if ($0 ~ /blobs\.lua/) {
            print "--lua-init=@" z2_lua "flowseal-blobs.lua"
            next
        }

        if ($0 ~ /^--new$/) {
            if (in_dtls) flush_buffered_domain_tls()
            reset_profile_state()
            print "--new"
            next
        }

        if ($0 ~ /^--filter-udp=/ || $0 ~ /^--filter-l7=.*(quic|discord|stun|wireguard|dht)/ || $0 ~ /^--payload=.*(quic|discord|stun)/) proto = "udp"
        if ($0 ~ /^--filter-tcp=/ || $0 ~ /^--filter-l7=.*(tls|http)/ || $0 ~ /^--payload=.*(tls_client_hello|http_req)/) proto = "tcp"

        if ($0 ~ /^--name="/) {
            if (in_dtls) flush_buffered_domain_tls()
            name = $0
            sub(/^--name="/, "", name)
            sub(/"$/, "", name)
            gsub(/[^A-Za-z0-9_.-]/, "_", name)
            cur_name = name

            if (name == "Googlevideo" && yws_profile != "") {
                skip_mode = "swallow_new"
                next
            }

            if (name == "GameFilter_UDP" && game_udp_strat == "stun_d2") {
                skip_mode = "emit_new"
                print "--name=GameFilter_UDP"
                print "--filter-udp=" gf_udp
                print "--import=i"
                print "--out-range=-d2"
                print "--payload=all"
                if (ttl_mode == "custom") {
                    print "--lua-desync=fake:blob=stun:ip_ttl=" ttl_custom ":repeats=6:payload=all"
                } else if (ttl_mode == "off") {
                    print "--lua-desync=fake:blob=stun:repeats=6:payload=all"
                } else {
                    print "--lua-desync=fake:blob=stun:ip_ttl=5:repeats=6:payload=all"
                }
                next
            }

            if (name == "Domain_TLS" && (has_user_dom == 1 || has_user_ip == 1)) {
                in_dtls = 1
                dtls_all[++dtls_all_n] = "--name=Domain_TLS"
                next
            }

            print "--name=" name
            # Ensure Youtube and Discord_Media also respect user exclusions
            if (name == "Youtube" || name == "Discord_Media") {
                print "--hostlist-exclude=" u_hosts_excl
                print "--ipset-exclude=" u_ip_excl
                seen_excl["--hostlist-exclude=" u_hosts_excl] = 1
                seen_excl["--ipset-exclude=" u_ip_excl] = 1
            }
            next
        }

        if ($0 ~ /^--lua-init="[^@]/) {
            sub(/^--lua-init="/, "--lua-init=")
            sub(/"$/, "")
            print $0
            next
        }

        gsub(/"/, "")

        if (ipset_mode == "any" && $0 ~ /^--ipset=.*ipset-all\.txt$/) next

        # Ensure Youtube hostfakesplit has repeats=4 for rock-solid reliability on YouTube API
        if (cur_name == "Youtube" && yws_mode == "hostfakesplit" && $0 ~ /^--lua-desync=hostfakesplit:/ && $0 !~ /repeats=/) {
            $0 = $0 ":repeats=4"
        }

        if ($0 ~ /^--lua-desync=fake:/ && $0 !~ /ip_ttl=/ && $0 !~ /ip_autottl=/) {
            if (ttl_mode == "ttl5") {
                $0 = $0 ":ip_ttl=5"
            } else if (ttl_mode == "custom") {
                $0 = $0 ":ip_ttl=" ttl_custom
            } else if (ttl_mode == "autottl") {
                if (proto == "udp") {
                    $0 = $0 ":ip_ttl=" ttl_custom
                } else {
                    $0 = $0 ":ip_autottl=-2,3-20"
                }
            }
        }

        if (in_dtls) {
            n = split($0, parts, /[ \t]+/)
            for (i = 1; i <= n; i++) {
                if (parts[i] != "") {
                    dtls_all[++dtls_all_n] = parts[i]
                    if (parts[i] ~ /^--(out-range|in-range|payload|lua-desync)=/) {
                        dtls_desync[++dtls_desync_n] = parts[i]
                    }
                }
            }
            next
        }

        emit_line($0)
    }
    END {
        if (in_dtls) flush_buffered_domain_tls()
    }
    ' "$bat_file" > "$out_opt"

    if [ ! -s "$out_opt" ]; then
        [ "$quiet" = "0" ] && printf "${C_RED}[!] Ошибка конвертации %s${C_RESET}\n" "$strat_name"
        return 1
    fi

    sed '$ { /^--new$/d; }' "$out_opt" > "${out_opt}.clean" && mv -f "${out_opt}.clean" "$out_opt"

    local cur_offload cur_dbg cur_dbg_max cur_dbg_file
    cur_offload=$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo "hardware")
    cur_dbg=$(get_debug_log_enabled)
    cur_dbg_max=$(uci -q get zapret2.config.DAEMON_LOG_SIZE_MAX 2>/dev/null || echo "2000")
    cur_dbg_file=$(uci -q get zapret2.config.DAEMON_LOG_FILE 2>/dev/null || echo "/tmp/zapret2+<DAEMON_NAME>+<DAEMON_IDNUM>+<DAEMON_CFGNAME>.log")

    {
        cat <<EOF

config main 'config'
	option run_on_boot '1'
	option FWTYPE 'nftables'
	option POSTNAT '1'
	option FLOWOFFLOAD '${cur_offload}'
	option INIT_APPLY_FW '1'
	option DISABLE_IPV4 '0'
	option DISABLE_IPV6 '1'
	option FILTER_TTL_EXPIRED_ICMP '1'
	option MODE_FILTER 'none'
	option DISABLE_CUSTOM '1'
	option WS_USER 'daemon'
	option DAEMON_LOG_ENABLE '${cur_dbg}'
	option DAEMON_LOG_SIZE_MAX '${cur_dbg_max}'
	option DAEMON_LOG_FILE '${cur_dbg_file}'
	option AUTOHOSTLIST_INCOMING_MAXSEQ '4096'
	option AUTOHOSTLIST_RETRANS_MAXSEQ '32768'
	option AUTOHOSTLIST_RETRANS_RESET '1'
	option AUTOHOSTLIST_RETRANS_THRESHOLD '3'
	option AUTOHOSTLIST_FAIL_THRESHOLD '3'
	option AUTOHOSTLIST_FAIL_TIME '60'
	option AUTOHOSTLIST_UDP_IN '1'
	option AUTOHOSTLIST_UDP_OUT '4'
	option AUTOHOSTLIST_DEBUGLOG '0'
	option NFQWS2_ENABLE '1'
	option DESYNC_MARK '0x40000000'
	option DESYNC_MARK_POSTNAT '0x20000000'
	option FILTER_MARK '	'
	option NFQWS2_PORTS_TCP '${ports_tcp}'
	option NFQWS2_PORTS_UDP '${ports_udp}'
	option NFQWS2_TCP_PKT_OUT '20'
	option NFQWS2_TCP_PKT_IN '10'
	option NFQWS2_UDP_PKT_OUT '5'
	option NFQWS2_UDP_PKT_IN '3'
	option NFQWS2_PORTS_TCP_KEEPALIVE '0'
	option NFQWS2_PORTS_UDP_KEEPALIVE '0'
	option NFQWS2_OPT '
EOF
        [ "$cur_dbg" = "1" ] && printf -- "--debug=@%s\n" "$Z2_DBG_LOG"
        cat "$out_opt"
        printf "'\n"
    } > "$Z2_UCI"

    /opt/zapret2/sync_config.sh >/dev/null 2>&1
    /etc/init.d/zapret2 enable >/dev/null 2>&1 || true
    /etc/init.d/zapret2 restart >/dev/null 2>&1
    sleep 1

    if is_zapret2_running; then
        ACTIVE_STRATEGY="$strat_name"
        save_settings
        [ "$quiet" = "0" ] && printf "${C_GREEN}[OK] Стратегия '%s' сконвертирована и запущена!${C_RESET}\n" "$strat_name"
        return 0
    else
        [ "$quiet" = "0" ] && printf "${C_RED}[!] nfqws2 не запустился после применения '%s'.${C_RESET}\n" "$strat_name"
        return 1
    fi
}

menu_select_strategy() {
    clear_screen
    require_zapret2_installed || { pause; return; }
    ensure_assets_present || { pause; return; }

    clear_screen
    local sdir list_file="${CACHE_DIR}/strategies.list"
    sdir=$(strat_dir)
    build_sorted_strategy_list || true

    local i=0 line num="" chosen="" meta=""
    printf "${C_BOLD}Доступные стратегии (Flowseal + ваши гибридные):${C_RESET}\n"
    while IFS= read -r line; do
        i=$((i + 1))
        meta=""
        case "$line" in
            custom*)
                meta=$(sed -n 's/^:: Z2FLOW_HYBRID: //p' "${sdir}/${line}" 2>/dev/null | head -n 1)
                [ -n "$meta" ] && meta=" [${meta}]"
                ;;
        esac
        if [ "$line" = "$ACTIVE_STRATEGY" ]; then
            printf "  ${C_GREEN}%2d. * %s%s${C_RESET}\n" "$i" "$line" "$meta"
        elif [ -n "$meta" ]; then
            printf "  ${C_CYAN}%2d.   %s%s${C_RESET}\n" "$i" "$line" "$meta"
        else
            printf "  %2d.   %s\n" "$i" "$line"
        fi
    done < "$list_file"
    echo "   0.   Назад"
    echo ""
    printf "Выберите номер стратегии (1-%d): " "$i"
    ask_input num
    [ -z "$num" ] || [ "$num" = "0" ] && return

    case "$num" in
        *[!0-9]*)
            printf "${C_RED}Неверный номер.${C_RESET}\n"
            pause
            return
            ;;
    esac

    chosen=$(sed -n "${num}p" "$list_file")
    if [ -z "$chosen" ]; then
        printf "${C_RED}Неверный номер.${C_RESET}\n"
        pause
        return
    fi
    clear_screen
    printf "${C_CYAN}[*] Конвертирую и применяю: %s...${C_RESET}\n" "$chosen"
    convert_and_apply_bat "$chosen" 0
    pause
}

# ==============================================================================
# BENCHMARK ENGINE & HYBRID STRATEGY BUILDER (BEST YT + BEST DISCORD + BEST CDN)
# ==============================================================================
LAST_TEST_MS=0

test_one_url() {
    local url="$1" min_b="${2:-0}" out
    out=$(curl -4 -sS --no-keepalive -o /dev/null -w '%{http_code} %{size_download} %{time_total}' \
        --connect-timeout 3 --max-time 4 "$url" 2>/dev/null || true)
    out=$(printf "%s" "$out" | head -n 1)
    [ -z "$out" ] && out="000 0 4.000"

    LAST_TEST_MS=$(printf "%s" "$out" | awk '{printf "%d", ($3 + 0) * 1000}')
    printf "%s" "$out" | awk -v minb="$min_b" '{
        code = $1
        bytes = $2 + 0
        if (code != "000" && code != "" && bytes >= minb) exit 0
        exit 1
    }'
}

test_udp_stun() {
    if ! command -v lua >/dev/null 2>&1; then
        LAST_TEST_MS=0
        return 0
    fi
    local res
    res=$(lua - <<'EOF' 2>/dev/null
local ok, nixio = pcall(require, "nixio")
if not ok then print("SKIP 0"); os.exit(0) end
local targets = {
    {"162.159.207.0", 3478},
    {"74.125.250.129", 19302}
}
local req = string.char(0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 1,2,3,4,5,6,7,8,9,10,11,12)
for _, t in ipairs(targets) do
    local s = nixio.socket("inet", "dgram")
    if s then
        s:setopt("socket", "rcvtimeo", 2)
        s:sendto(req, t[1], t[2])
        local resp = s:recv(256)
        s:close()
        if resp and #resp >= 20 then
            print("OK 80")
            os.exit(0)
        end
    end
end
print("FAIL 2000")
os.exit(1)
EOF
    ) || { LAST_TEST_MS=2000; return 1; }
    LAST_TEST_MS=$(printf "%s" "$res" | awk '{print $2 + 0}')
    return 0
}

eval_one_strategy() {
    # Evaluates 9 targets and records per-category scores + latencies for Hybrid assembly:
    # - YT group  (max 2): YT, IMG
    # - DC group  (max 3): DC, CDN, FIL
    # - WEB group (max 4): CF-87K, PW-25K, EU-DC, RU
    local strat="$1"
    local ok=0 total_ms=0 detail=""
    local yt_ok=0 yt_ms=0 dc_ok=0 dc_ms=0 web_ok=0 web_ms=0

    # --- Group 1: YouTube & Google ---
    if test_one_url "https://www.youtube.com" 10000; then
        ok=$((ok+1)); yt_ok=$((yt_ok+1)); detail="${detail}YT+ "
        total_ms=$((total_ms + LAST_TEST_MS)); yt_ms=$((yt_ms + LAST_TEST_MS))
    else
        detail="${detail}YT- "; total_ms=$((total_ms + 4000)); yt_ms=$((yt_ms + 4000))
    fi

    if test_one_url "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" 1000; then
        ok=$((ok+1)); yt_ok=$((yt_ok+1)); detail="${detail}IMG+ "
        total_ms=$((total_ms + LAST_TEST_MS)); yt_ms=$((yt_ms + LAST_TEST_MS))
    else
        detail="${detail}IMG- "; total_ms=$((total_ms + 4000)); yt_ms=$((yt_ms + 4000))
    fi

    # --- Group 2: Discord (Web + CDN + File Uploads) ---
    if test_one_url "https://discord.com" 10000; then
        ok=$((ok+1)); dc_ok=$((dc_ok+1)); detail="${detail}DC+ "
        total_ms=$((total_ms + LAST_TEST_MS)); dc_ms=$((dc_ms + LAST_TEST_MS))
    else
        detail="${detail}DC- "; total_ms=$((total_ms + 4000)); dc_ms=$((dc_ms + 4000))
    fi

    if test_one_url "https://cdn.discordapp.com" 0; then
        ok=$((ok+1)); dc_ok=$((dc_ok+1)); detail="${detail}CDN+ "
        total_ms=$((total_ms + LAST_TEST_MS)); dc_ms=$((dc_ms + LAST_TEST_MS))
    else
        detail="${detail}CDN- "; total_ms=$((total_ms + 4000)); dc_ms=$((dc_ms + 4000))
    fi

    if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then
        ok=$((ok+1)); dc_ok=$((dc_ok+1)); detail="${detail}FIL+ "
        total_ms=$((total_ms + LAST_TEST_MS)); dc_ms=$((dc_ms + LAST_TEST_MS))
    else
        detail="${detail}FIL- "; total_ms=$((total_ms + 4000)); dc_ms=$((dc_ms + 4000))
    fi

    # --- Group 3: General Websites, CDN >16KB (Cloudflare + Hetzner), EU & RU ---
    if test_one_url "https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js" 80000; then
        ok=$((ok+1)); web_ok=$((web_ok+1)); detail="${detail}CF+ "
        total_ms=$((total_ms + LAST_TEST_MS)); web_ms=$((web_ms + LAST_TEST_MS))
    else
        detail="${detail}CF- "; total_ms=$((total_ms + 4000)); web_ms=$((web_ms + 4000))
    fi

    if test_one_url "https://portwatch-vi.xyz/" 25000; then
        ok=$((ok+1)); web_ok=$((web_ok+1)); detail="${detail}PW+ "
        total_ms=$((total_ms + LAST_TEST_MS)); web_ms=$((web_ms + LAST_TEST_MS))
    else
        detail="${detail}PW- "; total_ms=$((total_ms + 4000)); web_ms=$((web_ms + 4000))
    fi

    local eu_ms=0
    if test_one_url "https://fsn1-speed.hetzner.com/" 100; then
        eu_ms=$((eu_ms + LAST_TEST_MS))
        if test_one_url "https://mirror.nl.leaseweb.net/" 100 || test_one_url "https://mirror.nl.leaseweb.net/" 100; then
            eu_ms=$((eu_ms + LAST_TEST_MS))
            ok=$((ok+1)); web_ok=$((web_ok+1)); detail="${detail}EU+ "
            total_ms=$((total_ms + eu_ms / 2)); web_ms=$((web_ms + eu_ms / 2))
        else
            detail="${detail}EU- "; total_ms=$((total_ms + 4000)); web_ms=$((web_ms + 4000))
        fi
    else
        detail="${detail}EU- "; total_ms=$((total_ms + 4000)); web_ms=$((web_ms + 4000))
    fi

    if test_one_url "https://ya.ru" 0; then
        ok=$((ok+1)); web_ok=$((web_ok+1)); detail="${detail}RU+"
        total_ms=$((total_ms + LAST_TEST_MS)); web_ms=$((web_ms + LAST_TEST_MS))
    else
        detail="${detail}RU-"; total_ms=$((total_ms + 4000)); web_ms=$((web_ms + 4000))
    fi

    local sort_key=$((ok * 1000000 - total_ms))
    [ "$sort_key" -lt 0 ] && sort_key=0

    if [ "$ok" -ge 8 ]; then
        printf "%-34s | ${C_GREEN}%d / 9 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    elif [ "$ok" -ge 6 ]; then
        printf "%-34s | ${C_YELLOW}%d / 9 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    else
        printf "%-34s | ${C_RED}%d / 9 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    fi

    printf "%08d|%d|%d|%s|%s|%d|%d|%d|%d|%d|%d\n" \
        "$sort_key" "$ok" "$total_ms" "$strat" "$detail" \
        "$yt_ok" "$yt_ms" "$dc_ok" "$dc_ms" "$web_ok" "$web_ms"
}

extract_bat_globals() {
    # Extracts --blob= and --lua-init= lines before --template=i from a .bat file
    awk '
        { gsub(/\r/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]*\^[ \t]*$/, ""); sub(/[ \t]+$/, "") }
        /^--template=/ { exit }
        /^--blob=/ || /^--lua-init=/ { print $0 }
    ' "$1"
}

extract_bat_domain_tls_desync() {
    # Extracts only range/payload/lua-desync lines from --name="Domain TLS" of $1
    awk '
        BEGIN { inside = 0 }
        {
            gsub(/\r/, "")
            sub(/^[ \t]+/, "")
            sub(/[ \t]*\^[ \t]*$/, "")
            sub(/[ \t]+$/, "")
            if ($0 == "") next
            if (!inside) {
                if ($0 == "--name=\"Domain TLS\"") inside = 1
                next
            }
            if ($0 == "--new" || $0 ~ /^--name="/) exit
            if ($0 ~ /^--(out-range|in-range|payload|lua-desync)=/) {
                print $0 " ^"
            }
        }
    ' "$1"
}

generate_hybrid_bat() {
    # $1 = yt_strat, $2 = dc_strat, $3 = web_strat
    local yt_s="$1" dc_s="$2" web_s="$3"
    local sdir yt_f dc_f web_f out_f
    sdir=$(strat_dir)
    yt_f="${sdir}/${yt_s}"
    dc_f="${sdir}/${dc_s}"
    web_f="${sdir}/${web_s}"
    out_f="${sdir}/${HYBRID_STRAT_NAME}"

    [ -s "$yt_f" ] && [ -s "$dc_f" ] && [ -s "$web_f" ] || return 1

    local short_yt short_dc short_web
    short_yt=$(printf "%s" "$yt_s" | sed 's/\.bat$//;s/^general //')
    short_dc=$(printf "%s" "$dc_s" | sed 's/\.bat$//;s/^general //')
    short_web=$(printf "%s" "$web_s" | sed 's/\.bat$//;s/^general //')

    # Deduplicate global --blob (by blob name) and --lua-init lines across all 3 winning strategies
    local globals_tmp="${CACHE_DIR}/hybrid_globals.tmp"
    {
        extract_bat_globals "$yt_f"
        extract_bat_globals "$dc_f"
        extract_bat_globals "$web_f"
    } | awk '
        /^--blob=/ {
            bname = $0
            sub(/^--blob=/, "", bname)
            sub(/:.*$/, "", bname)
            if (seen_blob[bname]++) next
            print $0 " ^"
            next
        }
        /^--lua-init=/ {
            if (seen_init[$0]++) next
            print $0 " ^"
        }
    ' > "$globals_tmp"

    {
        printf "@echo off\n"
        printf ":: Z2FLOW_HYBRID: YT=%s | DC=%s | CDN=%s\n" "$short_yt" "$short_dc" "$short_web"
        printf 'start "zapret: hybrid" /min "%%BIN%%winws2.exe" %%YoutubeWSOptions%% ^\n'
        cat "$globals_tmp"
        cat <<'EOF'
--template=i ^
--ipset-exclude="%LISTS%ipset-exclude.txt" --ipset-exclude="%LISTS%ipset-exclude-user.txt" ^
--new ^
--template=h ^
--hostlist-exclude="%LISTS%list-exclude-user.txt" ^
--import=i ^
--new ^
%YoutubeWSProfile% ^
EOF
        # 1. Domain Quic from WEB winner
        awk -v t='--name="Domain Quic"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$web_f"

        # 2. Discord Voice (prefer extended anti-5000ms RTP voice block if dc_f lacks payload=unknown) & Discord Media
        local voice_src="$dc_f"
        if ! grep -q "payload=unknown" "$dc_f" 2>/dev/null; then
            if grep -q "payload=unknown" "$web_f" 2>/dev/null && grep -q 'name="Discord Voice"' "$web_f" 2>/dev/null; then
                voice_src="$web_f"
            elif [ -s "${sdir}/general (EXP).bat" ]; then
                voice_src="${sdir}/general (EXP).bat"
            fi
        fi
        awk -v t='--name="Discord Voice"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$voice_src"
        awk -v t='--name="Discord Media"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$dc_f"

        # 3. Googlevideo (if present) & Youtube from YOUTUBE winner
        awk -v t='--name="Googlevideo"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$yt_f"
        awk -v t='--name="Youtube"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$yt_f"

        # 4. Dedicated Discord TLS (Web + CDN + Attachments) from DISCORD winner's Domain TLS desync
        printf -- '--name="Discord TLS" ^\n'
        printf -- '--filter-tcp=80,443 ^\n'
        printf -- '--hostlist-domains=discord.com,discordapp.com,discordapp.net,discord.gg,discord.media,discord.new,discord.gift,discordstatus.com,discord-attachments-uploads-prd.storage.googleapis.com ^\n'
        printf -- '--import=h ^\n'
        extract_bat_domain_tls_desync "$dc_f"
        printf -- '--new ^\n'

        # 5. Domain TLS, IP Quic, IP TLS, GameFilter TCP, GameFilter UDP from WEB/CDN winner
        awk -v t='--name="Domain TLS"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$web_f"
        awk -v t='--name="IP Quic"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$web_f"
        awk -v t='--name="IP TLS"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$web_f"
        awk -v t='--name="GameFilter TCP"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){print "--new ^";exit}print $0 " ^"}' "$web_f"
        awk -v t='--name="GameFilter UDP"' 'BEGIN{i=0}{gsub(/\r/,"");sub(/^[ \t]+/,"");sub(/[ \t]*\^[ \t]*$/,"");sub(/[ \t]+$/,"");if($0=="")next;if(!i){if($0==t){i=1;print $0 " ^"}next}if($0=="--new"){exit}print $0 " ^"}' "$web_f" | sed '$ s/ \^$//'
    } > "$out_f"

    rm -f "$globals_tmp"
    build_sorted_strategy_list || true
    [ -s "$out_f" ]
}

select_category_winners() {
    # Reads $1 (results_file) and sets:
    # HYB_YT_STRAT, HYB_YT_INFO, HYB_DC_STRAT, HYB_DC_INFO, HYB_WEB_STRAT, HYB_WEB_INFO
    # Prioritizes: 1) max category score, 2) overall strategy stability (tot_ok * 1500ms weight so broken 4/9 strategies don't displace 9/9 strategies on random DNS jitter), 3) fastest category ms
    local res_file="$1"
    local winners
    winners=$(awk -F'|' '
        $5 == "CRASH" || $4 ~ /^custom/ { next }
        {
            tot_ok = $2 + 0; tot_ms = $3 + 0; st = $4
            yt_ok  = $6 + 0; yt_ms  = $7 + 0
            dc_ok  = $8 + 0; dc_ms  = $9 + 0
            wb_ok  = $10 + 0; wb_ms = $11 + 0

            yt_k = yt_ok * 100000000 + tot_ok * 150000 - yt_ms * 100
            dc_k = dc_ok * 100000000 + tot_ok * 150000 - dc_ms * 100
            wb_k = wb_ok * 100000000 + tot_ok * 150000 - wb_ms * 100

            if (yt_st == "" || yt_k > best_yt_k) { best_yt_k = yt_k; yt_st = st; yt_inf = yt_ok "/2, " yt_ms " мс, общий " tot_ok "/9" }
            if (dc_st == "" || dc_k > best_dc_k) { best_dc_k = dc_k; dc_st = st; dc_inf = dc_ok "/3, " dc_ms " мс, общий " tot_ok "/9" }
            if (wb_st == "" || wb_k > best_wb_k) { best_wb_k = wb_k; wb_st = st; wb_inf = wb_ok "/4, " wb_ms " мс, общий " tot_ok "/9" }
        }
        END {
            printf "%s|%s\n%s|%s\n%s|%s\n", yt_st, yt_inf, dc_st, dc_inf, wb_st, wb_inf
        }
    ' "$res_file")

    HYB_YT_STRAT=$(printf "%s\n" "$winners" | sed -n '1p' | cut -d'|' -f1)
    HYB_YT_INFO=$(printf "%s\n" "$winners" | sed -n '1p' | cut -d'|' -f2)
    HYB_DC_STRAT=$(printf "%s\n" "$winners" | sed -n '2p' | cut -d'|' -f1)
    HYB_DC_INFO=$(printf "%s\n" "$winners" | sed -n '2p' | cut -d'|' -f2)
    HYB_WEB_STRAT=$(printf "%s\n" "$winners" | sed -n '3p' | cut -d'|' -f1)
    HYB_WEB_INFO=$(printf "%s\n" "$winners" | sed -n '3p' | cut -d'|' -f2)
    [ -n "$HYB_YT_STRAT" ] && [ -n "$HYB_DC_STRAT" ] && [ -n "$HYB_WEB_STRAT" ]
}

assemble_and_test_hybrid() {
    # $1 = results_file, $2 = auto_apply (1 = apply immediately, 0 = ask confirmation)
    local res_file="$1" auto_apply="${2:-1}"
    if ! select_category_winners "$res_file"; then
        printf "${C_RED}[!] Недостаточно данных тестов для сборки гибридной стратегии.${C_RESET}\n"
        return 1
    fi

    local top_row top_sc top_ms top_st
    top_row=$(awk -F'|' '$5 != "CRASH" && $4 !~ /^custom/ { print; exit }' "$res_file")
    top_sc=$(printf "%s" "$top_row" | cut -d'|' -f2)
    top_ms=$(printf "%s" "$top_row" | cut -d'|' -f3)
    top_st=$(printf "%s" "$top_row" | cut -d'|' -f4)

    echo ""
    printf "${C_BOLD}${C_CYAN}=== СБОРКА СВОЕЙ ГИБРИДНОЙ СТРАТЕГИИ: %s ===${C_RESET}\n" "$HYBRID_STRAT_NAME"
    printf "  • YouTube и Google:         из ${C_GREEN}%-32s${C_RESET} [%s]\n" "$HYB_YT_STRAT" "$HYB_YT_INFO"
    printf "  • Discord (Web/CDN/Голос):  из ${C_GREEN}%-32s${C_RESET} [%s]\n" "$HYB_DC_STRAT" "$HYB_DC_INFO"
    printf "  • Сайты, CDN >16КБ, EU/Игры: из ${C_GREEN}%-32s${C_RESET} [%s]\n" "$HYB_WEB_STRAT" "$HYB_WEB_INFO"
    if [ "$HYB_YT_STRAT" = "$HYB_DC_STRAT" ] && [ "$HYB_DC_STRAT" = "$HYB_WEB_STRAT" ]; then
        printf "  ${C_CYAN}[i] '%s' победила сразу во всех 3 группах — собираю усиленный профиль на её базе.${C_RESET}\n" "$HYB_YT_STRAT"
    fi
    echo ""

    if ! generate_hybrid_bat "$HYB_YT_STRAT" "$HYB_DC_STRAT" "$HYB_WEB_STRAT"; then
        printf "${C_RED}[!] Ошибка генерации файла %s.${C_RESET}\n" "$HYBRID_STRAT_NAME"
        return 1
    fi

    printf "${C_CYAN}[*] Проверяю собранную гибридную стратегию на всех 9 целях...${C_RESET}\n"
    if ! convert_and_apply_bat "$HYBRID_STRAT_NAME" 1; then
        printf "${C_RED}[!] nfqws2 не запустился на собранном гибриде.${C_RESET}\n"
        return 1
    fi

    local h_row h_sc h_ms h_yt h_dc h_wb
    h_row=$(eval_one_strategy "$HYBRID_STRAT_NAME")
    h_sc=$(printf "%s" "$h_row" | cut -d'|' -f2)
    h_ms=$(printf "%s" "$h_row" | cut -d'|' -f3)
    h_yt=$(printf "%s" "$h_row" | cut -d'|' -f6)
    h_dc=$(printf "%s" "$h_row" | cut -d'|' -f8)
    h_wb=$(printf "%s" "$h_row" | cut -d'|' -f10)

    # Self-healing check: if hybrid regressed below top single strategy on any block, replace regressed block and re-verify
    if [ -n "$top_st" ] && [ "${h_sc:-0}" -lt "${top_sc:-0}" ] 2>/dev/null; then
        printf "${C_YELLOW}[*] Довожу гибрид до максимума (%s/9 -> %s/9): заменяю просевший блок на '%s'...${C_RESET}\n" \
            "$h_sc" "$top_sc" "$top_st"
        [ "${h_yt:-0}" -lt 2 ] 2>/dev/null && HYB_YT_STRAT="$top_st"
        [ "${h_dc:-0}" -lt 3 ] 2>/dev/null && HYB_DC_STRAT="$top_st"
        [ "${h_wb:-0}" -lt 4 ] 2>/dev/null && HYB_WEB_STRAT="$top_st"
        if generate_hybrid_bat "$HYB_YT_STRAT" "$HYB_DC_STRAT" "$HYB_WEB_STRAT" && convert_and_apply_bat "$HYBRID_STRAT_NAME" 1; then
            h_row=$(eval_one_strategy "$HYBRID_STRAT_NAME")
            h_sc=$(printf "%s" "$h_row" | cut -d'|' -f2)
            h_ms=$(printf "%s" "$h_row" | cut -d'|' -f3)
        fi
    fi

    echo ""
    if [ "$auto_apply" = "1" ]; then
        ACTIVE_STRATEGY="$HYBRID_STRAT_NAME"
        save_settings
        printf "${C_GREEN}[OK] Ваша гибридная стратегия '%s' (%s/9, %s мс) сохранена и активирована!${C_RESET}\n" \
            "$HYBRID_STRAT_NAME" "$h_sc" "$h_ms"
        return 0
    fi

    printf "Оставить активной собранную гибридную стратегию (%s/9, %s мс)? [Y/n]: " "$h_sc" "$h_ms"
    local yn=""
    ask_input yn
    if is_no "$yn"; then
        return 2
    fi
    ACTIVE_STRATEGY="$HYBRID_STRAT_NAME"
    save_settings
    printf "${C_GREEN}[OK] Гибридная стратегия '%s' активирована!${C_RESET}\n" "$HYBRID_STRAT_NAME"
    return 0
}

write_quick_bench_list() {
    local list_file="$1" out_file="$2" s
    : > "$out_file"
    for s in \
        "general (EXP).bat" \
        "general (SIMPLE FAKE ALT2).bat" \
        "general (SIMPLE FAKE ALT).bat" \
        "general (ALT).bat" \
        "general (ALT4).bat" \
        "general (ALT11).bat" \
        "general (FAKE TLS AUTO).bat" \
        "general (FAKE TLS AUTO ALT2).bat"
    do
        grep -Fx "$s" "$list_file" >> "$out_file" 2>/dev/null || true
    done
}

run_bench_batch() {
    local in_list="$1" res_file="$2" skip_list="${3:-}" stop_on_9="${4:-0}"
    local strat row
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        case "$strat" in custom*) continue ;; esac
        if [ -n "$skip_list" ] && grep -Fx "$strat" "$skip_list" >/dev/null 2>&1; then
            continue
        fi
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} |    -    | nfqws2 не стартовал\n" "$strat"
            printf "00000000|0|99999|%s|CRASH|0|9999|0|9999|0|9999\n" "$strat" >> "$res_file"
            continue
        fi
        row=$(eval_one_strategy "$strat")
        printf "%s\n" "$row" >> "$res_file"
        if [ "$stop_on_9" = "1" ] && [ "$(printf "%s" "$row" | cut -d'|' -f2)" -eq 9 ]; then
            break
        fi
    done < "$in_list"
}

print_bench_header() {
    print_quick_warnings
    printf "${C_CYAN}Цели (9 шт.): YT, IMG, Discord, CDN, Files, CF-87K, PortWatch, EU-DC, Ya.ru${C_RESET}\n"
    printf "%-34s | %-6s | %-7s | %s\n" "Стратегия" "Итог" "Время" "Детали"
    printf -- "-----------------------------------+--------+---------+----------------------------------------------\n"
}

run_benchmark_menu() {
    clear_screen
    require_zapret2_installed || { pause; return; }
    ensure_assets_present || { pause; return; }

    local list_file="${CACHE_DIR}/strategies.list"
    local total mode=""
    total=$(grep -c '^general' "$list_file" 2>/dev/null || wc -l < "$list_file")

    clear_screen
    printf "${C_BOLD}Тестирование стратегий и сборка гибрида:${C_RESET}\n"
    print_quick_warnings
    echo "  1. Быстрый тест (8 популярных стратегий)"
    echo "  2. Полный тест ВСЕХ стратегий Flowseal (${total} шт., ~3-5 минут)"
    echo "  0. Назад"
    printf "Выбор: "
    ask_input mode

    local test_list="${CACHE_DIR}/bench_targets.list"
    case "$mode" in
        1) write_quick_bench_list "$list_file" "$test_list" ;;
        2) grep '^general' "$list_file" > "$test_list" ;;
        *) return ;;
    esac

    clear_screen
    local saved_uci="${CACHE_DIR}/pre_bench_zapret2.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

    local results_file="${CACHE_DIR}/bench_results.txt"
    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    : > "$results_file"

    print_bench_header
    run_bench_batch "$test_list" "$results_file" "" 0
    sort -nr "$results_file" > "$sorted_file"

    echo ""
    printf "${C_BOLD}=== РЕЙТИНГ СТРАТЕГИЙ (С УЧЁТОМ СКОРОСТИ ОТКЛИКА) ===${C_RESET}\n"
    head -n 10 "$sorted_file" | while IFS='|' read -r _sk sc ms st dt _rest; do
        printf "  ${C_GREEN}%s/9${C_RESET} (%5dms)  %-34s  %s\n" "$sc" "$ms" "$st" "$dt"
    done

    local best_score best_ms best_strat act=""
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    if select_category_winners "$sorted_file"; then
        echo ""
        printf "${C_BOLD}Лучшие блоки по отдельным направлениям:${C_RESET}\n"
        printf "  • YouTube/Google: %s (%s)\n" "$HYB_YT_STRAT" "$HYB_YT_INFO"
        printf "  • Discord:        %s (%s)\n" "$HYB_DC_STRAT" "$HYB_DC_INFO"
        printf "  • Сайты и CDN:    %s (%s)\n" "$HYB_WEB_STRAT" "$HYB_WEB_INFO"
    fi

    echo ""
    if [ -n "$best_strat" ] && [ "${best_score:-0}" -gt 0 ] 2>/dev/null; then
        printf "${C_BOLD}Что применить?${C_RESET}\n"
        printf "  ${C_GREEN}1. Лучшую готовую стратегию: %s (%s/9, %s мс)${C_RESET}\n" "$best_strat" "$best_score" "$best_ms"
        printf "  ${C_CYAN}2. Собрать и применить СВОЮ гибридную стратегию из лучших блоков [%s]${C_RESET}\n" "$HYBRID_STRAT_NAME"
        echo "  0. Отмена (вернуть предыдущую конфигурацию)"
        printf "Выбор [1/2/0, Enter=1]: "
        ask_input act
        case "$act" in
            ""|1|y|Y)
                rm -f "$saved_uci"
                convert_and_apply_bat "$best_strat" 0
                ;;
            2)
                if assemble_and_test_hybrid "$sorted_file" 0; then
                    rm -f "$saved_uci"
                else
                    ACTIVE_STRATEGY="$saved_strat"
                    save_settings
                    restore_zapret2_uci "$saved_uci" "$was_running"
                    printf "${C_YELLOW}[*] Восстановлена предыдущая стратегия (%s).${C_RESET}\n" "${saved_strat:-предыдущая}"
                fi
                ;;
            *)
                ACTIVE_STRATEGY="$saved_strat"
                save_settings
                restore_zapret2_uci "$saved_uci" "$was_running"
                printf "${C_YELLOW}[*] Отменено. Предыдущая конфигурация (%s) восстановлена.${C_RESET}\n" "${saved_strat:-предыдущая}"
                ;;
        esac
    else
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        restore_zapret2_uci "$saved_uci" "$was_running"
        printf "${C_RED}[!] Подходящая стратегия не найдена, восстановлена предыдущая.${C_RESET}\n"
    fi
    pause
}

menu_hybrid_builder() {
    clear_screen
    require_zapret2_installed || { pause; return; }
    ensure_assets_present || { pause; return; }

    local list_file="${CACHE_DIR}/strategies.list"
    local results_file="${CACHE_DIR}/bench_results.txt"
    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    local total
    total=$(grep -c '^general' "$list_file" 2>/dev/null || wc -l < "$list_file")

    printf "${C_BOLD}${C_CYAN}=== КОНСТРУКТОР СВОЕЙ ГИБРИДНОЙ СТРАТЕГИИ ===${C_RESET}\n"
    printf "${C_GRAY}Тестирует стратегии и берёт лучший блок отдельно для YouTube, отдельно для Discord и отдельно для сайтов/CDN.${C_RESET}\n\n"
    echo "  1. Быстрая сборка гибрида (из 8 популярных стратегий, ~1 мин)"
    echo "  2. Максимальная сборка гибрида (из ВСЕХ ${total} стратегий Flowseal, ~3-5 мин)"
    if [ -s "$sorted_file" ] && awk -F'|' 'NF>=11 && $5!="CRASH"{found=1;exit} END{exit(found?0:1)}' "$sorted_file" 2>/dev/null; then
        echo "  3. Собрать мгновенно из результатов последнего проведённого теста"
    fi
    echo "  0. Назад"
    printf "\nВыбор: "
    local mode=""
    ask_input mode

    local saved_uci="${CACHE_DIR}/pre_hyb_zapret2.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

    local test_list="${CACHE_DIR}/bench_targets.list"
    case "$mode" in
        1)
            clear_screen
            write_quick_bench_list "$list_file" "$test_list"
            : > "$results_file"
            print_bench_header
            run_bench_batch "$test_list" "$results_file" "" 0
            sort -nr "$results_file" > "$sorted_file"
            ;;
        2)
            clear_screen
            grep '^general' "$list_file" > "$test_list"
            : > "$results_file"
            print_bench_header
            run_bench_batch "$test_list" "$results_file" "" 0
            sort -nr "$results_file" > "$sorted_file"
            ;;
        3)
            if [ ! -s "$sorted_file" ]; then
                rm -f "$saved_uci"
                return
            fi
            clear_screen
            ;;
        *)
            rm -f "$saved_uci"
            return
            ;;
    esac

    if assemble_and_test_hybrid "$sorted_file" 0; then
        rm -f "$saved_uci"
    else
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        restore_zapret2_uci "$saved_uci" "$was_running"
        printf "${C_YELLOW}[*] Восстановлена предыдущая конфигурация (%s).${C_RESET}\n" "${saved_strat:-предыдущая}"
    fi
    pause
}

run_hybrid_cli() {
    # Non-interactive CLI: z2flow --hybrid [full|quick]
    local mode="${1:-quick}"
    require_zapret2_installed || return 1
    ensure_assets_present || return 1
    local list_file="${CACHE_DIR}/strategies.list"
    local test_list="${CACHE_DIR}/bench_targets.list"
    local results_file="${CACHE_DIR}/bench_results.txt"
    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    if [ "$mode" = "full" ]; then
        grep '^general' "$list_file" > "$test_list"
    else
        write_quick_bench_list "$list_file" "$test_list"
    fi
    : > "$results_file"
    print_bench_header
    run_bench_batch "$test_list" "$results_file" "" 0
    sort -nr "$results_file" > "$sorted_file"
    assemble_and_test_hybrid "$sorted_file" 1
}

# ==============================================================================
# GAMES TEST & GOOGLE / GOOGLEVIDEO TEST
# ==============================================================================
run_games_check() {
    local quiet="${1:-0}"
    local ok=0 total_ms=0

    [ "$quiet" = "0" ] && printf "Игровой узел / Протокол                      | Статус | Отклик / Диагноз\n"
    [ "$quiet" = "0" ] && printf -- "---------------------------------------------+--------+---------------------------\n"

    local entry label rest url min_b
    for entry in \
        "EU Germany #1 (Falkenstein)|https://fsn1-speed.hetzner.com/|100" \
        "EU Germany #2 (Nuremberg)|https://nbg1-speed.hetzner.com/|100" \
        "EU Netherlands (Amsterdam)|https://mirror.nl.leaseweb.net/|100" \
        "EU North (Helsinki / Ping)|https://europe-north1-5tkroniexa-lz.a.run.app/api/ping|0" \
        "EU Central (Frankfurt / Ping)|https://europe-west3-5tkroniexa-ey.a.run.app/api/ping|0" \
        "High-Port TLS (:8443 Cloudflare)|https://www.cloudflare.com:8443/|0" \
        "Cloudflare CDN (87 KB, анти-16КБ)|https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js|80000"
    do
        label="${entry%%|*}"
        rest="${entry#*|}"
        url="${rest%%|*}"
        min_b="${rest#*|}"
        if test_one_url "$url" "$min_b"; then
            ok=$((ok+1)); total_ms=$((total_ms + LAST_TEST_MS))
            [ "$quiet" = "0" ] && printf "%-44s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            total_ms=$((total_ms + 3000))
            [ "$quiet" = "0" ] && printf "%-44s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done

    if test_udp_stun; then
        ok=$((ok+1)); total_ms=$((total_ms + LAST_TEST_MS))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_GREEN}  OK  ${C_RESET} |  UDP OK\n" "UDP STUN (3478/19302 NAT/Voice/P2P)"
    else
        total_ms=$((total_ms + 2000))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_RED} FAIL ${C_RESET} | UDP блок\n" "UDP STUN (3478/19302 NAT/Voice/P2P)"
    fi

    local rtt rtt_int
    rtt=$(ping -c 1 -W 2 88.198.52.17 2>/dev/null | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rtt" ]; then
        ok=$((ok+1))
        rtt_int=$(printf "%s" "$rtt" | awk '{printf "%d", $1 + 0}')
        total_ms=$((total_ms + rtt_int))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_GREEN}  OK  ${C_RESET} | %4d мс (ICMP)\n" "ICMP EU маршрут (88.198.52.17)" "$rtt_int"
    else
        total_ms=$((total_ms + 2000))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_RED} FAIL ${C_RESET} | нет ответа ICMP\n" "ICMP EU маршрут (88.198.52.17)"
    fi

    if [ "$quiet" = "0" ]; then
        echo ""
        if [ "$ok" -eq 9 ]; then
            printf "${C_GREEN}Итог теста игр: %d / 9 (все EU-узлы, высокие порты и UDP STUN доступны!)${C_RESET}\n" "$ok"
        elif [ "$ok" -ge 7 ]; then
            printf "${C_YELLOW}Итог теста игр: %d / 9 (часть узлов недоступна — запустите автоподбор)${C_RESET}\n" "$ok"
        else
            printf "${C_RED}Итог теста игр: %d / 9 (рекомендуется автоподбор Game Filter + IPSet=any)${C_RESET}\n" "$ok"
        fi
    else
        printf "%d|%d\n" "$ok" "$total_ms"
    fi
}

auto_tune_game_filter() {
    clear_screen
    require_zapret2_installed || { pause; return; }
    ensure_assets_present || { pause; return; }

    printf "${C_BOLD}${C_CYAN}Автоподбор оптимального режима Game Filter...${C_RESET}\n\n"
    local orig_gf="$GAME_FILTER_MODE" orig_ip="$IPSET_MODE"
    IPSET_MODE="any"

    local sdir
    sdir=$(strat_dir)
    if [ -z "$ACTIVE_STRATEGY" ] || [ ! -s "${sdir}/${ACTIVE_STRATEGY}" ]; then
        ACTIVE_STRATEGY="general (EXP).bat"
    fi

    local best_m="" best_sc=-1 best_ms=999999 m res sc ms
    printf "%-24s | %-6s | %s\n" "Режим Game Filter" "Итог" "Суммарный отклик"
    printf -- "-------------------------+--------+------------------\n"
    for m in all tcp udp disabled; do
        GAME_FILTER_MODE="$m"
        silent_reapply_zapret2
        res=$(run_games_check 1)
        sc=$(printf "%s" "$res" | cut -d'|' -f1)
        ms=$(printf "%s" "$res" | cut -d'|' -f2)
        printf "%-24s |  %s / 9 | %s мс\n" "$m (IPSet=any)" "$sc" "$ms"
        if [ "$sc" -gt "$best_sc" ] || { [ "$sc" -eq "$best_sc" ] && [ "$ms" -lt "$best_ms" ]; }; then
            best_sc="$sc"
            best_ms="$ms"
            best_m="$m"
        fi
    done

    echo ""
    if [ -n "$best_m" ] && [ "$best_sc" -gt 0 ]; then
        GAME_FILTER_MODE="$best_m"
        IPSET_MODE="any"
        silent_reapply_zapret2
        printf "${C_GREEN}[OK] Применён лучший режим: GameFilter=%s, IPSet=any (%s/9, %s мс)${C_RESET}\n" \
            "$best_m" "$best_sc" "$best_ms"
    else
        GAME_FILTER_MODE="$orig_gf"
        IPSET_MODE="$orig_ip"
        silent_reapply_zapret2
        printf "${C_RED}[!] Узлы недоступны — попробуйте подобрать другую основную стратегию.${C_RESET}\n"
    fi
}

run_google_check() {
    printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА СЕРВИСОВ GOOGLE И *.GOOGLEVIDEO.COM ===${C_RESET}\n"
    printf "  Режим YouTube/Googlevideo: ${C_CYAN}%s${C_RESET} | Стратегия: ${C_CYAN}%s${C_RESET}\n\n" \
        "$YOUTUBE_WS_MODE" "$(get_current_strategy)"

    printf "Сервис / Видеосервер                         | Статус | Отклик\n"
    printf -- "---------------------------------------------+--------+-----------\n"

    local ok=0 total=0 entry label url
    for entry in \
        "Google Search (www.google.com)|https://www.google.com/generate_204" \
        "Google Auth (accounts.google.com)|https://accounts.google.com" \
        "Google Play (play.google.com)|https://play.google.com" \
        "Google Static (www.gstatic.com)|https://www.gstatic.com/generate_204" \
        "Google Fonts (fonts.googleapis.com)|https://fonts.googleapis.com/css?family=Roboto" \
        "YouTube Web (www.youtube.com)|https://www.youtube.com/generate_204" \
        "YouTube API (youtubei.googleapis.com)|https://youtubei.googleapis.com/generate_204" \
        "YouTube Images (i.ytimg.com)|https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" \
        "YouTube Avatars (yt3.ggpht.com)|https://yt3.ggpht.com" \
        "Googlevideo Redirector|https://redirector.googlevideo.com/report_mapping" \
        "Googlevideo CDN (*.googlevideo.com)|https://rr1---sn-4g5ednsz.googlevideo.com/generate_204"
    do
        total=$((total + 1))
        label="${entry%%|*}"
        url="${entry#*|}"
        if test_one_url "$url" 0 || test_one_url "$url" 0; then
            ok=$((ok + 1))
            printf "%-44s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            printf "%-44s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done

    if [ -s "$Z2_DBG_LOG" ]; then
        local gh
        for gh in $(grep -oE 'r[r0-9]+---sn-[a-z0-9-]+\.googlevideo\.com' "$Z2_DBG_LOG" 2>/dev/null | sort -u | head -n 4); do
            total=$((total + 1))
            if test_one_url "https://${gh}/generate_204" 0; then
                ok=$((ok + 1))
                printf "%-44s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$gh" "$LAST_TEST_MS"
            else
                printf "%-44s | ${C_YELLOW} SKIP ${C_RESET} | резервный узел\n" "$gh"
            fi
        done
    fi

    echo ""
    printf "${C_GREEN}Итог Google / YouTube: %d / %d ответили успешно.${C_RESET}\n" "$ok" "$total"
}

# ==============================================================================
# USER DOMAINS & IPS MANAGER (SMART CONFLICT DETECTION & AUTO-RESOLUTION)
# ==============================================================================
parse_user_entry() {
    # Sets U_TYPE ("ip" or "domain") and U_VAL (normalized IP/CIDR or domain)
    local raw="$1" clean
    U_TYPE=""; U_VAL=""
    clean=$(printf "%s" "$raw" | tr 'A-Z' 'a-z' | sed -e 's|^https\?://||' -e 's|[[:space:]]||g')
    [ -z "$clean" ] && return 1

    # Check IPv4 or IPv4/CIDR (strip :port if user typed 1.2.3.4:443)
    case "$clean" in
        [0-9]*.[0-9]*.[0-9]*.[0-9]*/*)
            clean="${clean%%/*}/${clean#*/}"
            clean=$(printf "%s" "$clean" | sed 's|/\([0-9]*\).*|/\1|')
            if printf "%s" "$clean" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$'; then
                U_TYPE="ip"; U_VAL="$clean"; return 0
            fi
            ;;
        [0-9]*.[0-9]*.[0-9]*.[0-9]*)
            clean="${clean%%/*}"
            clean="${clean%%:*}"
            if printf "%s" "$clean" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
                U_TYPE="ip"; U_VAL="${clean}/32"; return 0
            fi
            ;;
    esac

    clean=$(printf "%s" "$clean" | sed -e 's|/.*$||' -e 's|:.*$||' -e 's|^www\.||' -e 's|^\.||')
    if [ -n "$clean" ] && [ "$clean" != "domain.example.abc" ]; then
        U_TYPE="domain"; U_VAL="$clean"; return 0
    fi
    return 1
}

remove_exact_from_list() {
    # $1 = file, $2 = val
    # Also matches bare IP without /32 if /32 is passed; leaves empty file clean when last entry is removed
    local file="$1" val="$2" bare="${2%/32}"
    [ -f "$file" ] || return 1
    if grep -Fx "$val" "$file" >/dev/null 2>&1 || grep -Fx "$bare" "$file" >/dev/null 2>&1; then
        grep -Fxv "$val" "$file" | grep -Fxv "$bare" > "${file}.tmp" 2>/dev/null || : > "${file}.tmp"
        mv -f "${file}.tmp" "$file"
        return 0
    fi
    return 1
}

check_builtin_exclude_hit() {
    # Checks if domain $1 or any of its parent zones (e.g. "ru" or "microsoft.com") is in zapret-hosts-user-exclude.txt
    local dom="$1" ex_file="$USER_HOSTS_EXCL_FILE"
    [ -f "$ex_file" ] || return 1
    local cur="$dom"
    while [ -n "$cur" ]; do
        if grep -Fx "$cur" "$ex_file" >/dev/null 2>&1; then
            echo "$cur"
            return 0
        fi
        case "$cur" in
            *.*) cur="${cur#*.}" ;;
            *)   break ;;
        esac
    done
    return 1
}

add_to_user_bypass() {
    # $1 = raw domain or IP/CIDR
    ensure_user_lists
    if ! parse_user_entry "$1"; then
        printf "${C_RED}[!] Некорректный домен или IP.${C_RESET}\n"
        return 1
    fi

    if [ "$U_TYPE" = "ip" ]; then
        if remove_exact_from_list "$USER_IP_EXCL_FILE" "$U_VAL"; then
            printf "${C_YELLOW}[!] Конфликт решён: %s был в ваших ИСКЛЮЧЕНИЯХ — автоматически удалён оттуда.${C_RESET}\n" "$U_VAL"
        fi
        if ! grep -Fx "$U_VAL" "$USER_IP_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$U_VAL" >> "$USER_IP_FILE"
        fi
        silent_reapply_zapret2
        printf "${C_GREEN}[+] IP/подсеть добавлена в приоритетный ОБХОД (%s): %s${C_RESET}\n" "$USER_IP_FILE" "$U_VAL"
    else
        if remove_exact_from_list "$USER_HOSTS_EXCL_FILE" "$U_VAL"; then
            printf "${C_YELLOW}[!] Конфликт решён: '%s' был в ИСКЛЮЧЕНИЯХ — автоматически удалён оттуда.${C_RESET}\n" "$U_VAL"
        fi
        local builtin_hit=""
        builtin_hit=$(check_builtin_exclude_hit "$U_VAL" || true)
        if [ -n "$builtin_hit" ]; then
            printf "${C_CYAN}[i] Заметка: '%s' попадал под общее исключение ('%s'), но включён приоритетный профиль User_Bypass — обход для него БУДЕТ работать!${C_RESET}\n" \
                "$U_VAL" "$builtin_hit"
        fi
        if ! grep -Fx "$U_VAL" "$USER_HOSTS_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$U_VAL" >> "$USER_HOSTS_FILE"
        fi
        silent_reapply_zapret2
        printf "${C_GREEN}[+] Домен добавлен в приоритетный ОБХОД (%s): %s${C_RESET}\n" "$USER_HOSTS_FILE" "$U_VAL"
    fi
}

add_to_user_exclude() {
    # $1 = raw domain or IP/CIDR
    ensure_user_lists
    if ! parse_user_entry "$1"; then
        printf "${C_RED}[!] Некорректный домен или IP.${C_RESET}\n"
        return 1
    fi

    if [ "$U_TYPE" = "ip" ]; then
        if remove_exact_from_list "$USER_IP_FILE" "$U_VAL"; then
            printf "${C_YELLOW}[!] Конфликт решён: %s был в вашем списке ОБХОДА — автоматически удалён из обхода.${C_RESET}\n" "$U_VAL"
        fi
        if ! grep -Fx "$U_VAL" "$USER_IP_EXCL_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$U_VAL" >> "$USER_IP_EXCL_FILE"
        fi
        silent_reapply_zapret2
        printf "${C_GREEN}[+] IP/подсеть добавлена в ИСКЛЮЧЕНИЯ (%s): %s${C_RESET}\n" "$USER_IP_EXCL_FILE" "$U_VAL"
    else
        if remove_exact_from_list "$USER_HOSTS_FILE" "$U_VAL"; then
            printf "${C_YELLOW}[!] Конфликт решён: '%s' был в вашем списке ОБХОДА — автоматически удалён из обхода.${C_RESET}\n" "$U_VAL"
        fi
        if ! grep -Fx "$U_VAL" "$USER_HOSTS_EXCL_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$U_VAL" >> "$USER_HOSTS_EXCL_FILE"
        fi
        silent_reapply_zapret2
        printf "${C_GREEN}[+] Домен добавлен в ИСКЛЮЧЕНИЯ (%s): %s${C_RESET}\n" "$USER_HOSTS_EXCL_FILE" "$U_VAL"
    fi
}

remove_from_user_mode() {
    # $1 = mode ("bypass" or "exclude"), $2 = raw input
    ensure_user_lists
    parse_user_entry "$2" || return 1
    if [ "$1" = "bypass" ]; then
        if [ "$U_TYPE" = "ip" ]; then
            remove_exact_from_list "$USER_IP_FILE" "$U_VAL" || true
        else
            remove_exact_from_list "$USER_HOSTS_FILE" "$U_VAL" || true
        fi
    else
        if [ "$U_TYPE" = "ip" ]; then
            remove_exact_from_list "$USER_IP_EXCL_FILE" "$U_VAL" || true
        else
            remove_exact_from_list "$USER_HOSTS_EXCL_FILE" "$U_VAL" || true
        fi
    fi
    silent_reapply_zapret2
    printf "${C_YELLOW}[-] Удалено: %s${C_RESET}\n" "$U_VAL"
}

print_combined_user_entries() {
    # $1 = dom_file, $2 = ip_file
    local dom_f="$1" ip_f="$2" i=0 line
    while IFS= read -r line; do
        [ -z "$line" ] || [ "$line" = "domain.example.abc" ] && continue
        case "$line" in \#*) continue ;; esac
        i=$((i + 1))
        printf "  %2d. [Домен] %s\n" "$i" "$line"
    done < "$dom_f"
    while IFS= read -r line; do
        [ -z "$line" ] || [ "$line" = "203.0.113.113/32" ] && continue
        case "$line" in \#*) continue ;; esac
        i=$((i + 1))
        printf "  %2d. [IP]    %s\n" "$i" "$line"
    done < "$ip_f"
    [ "$i" -eq 0 ] && printf "  ${C_GRAY}(список пуст)${C_RESET}\n"
}

manage_user_mode_menu() {
    # $1 = "bypass" | "exclude"
    local mode="$1" dom_f ip_f title
    ensure_user_lists
    if [ "$mode" = "bypass" ]; then
        dom_f="$USER_HOSTS_FILE"
        ip_f="$USER_IP_FILE"
        title="МОЙ СПИСОК ОБХОДА DPI (ДОМЕНЫ И IP)"
    else
        dom_f="$USER_HOSTS_EXCL_FILE"
        ip_f="$USER_IP_EXCL_FILE"
        title="МОЙ СПИСОК ИСКЛЮЧЕНИЙ — ПУСКАТЬ НАПРЯМУЮ (ДОМЕНЫ И IP)"
    fi

    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== %s ===${C_RESET}\n" "$title"
        if [ "$mode" = "bypass" ]; then
            printf "${C_GRAY}Приоритет выше встроенных исключений Flowseal (.ru и др.); при конфликте с вашим списком исключений запись переносится автоматически.${C_RESET}\n\n"
        else
            printf "${C_GRAY}Имеет наивысший приоритет над всеми профилями zapret2; при конфликте с вашим списком обхода запись автоматически удаляется из обхода.${C_RESET}\n\n"
        fi

        print_combined_user_entries "$dom_f" "$ip_f"

        echo ""
        echo "  1. Добавить домен или IP / подсеть (например: site.com, 1.2.3.4, 1.2.3.0/24)"
        echo "  2. Удалить домен или IP / подсеть"
        echo "  0. Назад"
        printf "\nВыбор: "
        local act="" raw_in=""
        ask_input act
        case "$act" in
            1)
                printf "Введите домен или IP/CIDR: "
                ask_input raw_in
                if [ -n "$raw_in" ]; then
                    echo ""
                    if [ "$mode" = "bypass" ]; then
                        add_to_user_bypass "$raw_in" || true
                    else
                        add_to_user_exclude "$raw_in" || true
                    fi
                    pause
                fi
                ;;
            2)
                printf "Введите домен или IP/CIDR для удаления: "
                ask_input raw_in
                if [ -n "$raw_in" ]; then
                    remove_from_user_mode "$mode" "$raw_in" || true
                    sleep 1
                fi
                ;;
            *) break ;;
        esac
    done
}

menu_user_domains() {
    ensure_user_lists
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== МОИ ДОМЕНЫ И IP (ОБХОД И ИСКЛЮЧЕНИЯ) ===${C_RESET}\n"
        printf "${C_GRAY}Конфликты между обходом и исключениями разрешаются автоматически.${C_RESET}\n\n"

        echo "  1. Мой список ОБХОДА (домены и IP)        — пробивать через zapret2"
        echo "  2. Мой список ИСКЛЮЧЕНИЙ (домены и IP)    — не трогать (банки, игры, свои серверы)"
        echo "  3. Быстро добавить домен или IP в ОБХОД"
        echo "  4. Быстро добавить домен или IP в ИСКЛЮЧЕНИЯ"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch="" raw_in=""
        ask_input ch
        case "$ch" in
            1) manage_user_mode_menu "bypass" ;;
            2) manage_user_mode_menu "exclude" ;;
            3)
                printf "\nВведите домен или IP/CIDR для ОБХОДА: "
                ask_input raw_in
                [ -n "$raw_in" ] && { echo ""; add_to_user_bypass "$raw_in" || true; pause; }
                ;;
            4)
                printf "\nВведите домен или IP/CIDR для ИСКЛЮЧЕНИЙ: "
                ask_input raw_in
                [ -n "$raw_in" ] && { echo ""; add_to_user_exclude "$raw_in" || true; pause; }
                ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# TARGET PROBE: COMPARE DIRECT vs NORMAL STRATEGY vs GAME STRATEGY
# ==============================================================================
parse_target_host_port() {
    local raw="$1" clean
    PROBE_SCHEME="https"
    case "$raw" in
        http://*)  PROBE_SCHEME="http" ;;
        https://*) PROBE_SCHEME="https" ;;
    esac
    clean=$(printf "%s" "$raw" | sed -e 's|^https\?://||' -e 's|/.*$||' -e 's|[[:space:]]||g')
    case "$clean" in
        *:*)
            PROBE_HOST="${clean%%:*}"
            PROBE_PORT="${clean##*:}"
            ;;
        *)
            PROBE_HOST="$clean"
            if [ "$PROBE_SCHEME" = "http" ]; then PROBE_PORT="80"; else PROBE_PORT="443"; fi
            ;;
    esac
    case "$PROBE_PORT" in
        ''|*[!0-9]*) PROBE_PORT="443" ;;
    esac
    PROBE_HOST=$(printf "%s" "$PROBE_HOST" | tr 'A-Z' 'a-z')
    if printf "%s" "$PROBE_HOST" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        PROBE_IS_IP="1"
        PROBE_IP="$PROBE_HOST"
    else
        PROBE_IS_IP="0"
        PROBE_IP=$(resolve_ipv4 "$PROBE_HOST")
    fi
}

probe_once() {
    P_TCP="FAIL"; P_HTTP="SKIP"; P_BYTES="0"; P_MS="0"; P_OK="0"
    [ -z "$PROBE_IP" ] && return 1

    local tcp_out conn_ms
    tcp_out=$(curl -4 -sS --connect-timeout 2 --max-time 2 -o /dev/null -w '%{time_connect}' \
        "http://${PROBE_IP}:${PROBE_PORT}" 2>/dev/null || true)
    conn_ms=$(printf "%s" "$tcp_out" | awk '{printf "%d", ($1 + 0) * 1000}')
    if [ "${conn_ms:-0}" -gt 0 ] 2>/dev/null; then
        P_TCP="OK"
        P_MS="$conn_ms"
    else
        local lua_tcp
        lua_tcp=$(lua - "$PROBE_IP" "$PROBE_PORT" <<'EOF' 2>/dev/null
local ok, nixio = pcall(require, "nixio")
if not ok then print("SKIP"); os.exit(0) end
local s = nixio.socket("inet", "stream")
if not s then print("FAIL"); os.exit(1) end
s:setopt("socket", "sndtimeo", 2)
s:setopt("socket", "rcvtimeo", 2)
local cok = s:connect(arg[1], tonumber(arg[2]))
s:close()
print(cok and "OK" or "FAIL")
EOF
        ) || true
        case "$lua_tcp" in
            OK*) P_TCP="OK" ;;
            SKIP*)
                if nc -w 2 "$PROBE_IP" "$PROBE_PORT" </dev/null >/dev/null 2>&1; then
                    P_TCP="OK"
                fi
                ;;
        esac
    fi

    case "$PROBE_PORT" in
        80|443|8080|8443|2053|2083|2087|2096)
            local url_proto="https" out code
            [ "$PROBE_PORT" = "80" ] || [ "$PROBE_PORT" = "8080" ] && url_proto="http"
            out=$(curl -4 -sS --no-keepalive -k -o /dev/null -w '%{http_code} %{size_download} %{time_total}' \
                --connect-timeout 3 --max-time 4 "${url_proto}://${PROBE_HOST}:${PROBE_PORT}/" 2>/dev/null || true)
            out=$(printf "%s" "$out" | head -n 1)
            [ -z "$out" ] && out="000 0 4.000"
            code=$(printf "%s" "$out" | awk '{print $1}')
            P_BYTES=$(printf "%s" "$out" | awk '{print $2 + 0}')
            P_MS=$(printf "%s" "$out" | awk '{printf "%d", ($3 + 0) * 1000}')
            if [ -n "$code" ] && [ "$code" != "000" ]; then
                P_HTTP="$code"
                P_TCP="OK"
                P_OK="1"
            else
                P_HTTP="FAIL"
            fi
            ;;
        *)
            if [ "$P_TCP" = "OK" ]; then
                P_OK="1"
                P_HTTP="TCP-ONLY"
            else
                P_HTTP="FAIL"
            fi
            ;;
    esac
}

run_probe_target() {
    local raw_target="$1"
    local interactive="${2:-1}"

    parse_target_host_port "$raw_target"
    if [ -z "$PROBE_HOST" ]; then
        printf "${C_RED}[!] Некорректный адрес.${C_RESET}\n"
        return 1
    fi

    printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА ПОДКЛЮЧЕНИЯ: %s:%s ===${C_RESET}\n" "$PROBE_HOST" "$PROBE_PORT"
    if [ "$PROBE_IS_IP" = "1" ]; then
        printf "  Тип: IP-адрес (%s)\n" "$PROBE_IP"
    else
        printf "  Тип: Домен -> IP: %s\n" "${PROBE_IP:-не разрешился DNS}"
        if printf "%s" "${PROBE_IP:-}" | grep -qE '^198\.1[89]\.'; then
            printf "  ${C_YELLOW}[!] ВНИМАНИЕ: домен резолвится в FakeIP (%s) — его перехватывает VPN/TProxy, а не zapret2!${C_RESET}\n" "$PROBE_IP"
        fi
    fi

    if [ -z "$PROBE_IP" ]; then
        printf "${C_RED}[!] DNS не смог разрешить '%s'. Проверьте написание или DNS на роутере.${C_RESET}\n" "$PROBE_HOST"
        return 1
    fi

    local rtt
    rtt=$(ping -c 1 -W 2 "$PROBE_IP" 2>/dev/null | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rtt" ]; then
        printf "  ICMP ping: ${C_GREEN}OK (%s мс)${C_RESET}\n\n" "$rtt"
    else
        printf "  ICMP ping: ${C_GRAY}нет ответа (возможно, закрыт на сервере)${C_RESET}\n\n"
    fi

    local saved_uci="${CACHE_DIR}/pre_probe_z2.uci"
    local saved_gf="$GAME_FILTER_MODE"
    local saved_ip="$IPSET_MODE"
    local saved_gudp="${GAME_UDP_STRATEGY:-stun_d2}"
    local saved_strat="$ACTIVE_STRATEGY"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

    local sdir
    sdir=$(strat_dir)
    if [ -z "$ACTIVE_STRATEGY" ] || [ ! -s "${sdir}/${ACTIVE_STRATEGY}" ]; then
        ensure_assets_present >/dev/null 2>&1 || true
        ACTIVE_STRATEGY="general (EXP).bat"
    fi

    printf "Режим проверки                   | TCP   | HTTP/TLS  | Размер   | Время\n"
    printf -- "---------------------------------+-------+-----------+----------+---------\n"

    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    sleep 1
    probe_once
    local d_ok="$P_OK" d_tcp="$P_TCP" d_http="$P_HTTP" d_bytes="$P_BYTES" d_ms="$P_MS"
    printf "1. Напрямую (без zapret2)        | %-5s | %-9s | %7sB | %4s мс\n" "$d_tcp" "$d_http" "$d_bytes" "$d_ms"

    local n_ok="0" n_tcp="SKIP" n_http="SKIP" n_bytes="0" n_ms="0"
    local g_ok="0" g_tcp="SKIP" g_http="SKIP" g_bytes="0" g_ms="0"

    if is_zapret2_installed; then
        GAME_FILTER_MODE="disabled"
        IPSET_MODE="any"
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
        probe_once
        n_ok="$P_OK"; n_tcp="$P_TCP"; n_http="$P_HTTP"; n_bytes="$P_BYTES"; n_ms="$P_MS"
        printf "2. Обычная (GameFilter=disabled) | %-5s | %-9s | %7sB | %4s мс\n" "$n_tcp" "$n_http" "$n_bytes" "$n_ms"

        GAME_FILTER_MODE="all"
        GAME_UDP_STRATEGY="stun_d2"
        IPSET_MODE="any"
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
        probe_once
        g_ok="$P_OK"; g_tcp="$P_TCP"; g_http="$P_HTTP"; g_bytes="$P_BYTES"; g_ms="$P_MS"
        printf "3. Игровая (GameFilter=all+stun) | %-5s | %-9s | %7sB | %4s мс\n" "$g_tcp" "$g_http" "$g_bytes" "$g_ms"
    fi

    # Restore previous state first before optional user action
    GAME_FILTER_MODE="$saved_gf"
    IPSET_MODE="$saved_ip"
    GAME_UDP_STRATEGY="$saved_gudp"
    ACTIVE_STRATEGY="$saved_strat"
    save_settings
    restore_zapret2_uci "$saved_uci" "$was_running"

    echo ""
    local rec=""
    if [ "$d_tcp" = "FAIL" ] && [ "$n_tcp" = "FAIL" ] && [ "$g_tcp" = "FAIL" ]; then
        printf "${C_YELLOW}Диагноз: не проходит даже TCP SYN до %s:%s.${C_RESET}\n" "$PROBE_IP" "$PROBE_PORT"
        printf "  Это блокировка по IP на уровне провайдера (или порт закрыт). DPI-обход (zapret2) это не пробивает.\n"
    elif [ "$g_ok" = "1" ] && [ "$n_ok" = "0" ]; then
        rec="game"
        printf "${C_GREEN}Рекомендация: работает ИГРОВАЯ стратегия (GameFilter=all + stun.bin/-d2): %sB / %sмс.${C_RESET}\n" "$g_bytes" "$g_ms"
    elif [ "$n_ok" = "1" ] && [ "$g_ok" = "0" ]; then
        rec="normal"
        printf "${C_GREEN}Рекомендация: работает ОБЫЧНАЯ стратегия (GameFilter=disabled): %sB / %sмс — игровая мешает.${C_RESET}\n" "$n_bytes" "$n_ms"
    elif [ "$g_ok" = "1" ] && [ "$n_ok" = "1" ]; then
        if [ "$g_bytes" -gt "$n_bytes" ] 2>/dev/null; then
            rec="game"
            printf "${C_GREEN}Рекомендация: работают оба режима, но ИГРОВАЯ скачала больше (%sB vs %sB).${C_RESET}\n" "$g_bytes" "$n_bytes"
        else
            rec="normal"
            printf "${C_GREEN}Рекомендация: работают оба режима (обычная: %sB / %sмс, игровая: %sB / %sмс).${C_RESET}\n" "$n_bytes" "$n_ms" "$g_bytes" "$g_ms"
        fi
    elif [ "$d_ok" = "1" ] && [ "$n_ok" = "0" ] && [ "$g_ok" = "0" ]; then
        rec="exclude"
        printf "${C_YELLOW}Рекомендация: напрямую работает, а zapret2 мешает! Добавьте '%s' в список исключений.${C_RESET}\n" "$PROBE_HOST"
    else
        printf "${C_RED}Диагноз: ответ не получен ни в одном режиме. Попробуйте подобрать другую основную стратегию.${C_RESET}\n"
    fi

    if [ "$interactive" = "1" ]; then
        echo ""
        echo "  Действия с проверенным адресом:"
        [ "$rec" = "game" ]   && echo "    1. Включить ИГРОВУЮ стратегию (GameFilter=all, stun_d2, IPSet=any)"
        [ "$rec" = "normal" ] && echo "    1. Включить ОБЫЧНУЮ стратегию (GameFilter=disabled, IPSet=any)"
        printf "    2. Добавить '%s' в мой список ОБХОДА\n" "$PROBE_HOST"
        printf "    3. Добавить '%s' в мой список ИСКЛЮЧЕНИЙ (не трогать через zapret2)\n" "$PROBE_HOST"
        echo "    0. Ничего не менять"
        printf "  Выбор: "
        local act=""
        ask_input act
        case "$act" in
            1)
                if [ "$rec" = "game" ]; then
                    GAME_FILTER_MODE="all"; GAME_UDP_STRATEGY="stun_d2"; IPSET_MODE="any"
                    silent_reapply_zapret2
                    printf "${C_GREEN}[OK] Игровая стратегия включена.${C_RESET}\n"
                elif [ "$rec" = "normal" ]; then
                    GAME_FILTER_MODE="disabled"; IPSET_MODE="any"
                    silent_reapply_zapret2
                    printf "${C_GREEN}[OK] Обычная стратегия включена.${C_RESET}\n"
                fi
                ;;
            2) add_to_user_bypass "$PROBE_HOST" || true ;;
            3) add_to_user_exclude "$PROBE_HOST" || true ;;
        esac
    fi
}

menu_probe_target() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА ПОДКЛЮЧЕНИЯ К IP ИЛИ ДОМЕНУ ===${C_RESET}\n"
    printf "${C_GRAY}Сравнит: напрямую (без zapret2) vs обычная стратегия vs игровая (all + stun.bin/-d2)${C_RESET}\n\n"
    printf "Примеры: example.com, 1.2.3.4:27015, 135.125.189.59:443, https://site.xyz\n"
    printf "Введите IP или домен (пусто — отмена): "
    local target_input=""
    ask_input target_input
    [ -z "$target_input" ] && return
    echo ""
    run_probe_target "$target_input" 1
    pause
}

# ==============================================================================
# AUTO SETUP (ONE-CLICK: INSTALL/UPDATE + ASSETS + OFFLOAD + BENCHMARK + APPLY)
# ==============================================================================
auto_setup_all() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== АВТОМАТИЧЕСКАЯ НАСТРОЙКА Z2FLOW ===${C_RESET}\n\n"
    print_quick_warnings

    local latest_tag cur_ver
    latest_tag=$(get_latest_zapret2_tag)

    if ! is_zapret2_installed; then
        printf "${C_CYAN}[1/4] zapret2 не установлен — устанавливаю последнюю версию...${C_RESET}\n"
        install_zapret2_latest || return 1
    else
        cur_ver=$(get_zapret2_version)
        local latest_num="${latest_tag#v}"
        if [ -n "$latest_num" ] && ! printf '%s' "$cur_ver" | grep -q "$latest_num"; then
            printf "${C_CYAN}[1/4] Найдено обновление zapret2 (%s -> %s) — обновляю...${C_RESET}\n" "$cur_ver" "$latest_tag"
            install_zapret2_latest || true
        else
            printf "${C_GREEN}[1/4] zapret2 актуален (%s).${C_RESET}\n" "$cur_ver"
        fi
    fi

    printf "\n${C_CYAN}[2/4] Синхронизирую стратегии, листы, фейки и Lua-скрипты Flowseal...${C_RESET}\n"
    update_flowseal_assets || return 1

    printf "\n${C_CYAN}[3/4] Настраиваю Flow Offloading (hardware в zapret2, fw4=0/0)...${C_RESET}\n"
    apply_flow_offloading "hardware" 0

    printf "\n${C_CYAN}[4/4] Подбираю самую быструю и стабильную стратегию...${C_RESET}\n"
    local list_file="${CACHE_DIR}/strategies.list"
    local test_list="${CACHE_DIR}/bench_targets.list"
    local results_file="${CACHE_DIR}/bench_results.txt"
    local sorted_file="${CACHE_DIR}/bench_sorted.txt"

    write_quick_bench_list "$list_file" "$test_list"
    : > "$results_file"

    print_bench_header
    run_bench_batch "$test_list" "$results_file" "" 0
    sort -nr "$results_file" > "$sorted_file"

    local best_score best_ms best_strat
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    if [ "${best_score:-0}" -lt 8 ] 2>/dev/null; then
        printf "\n${C_YELLOW}[*] В быстром наборе лучший результат %s/9 — проверяю остальные стратегии...${C_RESET}\n" "${best_score:-0}"
        grep '^general' "$list_file" > "${CACHE_DIR}/all_general.list"
        run_bench_batch "${CACHE_DIR}/all_general.list" "$results_file" "$test_list" 1
        sort -nr "$results_file" > "$sorted_file"
        best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
        best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
        best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)
    fi

    # If no single strategy hit 9/9, try assembling a Hybrid strategy from the best per-service winners!
    if [ "${best_score:-0}" -lt 9 ] 2>/dev/null && select_category_winners "$sorted_file"; then
        if [ "$HYB_YT_STRAT" != "$HYB_DC_STRAT" ] || [ "$HYB_DC_STRAT" != "$HYB_WEB_STRAT" ]; then
            printf "\n${C_CYAN}[*] Ни одна одиночная не выбила 9/9 — пробую собрать гибрид из лучших блоков...${C_RESET}\n"
            if generate_hybrid_bat "$HYB_YT_STRAT" "$HYB_DC_STRAT" "$HYB_WEB_STRAT" && convert_and_apply_bat "$HYBRID_STRAT_NAME" 1; then
                local h_row h_sc h_ms
                h_row=$(eval_one_strategy "$HYBRID_STRAT_NAME")
                h_sc=$(printf "%s" "$h_row" | cut -d'|' -f2)
                h_ms=$(printf "%s" "$h_row" | cut -d'|' -f3)
                if [ "${h_sc:-0}" -gt "${best_score:-0}" ] 2>/dev/null; then
                    best_strat="$HYBRID_STRAT_NAME"
                    best_score="$h_sc"
                    best_ms="$h_ms"
                fi
            fi
        fi
    fi

    echo ""
    if [ -n "$best_strat" ]; then
        convert_and_apply_bat "$best_strat" 0
        printf "\n${C_BOLD}${C_GREEN}=== АВТОНАСТРОЙКА ЗАВЕРШЕНА ===${C_RESET}\n"
        printf "  zapret2:    %s\n" "$(get_zapret2_version)"
        printf "  Стратегия:  %s (%s/9, %s мс)\n" "$best_strat" "$best_score" "$best_ms"
        printf "  Offloading: %s\n" "$(get_flowoffload_status)"
    else
        printf "${C_RED}[!] Не удалось подобрать стратегию.${C_RESET}\n"
    fi
}

# ==============================================================================
# SUBMENU 3: TESTS, HYBRID BUILDER & DIAGNOSTICS
# ==============================================================================
menu_tests_and_diagnostics() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== ТЕСТЫ, ГИБРИД И ДИАГНОСТИКА ===${C_RESET}\n"
        printf "  Стратегия: ${C_CYAN}%s${C_RESET} | GameFilter: ${C_CYAN}%s(%s)${C_RESET} | YT: ${C_CYAN}%s${C_RESET}\n\n" \
            "$(get_current_strategy)" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}" "$YOUTUBE_WS_MODE"

        echo "  1. Тест и рейтинг стратегий Flowseal (быстрый 8 шт. / полный все)"
        printf "  ${C_CYAN}2. Собрать СВОЮ гибридную стратегию (лучшее для YouTube + Discord + CDN)${C_RESET}\n"
        echo "  3. Тест игр (EU-узлы, высокие порты, UDP STUN, ICMP)"
        echo "  4. Автоподбор лучшего режима Game Filter для игр"
        echo "  5. Проверить свой IP или домен (+ добавить в обход или исключения)"
        echo "  6. Проверить сервисы Google и видеосерверы *.googlevideo.com"
        echo "  7. Диагностика роутера (FakeIP, fw4 offload, nftables, память)"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) run_benchmark_menu ;;
            2) menu_hybrid_builder ;;
            3)
                clear_screen
                printf "${C_BOLD}Выполняю тест игровой связности...${C_RESET}\n\n"
                run_games_check 0
                if [ "$IPSET_MODE" != "any" ]; then
                    printf "\n${C_YELLOW}Подсказка: сейчас IPSet=%s. Для зарубежных игровых IP рекомендуется IPSet=any.${C_RESET}\n" "$IPSET_MODE"
                fi
                pause
                ;;
            4) auto_tune_game_filter; pause ;;
            5) menu_probe_target ;;
            6) clear_screen; run_google_check; pause ;;
            7) run_diagnostics; pause ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# SUBMENU 4: BYPASS, GAME & ACCELERATION SETTINGS
# ==============================================================================
menu_settings() {
    while true; do
        clear_screen
        local dbg_state="ВЫКЛ"
        [ "$(get_debug_log_enabled)" = "1" ] && dbg_state="ВКЛ"

        printf "${C_BOLD}${C_CYAN}=== НАСТРОЙКИ ОБХОДА, ИГР И УСКОРЕНИЯ ===${C_RESET}\n"
        printf "${C_GRAY}(все изменения автоматически и тихо применяются к zapret2)${C_RESET}\n\n"
        printf "  1. Game Filter (режим игр)        [%s]\n" "$GAME_FILTER_MODE"
        printf "  2. UDP-стратегия игр              [%s]\n" "${GAME_UDP_STRATEGY:-stun_d2}"
        printf "  3. IPSet Filter (охват IP)        [%s]\n" "$IPSET_MODE"
        printf "  4. YouTube / *.googlevideo.com    [%s]\n" "$YOUTUBE_WS_MODE"
        printf "  5. Режим TTL фейков               [%s]\n" "$(get_ttl_label)"
        printf "  6. Flow Offloading (ускорение)    [%s]\n" "$(get_flowoffload_status)"
        printf "  7. Debug-лог zapret2 (для LuCI)   [%s]\n" "$dbg_state"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch="" sub=""
        ask_input ch
        case "$ch" in
            1)
                echo ""
                echo "  Режим Game Filter:"
                echo "    1) disabled — выкл"
                echo "    2) tcp      — только TCP 1024-65535"
                echo "    3) udp      — только UDP 1024-65535"
                echo "    4) all      — TCP + UDP 1024-65535 (максимальный охват игр)"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) GAME_FILTER_MODE="disabled"; silent_reapply_zapret2 ;;
                    2) GAME_FILTER_MODE="tcp"; silent_reapply_zapret2 ;;
                    3) GAME_FILTER_MODE="udp"; silent_reapply_zapret2 ;;
                    4) GAME_FILTER_MODE="all"; silent_reapply_zapret2 ;;
                esac
                ;;
            2)
                if [ "${GAME_UDP_STRATEGY:-stun_d2}" = "stun_d2" ]; then
                    GAME_UDP_STRATEGY="flowseal"
                else
                    GAME_UDP_STRATEGY="stun_d2"
                fi
                silent_reapply_zapret2
                ;;
            3)
                echo ""
                echo "  Режим IPSet Filter:"
                echo "    1) any    — все зарубежные IP (рекомендуется для сайтов и игр)"
                echo "    2) loaded — только список подсетей Flowseal"
                echo "    3) none   — отключить обход по IP (только по доменам)"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) IPSET_MODE="any"; silent_reapply_zapret2 ;;
                    2) IPSET_MODE="loaded"; silent_reapply_zapret2 ;;
                    3) IPSET_MODE="none"; silent_reapply_zapret2 ;;
                esac
                ;;
            4)
                echo ""
                echo "  Профиль YouTube и *.googlevideo.com:"
                echo "    1) hostfakesplit — рекомендуется (работает и на Shorts/TV 3-хоповых GGC, и на дальних CDN)"
                echo "    2) ws-disorder   — wssize + multidisorder"
                echo "    3) ws-disorder2  — wssize + multidisorder2"
                echo "    4) ws-fake       — wssize + fake + multidisorder"
                echo "    5) disabled      — использовать только профиль из .bat"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) YOUTUBE_WS_MODE="hostfakesplit"; silent_reapply_zapret2 ;;
                    2) YOUTUBE_WS_MODE="ws-disorder"; silent_reapply_zapret2 ;;
                    3) YOUTUBE_WS_MODE="ws-disorder2"; silent_reapply_zapret2 ;;
                    4) YOUTUBE_WS_MODE="ws-fake"; silent_reapply_zapret2 ;;
                    5) YOUTUBE_WS_MODE="disabled"; silent_reapply_zapret2 ;;
                esac
                ;;
            5)
                echo ""
                echo "  Режим TTL для fake-пакетов:"
                echo "    1) ttl5    — фиксированный ip_ttl=5 (надёжно на большинстве ТСПУ)"
                echo "    2) autottl — ip_autottl=-2,3-20 на TCP + ip_ttl=${TTL_CUSTOM} на UDP"
                echo "    3) custom  — задать свой фиксированный ip_ttl (1..19)"
                echo "    4) off     — ничего не добавлять (чистый .bat из Flowseal)"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) TTL_MODE="ttl5"; silent_reapply_zapret2 ;;
                    2) TTL_MODE="autottl"; silent_reapply_zapret2 ;;
                    3)
                        printf "  Введите число TTL (например, 4..8): "
                        local tv=""
                        ask_input tv
                        case "$tv" in
                            [1-9]|1[0-9]) TTL_CUSTOM="$tv"; TTL_MODE="custom"; silent_reapply_zapret2 ;;
                        esac
                        ;;
                    4) TTL_MODE="off"; silent_reapply_zapret2 ;;
                esac
                ;;
            6)
                echo ""
                echo "  Режим Flow Offloading:"
                echo "    1) hardware в zapret2 + выкл в fw4 (Рекомендуется: максимальная скорость)"
                echo "    2) software в zapret2 + выкл в fw4"
                echo "    3) none     — отключить везде"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) apply_flow_offloading "hardware" 1 ;;
                    2) apply_flow_offloading "software" 1 ;;
                    3) apply_flow_offloading "none" 1 ;;
                esac
                ;;
            7)
                if is_zapret2_installed; then
                    if [ "$(get_debug_log_enabled)" = "1" ]; then
                        uci set zapret2.config.DAEMON_LOG_ENABLE='0'
                        uci commit zapret2
                        rm -f "$Z2_DBG_LOG"
                    else
                        uci set zapret2.config.DAEMON_LOG_ENABLE='1'
                        uci commit zapret2
                    fi
                    silent_reapply_zapret2
                fi
                ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# SUBMENU 6: SERVICE, UPDATES & BACKUPS
# ==============================================================================
menu_backup_restore() {
    clear_screen
    local bdir="$BACKUP_DIR"
    is_low_flash && bdir="/tmp/z2flow_backups"
    mkdir -p "$bdir"

    printf "${C_BOLD}Бэкап / Восстановление конфигурации zapret2:${C_RESET}\n"
    printf "${C_GRAY}Папка: %s${C_RESET}\n\n" "$bdir"
    echo "  1. Сохранить бэкап текущей стратегии"
    echo "  2. Восстановить из бэкапа"
    echo "  0. Назад"
    printf "\nВыбор: "
    local ch=""
    ask_input ch
    case "$ch" in
        1)
            local ts file
            ts=$(date +%Y%m%d_%H%M%S)
            file="${bdir}/zapret2_${ts}.tar.gz"
            tar -czf "$file" /etc/config/zapret2 /etc/z2flow /opt/zapret2/lua/flowseal-blobs.lua /opt/zapret2/lua/wssize-*.lua /opt/zapret2/files/fake/flowseal /opt/zapret2/ipset/flowseal "$USER_HOSTS_FILE" "$USER_HOSTS_EXCL_FILE" "$USER_IP_FILE" "$USER_IP_EXCL_FILE" 2>/dev/null || \
                tar -czf "$file" /etc/config/zapret2 /etc/z2flow 2>/dev/null
            printf "${C_GREEN}[OK] Бэкап сохранён: %s${C_RESET}\n" "$file"
            pause
            ;;
        2)
            local i=0 f list="${CACHE_DIR}/backups.list" num=""
            ls -1t "${bdir}"/*.tar.gz 2>/dev/null > "$list" || true
            if [ ! -s "$list" ]; then
                printf "${C_YELLOW}Бэкапов пока нет.${C_RESET}\n"
                pause
                return
            fi
            while IFS= read -r f; do
                i=$((i + 1))
                printf "  %2d. %s\n" "$i" "$(basename "$f")"
            done < "$list"
            printf "Выберите номер (0 - отмена): "
            ask_input num
            [ -z "$num" ] || [ "$num" = "0" ] && return
            case "$num" in *[!0-9]*) return ;; esac
            f=$(sed -n "${num}p" "$list")
            if [ -n "$f" ] && [ -f "$f" ]; then
                tar -xzf "$f" -C /
                load_settings
                /opt/zapret2/sync_config.sh >/dev/null 2>&1
                /etc/init.d/zapret2 restart >/dev/null 2>&1
                printf "${C_GREEN}[OK] Восстановлено из %s${C_RESET}\n" "$(basename "$f")"
                pause
            fi
            ;;
    esac
}

install_self_binary() {
    clear_screen
    printf "${C_CYAN}[*] Обновляю /usr/bin/z2flow с GitHub...${C_RESET}\n"
    if http_get "$Z2FLOW_SELF_URL" "/usr/bin/z2flow.tmp"; then
        tr -d '\r' < "/usr/bin/z2flow.tmp" > "/usr/bin/z2flow"
        rm -f "/usr/bin/z2flow.tmp"
        chmod +x /usr/bin/z2flow
        printf "${C_GREEN}[OK] Готово! Теперь менеджер запускается командой: z2flow${C_RESET}\n"
    else
        rm -f "/usr/bin/z2flow.tmp"
        printf "${C_RED}[!] Не удалось скачать %s${C_RESET}\n" "$Z2FLOW_SELF_URL"
    fi
}

menu_service() {
    while true; do
        clear_screen
        local z2_label="НЕ УСТАНОВЛЕН"
        is_zapret2_installed && z2_label="$(get_zapret2_version)"

        printf "${C_BOLD}${C_CYAN}=== СЕРВИС, ОБНОВЛЕНИЯ И БЭКАП ===${C_RESET}\n\n"
        echo "  1. Обновить стратегии, листы, фейки и Lua-скрипты Flowseal"
        echo "  2. Обновить только список исключений с GitHub (z2flow)"
        echo "  3. Перезапустить службу zapret2"
        echo "  4. Бэкап / Восстановление конфигурации"
        printf "  5. Пакет zapret2 [%s] — Установить / Обновить / Удалить\n" "$z2_label"
        echo "  6. Установить / обновить команду 'z2flow' в /usr/bin/z2flow"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) clear_screen; update_flowseal_assets && silent_reapply_zapret2; pause ;;
            2) clear_screen; update_exclude_from_repo && silent_reapply_zapret2; pause ;;
            3)
                clear_screen
                if is_zapret2_installed; then
                    /opt/zapret2/sync_config.sh >/dev/null 2>&1
                    /etc/init.d/zapret2 restart
                    printf "${C_GREEN}[OK] Служба zapret2 перезапущена.${C_RESET}\n"
                else
                    printf "${C_YELLOW}[!] zapret2 не установлен.${C_RESET}\n"
                fi
                pause
                ;;
            4) menu_backup_restore ;;
            5) menu_install_remove_zapret2 ;;
            6) install_self_binary; pause ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# COMPACT MAIN MENU (6 CLEAN SECTIONS)
# ==============================================================================
show_menu() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}============================================================${C_RESET}\n"
        printf "${C_BOLD}   Z2FLOW v%s — Flowseal -> OpenWrt zapret2 Manager${C_RESET}\n" "$Z2FLOW_VERSION"
        printf "${C_CYAN}============================================================${C_RESET}\n"

        if is_zapret2_installed; then
            if is_zapret2_running; then
                printf "  zapret2:     ${C_GREEN}Установлен (%s) | ЗАПУЩЕН${C_RESET}\n" "$(get_zapret2_version)"
            else
                printf "  zapret2:     ${C_YELLOW}Установлен (%s) | ОСТАНОВЛЕН${C_RESET}\n" "$(get_zapret2_version)"
            fi
        else
            printf "  zapret2:     ${C_RED}НЕ УСТАНОВЛЕН${C_RESET}\n"
        fi

        printf "  Стратегия:   ${C_CYAN}%s${C_RESET}\n" "$(get_current_strategy)"
        printf "  Offloading:  %s\n" "$(get_flowoffload_status)"
        printf "  Параметры:   Game=%s(%s) | IPSet=%s | YT=%s | TTL=%s\n" \
            "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}" "$IPSET_MODE" "$YOUTUBE_WS_MODE" "$TTL_MODE"
        if [ "$(get_debug_log_enabled)" = "1" ]; then
            printf "  Отладка:     ${C_YELLOW}Debug-лог ВКЛ (отключите после проверки в п.4 -> п.7)${C_RESET}\n"
        fi
        print_quick_warnings
        printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n"

        printf "  ${C_GREEN}1. Автоматическая настройка (в 1 клик: установка + подбор лучшей)${C_RESET}\n"
        echo "  2. Выбрать стратегию (Flowseal или собранная гибридная)"
        echo "  3. Тесты, сборка своей гибридной стратегии и диагностика"
        echo "  4. Настройки обхода и игр (GameFilter, IPSet, YouTube, TTL, Offload)"
        echo "  5. Мои домены и IP (список обхода и список исключений)"
        echo "  6. Сервис и обновления (обновить листы, бэкап, zapret2, z2flow)"
        echo "  0. Выход"
        printf "${C_CYAN}============================================================${C_RESET}\n"
        printf "Выберите пункт (0-6): "
        local choice=""
        ask_input choice

        case "$choice" in
            1) auto_setup_all; pause ;;
            2) menu_select_strategy ;;
            3) menu_tests_and_diagnostics ;;
            4) menu_settings ;;
            5) menu_user_domains ;;
            6) menu_service ;;
            0) clear_screen; exit 0 ;;
        esac
    done
}

# Non-interactive CLI subcommands
init_dirs
load_settings

case "${1:-}" in
    --auto)          auto_setup_all ;;
    --hybrid)        run_hybrid_cli "${2:-quick}" ;;
    --games)         ensure_assets_present >/dev/null && run_games_check 0 ;;
    --google)        ensure_assets_present >/dev/null && run_google_check ;;
    --probe)         ensure_assets_present >/dev/null && run_probe_target "${2:-}" 0 ;;
    --add-bypass)    add_to_user_bypass "${2:-}" ;;
    --add-exclude)   add_to_user_exclude "${2:-}" ;;
    --update-assets) update_flowseal_assets && silent_reapply_zapret2 ;;
    --update-exclude) update_exclude_from_repo && silent_reapply_zapret2 ;;
    --doctor)        run_diagnostics ;;
    --list)          ensure_assets_present >/dev/null && cat "${CACHE_DIR}/strategies.list" ;;
    --apply)         ensure_assets_present && convert_and_apply_bat "${2:-}" 0 ;;
    --status)
        echo "version=${Z2FLOW_VERSION}"
        echo "installed=$(is_zapret2_installed && echo 1 || echo 0)"
        echo "running=$(is_zapret2_running && echo 1 || echo 0)"
        echo "strategy=$(get_current_strategy)"
        echo "offload=$(get_flowoffload_status)"
        echo "youtube_mode=${YOUTUBE_WS_MODE}"
        echo "ttl_mode=${TTL_MODE}"
        echo "debug_log=$(get_debug_log_enabled)"
        ;;
    *)               show_menu ;;
esac
