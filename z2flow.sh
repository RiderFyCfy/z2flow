#!/bin/sh
# z2flow v2.17 - Flowseal zapret-discord-youtube -> OpenWrt zapret2 (1andrevich) Manager & Hybrid Builder
# Works on OpenWrt BusyBox ash (apk & opkg), zero GitHub API rate-limit issues, no Python/jq required.

set -u

Z2FLOW_VERSION="2.17"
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
BC2_STRAT_NAME="custom (BLOCKCHECK2).bat"
BC2_BIN="/opt/zapret2/blockcheck2.sh"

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
GAME_UDP_STRATEGY="flowseal"    # flowseal (default .bat) | quic_ttl3 (quic_4pda+ACTIVE_GAME ttl=3) | stun_d2 (legacy stun.bin + -d2)
IPSET_MODE="any"                # any | loaded | none
YOUTUBE_WS_MODE="multisplit"    # multisplit | multidisorder | hostfakesplit | ws-hfs | ws-disorder | ws-disorder2 | ws-fake | disabled
STRIP_IP_ID_ZERO="0"            # 0 = keep raw Flowseal flags; 1 = strip :ip_id=zero (auto-detected by probe_dpi_flags in Auto-Setup)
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
    local _val="" _rc=0
    if (exec </dev/tty) 2>/dev/null; then
        IFS= read -r _val </dev/tty || _rc=$?
    else
        IFS= read -r _val || _rc=$?
    fi
    _val=$(printf '%s' "$_val" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    eval "$1=\"\$_val\""
    return $_rc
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
    kb=$(df -Pk /overlay 2>/dev/null | awk 'NR==2 {print $4}')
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
STRIP_IP_ID_ZERO='${STRIP_IP_ID_ZERO:-0}'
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
    pidof nfqws2 >/dev/null 2>&1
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
        "$(overlay_free_kb)" "$(df -Pk /tmp 2>/dev/null | awk 'NR==2 {print $4}')"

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
    if [ "$pm" = "unknown" ]; then
        printf "${C_RED}[!] Не найден пакетный менеджер (apk или opkg).${C_RESET}\n"
        return 1
    fi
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
        opkg install --force-reinstall "/tmp/${z2_pkg}" "/tmp/${luci_pkg}" || opkg install --force-reinstall "/tmp/${z2_pkg}"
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
    if [ "$pm" = "unknown" ]; then
        printf "${C_RED}[!] Не найден пакетный менеджер (apk или opkg).${C_RESET}\n"
        return 1
    fi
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
    ensure_user_lists
    local tmp_ex="${CACHE_DIR}/repo_exclude.txt"
    local merged="${CACHE_DIR}/merged_exclude.txt"
    if http_get "$USER_EXCLUDE_URL" "$tmp_ex" 2>/dev/null && [ -s "$tmp_ex" ]; then
        # Merge repo exclusions with existing user exclusions while respecting explicit bypass entries
        {
            tr -d '\r' < "$tmp_ex"
            [ -f "$USER_HOSTS_EXCL_FILE" ] && tr -d '\r' < "$USER_HOSTS_EXCL_FILE"
        } | sed -e 's/^[[:space:]]*//;s/[[:space:]]*$//' -e '/^$/d' -e '/^domain\.example\.abc$/d' | \
        awk -v bypass_f="$USER_HOSTS_FILE" '
            BEGIN {
                while ((getline b < bypass_f) > 0) {
                    gsub(/\r/, "", b); sub(/^[ \t]+/, "", b); sub(/[ \t]+$/, "", b)
                    if (b != "" && b !~ /^#/ && b != "domain.example.abc") skip[b] = 1
                }
                close(bypass_f)
            }
            !skip[$0] && !seen[$0]++ { print $0 }
        ' > "$merged"
        if [ -s "$merged" ]; then
            mv -f "$merged" "$USER_HOSTS_EXCL_FILE"
        fi
        rm -f "$tmp_ex" "$merged"
        printf "  ${C_GREEN}OK${C_RESET} %s (%s строк, с сохранением ваших записей) <- GitHub\n" "$USER_HOSTS_EXCL_FILE" "$(wc -l < "$USER_HOSTS_EXCL_FILE")"
        return 0
    fi
    rm -f "$tmp_ex" "$merged"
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

    # Update general*.bat only if archive actually contains strategies (preserve custom*.bat)
    local bat_count=0 bf
    for bf in "${src_root}"/general*.bat; do
        [ -f "$bf" ] && bat_count=$((bat_count + 1))
    done
    if [ "$bat_count" -gt 0 ]; then
        rm -f "${sdir}"/general*.bat 2>/dev/null || true
        bat_count=0
        for bf in "${src_root}"/general*.bat; do
            [ -f "$bf" ] || continue
            cp -f "$bf" "${sdir}/$(basename "$bf")"
            bat_count=$((bat_count + 1))
        done
    fi
    printf "  ${C_GREEN}OK${C_RESET} Стратегии .bat: %d шт.\n" "$bat_count"

    local lua_count=0 lf base_lf
    for lf in "${src_root}"/lua/*.lua; do
        [ -f "$lf" ] || continue
        base_lf=$(basename "$lf")
        case "$base_lf" in
            zapret-*.lua) continue ;;
            blobs.lua)
                tr -d '\r' < "$lf" | \
                    sed 's|local folders = {[[:space:]]*"",[[:space:]]*"bin/"[[:space:]]*}|local folders = { "/opt/zapret2/files/fake/flowseal/", "/opt/zapret2/files/fake/" }|' \
                    > "${Z2_LUA}/flowseal-blobs.lua"
                lua_count=$((lua_count + 1))
                ;;
            *)
                tr -d '\r' < "$lf" > "${Z2_LUA}/${base_lf}"
                lua_count=$((lua_count + 1))
                ;;
        esac
    done
    ensure_wssize_noscale_lua
    printf "  ${C_GREEN}OK${C_RESET} Lua-скрипты: %d шт. (+ wssize-noscale.lua)\n" "$lua_count"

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

ensure_wssize_noscale_lua() {
    mkdir -p "$Z2_LUA"
    local f="${Z2_LUA}/wssize-noscale.lua"
    cat > "$f" <<'LUAEOF'
-- RFC 7323 clean unscaled window for GooglevideoWS + Hardware Flow Offloading:
-- Stripping TCP_KIND_SCALE from outgoing SYN forces the server to omit Window Scale
-- in SYN-ACK, so BOTH client and server negotiate scale=0 (64 KB unscaled).
-- After handshake wssize forced_cutoff, the client advertises full 64 KB unscaled
-- window with ZERO scale mismatch when HW Flow Offloading takes over.
function wssize_strip_scale(ctx, desync)
    local tcp = desync.dis and desync.dis.tcp
    if not tcp then
        if not desync.dis.icmp then instance_cutoff_shim(ctx, desync) end
        return
    end
    direction_cutoff_opposite(ctx, desync)
    if not desync.outgoing then return end
    local flags = bitand(tcp.th_flags, TH_SYN + TH_ACK + TH_RST)
    if flags == TH_SYN and tcp.options then
        local idx = find_tcp_option(tcp.options, TCP_KIND_SCALE)
        if idx then
            table.remove(tcp.options, idx)
            instance_cutoff_shim(ctx, desync)
            return VERDICT_MODIFY
        end
    end
    instance_cutoff_shim(ctx, desync)
end
LUAEOF
    chmod 644 "$f" 2>/dev/null || true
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
    local strat_name="${1:-}"
    local quiet="${2:-0}"
    if [ -z "$strat_name" ]; then
        [ "$quiet" = "0" ] && printf "${C_RED}[!] Не указано имя стратегии.${C_RESET}\n"
        return 1
    fi
    local sdir bat_file out_opt
    sdir=$(strat_dir)
    bat_file="${sdir}/${strat_name}"
    out_opt="${CACHE_DIR}/converted_opt.txt"

    if [ ! -f "$bat_file" ] || [ ! -s "$bat_file" ]; then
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

    local gf_tcp="12" gf_udp="12" ports_tcp="80,443,2053,2083,2087,2096,8443" ports_udp="443,19294-19344,50000-65535"
    case "$GAME_FILTER_MODE" in
        all)
            gf_tcp="$GAME_TCP_RANGE"; gf_udp="$GAME_UDP_RANGE"
            if [ "$GAME_TCP_RANGE" = "1024-65535" ]; then
                ports_tcp="80,443,${GAME_TCP_RANGE}"
            else
                ports_tcp="80,443,2053,2083,2087,2096,8443,${GAME_TCP_RANGE}"
            fi
            if [ "$GAME_UDP_RANGE" = "1024-65535" ]; then
                ports_udp="443,${GAME_UDP_RANGE}"
            else
                ports_udp="443,19294-19344,50000-65535,${GAME_UDP_RANGE}"
            fi
            ;;
        tcp)
            gf_tcp="$GAME_TCP_RANGE"
            if [ "$GAME_TCP_RANGE" = "1024-65535" ]; then
                ports_tcp="80,443,${GAME_TCP_RANGE}"
            else
                ports_tcp="80,443,2053,2083,2087,2096,8443,${GAME_TCP_RANGE}"
            fi
            ;;
        udp)
            gf_udp="$GAME_UDP_RANGE"
            if [ "$GAME_UDP_RANGE" = "1024-65535" ]; then
                ports_udp="443,${GAME_UDP_RANGE}"
            else
                ports_udp="443,19294-19344,50000-65535,${GAME_UDP_RANGE}"
            fi
            ;;
    esac

    local is_bc2=0
    [ "$strat_name" = "$BC2_STRAT_NAME" ] && is_bc2=1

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
    local yt_quic_drop="--name=Youtube_Quic_Drop
--filter-udp=443
--filter-l7=quic
--hostlist-domains=youtube.com,googlevideo.com,ytimg.com,ggpht.com,youtu.be,youtubei.googleapis.com,youtube-nocookie.com,youtubekids.com,youtube.googleapis.com,wide-youtube.l.google.com,youtube-ui.l.google.com,yt-video-upload.l.google.com,jnn-pa.googleapis.com
${u_excl}
--payload=quic_initial
--lua-desync=drop
--new"

    if [ "$is_bc2" = "0" ]; then
    case "$YOUTUBE_WS_MODE" in
        multidisorder)
            # Clean multidisorder without ip_id=zero or wssize (bypasses local & EU GGC DPI, full HW Offload speed, works on Windows/Phone/TV) + QUIC drop
            yws_profile="${yt_quic_drop}
--name=Googlevideo
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=multidisorder:pos=1,midsld
--new"
            ;;
        multisplit)
            # Clean multisplit with seqovl=1 without ip_id=zero or wssize + QUIC drop
            yws_profile="${yt_quic_drop}
--name=Googlevideo
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=multisplit:pos=1,midsld:seqovl=1
--new"
            ;;
        multisplit-ipid)
            # Internal A/B probe profile: multisplit WITH :ip_id=zero to test whether ISP drops IP-ID=0 packets
            yws_profile="${yt_quic_drop}
--name=Googlevideo
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=multisplit:pos=1,midsld:seqovl=1:ip_id=zero
--new"
            ;;
        ws-hfs)
            # RFC 7323 strip_scale + wssize:wsize=1 + hostfakesplit:nofake2 (100% GGC + full HW Offload speed) + QUIC drop
            ensure_wssize_noscale_lua
            if [ -f "${Z2_LUA}/wssize-retry.lua" ]; then
                yws_opts="--ipcache-hostname=1
--lua-init=@${Z2_LUA}/wssize-noscale.lua
--lua-init=@${Z2_LUA}/wssize-retry.lua"
                yws_profile="${yt_quic_drop}
--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=all
--in-range=-s1
--lua-desync=wssize_first_retry
--lua-desync=wssize_strip_scale
--in-range=x
--lua-desync=wssize:wsize=1
--payload=tls_client_hello
--lua-desync=hostfakesplit:host=www.google.com:nofake2:tcp_ts=-600000:ip_id=zero:repeats=4
--new"
            else
                yws_profile="${yt_quic_drop}
--name=Googlevideo_HFS
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=hostfakesplit:host=www.google.com:nofake2:tcp_ts=-600000:ip_id=zero:repeats=4
--new"
            fi
            ;;
        hostfakesplit)
            # Dedicated *.googlevideo.com PAWS profile without wssize + YouTube QUIC drop
            yws_profile="${yt_quic_drop}
--name=Googlevideo_HFS
--filter-tcp=443
--hostlist-domains=googlevideo.com
${u_excl}
--payload=tls_client_hello
--lua-desync=hostfakesplit:host=www.google.com:nofake2:tcp_ts=-600000:ip_id=zero:repeats=4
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
            yws_profile="${yt_quic_drop}
--name=GooglevideoWS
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
    fi

    local safe_comment
    safe_comment=$(printf "Flowseal_%s" "$strat_name" | sed -e 's/\.bat$//' -e 's/[^A-Za-z0-9_.-]/_/g')

    awk \
        -v comment="$safe_comment" \
        -v is_bc2="$is_bc2" \
        -v z2_lists="${Z2_LISTS}/" \
        -v u_hosts="$USER_HOSTS_FILE" \
        -v u_hosts_excl="$USER_HOSTS_EXCL_FILE" \
        -v u_ip="$USER_IP_FILE" \
        -v u_ip_excl="$USER_IP_EXCL_FILE" \
        -v z2_fake="${Z2_FAKE}/" \
        -v z2_lua="${Z2_LUA}/" \
        -v gf_tcp="$gf_tcp" \
        -v gf_udp="$gf_udp" \
        -v game_udp_strat="${GAME_UDP_STRATEGY:-flowseal}" \
        -v ipset_mode="$IPSET_MODE" \
        -v strip_ipid="${STRIP_IP_ID_ZERO:-0}" \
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
            if (tok == "--hostlist-exclude=" u_hosts_excl || tok == "--ipset-exclude=" u_ip_excl || tok == "--import=i") {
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
            if (yws_profile != "") {
                yp = yws_profile
                if (strip_ipid == 1) {
                    gsub(/:ip_id=zero/, "", yp)
                    gsub(/ip_id=zero:/, "", yp)
                }
                print yp
            }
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

            if (is_bc2 == "0" && name == "GameFilter_UDP" && (game_udp_strat == "stun_d2" || game_udp_strat == "quic_ttl3")) {
                skip_mode = "emit_new"
                print "--name=GameFilter_UDP"
                print "--filter-udp=" gf_udp
                if (ipset_mode != "any") print "--ipset=" z2_lists "ipset-all.txt"
                print "--import=i"
                if (game_udp_strat == "quic_ttl3") {
                    print "--out-range=-n4"
                    print "--payload=all"
                    print "--lua-desync=fake:blob=quic_4pda:ip_ttl=3:repeats=4:payload=all"
                    print "--lua-desync=fake:blob=ACTIVE_GAME:ip_ttl=3:repeats=4:payload=all"
                } else {
                    print "--out-range=-d2"
                    print "--payload=all"
                    if (ttl_mode == "custom" || ttl_mode == "autottl") {
                        print "--lua-desync=fake:blob=stun:ip_ttl=" ttl_custom ":repeats=6:payload=all"
                    } else if (ttl_mode == "off") {
                        print "--lua-desync=fake:blob=stun:repeats=6:payload=all"
                    } else {
                        print "--lua-desync=fake:blob=stun:ip_ttl=5:repeats=6:payload=all"
                    }
                }
                next
            }

            if (name == "Domain_TLS" && (has_user_dom == 1 || has_user_ip == 1)) {
                in_dtls = 1
                dtls_all[++dtls_all_n] = "--name=Domain_TLS"
                next
            }

            print "--name=" name
            # Ensure Youtube, Googlevideo, and Discord_Media also respect user exclusions
            if (name == "Youtube" || name == "Googlevideo" || name == "Discord_Media") {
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

        # Ensure Youtube hostfakesplit has repeats=4 for rock-solid reliability on YouTube API (skip for custom blockcheck2)
        if (is_bc2 == "0" && cur_name == "Youtube" && (yws_mode == "hostfakesplit" || yws_mode == "ws-hfs") && $0 ~ /^--lua-desync=hostfakesplit:/ && $0 !~ /repeats=/) {
            $0 = $0 ":repeats=4"
        }

        if (is_bc2 == "0" && $0 ~ /^--lua-desync=fake:/ && $0 !~ /ip_ttl=/ && $0 !~ /ip_autottl=/) {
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

        if (is_bc2 == "0" && strip_ipid == "1" && $0 ~ /--lua-desync=/) {
            gsub(/:ip_id=zero/, "")
            gsub(/ip_id=zero:/, "")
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

    if [ ! -s "$out_opt" ] || ! grep -q '^--name=' "$out_opt" 2>/dev/null; then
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
	# Keep literal TAB in FILTER_MARK so LuCI luci-app-zapret2 non-empty validation succeeds while nfqws2 trims whitespace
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
        sed "s/'/'\\\\''/g" "$out_opt"
        printf "'\n"
    } > "$Z2_UCI"

    /opt/zapret2/sync_config.sh >/dev/null 2>&1
    /etc/init.d/zapret2 enable >/dev/null 2>&1 || true
    /etc/init.d/zapret2 restart >/dev/null 2>&1
    sleep 1

    if is_zapret2_running; then
        ACTIVE_STRATEGY="$strat_name"
        [ "$quiet" = "0" ] && save_settings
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

BENCH_GGC_HOST=""

_init_bench_ggc_host() {
    [ -n "$BENCH_GGC_HOST" ] && return 0
    local found=""
    if command -v curl >/dev/null 2>&1; then
        found=$(curl -4 -sSL --connect-timeout 3 --max-time 8 "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>/dev/null \
            | grep -oE 'rr[0-9]+---sn-[a-z0-9-]+\.googlevideo\.com' | head -n 1)
    fi
    BENCH_GGC_HOST="${found:-rr1---sn-4g5ednsz.googlevideo.com}"
}

eval_one_strategy() {
    # Evaluates 11 targets (including live YouTube video GGC + UDP voice/game packets) for Hybrid assembly:
    # - YT group  (max 3): YT, IMG, VID (*.googlevideo.com)
    # - DC group  (max 4): DC, CDN, FIL, UDP (STUN 3478/19302)
    # - WEB group (max 4): CF-87K, PW-25K, EU-DC, RU
    local strat="$1"
    local ok=0 total_ms=0 detail=""
    local yt_ok=0 yt_ms=0 dc_ok=0 dc_ms=0 web_ok=0 web_ms=0
    local ggc_host="${BENCH_GGC_HOST:-rr1---sn-4g5ednsz.googlevideo.com}"

    # --- Group 1: YouTube Web + Images + Live Video Server (*.googlevideo.com) ---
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

    if test_one_url "https://${ggc_host}/generate_204" 0; then
        ok=$((ok+1)); yt_ok=$((yt_ok+1)); detail="${detail}VID+ "
        total_ms=$((total_ms + LAST_TEST_MS)); yt_ms=$((yt_ms + LAST_TEST_MS))
    else
        detail="${detail}VID- "; total_ms=$((total_ms + 4000)); yt_ms=$((yt_ms + 4000))
    fi

    # --- Group 2: Discord (Web + CDN + File Uploads + Voice/Game UDP Packets) ---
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

    if test_udp_stun; then
        ok=$((ok+1)); dc_ok=$((dc_ok+1)); detail="${detail}UDP+ "
        total_ms=$((total_ms + LAST_TEST_MS)); dc_ms=$((dc_ms + LAST_TEST_MS))
    else
        detail="${detail}UDP- "; total_ms=$((total_ms + 2000)); dc_ms=$((dc_ms + 2000))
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

    if [ "$ok" -ge 10 ]; then
        printf "%-34s | ${C_GREEN}%2d/11 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    elif [ "$ok" -ge 7 ]; then
        printf "%-34s | ${C_YELLOW}%2d/11 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    else
        printf "%-34s | ${C_RED}%2d/11 ${C_RESET} | %5dms | %s\n" "$strat" "$ok" "$total_ms" "$detail" >&2
    fi

    printf "%08d|%d|%d|%s|%s|%d|%d|%d|%d|%d|%d\n" \
        "$sort_key" "$ok" "$total_ms" "$strat" "$detail" \
        "$yt_ok" "$yt_ms" "$dc_ok" "$dc_ms" "$web_ok" "$web_ms"
}

extract_bat_globals() {
    # Extracts --blob=, --lua-init=, and --ipcache-* lines before --template= from a .bat file
    awk '
        { gsub(/\r/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]*\^[ \t]*$/, ""); sub(/[ \t]+$/, "") }
        /^--template=/ { exit }
        /^--blob=/ || /^--lua-init=/ || /^--ipcache-/ { print $0 }
    ' "$1"
}

extract_bat_section() {
    # $1 = section name (without quotes), $2 = bat file, $3 = omit_trailing_new (0|1)
    awk -v t="--name=\"$1\"" -v omit="${3:-0}" '
        BEGIN { i = 0; closed = 0 }
        {
            gsub(/\r/, ""); sub(/^[ \t]+/, ""); sub(/[ \t]*\^[ \t]*$/, ""); sub(/[ \t]+$/, "")
            if ($0 == "") next
            if (!i) {
                if ($0 == t) { i = 1; print $0 " ^" }
                next
            }
            if ($0 == "--new") {
                if (!omit) print "--new ^"
                closed = 1
                exit
            }
            print $0 " ^"
        }
        END {
            if (i && !closed && !omit) print "--new ^"
        }
    ' "$2"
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

    # Deduplicate global --blob (by blob name), --lua-init, and --ipcache-* lines across all 3 winning strategies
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
        /^--lua-init=/ || /^--ipcache-/ {
            if (seen_init[$0]++) next
            print $0 " ^"
        }
    ' > "$globals_tmp"

    local dc_tls_desync
    dc_tls_desync=$(extract_bat_domain_tls_desync "$dc_f")

    {
        printf "@echo off\n"
        printf ":: Z2FLOW_HYBRID: YT=%s | DC=%s+hyb_ttl4 | CDN=%s | GAME=quic_ttl3\n" "$short_yt" "$short_dc" "$short_web"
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
        extract_bat_section "Domain Quic" "$web_f" 0

        # 2. Proven low-loss Discord Voice (19294-19344,50000-65535, quic_4pda+ACTIVE_DISCORD+quic_google2 ip_ttl=4) & Discord Media
        cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-65535 ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=quic_4pda:ip_ttl=4:repeats=4:payload=all ^
--lua-desync=fake:blob=ACTIVE_DISCORD:ip_ttl=4:repeats=4:payload=all ^
--lua-desync=fake:blob=quic_google2:ip_ttl=4:repeats=2:payload=all ^
--new ^
EOF
        extract_bat_section "Discord Media" "$dc_f" 0

        # 3. Googlevideo (if present) & Youtube from YOUTUBE winner
        extract_bat_section "Googlevideo" "$yt_f" 0
        extract_bat_section "Youtube" "$yt_f" 0

        # 4. Dedicated Discord TLS (Web + CDN + Gateway + Updates + Status + Attachments)
        if [ -n "$dc_tls_desync" ]; then
            printf -- '--name="Discord TLS" ^\n'
            printf -- '--filter-tcp=80,443 ^\n'
            printf -- '--hostlist-domains=discord.com,discordapp.com,discordapp.net,discord.gg,discord.media,discord.new,discord.gift,discordstatus.com,gateway.discord.gg,updates.discord.com,status.discord.com,discord-attachments-uploads-prd.storage.googleapis.com ^\n'
            printf -- '--import=h ^\n'
            printf "%s\n" "$dc_tls_desync"
            printf -- '--new ^\n'
        fi

        # 5. Domain TLS, IP Quic, IP TLS, GameFilter TCP from WEB/CDN winner + clean GameFilter UDP (quic_ttl3)
        extract_bat_section "Domain TLS" "$web_f" 0
        extract_bat_section "IP Quic" "$web_f" 0
        extract_bat_section "IP TLS" "$web_f" 0
        extract_bat_section "GameFilter TCP" "$web_f" 0
        cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=quic_4pda:ip_ttl=3:repeats=4:payload=all ^
--lua-desync=fake:blob=ACTIVE_GAME:ip_ttl=3:repeats=4:payload=all
EOF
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

            if (yt_st == "" || yt_k > best_yt_k) { best_yt_k = yt_k; yt_st = st; yt_inf = yt_ok "/3, " yt_ms " мс, общий " tot_ok "/11" }
            if (dc_st == "" || dc_k > best_dc_k) { best_dc_k = dc_k; dc_st = st; dc_inf = dc_ok "/4, " dc_ms " мс, общий " tot_ok "/11" }
            if (wb_st == "" || wb_k > best_wb_k) { best_wb_k = wb_k; wb_st = st; wb_inf = wb_ok "/4, " wb_ms " мс, общий " tot_ok "/11" }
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

    printf "${C_CYAN}[*] Проверяю собранную гибридную стратегию на всех 11 целях (включая видео YouTube и UDP)...${C_RESET}\n"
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
        printf "${C_YELLOW}[*] Довожу гибрид до максимума (%s/11 -> %s/11): заменяю просевший блок на '%s'...${C_RESET}\n" \
            "$h_sc" "$top_sc" "$top_st"
        [ "${h_yt:-0}" -lt 3 ] 2>/dev/null && HYB_YT_STRAT="$top_st"
        [ "${h_dc:-0}" -lt 4 ] 2>/dev/null && HYB_DC_STRAT="$top_st"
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
        printf "${C_GREEN}[OK] Ваша гибридная стратегия '%s' (%s/11, %s мс) сохранена и активирована!${C_RESET}\n" \
            "$HYBRID_STRAT_NAME" "$h_sc" "$h_ms"
        return 0
    fi

    printf "Оставить активной собранную гибридную стратегию (%s/11, %s мс)? [Y/n]: " "$h_sc" "$h_ms"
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
    local in_list="$1" res_file="$2" skip_list="${3:-}" stop_on_11="${4:-0}"
    local strat row
    _init_bench_ggc_host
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
        if [ "$stop_on_11" = "1" ] && [ "$(printf "%s" "$row" | cut -d'|' -f2)" -eq 11 ]; then
            break
        fi
    done < "$in_list"
}

print_bench_header() {
    _init_bench_ggc_host
    print_quick_warnings
    printf "${C_CYAN}Цели (11 шт.): YT, IMG, VID(видео GGC), DC, CDN, FIL, UDP(голос/игры), CF-87K, PW, EU, RU${C_RESET}\n"
    printf "${C_GRAY}  Видеосервер теста (VID): %s${C_RESET}\n" "$BENCH_GGC_HOST"
    printf "%-34s | %-6s | %-7s | %s\n" "Стратегия" "Итог" "Время" "Детали"
    printf -- "-----------------------------------+--------+---------+---------------------------------------------------------\n"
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
        printf "  ${C_GREEN}%2s/11${C_RESET} (%5dms)  %-34s  %s\n" "$sc" "$ms" "$st" "$dt"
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
        printf "  ${C_GREEN}1. Лучшую готовую стратегию: %s (%s/11, %s мс)${C_RESET}\n" "$best_strat" "$best_score" "$best_ms"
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
            if [ ! -s "$sorted_file" ] || ! awk -F'|' 'NF>=11 && $5!="CRASH"{found=1;exit} END{exit(found?0:1)}' "$sorted_file" 2>/dev/null; then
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

# ==============================================================================
# EXPERIMENTAL: BLOCKCHECK2 ISP-TAILORED STRATEGY BUILDER & CUSTOM TARGET PROBE
# ==============================================================================
bc2_cleanup() {
    killall -TERM z2bc_run.sh blockcheck2.sh >/dev/null 2>&1 || true
    rm -f /tmp/z2bc_run.sh /tmp/z2bc_cands_*.txt /tmp/z2bc_out_*.log /tmp/z2bc_verify.txt 2>/dev/null || true
    rm -rf /opt/zapret2/blockcheck2.d/z2flow_deep 2>/dev/null || true
    local t
    for t in $(nft list tables 2>/dev/null | awk '$2=="inet" && $3 ~ /blockcheck|zapret2_block|ztest|zapret_test/ {print $3}'); do
        nft delete table inet "$t" >/dev/null 2>&1 || true
    done
}

bc2_prepare_wrapper() {
    if [ ! -f "$BC2_BIN" ]; then
        printf "${C_RED}[!] Не найден %s — переустановите zapret2.${C_RESET}\n" "$BC2_BIN"
        return 1
    fi
    # Patch a temp copy so we never modify /opt/zapret2/blockcheck2.sh or Tachyon:
    # 1) Pin ZAPRET_BASE=/opt/zapret2
    # 2) Use DESYNC_MARK=0x40000000 (avoids collision with TachyonTable's 0x10000000 mark!)
    # 3) Load flowseal-blobs.lua if present so both built-in and Flowseal blob strategies can be tested
    local blob_inject=""
    if [ -f "${Z2_LUA}/flowseal-blobs.lua" ]; then
        blob_inject="--blob=zero4:0x00000000 --lua-init=@${Z2_LUA}/flowseal-blobs.lua "
    fi
    sed \
        -e 's|^ZAPRET_BASE=.*|ZAPRET_BASE=/opt/zapret2|' \
        -e 's|^DESYNC_MARK=.*|DESYNC_MARK=0x40000000|' \
        -e "s|--lua-init=@\"\$ZAPRET_BASE/lua/zapret-antidpi.lua\" \"\$@\"|--lua-init=@\"\$ZAPRET_BASE/lua/zapret-antidpi.lua\" ${blob_inject}\"\$@\"|" \
        "$BC2_BIN" > /tmp/z2bc_run.sh
    chmod +x /tmp/z2bc_run.sh 2>/dev/null || true
}

bc2_write_candidates() {
    # $1 = out_file, $2 = group (youtube | discord | cdn | games | target | http)
    local out_f="$1" grp="$2" has_blobs=0
    [ -f "${Z2_LUA}/flowseal-blobs.lua" ] && has_blobs=1
    : > "$out_f"
    case "$grp" in
        youtube)
            cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:midhost=midsld:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=3:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=4:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=5:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:ip_id=zero:repeats=4 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=6 --lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=4:ip_id=zero:repeats=6 --lua-desync=multisplit:pos=1,midsld:ip_id=zero
--payload=all --lua-desync=wssize:wsize=1:scale=6 --payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld:seqovl=1
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
EOF
            if [ "$has_blobs" = "1" ]; then
                cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google:ip_id=zero
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=480:seqovl_pattern=stun2
EOF
            fi
            ;;
        discord)
            if [ "$has_blobs" = "1" ]; then
                cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=480:seqovl_pattern=stun2
--payload=tls_client_hello --lua-desync=fake:blob=tls_google:tcp_ts=-600000:repeats=8:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google
--payload=tls_client_hello --lua-desync=fake:blob=tls_sochi_park:tcp_ts=-600000:repeats=5:ip_ttl=5 --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=5:ip_ttl=5 --lua-desync=hostfakesplit:host=mail.ru:tcp_ts=-600000:repeats=5
EOF
            fi
            cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=-10000:tcp_ack=-66000:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=5:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=4:repeats=4
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=4:repeats=4 --lua-desync=multisplit:pos=1:seqovl=1
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
EOF
            ;;
        cdn)
            if [ "$has_blobs" = "1" ]; then
                cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=480:seqovl_pattern=stun2
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum
--payload=tls_client_hello --lua-desync=fake:blob=tls_google:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google
EOF
            fi
            cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=5:repeats=4
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=-10000:tcp_ack=-66000:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=4:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=5:repeats=6 --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld:seqovl=1
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=2,midsld
EOF
            ;;
        games)
            if [ "$has_blobs" = "1" ]; then
                cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=480:seqovl_pattern=stun2
--payload=tls_client_hello --lua-desync=fake:blob=tls_google:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google
EOF
            fi
            cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=5:repeats=4
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=-10000:tcp_ack=-66000:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=5:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld:seqovl=1
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld
EOF
            ;;
        target)
            if [ "$has_blobs" = "1" ]; then
                cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=480:seqovl_pattern=stun2
--payload=tls_client_hello --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum
--payload=tls_client_hello --lua-desync=fake:blob=tls_google:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google
--payload=tls_client_hello --lua-desync=multisplit:pos=1:seqovl=681:seqovl_pattern=tls_google:ip_id=zero
EOF
            fi
            cat >> "$out_f" <<'EOF'
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=4:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:ip_ttl=5:ip_id=zero:repeats=4
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_seq=-10000:tcp_ack=-66000:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=4:repeats=6 --lua-desync=multidisorder:pos=1
--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:ip_ttl=5:repeats=6 --lua-desync=multidisorder:pos=1,midsld
--payload=all --lua-desync=wssize:wsize=1:scale=6 --payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--payload=tls_client_hello --lua-desync=multisplit:pos=1,midsld:seqovl=1
--payload=tls_client_hello --lua-desync=multidisorder:pos=1,midsld
--payload=tls_client_hello --lua-desync=multisplit:pos=1
--payload=tls_client_hello --lua-desync=multisplit:pos=2
EOF
            ;;
        http)
            cat >> "$out_f" <<'EOF'
--payload=http_req --lua-desync=multisplit:pos=method+2
--payload=http_req --lua-desync=multisplit:pos=host,midsld
--payload=http_req --lua-desync=multidisorder:pos=method+2
--payload=http_req --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--payload=http_req --lua-desync=fake:blob=fake_default_http:tcp_ts=-600000:repeats=4:ip_ttl=5 --lua-desync=multisplit:pos=method+2
--payload=http_req --lua-desync=fake:blob=fake_default_http:ip_ttl=4:repeats=6 --lua-desync=multidisorder:pos=method+2
--payload=http_req --lua-desync=http_methodeol
--payload=http_req --lua-desync=http_domcase
EOF
            ;;
    esac
}

bc2_discover_ggc_hosts() {
    local found="" h
    if [ -s "$Z2_DBG_LOG" ]; then
        for h in $(grep -oE 'r[r0-9]+---sn-[a-z0-9-]+\.googlevideo\.com' "$Z2_DBG_LOG" 2>/dev/null | sort -u | head -n 2); do
            [ -n "$(resolve_ipv4 "$h")" ] && found="${found} ${h}"
        done
    fi
    for h in rr1---sn-gvnuxaxjvh-hh3l.googlevideo.com rr1---sn-4g5ednsz.googlevideo.com; do
        case " $found " in *" $h "*) continue ;; esac
        if [ -n "$(resolve_ipv4 "$h")" ]; then
            found="${found} ${h}"
        fi
    done
    printf "%s" "$found" | sed 's/^[[:space:]]*//'
}

bc2_run_group() {
    # $1 = group (youtube|discord|cdn|games), $2 = mode (fast|deep), $3 = space-separated domains, $4 = out_log
    local grp="$1" mode="$2" doms="$3" out_log="$4"
    local cands="/tmp/z2bc_cands_${grp}.txt"
    bc2_write_candidates "$cands" "$grp"

    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    sleep 1

    if [ "$mode" = "deep" ]; then
        rm -rf /opt/zapret2/blockcheck2.d/z2flow_deep
        mkdir -p /opt/zapret2/blockcheck2.d/z2flow_deep
        local f
        for f in def.inc 20-multi.sh 23-seqovl.sh 25-fake.sh 35-hostfake.sh; do
            [ -f "/opt/zapret2/blockcheck2.d/standard/$f" ] && \
                ln -s "/opt/zapret2/blockcheck2.d/standard/$f" "/opt/zapret2/blockcheck2.d/z2flow_deep/$f"
        done
        TEST=z2flow_deep BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$doms" IPVS=4 \
            ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
            SCANLEVEL=veryquick REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=2 CURL_HTTPS_GET=1 \
            MIN_TTL=2 MAX_TTL=5 MAX_AUTOTTL_DELTA=0 \
            FOOLINGS46_TCP="tcp_ts=-600000 tcp_seq=-10000 tcp_ack=-66000:tcp_ts_up" \
            /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
        rm -rf /opt/zapret2/blockcheck2.d/z2flow_deep
    else
        TEST=custom LIST_HTTPS_TLS12="$cands" BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$doms" IPVS=4 \
            ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
            SCANLEVEL=force REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=2 CURL_HTTPS_GET=1 \
            /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
    fi
}

bc2_extract_winner() {
    # $1 = raw blockcheck2 log, $2 = group (youtube|discord|cdn|games), $3 = fallback
    local log="$1" grp="$2" fb="$3" picked=""
    picked=$(awk -v grp="$grp" '
        /^\* COVERAGE/ { in_cov = 1; next }
        /^\* SUMMARY/ { in_sum = 1; next }
        in_cov && /^$/ { in_cov = 0; next }
        in_cov && /^[0-9]+\/[0-9]+ : .* : nfqws2 / {
            line = $0
            if (line ~ /not working/ || line ~ /working without bypass/ || line ~ /luaexec:code=/) next
            split(line, p, /[\/ ]/)
            ct = p[1] + 0; tot = p[2] + 0
            sub(/^.* : nfqws2 /, "", line)
            sub(/[[:space:]]*$/, "", line)
            bonus = 0
            if (grp == "youtube") {
                if (line ~ /hostfakesplit:.*tcp_ts=-600000/) bonus = 50
                else if (line ~ /hostfakesplit:/) bonus = 30
                else if (line ~ /tcp_ts=-600000/) bonus = 15
            } else if (grp == "games") {
                if (line ~ /blob=stun2/ && line ~ /seqovl=/) bonus = 40
                else if (line ~ /seqovl=/) bonus = 25
                if (line ~ /tcp_ts=-600000/) bonus += 15
            } else {
                if (line ~ /seqovl=/) bonus = 20
                if (line ~ /tcp_ts=-600000/) bonus += 15
            }
            score = ct * 1000 + bonus
            if (score > best_s) { best_s = score; best_l = line; best_ct = ct; best_tot = tot }
            next
        }
        in_sum && best_l == "" && / : nfqws2 / {
            line = $0
            if (line ~ /not working/ || line ~ /working without bypass/ || line ~ /luaexec:code=/) next
            sub(/^.* : nfqws2 /, "", line)
            sub(/[[:space:]]*$/, "", line)
            if (line != "") { best_l = line; best_ct = 1; best_tot = 1 }
        }
        END {
            if (best_l != "") printf "%d/%d|%s\n", best_ct, best_tot, best_l
        }
    ' "$log")
    if [ -n "$picked" ]; then
        printf "%s\n" "$picked"
    else
        printf "0/0|%s\n" "$fb"
    fi
}

bc2_check_single_stun() {
    # $1 = ip, $2 = port; returns 0 on RFC 5389 UDP STUN reply
    command -v lua >/dev/null 2>&1 || return 0
    lua - "$1" "$2" <<'EOF' 2>/dev/null
local ok, nixio = pcall(require, "nixio")
if not ok then os.exit(0) end
local s = nixio.socket("inet", "dgram")
if not s then os.exit(1) end
s:setopt("socket", "rcvtimeo", 2)
local req = string.char(0x00,0x01, 0x00,0x00, 0x21,0x12,0xA4,0x42, 1,2,3,4,5,6,7,8,9,10,11,12)
s:sendto(req, arg[1], tonumber(arg[2]))
local resp = s:recv(256)
s:close()
if resp and #resp >= 20 then os.exit(0) end
os.exit(1)
EOF
}

bc2_voice_block_by_id() {
    local vid="$1"
    case "$vid" in
        hyb_ttl4)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-65535 ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=quic_4pda:ip_ttl=4:repeats=4:payload=all ^
--lua-desync=fake:blob=ACTIVE_DISCORD:ip_ttl=4:repeats=4:payload=all ^
--lua-desync=fake:blob=quic_google2:ip_ttl=4:repeats=2:payload=all ^
--new ^
EOF
            ;;
        ext_rtp_ttl5)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-50100 ^
--filter-l7=discord,stun,unknown ^
--out-range=a ^
--payload=discord_ip_discovery,stun ^
--lua-desync=fake:blob=quic_google2:repeats=6:ip_ttl=5 ^
--lua-desync=fake:blob=quic_google3:repeats=1:ip_ttl=5 ^
--lua-desync=udplen:increment=32:min=1200:max=1300 ^
--out-range=-n4 ^
--payload=unknown ^
--lua-desync=fake:blob=quic_google2:repeats=6:ip_ttl=5 ^
--lua-desync=fake:blob=quic_google3:repeats=1:ip_ttl=5 ^
--lua-desync=udplen:increment=32:min=1200:max=1300 ^
--new ^
EOF
            ;;
        ext_rtp_ttl4)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-50100 ^
--filter-l7=discord,stun,unknown ^
--out-range=a ^
--payload=discord_ip_discovery,stun ^
--lua-desync=fake:blob=quic_google2:repeats=6:ip_ttl=4 ^
--lua-desync=fake:blob=quic_google3:repeats=1:ip_ttl=4 ^
--lua-desync=udplen:increment=32:min=1200:max=1300 ^
--out-range=-n4 ^
--payload=unknown ^
--lua-desync=fake:blob=quic_google2:repeats=6:ip_ttl=4 ^
--lua-desync=fake:blob=quic_google3:repeats=1:ip_ttl=4 ^
--lua-desync=udplen:increment=32:min=1200:max=1300 ^
--new ^
EOF
            ;;
        active_dc)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-50100 ^
--filter-l7=discord,stun ^
--payload=discord_ip_discovery,stun ^
--lua-desync=fake:blob=ACTIVE_DISCORD:repeats=6:ip_ttl=5 ^
--new ^
EOF
            ;;
        stun_d2)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-50100 ^
--import=i ^
--out-range=-d2 ^
--payload=all ^
--lua-desync=fake:blob=stun:ip_ttl=5:repeats=6:payload=all ^
--new ^
EOF
            ;;
        *)
            cat <<'EOF'
--name="Discord Voice" ^
--filter-udp=19294-19344,50000-50100 ^
--filter-l7=discord,stun ^
--payload=discord_ip_discovery,stun ^
--lua-desync=fake:blob=fake_default_quic:repeats=6:ip_ttl=5 ^
--new ^
EOF
            ;;
    esac
}

bc2_game_udp_block_by_id() {
    local guid="$1"
    case "$guid" in
        quic_4pda_ttl3)
            cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=quic_4pda:ip_ttl=3:repeats=4:payload=all ^
--lua-desync=fake:blob=ACTIVE_GAME:ip_ttl=3:repeats=4:payload=all
EOF
            ;;
        stun_d2)
            cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-d2 ^
--payload=all ^
--lua-desync=fake:blob=stun:ip_ttl=5:repeats=6:payload=all
EOF
            ;;
        quic_4pda_game)
            cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=quic_4pda:ip_ttl=5:repeats=5:payload=all ^
--lua-desync=fake:blob=ACTIVE_GAME:ip_ttl=5:repeats=5:payload=all
EOF
            ;;
        active_game)
            cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-n4 ^
--payload=all ^
--lua-desync=fake:blob=ACTIVE_GAME:ip_ttl=5:repeats=6:payload=all
EOF
            ;;
        *)
            cat <<'EOF'
--name="GameFilter UDP" ^
--filter-udp=%GameFilterUDP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-d2 ^
--payload=all ^
--lua-desync=fake:blob=fake_default_quic:ip_ttl=5:repeats=6:payload=all
EOF
            ;;
    esac
}

bc2_emit_flags_as_bat() {
    # Splits a blockcheck2 flag string into bat lines (skipping --lua-init= which goes in header)
    printf "%s\n" "$1" | awk '{
        for (i = 1; i <= NF; i++) {
            if ($i ~ /^--lua-init=/ || $i ~ /^--blob=/) continue
            print $i " ^"
        }
    }'
}

bc2_write_bat() {
    # $1 = yt_flags, $2 = dc_flags, $3 = cdn_flags, $4 = game_tcp_flags, $5 = voice_id, $6 = game_udp_id, $7 = summary_tag
    local yt_s="$1" dc_s="$2" cdn_s="$3" gtcp_s="$4" vid="$5" guid="$6" meta="$7"
    local sdir out_f
    sdir=$(strat_dir)
    out_f="${sdir}/${BC2_STRAT_NAME}"

    local has_blobs=0
    [ -f "${Z2_LUA}/flowseal-blobs.lua" ] && has_blobs=1

    # Hoist any --lua-init= or --blob= flags from winning blockcheck2 strategies into global header
    local extra_inits
    extra_inits=$(printf "%s\n%s\n%s\n%s\n" "$yt_s" "$dc_s" "$cdn_s" "$gtcp_s" | tr ' ' '\n' | awk '(/^--lua-init=/ || /^--blob=/) && !seen[$0]++ { print $0 " ^" }')

    {
        printf "@echo off\n"
        printf ":: Z2FLOW_HYBRID: %s\n" "$meta"
        printf 'start "zapret: blockcheck2" /min "%%BIN%%winws2.exe" ^\n'
        printf -- '--blob=zero4:0x00000000 ^\n'
        [ "$has_blobs" = "1" ] && printf -- '--lua-init=@"%%LUA%%blobs.lua" ^\n'
        printf -- '--lua-init=@"%%LUA%%zapret-lib.lua" ^\n'
        printf -- '--lua-init=@"%%LUA%%zapret-antidpi.lua" ^\n'
        printf -- '--lua-init="zero256=string.rep(string.char(0),256)" ^\n'
        [ -n "$extra_inits" ] && printf "%s\n" "$extra_inits"
        cat <<EOF
--template=i ^
--ipset-exclude="%LISTS%ipset-exclude.txt" --ipset-exclude="${USER_IP_EXCL_FILE}" ^
--new ^
--template=h ^
--hostlist-exclude="${USER_HOSTS_EXCL_FILE}" ^
--import=i ^
--new ^
--name="Youtube Quic Drop" ^
--filter-udp=443 ^
--filter-l7=quic ^
--hostlist-domains=youtube.com,googlevideo.com,ytimg.com,ggpht.com,youtu.be,youtubei.googleapis.com,youtube-nocookie.com,youtubekids.com,youtube.googleapis.com,wide-youtube.l.google.com,youtube-ui.l.google.com,yt-video-upload.l.google.com,jnn-pa.googleapis.com ^
--hostlist-exclude="${USER_HOSTS_EXCL_FILE}" ^
--ipset-exclude="${USER_IP_EXCL_FILE}" ^
--payload=quic_initial ^
--lua-desync=drop ^
--new ^
--name="Googlevideo" ^
--filter-tcp=443 ^
--hostlist-domains=googlevideo.com ^
--hostlist-exclude="${USER_HOSTS_EXCL_FILE}" ^
--ipset-exclude="${USER_IP_EXCL_FILE}" ^
EOF
        bc2_emit_flags_as_bat "$yt_s"
        cat <<EOF
--new ^
--name="Youtube" ^
--filter-tcp=443 ^
--hostlist="%LISTS%list-google.txt" ^
--hostlist-exclude="${USER_HOSTS_EXCL_FILE}" ^
--ipset-exclude="${USER_IP_EXCL_FILE}" ^
EOF
        bc2_emit_flags_as_bat "$yt_s"
        cat <<EOF
--new ^
--name="Domain Quic" ^
--filter-l7=quic ^
--hostlist="%LISTS%list-general.txt" --hostlist="${USER_HOSTS_FILE}" ^
--import=h ^
--import=i ^
--payload=quic_initial ^
EOF
        if [ "$has_blobs" = "1" ]; then
            printf -- '--lua-desync=fake:blob=quic_google2:repeats=4:ip_id=zero:ip_ttl=5 ^\n'
            printf -- '--lua-desync=fake:blob=quic_google3:repeats=1:ip_id=zero:ip_ttl=5 ^\n'
        else
            printf -- '--lua-desync=fake:blob=fake_default_quic:repeats=6:ip_ttl=5 ^\n'
        fi
        printf -- '--new ^\n'
        bc2_voice_block_by_id "$vid"
        cat <<EOF
--name="Discord Media" ^
--filter-tcp=2053,2083,2087,2096,8443 ^
--hostlist-domains=discord.media ^
--hostlist-exclude="${USER_HOSTS_EXCL_FILE}" ^
--ipset-exclude="${USER_IP_EXCL_FILE}" ^
EOF
        bc2_emit_flags_as_bat "$dc_s"
        cat <<EOF
--new ^
--name="Discord TLS" ^
--filter-tcp=80,443 ^
--hostlist-domains=discord.com,discordapp.com,discordapp.net,discord.gg,discord.media,discord.new,discord.gift,discordstatus.com,gateway.discord.gg,updates.discord.com,status.discord.com,discord-attachments-uploads-prd.storage.googleapis.com ^
--import=h ^
EOF
        bc2_emit_flags_as_bat "$dc_s"
        printf -- '--payload=http_req ^\n--lua-desync=multisplit:pos=method+2 ^\n--new ^\n'
        cat <<EOF
--name="Domain TLS" ^
--filter-tcp=80,443 ^
--hostlist="%LISTS%list-general.txt" --hostlist="${USER_HOSTS_FILE}" ^
--import=h ^
--import=i ^
EOF
        bc2_emit_flags_as_bat "$cdn_s"
        printf -- '--payload=http_req ^\n--lua-desync=multisplit:pos=method+2 ^\n--new ^\n'
        cat <<EOF
--name="IP Quic" ^
--filter-udp=443 ^
--ipset="%LISTS%ipset-all.txt" ^
--import=h ^
--import=i ^
--payload=quic_initial ^
EOF
        if [ "$has_blobs" = "1" ]; then
            printf -- '--lua-desync=fake:blob=quic_google:repeats=8:ip_ttl=5 ^\n'
        else
            printf -- '--lua-desync=fake:blob=fake_default_quic:repeats=6:ip_ttl=5 ^\n'
        fi
        printf -- '--new ^\n'
        cat <<EOF
--name="IP TLS" ^
--filter-tcp=80,443,8443 ^
--ipset="%LISTS%ipset-all.txt" ^
--import=h ^
--hostlist-exclude-domains=fonts.googleapis.com ^
--import=i ^
EOF
        bc2_emit_flags_as_bat "$cdn_s"
        printf -- '--payload=http_req ^\n--lua-desync=multisplit:pos=method+2 ^\n--new ^\n'
        cat <<EOF
--name="GameFilter TCP" ^
--filter-tcp=%GameFilterTCP% ^
--ipset="%LISTS%ipset-all.txt" ^
--import=i ^
--out-range=-n4 ^
EOF
        bc2_emit_flags_as_bat "$gtcp_s"
        cat <<EOF
--payload=http_req ^
--lua-desync=multisplit:pos=method+2 ^
--payload=unknown ^
--lua-desync=fake:blob=zero256:tcp_ts=-600000:ip_ttl=5:repeats=6:payload=all ^
EOF
        if [ "$has_blobs" = "1" ]; then
            printf -- '--lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum:payload=all ^\n'
        else
            printf -- '--lua-desync=multisplit:pos=1:payload=all ^\n'
        fi
        printf -- '--new ^\n'
        bc2_game_udp_block_by_id "$guid"
    } > "$out_f"

    build_sorted_strategy_list || true
    [ -s "$out_f" ]
}

bc2_verify_all_domains() {
    # $1 = space-separated discovered ggc hosts
    local ggc_hosts="${1:-}"
    local yt_ok=0 yt_tot=0 dc_ok=0 dc_tot=0 cdn_ok=0 cdn_tot=0 game_ok=0 game_tot=0
    local entry label rest url min_b h

    printf "\n${C_BOLD}${C_CYAN}=== ПОЛНАЯ ПРОВЕРКА КАЖДОГО ДОМЕНА И ИГР НА СОБРАННОЙ СТРАТЕГИИ ===${C_RESET}\n"
    printf "%-48s | %-6s | %s\n" "Группа / Домен / Узел" "Статус" "Отклик"
    printf -- "-------------------------------------------------+--------+----------\n"

    # 1. YouTube & Google
    for entry in \
        "YouTube Web (www.youtube.com)|https://www.youtube.com|10000" \
        "YouTube API (youtubei.googleapis.com)|https://youtubei.googleapis.com/generate_204|0" \
        "YouTube Images (i.ytimg.com)|https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg|1000" \
        "YouTube Avatars (yt3.ggpht.com)|https://yt3.ggpht.com|0" \
        "Googlevideo Redirector|https://redirector.googlevideo.com/report_mapping|0" \
        "Google Search (www.google.com)|https://www.google.com/generate_204|0" \
        "Google Auth (accounts.google.com)|https://accounts.google.com|0"
    do
        label="${entry%%|*}"; rest="${entry#*|}"; url="${rest%%|*}"; min_b="${rest#*|}"
        yt_tot=$((yt_tot + 1))
        if test_one_url "$url" "$min_b" || test_one_url "$url" "$min_b"; then
            yt_ok=$((yt_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done
    for h in $ggc_hosts; do
        yt_tot=$((yt_tot + 1))
        if test_one_url "https://${h}/generate_204" 0 || test_one_url "https://${h}/generate_204" 0; then
            yt_ok=$((yt_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$h" "$LAST_TEST_MS"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$h"
        fi
    done

    # 2. Discord TCP + Voice UDP STUN
    for entry in \
        "Discord Web (discord.com)|https://discord.com|10000" \
        "Discord CDN (cdn.discordapp.com)|https://cdn.discordapp.com|0" \
        "Discord Files (storage.googleapis.com)|https://discord-attachments-uploads-prd.storage.googleapis.com|0" \
        "Discord Gateway (gateway.discord.gg)|https://gateway.discord.gg|0" \
        "Discord Updates (updates.discord.com)|https://updates.discord.com|0" \
        "Discord Status (status.discord.com)|https://status.discord.com|0"
    do
        label="${entry%%|*}"; rest="${entry#*|}"; url="${rest%%|*}"; min_b="${rest#*|}"
        dc_tot=$((dc_tot + 1))
        if test_one_url "$url" "$min_b" || test_one_url "$url" "$min_b"; then
            dc_ok=$((dc_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done
    local sip sp
    for entry in "Discord Voice STUN (Cloudflare :3478)|162.159.207.0|3478" "Discord Voice STUN (Google :19302)|74.125.250.129|19302"; do
        label="${entry%%|*}"; rest="${entry#*|}"; sip="${rest%%|*}"; sp="${rest#*|}"
        dc_tot=$((dc_tot + 1))
        if bc2_check_single_stun "$sip" "$sp"; then
            dc_ok=$((dc_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | UDP OK\n" "$label"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | UDP блок\n" "$label"
        fi
    done

    # 3. CDN / Sites / EU / RU
    for entry in \
        "Cloudflare CDN (87 KB, анти-16КБ)|https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js|80000" \
        "Hetzner Web (portwatch-vi.xyz, >=25KB)|https://portwatch-vi.xyz/|25000" \
        "EU Germany #1 (fsn1-speed.hetzner.com)|https://fsn1-speed.hetzner.com/|100" \
        "EU Netherlands (mirror.nl.leaseweb.net)|https://mirror.nl.leaseweb.net/|100" \
        "RU Sanity (ya.ru)|https://ya.ru|0"
    do
        label="${entry%%|*}"; rest="${entry#*|}"; url="${rest%%|*}"; min_b="${rest#*|}"
        cdn_tot=$((cdn_tot + 1))
        if test_one_url "$url" "$min_b" || test_one_url "$url" "$min_b"; then
            cdn_ok=$((cdn_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done

    # 4. Games (EU nodes, High-Port TLS :8443, ICMP EU)
    for entry in \
        "Game EU Germany #2 (nbg1-speed.hetzner.com)|https://nbg1-speed.hetzner.com/|100" \
        "Game EU North (Helsinki / Ping)|https://europe-north1-5tkroniexa-lz.a.run.app/api/ping|0" \
        "Game EU Central (Frankfurt / Ping)|https://europe-west3-5tkroniexa-ey.a.run.app/api/ping|0" \
        "Game High-Port TLS (:8443 Cloudflare)|https://www.cloudflare.com:8443/|0"
    do
        label="${entry%%|*}"; rest="${entry#*|}"; url="${rest%%|*}"; min_b="${rest#*|}"
        game_tot=$((game_tot + 1))
        if test_one_url "$url" "$min_b" || test_one_url "$url" "$min_b"; then
            game_ok=$((game_ok + 1))
            printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "$label" "$LAST_TEST_MS"
        else
            printf "%-48s | ${C_RED} FAIL ${C_RESET} | таймаут\n" "$label"
        fi
    done
    local rtt rtt_int
    game_tot=$((game_tot + 1))
    rtt=$(ping -c 1 -W 2 88.198.52.17 2>/dev/null | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rtt" ]; then
        game_ok=$((game_ok + 1))
        rtt_int=$(printf "%s" "$rtt" | awk '{printf "%d", $1 + 0}')
        printf "%-48s | ${C_GREEN}  OK  ${C_RESET} | %4d мс\n" "Game ICMP EU (88.198.52.17)" "$rtt_int"
    else
        printf "%-48s | ${C_RED} FAIL ${C_RESET} | нет ICMP\n" "Game ICMP EU (88.198.52.17)"
    fi

    BC2_YT_SCORE="${yt_ok}/${yt_tot}"
    BC2_DC_SCORE="${dc_ok}/${dc_tot}"
    BC2_CDN_SCORE="${cdn_ok}/${cdn_tot}"
    BC2_GAME_SCORE="${game_ok}/${game_tot}"
    BC2_TOTAL_OK=$((yt_ok + dc_ok + cdn_ok + game_ok))
    BC2_TOTAL_ALL=$((yt_tot + dc_tot + cdn_tot + game_tot))

    echo ""
    printf "${C_BOLD}Итого по группам:${C_RESET}  YouTube=${C_GREEN}%s${C_RESET}  |  Discord+Голос=${C_GREEN}%s${C_RESET}  |  CDN/Сайты=${C_GREEN}%s${C_RESET}  |  Игры=${C_GREEN}%s${C_RESET}  |  ${C_BOLD}ВСЕГО: %d / %d${C_RESET}\n" \
        "$BC2_YT_SCORE" "$BC2_DC_SCORE" "$BC2_CDN_SCORE" "$BC2_GAME_SCORE" "$BC2_TOTAL_OK" "$BC2_TOTAL_ALL"
}

run_blockcheck2_builder() {
    # $1 = mode (fast | deep), $2 = interactive (1 | 0), $3 = cli_action (keep | apply)
    local mode="${1:-fast}" interactive="${2:-1}" cli_action="${3:-keep}"
    require_zapret2_installed || return 1
    ensure_assets_present || return 1
    bc2_prepare_wrapper || return 1

    local saved_uci="${CACHE_DIR}/pre_bc2_zapret2.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    local saved_gf="$GAME_FILTER_MODE"
    local saved_ip="$IPSET_MODE"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

    # Guarantee restoration on Ctrl+C / TERM (use global flag so BusyBox ash unwinds cleanly across nested calls)
    _BC2_ABORTED=0
    trap '_BC2_ABORTED=1; echo ""; printf "${C_YELLOW}[!] Прервано — восстанавливаю предыдущую стратегию...${C_RESET}\n"; bc2_cleanup; GAME_FILTER_MODE="$saved_gf"; IPSET_MODE="$saved_ip"; ACTIVE_STRATEGY="$saved_strat"; save_settings; restore_zapret2_uci "$saved_uci" "$was_running"; trap - INT TERM' INT TERM

    printf "${C_BOLD}${C_CYAN}=== [ЭКСПЕРИМЕНТАЛЬНО] СОЗДАНИЕ СТРАТЕГИИ ЧЕРЕЗ BLOCKCHECK2 (%s) ===${C_RESET}\n" "$mode"
    printf "${C_GRAY}Текущая стратегия (%s) сохранена во временный бэкап и восстановится при отмене.${C_RESET}\n\n" "${saved_strat:-нет}"

    local has_blobs=0
    [ -f "${Z2_LUA}/flowseal-blobs.lua" ] && has_blobs=1

    local ggc_hosts
    ggc_hosts=$(bc2_discover_ggc_hosts)
    local yt_doms="www.youtube.com/generate_204 youtubei.googleapis.com/generate_204"
    local first_ggc=""
    for first_ggc in $ggc_hosts; do
        yt_doms="${yt_doms} ${first_ggc}/generate_204"
        break
    done
    local dc_doms="discord.com cdn.discordapp.com discord-attachments-uploads-prd.storage.googleapis.com"
    local cdn_doms="cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js portwatch-vi.xyz fsn1-speed.hetzner.com"
    local game_doms="nbg1-speed.hetzner.com europe-north1-5tkroniexa-lz.a.run.app/api/ping europe-west3-5tkroniexa-ey.a.run.app/api/ping"

    local fb_yt="--payload=tls_client_hello --lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4"
    local fb_dc="--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld"
    local fb_cdn="--payload=tls_client_hello --lua-desync=fake:blob=fake_default_tls:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1,midsld"
    local fb_game="$fb_cdn"
    if [ "$has_blobs" = "1" ]; then
        fb_game="--payload=tls_client_hello --lua-desync=fake:blob=stun2:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=fake:blob=tls_sferum:tcp_ts=-600000:repeats=6:ip_ttl=5 --lua-desync=multisplit:pos=1:seqovl=661:seqovl_pattern=tls_sferum"
    fi

    # Stage 1: YouTube via blockcheck2
    printf "${C_CYAN}[1/5] Прогон blockcheck2 для YouTube (%s)...${C_RESET}\n" "$yt_doms"
    bc2_run_group "youtube" "$mode" "$yt_doms" "/tmp/z2bc_out_youtube.log"
    [ "$_BC2_ABORTED" = "1" ] && return 1
    local yt_res yt_cov yt_win
    yt_res=$(bc2_extract_winner "/tmp/z2bc_out_youtube.log" "youtube" "$fb_yt")
    yt_cov="${yt_res%%|*}"; yt_win="${yt_res#*|}"
    printf "  ${C_GREEN}YT [%s]:${C_RESET} %s\n" "$yt_cov" "$yt_win"

    # Stage 2: Discord TCP via blockcheck2
    printf "\n${C_CYAN}[2/5] Прогон blockcheck2 для Discord (%s)...${C_RESET}\n" "$dc_doms"
    bc2_run_group "discord" "$mode" "$dc_doms" "/tmp/z2bc_out_discord.log"
    [ "$_BC2_ABORTED" = "1" ] && return 1
    local dc_res dc_cov dc_win
    dc_res=$(bc2_extract_winner "/tmp/z2bc_out_discord.log" "discord" "$fb_dc")
    dc_cov="${dc_res%%|*}"; dc_win="${dc_res#*|}"
    printf "  ${C_GREEN}DC [%s]:${C_RESET} %s\n" "$dc_cov" "$dc_win"

    # Stage 3: CDN & Sites via blockcheck2
    printf "\n${C_CYAN}[3/5] Прогон blockcheck2 для CDN и сайтов (%s)...${C_RESET}\n" "$cdn_doms"
    bc2_run_group "cdn" "$mode" "$cdn_doms" "/tmp/z2bc_out_cdn.log"
    [ "$_BC2_ABORTED" = "1" ] && return 1
    local cdn_res cdn_cov cdn_win
    cdn_res=$(bc2_extract_winner "/tmp/z2bc_out_cdn.log" "cdn" "$fb_cdn")
    cdn_cov="${cdn_res%%|*}"; cdn_win="${cdn_res#*|}"
    printf "  ${C_GREEN}CDN [%s]:${C_RESET} %s\n" "$cdn_cov" "$cdn_win"

    # Stage 4: Games (GameFilter TCP) via blockcheck2
    printf "\n${C_CYAN}[4/5] Прогон blockcheck2 для Игр / EU-узлов (GameFilter TCP)...${C_RESET}\n"
    bc2_run_group "games" "$mode" "$game_doms" "/tmp/z2bc_out_games.log"
    [ "$_BC2_ABORTED" = "1" ] && return 1
    local game_res game_cov game_win
    game_res=$(bc2_extract_winner "/tmp/z2bc_out_games.log" "games" "$fb_game")
    game_cov="${game_res%%|*}"; game_win="${game_res#*|}"
    printf "  ${C_GREEN}GAME TCP [%s]:${C_RESET} %s\n" "$game_cov" "$game_win"

    # Stage 5: Discord Voice UDP + GameFilter UDP selection + final build + full per-domain check
    printf "\n${C_CYAN}[5/5] Подбор UDP-профилей (Discord Голос + GameFilter UDP) и сборка '%s'...${C_RESET}\n" "$BC2_STRAT_NAME"
    GAME_FILTER_MODE="all"
    IPSET_MODE="any"

    local voice_list="builtin_quic" game_udp_list="builtin_quic"
    if [ "$has_blobs" = "1" ]; then
        voice_list="hyb_ttl4 ext_rtp_ttl4 ext_rtp_ttl5 active_dc builtin_quic"
        game_udp_list="quic_4pda_ttl3 quic_4pda_game active_game stun_d2 builtin_quic"
    fi

    local default_guid="builtin_quic"
    [ "$has_blobs" = "1" ] && default_guid="quic_4pda_ttl3"

    local best_vid="" vid v_ok=0
    for vid in $voice_list; do
        bc2_write_bat "$yt_win" "$dc_win" "$cdn_win" "$game_win" "$vid" "$default_guid" \
            "YT=${yt_cov} | DC=${dc_cov} | VOICE=${vid} | CDN=${cdn_cov} | GAME=${game_cov}+${default_guid}" || continue
        convert_and_apply_bat "$BC2_STRAT_NAME" 1 >/dev/null 2>&1 || continue
        if bc2_check_single_stun "162.159.207.0" 3478 && bc2_check_single_stun "74.125.250.129" 19302; then
            best_vid="$vid"; v_ok=2
            printf "  ${C_GREEN}VOICE UDP OK (2/2 STUN):${C_RESET} %s\n" "$vid"
            break
        elif bc2_check_single_stun "74.125.250.129" 19302 || bc2_check_single_stun "162.159.207.0" 3478; then
            if [ "$v_ok" -lt 1 ]; then best_vid="$vid"; v_ok=1; fi
        fi
    done
    if [ -z "$best_vid" ]; then
        best_vid="builtin_quic"
        [ "$has_blobs" = "1" ] && best_vid="hyb_ttl4"
    fi

    local best_guid="" guid g_ok=0
    for guid in $game_udp_list; do
        bc2_write_bat "$yt_win" "$dc_win" "$cdn_win" "$game_win" "$best_vid" "$guid" \
            "YT=${yt_cov} | DC=${dc_cov} | VOICE=${best_vid} | CDN=${cdn_cov} | GAME=${game_cov}+${guid}" || continue
        convert_and_apply_bat "$BC2_STRAT_NAME" 1 >/dev/null 2>&1 || continue
        if bc2_check_single_stun "162.159.207.0" 3478 && test_one_url "https://www.cloudflare.com:8443/" 0; then
            best_guid="$guid"; g_ok=2
            printf "  ${C_GREEN}GAME UDP+TCP OK (:3478 + :8443):${C_RESET} %s\n" "$guid"
            break
        elif bc2_check_single_stun "162.159.207.0" 3478; then
            if [ "$g_ok" -lt 1 ]; then best_guid="$guid"; g_ok=1; fi
        fi
    done
    [ -z "$best_guid" ] && best_guid="$default_guid"

    bc2_write_bat "$yt_win" "$dc_win" "$cdn_win" "$game_win" "$best_vid" "$best_guid" \
        "YT=${yt_cov} | DC=${dc_cov} | VOICE=${best_vid} | CDN=${cdn_cov} | GAME=${game_cov}+${best_guid}"
    convert_and_apply_bat "$BC2_STRAT_NAME" 1 >/dev/null 2>&1 || true

    # Full per-domain & games verification table
    bc2_verify_all_domains "$ggc_hosts"

    bc2_cleanup
    trap - INT TERM

    if [ "$interactive" = "1" ]; then
        echo ""
        printf "Активировать созданную стратегию '%s' (%d/%d)? [y/N]: " "$BC2_STRAT_NAME" "$BC2_TOTAL_OK" "$BC2_TOTAL_ALL"
        local yn=""
        ask_input yn
        if is_yes "$yn"; then
            rm -f "$saved_uci"
            ACTIVE_STRATEGY="$BC2_STRAT_NAME"
            save_settings
            printf "${C_GREEN}[OK] '%s' оставлена активной (GameFilter=all, IPSet=any)! Старые стратегии доступны в п.3.${C_RESET}\n" "$BC2_STRAT_NAME"
            return 0
        fi
        GAME_FILTER_MODE="$saved_gf"
        IPSET_MODE="$saved_ip"
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        restore_zapret2_uci "$saved_uci" "$was_running"
        printf "${C_YELLOW}[*] '%s' сохранена в списке (п.3), активной оставлена '%s'.${C_RESET}\n" "$BC2_STRAT_NAME" "${saved_strat:-предыдущая}"
        return 0
    fi

    if [ "$cli_action" = "apply" ]; then
        rm -f "$saved_uci"
        ACTIVE_STRATEGY="$BC2_STRAT_NAME"
        save_settings
        printf "${C_GREEN}[OK] '%s' сохранена и активирована (GameFilter=all, IPSet=any)!${C_RESET}\n" "$BC2_STRAT_NAME"
    else
        GAME_FILTER_MODE="$saved_gf"
        IPSET_MODE="$saved_ip"
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        restore_zapret2_uci "$saved_uci" "$was_running"
        printf "${C_YELLOW}[*] '%s' сохранена в списке (п.3), восстановлена активная '%s'.${C_RESET}\n" "$BC2_STRAT_NAME" "${saved_strat:-предыдущая}"
    fi
}

bc2_parse_target_summary() {
    # $1 = blockcheck2 log, $2 = out wins file
    # Sets BC2_T_DIRECT (0/1), BC2_T_ABORT (string), writes deduplicated working nfqws2 strategies to $2
    local log="$1" wins_f="$2"
    BC2_T_DIRECT=0
    BC2_T_ABORT=""
    : > "$wins_f"
    [ -s "$log" ] || return 0

    if awk '/^\* SUMMARY/{s=1;next} s && /working without bypass/{found=1;exit} END{exit !found}' "$log"; then
        BC2_T_DIRECT=1
    fi
    BC2_T_ABORT=$(awk '/^\* SUMMARY/{s=1;next} s && /test aborted/{sub(/^.* : /,""); print; exit}' "$log")
    awk '
        /^\* SUMMARY/ { s = 1; next }
        s && / : nfqws2 / {
            line = $0
            if (line ~ /not working/ || line ~ /working without bypass/ || line ~ /luaexec:code=/) next
            sub(/^.* : nfqws2 /, "", line)
            sub(/[[:space:]]*$/, "", line)
            if (line != "" && !seen[line]++) print line
        }
    ' "$log" > "$wins_f"
}

run_blockcheck2_target() {
    # $1 = raw domain / URL / IP[:port], $2 = mode (fast | deep), $3 = interactive (1 | 0)
    local raw_target="${1:-}" mode="${2:-fast}" interactive="${3:-1}"
    if [ -z "$raw_target" ]; then
        printf "${C_RED}[!] Укажите домен или IP для пробива (например: site.com или 1.2.3.4:443).${C_RESET}\n"
        return 1
    fi
    require_zapret2_installed || return 1
    ensure_assets_present >/dev/null 2>&1 || true

    parse_target_host_port "$raw_target"
    if [ -z "$PROBE_HOST" ]; then
        printf "${C_RED}[!] Некорректный адрес: %s${C_RESET}\n" "$raw_target"
        return 1
    fi

    local no_scheme after_host target_uri=""
    no_scheme=$(printf "%s" "$raw_target" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's|^[Hh][Tt][Tt][Pp][Ss]://||' -e 's|^[Hh][Tt][Tt][Pp]://||')
    case "$no_scheme" in
        */*)
            after_host="/${no_scheme#*/}"
            [ "$after_host" != "/" ] && target_uri="$after_host"
            ;;
    esac

    printf "${C_BOLD}${C_CYAN}=== [BLOCKCHECK2] ПРОБИВ АДРЕСА: %s:%s (%s) ===${C_RESET}\n" "$PROBE_HOST" "$PROBE_PORT" "$mode"
    if [ "$PROBE_IS_IP" = "1" ]; then
        printf "  Тип:       IP-адрес (%s)\n" "$PROBE_IP"
    else
        printf "  Тип:       Домен -> IP: %s\n" "${PROBE_IP:-не разрешился DNS}"
        if printf "%s" "${PROBE_IP:-}" | grep -qE '^198\.1[89]\.'; then
            printf "  ${C_YELLOW}[!] ВНИМАНИЕ: домен резолвится в FakeIP (%s) — перехватывается VPN/TProxy, а не zapret2!${C_RESET}\n" "$PROBE_IP"
        fi
    fi

    if [ -z "$PROBE_IP" ]; then
        printf "${C_RED}[!] DNS не смог разрешить '%s'. Проверьте написание или DNS на роутере.${C_RESET}\n" "$PROBE_HOST"
        return 1
    fi

    local rtt
    rtt=$(ping -c 1 -W 2 "$PROBE_IP" 2>/dev/null | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rtt" ]; then
        printf "  ICMP ping: ${C_GREEN}OK (%s мс)${C_RESET}\n" "$rtt"
    else
        printf "  ICMP ping: ${C_GRAY}нет ответа (возможно, закрыт на сервере)${C_RESET}\n"
    fi

    # Non-HTTP/HTTPS ports cannot be probed with curl inside blockcheck2 — fall back to TCP/GameFilter probe
    case "$PROBE_PORT" in
        80|443|8080|8443|2053|2083|2087|2096) ;;
        *)
            printf "\n${C_YELLOW}[i] blockcheck2 тестирует HTTP/HTTPS; для порта :%s запускаю проверку Напрямую / Обычная / Игровая...${C_RESET}\n\n" "$PROBE_PORT"
            run_probe_target "$raw_target" "$interactive"
            return $?
            ;;
    esac

    bc2_prepare_wrapper || return 1

    local saved_uci="${CACHE_DIR}/pre_bc2_target.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

    _BC2_ABORTED=0
    trap '_BC2_ABORTED=1; echo ""; printf "${C_YELLOW}[!] Прервано — восстанавливаю zapret2...${C_RESET}\n"; bc2_cleanup; ACTIVE_STRATEGY="$saved_strat"; save_settings; restore_zapret2_uci "$saved_uci" "$was_running"; trap - INT TERM' INT TERM

    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    sleep 1

    # Quick raw TCP SYN test (with zapret2 stopped) to distinguish IP-level block from DPI block
    local tcp_syn_ok=0 tcp_out conn_ms
    tcp_out=$(curl -4 -sS --connect-timeout 2 --max-time 2 -o /dev/null -w '%{time_connect}' "http://${PROBE_IP}:${PROBE_PORT}" 2>/dev/null || true)
    conn_ms=$(printf "%s" "$tcp_out" | awk '{printf "%d", ($1 + 0) * 1000}')
    if [ "${conn_ms:-0}" -gt 0 ] 2>/dev/null; then
        tcp_syn_ok=1
        printf "  TCP SYN:   ${C_GREEN}OK (%s мс)${C_RESET}\n\n" "$conn_ms"
    else
        printf "  TCP SYN:   ${C_YELLOW}FAIL (возможна блокировка по IP или порт закрыт)${C_RESET}\n\n"
    fi

    local is_http=0 proto_label="HTTPS TLS 1.2 :${PROBE_PORT}" cand_grp="target"
    if [ "$PROBE_PORT" = "80" ] || [ "$PROBE_PORT" = "8080" ]; then
        is_http=1
        proto_label="HTTP :${PROBE_PORT}"
        cand_grp="http"
    fi

    local bc2_dom="${PROBE_HOST}${target_uri}"
    local curl_opt_val=""
    [ "$PROBE_IS_IP" = "1" ] && curl_opt_val="-k"

    local cands="/tmp/z2bc_cands_target.txt"
    local out_log="/tmp/z2bc_out_target.log"
    local wins_file="${CACHE_DIR}/bc2_target_wins.txt"
    bc2_write_candidates "$cands" "$cand_grp"

    printf "${C_CYAN}[*] Запускаю blockcheck2 для '%s' (%s, режим: %s)...${C_RESET}\n" "$bc2_dom" "$proto_label" "$mode"
    if [ "$mode" = "deep" ]; then
        rm -rf /opt/zapret2/blockcheck2.d/z2flow_deep
        mkdir -p /opt/zapret2/blockcheck2.d/z2flow_deep
        local f
        for f in def.inc 20-multi.sh 23-seqovl.sh 25-fake.sh 35-hostfake.sh; do
            [ -f "/opt/zapret2/blockcheck2.d/standard/$f" ] && \
                ln -s "/opt/zapret2/blockcheck2.d/standard/$f" "/opt/zapret2/blockcheck2.d/z2flow_deep/$f"
        done
        if [ "$is_http" = "1" ]; then
            TEST=z2flow_deep BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTP_PORT="$PROBE_PORT" \
                ENABLE_HTTP=1 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
                SCANLEVEL=veryquick REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 \
                MIN_TTL=2 MAX_TTL=5 MAX_AUTOTTL_DELTA=0 \
                FOOLINGS46_TCP="tcp_ts=-600000 tcp_seq=-10000 tcp_ack=-66000:tcp_ts_up" \
                /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
        else
            TEST=z2flow_deep BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTPS_PORT="$PROBE_PORT" CURL_OPT="$curl_opt_val" \
                ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
                SCANLEVEL=veryquick REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 CURL_HTTPS_GET=1 \
                MIN_TTL=2 MAX_TTL=5 MAX_AUTOTTL_DELTA=0 \
                FOOLINGS46_TCP="tcp_ts=-600000 tcp_seq=-10000 tcp_ack=-66000:tcp_ts_up" \
                /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
        fi
    else
        if [ "$is_http" = "1" ]; then
            TEST=custom LIST_HTTP="$cands" BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTP_PORT="$PROBE_PORT" \
                ENABLE_HTTP=1 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
                SCANLEVEL=standard REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 \
                /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
        else
            TEST=custom LIST_HTTPS_TLS12="$cands" BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTPS_PORT="$PROBE_PORT" CURL_OPT="$curl_opt_val" \
                ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=1 ENABLE_HTTPS_TLS13=0 ENABLE_HTTP3=0 \
                SCANLEVEL=standard REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 CURL_HTTPS_GET=1 \
                /tmp/z2bc_run.sh > "$out_log" 2>&1 || true
        fi
    fi

    [ "$_BC2_ABORTED" = "1" ] && return 1
    bc2_parse_target_summary "$out_log" "$wins_file"

    # Auto-retry with TLS 1.3 if TLS 1.2 found nothing and direct failed
    if [ "$is_http" = "0" ] && [ "$BC2_T_DIRECT" = "0" ] && [ ! -s "$wins_file" ]; then
        printf "${C_YELLOW}[*] На TLS 1.2 рабочих стратегий не найдено — проверяю TLS 1.3...${C_RESET}\n"
        proto_label="HTTPS TLS 1.3 :${PROBE_PORT}"
        local out_log13="/tmp/z2bc_out_target13.log"
        if [ "$mode" = "deep" ]; then
            TEST=z2flow_deep BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTPS_PORT="$PROBE_PORT" CURL_OPT="$curl_opt_val" \
                ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
                SCANLEVEL=veryquick REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 CURL_HTTPS_GET=1 \
                MIN_TTL=2 MAX_TTL=5 MAX_AUTOTTL_DELTA=0 \
                FOOLINGS46_TCP="tcp_ts=-600000 tcp_seq=-10000 tcp_ack=-66000:tcp_ts_up" \
                /tmp/z2bc_run.sh > "$out_log13" 2>&1 || true
        else
            TEST=custom LIST_HTTPS_TLS13="$cands" BATCH=1 DESYNC_MARK=0x40000000 DOMAINS="$bc2_dom" IPVS=4 HTTPS_PORT="$PROBE_PORT" CURL_OPT="$curl_opt_val" \
                ENABLE_HTTP=0 ENABLE_HTTPS_TLS12=0 ENABLE_HTTPS_TLS13=1 ENABLE_HTTP3=0 \
                SCANLEVEL=standard REPEATS=1 SKIP_IPBLOCK=1 SKIP_DNSCHECK=1 CURL_MAX_TIME=3 CURL_HTTPS_GET=1 \
                /tmp/z2bc_run.sh > "$out_log13" 2>&1 || true
        fi
        [ "$_BC2_ABORTED" = "1" ] && return 1
        bc2_parse_target_summary "$out_log13" "$wins_file"
    fi

    # Always restore previous zapret2 config immediately before displaying results / prompts
    bc2_cleanup
    trap - INT TERM
    ACTIVE_STRATEGY="$saved_strat"
    save_settings
    restore_zapret2_uci "$saved_uci" "$was_running"

    echo ""
    local win_cnt=0
    [ -s "$wins_file" ] && win_cnt=$(wc -l < "$wins_file")

    if [ "$BC2_T_DIRECT" = "1" ]; then
        printf "${C_GREEN}[OK] Адрес '%s:%s' работает НАПРЯМУЮ без обхода DPI!${C_RESET}\n" "$PROBE_HOST" "$PROBE_PORT"
        printf "${C_GRAY}     Если в браузере он всё же плохо открывается с zapret2 — добавьте его в ИСКЛЮЧЕНИЯ.${C_RESET}\n"
    elif [ "$win_cnt" -gt 0 ]; then
        printf "${C_GREEN}[OK] Найдено рабочих стратегий для '%s:%s' (%s): %d шт.${C_RESET}\n\n" "$PROBE_HOST" "$PROBE_PORT" "$proto_label" "$win_cnt"
        local i=0 sline
        while IFS= read -r sline; do
            i=$((i + 1))
            printf "  ${C_GREEN}%2d.${C_RESET} %s\n" "$i" "$sline"
            [ "$i" -ge 15 ] && break
        done < "$wins_file"
        [ "$win_cnt" -gt 15 ] && printf "  ${C_GRAY}...и ещё %d стратегий.${C_RESET}\n" $((win_cnt - 15))
        echo ""
        printf "${C_CYAN}[i] Совет: добавьте '%s' в список ОБХОДА, чтобы zapret2 гарантированно применял обход к нему.${C_RESET}\n" "$PROBE_HOST"
    else
        printf "${C_RED}[!] Рабочих стратегий для '%s:%s' в режиме '%s' не найдено.${C_RESET}\n" "$PROBE_HOST" "$PROBE_PORT" "$mode"
        [ -n "$BC2_T_ABORT" ] && printf "    Причина blockcheck2: %s\n" "$BC2_T_ABORT"
        if [ "$tcp_syn_ok" = "0" ]; then
            printf "${C_YELLOW}    Не проходит даже TCP SYN до %s:%s — вероятна блокировка по IP на уровне провайдера или порт закрыт.${C_RESET}\n" "$PROBE_IP" "$PROBE_PORT"
        elif [ "$mode" = "fast" ]; then
            printf "${C_GRAY}    Попробуйте повторить в глубоком режиме blockcheck2 (стандартные скрипты).${C_RESET}\n"
        fi
    fi

    rm -f "$wins_file"

    if [ "$interactive" = "1" ]; then
        echo ""
        echo "  Действия:"
        printf "    1. Добавить '%s' в мой список ОБХОДА\n" "$PROBE_HOST"
        printf "    2. Добавить '%s' в мой список ИСКЛЮЧЕНИЙ (не трогать через zapret2)\n" "$PROBE_HOST"
        [ "$mode" = "fast" ] && echo "    3. Повторить пробив в ГЛУБОКОМ режиме blockcheck2 (стандартные скрипты)"
        echo "    0. Назад"
        printf "  Выбор: "
        local act=""
        ask_input act
        case "$act" in
            1) add_to_user_bypass "$PROBE_HOST" || true ;;
            2) add_to_user_exclude "$PROBE_HOST" || true ;;
            3)
                if [ "$mode" = "fast" ]; then
                    clear_screen
                    run_blockcheck2_target "$raw_target" "deep" 1
                fi
                ;;
        esac
    fi
}

menu_blockcheck2_target() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== [ЭКСПЕРИМЕНТАЛЬНО] ПРОБИВ СВОЕГО ДОМЕНА ИЛИ IP ЧЕРЕЗ BLOCKCHECK2 ===${C_RESET}\n"
    printf "${C_GRAY}Запускает blockcheck2.sh точечно по одному адресу и показывает все рабочие стратегии nfqws2.\n"
    printf "Поддерживаются домены, URL с путём, IP и нестандартные порты (например: :8443, :80, :27015).${C_RESET}\n\n"
    printf "Примеры: portwatch-vi.xyz, https://site.org/test, 1.1.1.1:443, www.cloudflare.com:8443\n"
    printf "Введите домен или IP (пусто — отмена): "
    local target_in=""
    ask_input target_in
    [ -z "$target_in" ] && return

    echo ""
    echo "  Режим пробива:"
    echo "    1. Быстрый (кураторский набор из 17 стратегий, ~15-30 сек)"
    echo "    2. Глубокий (стандартные скрипты blockcheck2, ~2-4 мин)"
    printf "  Выбор [1]: "
    local mch="" bmode="fast"
    ask_input mch
    [ "$mch" = "2" ] && bmode="deep"

    clear_screen
    run_blockcheck2_target "$target_in" "$bmode" 1
    pause
}

menu_blockcheck2_builder() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== [ЭКСПЕРИМЕНТАЛЬНО] КОНСТРУКТОР СТРАТЕГИИ ЧЕРЕЗ BLOCKCHECK2 ===${C_RESET}\n"
    printf "${C_GRAY}По очереди прогоняет blockcheck2 для YouTube, Discord (+ голос UDP STUN), CDN/сайтов и Игр\n"
    printf "(GameFilter TCP/UDP), затем собирает '%s' и проверяет КАЖДЫЙ домен отдельно.${C_RESET}\n\n" "$BC2_STRAT_NAME"
    echo "  1. Быстрый прогон конструктора (YT + Discord + CDN + Игры, ~2 минуты)"
    echo "  2. Глубокий прогон конструктора (стандартные скрипты blockcheck2, ~6-12 минут)"
    echo "  3. Пробить свой домен или IP через blockcheck2 (подобрать рабочие стратегии)"
    echo "  0. Назад"
    printf "\nВыбор: "
    local ch=""
    ask_input ch
    case "$ch" in
        1) clear_screen; run_blockcheck2_builder "fast" 1 "keep"; pause ;;
        2) clear_screen; run_blockcheck2_builder "deep" 1 "keep"; pause ;;
        3) menu_blockcheck2_target ;;
    esac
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
    local raw="$1" clean host_part
    U_TYPE=""; U_VAL=""
    clean=$(printf "%s" "$raw" | tr 'A-Z' 'a-z' | sed -e 's|[[:space:]]||g' -e 's|^https://||' -e 's|^http://||' -e 's|[?#].*$||')
    [ -z "$clean" ] && return 1
    case "$clean" in -*) return 1 ;; esac

    # Strictly check IPv4/CIDR first (e.g. 1.2.3.0/24), validating octets 0..255 and prefix 0..32
    if printf "%s" "$clean" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/[0-9]+$'; then
        if printf "%s" "$clean" | awk '
            {
                split($0, a, "/")
                if (a[2]+0 < 0 || a[2]+0 > 32) exit 1
                split(a[1], o, ".")
                for (i=1; i<=4; i++) if (o[i]+0 < 0 || o[i]+0 > 255) exit 1
                exit 0
            }
        '; then
            U_TYPE="ip"; U_VAL="$clean"; return 0
        fi
        return 1
    fi

    # Strip path & port (e.g. 1.2.3.4:443/path -> 1.2.3.4, site.com:443/path -> site.com)
    host_part=$(printf "%s" "$clean" | sed -e 's|/.*$||' -e 's|:.*$||')
    if printf "%s" "$host_part" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        if printf "%s" "$host_part" | awk '
            {
                split($0, o, ".")
                for (i=1; i<=4; i++) if (o[i]+0 < 0 || o[i]+0 > 255) exit 1
                exit 0
            }
        '; then
            U_TYPE="ip"; U_VAL="${host_part}/32"; return 0
        fi
        return 1
    fi

    host_part=$(printf "%s" "$host_part" | sed -e 's|^www\.||' -e 's|^\.||')
    if [ -n "$host_part" ] && [ "$host_part" != "domain.example.abc" ] && \
       printf "%s" "$host_part" | grep -qE '^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$'; then
        U_TYPE="domain"; U_VAL="$host_part"; return 0
    fi
    return 1
}

remove_exact_from_list() {
    # $1 = file, $2 = val (safe awk rewrite, immune to leading '-' or grep errors)
    local file="$1" val="$2" bare="${2%/32}"
    [ -f "$file" ] || return 1
    if grep -Fx -- "$val" "$file" >/dev/null 2>&1 || grep -Fx -- "$bare" "$file" >/dev/null 2>&1; then
        if awk -v v="$val" -v b="$bare" '$0 != v && $0 != b { print }' "$file" > "${file}.tmp"; then
            mv -f "${file}.tmp" "$file"
            return 0
        fi
        rm -f "${file}.tmp"
    fi
    return 1
}

check_builtin_exclude_hit() {
    # Checks if domain $1 or any of its parent zones (e.g. "ru" or "microsoft.com") is in zapret-hosts-user-exclude.txt
    local dom="$1" ex_file="$USER_HOSTS_EXCL_FILE"
    [ -f "$ex_file" ] || return 1
    local cur="$dom"
    while [ -n "$cur" ]; do
        if grep -Fx -- "$cur" "$ex_file" >/dev/null 2>&1; then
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
        if ! grep -Fx -- "$U_VAL" "$USER_IP_FILE" >/dev/null 2>&1; then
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
        if ! grep -Fx -- "$U_VAL" "$USER_HOSTS_FILE" >/dev/null 2>&1; then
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
        if ! grep -Fx -- "$U_VAL" "$USER_IP_EXCL_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$U_VAL" >> "$USER_IP_EXCL_FILE"
        fi
        silent_reapply_zapret2
        printf "${C_GREEN}[+] IP/подсеть добавлена в ИСКЛЮЧЕНИЯ (%s): %s${C_RESET}\n" "$USER_IP_EXCL_FILE" "$U_VAL"
    else
        if remove_exact_from_list "$USER_HOSTS_FILE" "$U_VAL"; then
            printf "${C_YELLOW}[!] Конфликт решён: '%s' был в вашем списке ОБХОДА — автоматически удалён из обхода.${C_RESET}\n" "$U_VAL"
        fi
        if ! grep -Fx -- "$U_VAL" "$USER_HOSTS_EXCL_FILE" >/dev/null 2>&1; then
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
    local removed=0
    if [ "$1" = "bypass" ]; then
        if [ "$U_TYPE" = "ip" ]; then
            remove_exact_from_list "$USER_IP_FILE" "$U_VAL" && removed=1
        else
            remove_exact_from_list "$USER_HOSTS_FILE" "$U_VAL" && removed=1
        fi
    else
        if [ "$U_TYPE" = "ip" ]; then
            remove_exact_from_list "$USER_IP_EXCL_FILE" "$U_VAL" && removed=1
        else
            remove_exact_from_list "$USER_HOSTS_EXCL_FILE" "$U_VAL" && removed=1
        fi
    fi
    if [ "$removed" = "1" ]; then
        silent_reapply_zapret2
        printf "${C_YELLOW}[-] Удалено: %s${C_RESET}\n" "$U_VAL"
    else
        printf "${C_GRAY}[i] Запись '%s' не найдена в списке.${C_RESET}\n" "$U_VAL"
    fi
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
    local raw="$1" lower clean
    lower=$(printf "%s" "$raw" | tr 'A-Z' 'a-z' | sed -e 's|[[:space:]]||g')
    PROBE_SCHEME="https"
    case "$lower" in
        http://*)  PROBE_SCHEME="http" ;;
        https://*) PROBE_SCHEME="https" ;;
    esac
    clean=$(printf "%s" "$lower" | sed -e 's|^https://||' -e 's|^http://||' -e 's|[/?#].*$||')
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
    local saved_gudp="${GAME_UDP_STRATEGY:-flowseal}"
    local saved_strat="$ACTIVE_STRATEGY"
    local was_running=0
    is_zapret2_running && was_running=1
    [ -f "$Z2_UCI" ] && cp -f "$Z2_UCI" "$saved_uci"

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
        local sdir
        sdir=$(strat_dir)
        if [ -z "$ACTIVE_STRATEGY" ] || [ ! -s "${sdir}/${ACTIVE_STRATEGY}" ]; then
            ensure_assets_present >/dev/null 2>&1 || true
            ACTIVE_STRATEGY="general (EXP).bat"
        fi

        GAME_FILTER_MODE="disabled"
        IPSET_MODE="any"
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
        probe_once
        n_ok="$P_OK"; n_tcp="$P_TCP"; n_http="$P_HTTP"; n_bytes="$P_BYTES"; n_ms="$P_MS"
        printf "2. Обычная (GameFilter=disabled) | %-5s | %-9s | %7sB | %4s мс\n" "$n_tcp" "$n_http" "$n_bytes" "$n_ms"

        GAME_FILTER_MODE="all"
        GAME_UDP_STRATEGY="quic_ttl3"
        IPSET_MODE="any"
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
        probe_once
        g_ok="$P_OK"; g_tcp="$P_TCP"; g_http="$P_HTTP"; g_bytes="$P_BYTES"; g_ms="$P_MS"
        printf "3. Игровая (GameFilter=all+quic) | %-5s | %-9s | %7sB | %4s мс\n" "$g_tcp" "$g_http" "$g_bytes" "$g_ms"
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
        printf "${C_GREEN}Рекомендация: работает ИГРОВАЯ стратегия (GameFilter=all + quic_ttl3): %sB / %sмс.${C_RESET}\n" "$g_bytes" "$g_ms"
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
        [ "$rec" = "game" ]   && echo "    1. Включить ИГРОВУЮ стратегию (GameFilter=all, quic_ttl3, IPSet=any)"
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
                    GAME_FILTER_MODE="all"; GAME_UDP_STRATEGY="quic_ttl3"; IPSET_MODE="any"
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
# AUTO-DETECT ISP DPI FLAGS (:ip_id=zero AND wssize) BEFORE STRIPPING
# ==============================================================================
_eval_dpi_flag_4targets() {
    # Sets PF_OK (0..4), PF_VID (0/1), PF_MS, PF_DET
    local ggc="${BENCH_GGC_HOST:-rr1---sn-4g5ednsz.googlevideo.com}"
    PF_OK=0; PF_VID=0; PF_MS=0; PF_DET=""
    if test_one_url "https://www.youtube.com" 10000; then
        PF_OK=$((PF_OK+1)); PF_MS=$((PF_MS+LAST_TEST_MS)); PF_DET="YT+"
    else
        PF_MS=$((PF_MS+4000)); PF_DET="YT-"
    fi
    if test_one_url "https://${ggc}/generate_204" 0; then
        PF_OK=$((PF_OK+1)); PF_VID=1; PF_MS=$((PF_MS+LAST_TEST_MS)); PF_DET="${PF_DET} VID+"
    else
        PF_MS=$((PF_MS+4000)); PF_DET="${PF_DET} VID-"
    fi
    if test_one_url "https://discord.com" 10000; then
        PF_OK=$((PF_OK+1)); PF_MS=$((PF_MS+LAST_TEST_MS)); PF_DET="${PF_DET} DC+"
    else
        PF_MS=$((PF_MS+4000)); PF_DET="${PF_DET} DC-"
    fi
    if test_one_url "https://portwatch-vi.xyz/" 25000; then
        PF_OK=$((PF_OK+1)); PF_MS=$((PF_MS+LAST_TEST_MS)); PF_DET="${PF_DET} PW+"
    else
        PF_MS=$((PF_MS+4000)); PF_DET="${PF_DET} PW-"
    fi
}

probe_dpi_flags() {
    # $1 = 1 to skip clear_screen (when called inside auto_setup_all)
    local no_clear="${1:-0}"
    [ "$no_clear" != "1" ] && clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] zapret2 не установлен. Сначала запустите автонастройку (п. 1).${C_RESET}\n"
        return 1
    fi
    ensure_assets_present || return 1

    local sdir base_strat
    sdir=$(strat_dir)
    base_strat=$(get_current_strategy)
    if [ -z "$base_strat" ] || [ ! -f "${sdir}/${base_strat}" ]; then
        if [ -f "${sdir}/general (EXP).bat" ]; then
            base_strat="general (EXP).bat"
        else
            base_strat=$(awk '/^general/{print; exit}' "${CACHE_DIR}/strategies.list" 2>/dev/null || true)
        fi
    fi
    [ -z "$base_strat" ] && { printf "${C_RED}[!] Нет стратегий для проверки флагов.${C_RESET}\n"; return 1; }

    local orig_strip="${STRIP_IP_ID_ZERO:-0}" orig_yt="$YOUTUBE_WS_MODE"
    BENCH_GGC_HOST=""
    _init_bench_ggc_host

    printf "${C_BOLD}${C_CYAN}=== АВТОПРОВЕРКА ФЛАГОВ ПРОВАЙДЕРА (:ip_id=zero И wssize) ===${C_RESET}\n"
    printf "  Базовая стратегия: ${C_CYAN}%s${C_RESET} | Видеосервер: ${C_CYAN}%s${C_RESET}\n\n" "$base_strat" "$BENCH_GGC_HOST"

    # --- Test A: WITH :ip_id=zero ---
    local w_ok=0 w_vid=0 w_ms=16000 w_det="ERR"
    STRIP_IP_ID_ZERO="0"
    YOUTUBE_WS_MODE="multisplit-ipid"
    if convert_and_apply_bat "$base_strat" 1 >/dev/null 2>&1; then
        sleep 1
        _eval_dpi_flag_4targets
        w_ok="$PF_OK"; w_vid="$PF_VID"; w_ms="$PF_MS"; w_det="$PF_DET"
    fi
    printf "  1) С флагом :ip_id=zero:     %d/4 (%5dms)  [%s]\n" "$w_ok" "$w_ms" "$w_det"

    # --- Test B: WITHOUT :ip_id=zero ---
    local wo_ok=0 wo_vid=0 wo_ms=16000 wo_det="ERR"
    STRIP_IP_ID_ZERO="1"
    YOUTUBE_WS_MODE="multisplit"
    if convert_and_apply_bat "$base_strat" 1 >/dev/null 2>&1; then
        sleep 1
        _eval_dpi_flag_4targets
        wo_ok="$PF_OK"; wo_vid="$PF_VID"; wo_ms="$PF_MS"; wo_det="$PF_DET"
    fi
    printf "  2) Без флага :ip_id=zero:    %d/4 (%5dms)  [%s]\n" "$wo_ok" "$wo_ms" "$wo_det"

    # Decide strictly on evidence: only strip :ip_id=zero if ISP actually hurts it!
    if [ "$wo_ok" -gt "$w_ok" ] || { [ "$wo_vid" = "1" ] && [ "$w_vid" = "0" ]; }; then
        STRIP_IP_ID_ZERO="1"
        printf "\n  ${C_YELLOW}[!] Вывод: провайдер РЕЖЕТ пакеты с :ip_id=zero -> автообрезка :ip_id=zero ВКЛЮЧЕНА.${C_RESET}\n"
    else
        STRIP_IP_ID_ZERO="0"
        printf "\n  ${C_GREEN}[OK] Вывод: провайдер ПРОПУСКАЕТ :ip_id=zero нормально -> оставляем оригинальные флаги (обрезка ВЫКЛ).${C_RESET}\n"
    fi

    # --- Test C: Check wssize (ws-hfs) vs clean multisplit/multidisorder on YouTube + Video GGC ---
    local ws_ok=0 ws_vid=0 ws_ms=8000
    YOUTUBE_WS_MODE="ws-hfs"
    if convert_and_apply_bat "$base_strat" 1 >/dev/null 2>&1; then
        sleep 1
        if test_one_url "https://www.youtube.com" 10000; then
            ws_ok=$((ws_ok+1)); ws_ms="$LAST_TEST_MS"
        else
            ws_ms=4000
        fi
        if test_one_url "https://${BENCH_GGC_HOST}/generate_204" 0; then
            ws_ok=$((ws_ok+1)); ws_vid=1; ws_ms=$((ws_ms+LAST_TEST_MS))
        else
            ws_ms=$((ws_ms+4000))
        fi
    fi

    local chosen_yt="multisplit"
    if [ "$wo_vid" = "1" ]; then
        chosen_yt="multisplit"
        if [ "$ws_vid" = "0" ]; then
            printf "  ${C_YELLOW}[!] Сжатие окна wssize на видео YouTube: РЕЖЕТСЯ (%d/2) -> выбран чистый профиль 'multisplit'.${C_RESET}\n" "$ws_ok"
        else
            printf "  ${C_GREEN}[OK] Сжатие окна wssize: работает (%d/2, %d мс), но чистый 'multisplit' быстрее и универсальнее — выбран 'multisplit'.${C_RESET}\n" "$ws_ok" "$ws_ms"
        fi
    elif [ "$ws_vid" = "1" ]; then
        chosen_yt="ws-hfs"
        printf "  ${C_GREEN}[OK] На вашем провайдере видео YouTube лучше идёт через 'ws-hfs' (%d/2, %d мс) -> выбран 'ws-hfs'.${C_RESET}\n" "$ws_ok" "$ws_ms"
    else
        # Fallback check: try multidisorder
        YOUTUBE_WS_MODE="multidisorder"
        if convert_and_apply_bat "$base_strat" 1 >/dev/null 2>&1; then
            sleep 1
            if test_one_url "https://${BENCH_GGC_HOST}/generate_204" 0; then
                chosen_yt="multidisorder"
                printf "  ${C_GREEN}[OK] Видеосервер YouTube ответил на 'multidisorder' -> выбран 'multidisorder'.${C_RESET}\n"
            else
                chosen_yt="$orig_yt"
                [ "$chosen_yt" = "multisplit-ipid" ] && chosen_yt="multisplit"
                printf "  ${C_YELLOW}[!] Видеосервер не ответил ни на один базовый профиль — оставлен '%s'.${C_RESET}\n" "$chosen_yt"
            fi
        fi
    fi

    YOUTUBE_WS_MODE="$chosen_yt"
    save_settings
    convert_and_apply_bat "$base_strat" 1 >/dev/null 2>&1 || true
    return 0
}

# ==============================================================================
# AUTO-CHECK & AUTO-FIX STEAM (11 DOMAINS: AUTO BYPASS / EXCLUDE SWITCHING)
# ==============================================================================
_steam_dom_mode() {
    # $1 = domain -> echoes BYPASS | EXCLUDE | BYPASS(IP)
    local d="$1"
    if [ -f "$USER_HOSTS_FILE" ] && grep -Fx -- "$d" "$USER_HOSTS_FILE" >/dev/null 2>&1; then
        echo "BYPASS"
        return 0
    fi
    if check_builtin_exclude_hit "$d" >/dev/null 2>&1; then
        echo "EXCLUDE"
        return 0
    fi
    echo "BYPASS(IP)"
}

_steam_set_dom_mode() {
    # $1 = domain, $2 = BYPASS | EXCLUDE (batches list edits without restarting zapret2)
    local d="$1" mode="$2"
    ensure_user_lists
    if [ "$mode" = "BYPASS" ]; then
        remove_exact_from_list "$USER_HOSTS_EXCL_FILE" "$d" >/dev/null 2>&1 || true
        if ! grep -Fx -- "$d" "$USER_HOSTS_FILE" >/dev/null 2>&1; then
            printf "%s\n" "$d" >> "$USER_HOSTS_FILE"
        fi
    else
        remove_exact_from_list "$USER_HOSTS_FILE" "$d" >/dev/null 2>&1 || true
        if ! check_builtin_exclude_hit "$d" >/dev/null 2>&1; then
            printf "%s\n" "$d" >> "$USER_HOSTS_EXCL_FILE"
        fi
    fi
}

_steam_test_one() {
    # $1 = url, $2 = min_bytes; retries once on failure to avoid transient blips
    if test_one_url "$1" "$2"; then return 0; fi
    sleep 1
    test_one_url "$1" "$2"
}

_steam_verify_stable() {
    # $1 = url, $2 = min_bytes; requires 2 consecutive OK replies after flip so Akamai/CDN edge jitter never causes false keeps
    test_one_url "$1" "$2" || return 1
    local m1="$LAST_TEST_MS"
    test_one_url "$1" "$2" || return 1
    LAST_TEST_MS=$(( (m1 + LAST_TEST_MS) / 2 ))
    return 0
}

fix_steam_now() {
    # $1 = 1 to skip clear_screen (when called inside auto_setup_all / fix_all_now)
    local no_clear="${1:-0}"
    [ "$no_clear" != "1" ] && clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] zapret2 не установлен. Сначала запустите автонастройку (п. 1).${C_RESET}\n"
        return 1
    fi
    ensure_user_lists

    printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА И АВТОПОЧИНКА STEAM (МАГАЗИН, ПРОФИЛИ, КАРТИНКИ, CDN) ===${C_RESET}\n"
    printf "  Стратегия: ${C_CYAN}%s${C_RESET}\n\n" "$(get_current_strategy)"
    printf "%-34s | %-10s | %-6s | %s\n" "Домен Steam" "Режим" "Статус" "Отклик / Раздел"
    echo "-----------------------------------+------------+--------+--------------------------"

    local targets_f="/tmp/z2_steam_targets.txt"
    local flips_f="/tmp/z2_steam_flips.txt"
    local changes_f="/tmp/z2_steam_changes.txt"
    : > "$flips_f"
    : > "$changes_f"

    cat > "$targets_f" <<'EOF'
store.steampowered.com|20000|Магазин|https://store.steampowered.com/about/
steamcommunity.com|18000|Сообщество/Профили|https://steamcommunity.com/
api.steampowered.com|20|Steam API|https://api.steampowered.com/ISteamWebAPIUtil/GetServerInfo/v1/
login.steampowered.com|0|Авторизация|https://login.steampowered.com/
cdn.cloudflare.steamstatic.com|18000|Cloudflare CDN|https://cdn.cloudflare.steamstatic.com/steam/apps/730/header.jpg
shared.fastly.steamstatic.com|18000|Обложки Fastly|https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/730/header.jpg
avatars.fastly.steamstatic.com|1000|Аватары Fastly|https://avatars.fastly.steamstatic.com/fef49e7fa7e1997310d705b2a6158ff8dc1cdfeb_full.jpg
community.fastly.steamstatic.com|18000|CSS/JS Сообщества|https://community.fastly.steamstatic.com/public/shared/css/shared_global.css
store.fastly.steamstatic.com|18000|CSS/JS Магазина|https://store.fastly.steamstatic.com/public/shared/css/shared_global.css
steamcdn-a.akamaihd.net|18000|Akamai CDN|https://steamcdn-a.akamaihd.net/steam/apps/730/header.jpg
images.steamusercontent.com|0|Мастерская/Скрины|https://images.steamusercontent.com/
EOF

    local tot=0 ok_cnt=0 dom min_b lbl url cur_mode
    while IFS='|' read -r dom min_b lbl url; do
        [ -z "$dom" ] && continue
        tot=$((tot + 1))
        cur_mode=$(_steam_dom_mode "$dom")
        if _steam_test_one "$url" "$min_b"; then
            ok_cnt=$((ok_cnt + 1))
            printf "%-34s | %-10s | ${C_GREEN}OK    ${C_RESET} | %4d мс (%s)\n" "$dom" "$cur_mode" "$LAST_TEST_MS" "$lbl"
        else
            printf "%-34s | %-10s | ${C_RED}FAIL  ${C_RESET} | таймаут (%s)\n" "$dom" "$cur_mode" "$lbl"
            printf "%s|%s|0|4000|%s|%s|%s\n" "$dom" "$cur_mode" "$min_b" "$lbl" "$url" >> "$flips_f"
        fi
    done < "$targets_f"

    STEAM_LAST_OK="$ok_cnt"
    STEAM_LAST_TOT="$tot"

    if [ ! -s "$flips_f" ]; then
        rm -f "$targets_f" "$flips_f" "$changes_f"
        printf "\n${C_GREEN}[OK] Steam полностью исправен (%d/%d доменов работают) — правки не требуются!${C_RESET}\n" "$ok_cnt" "$tot"
        return 0
    fi

    printf "\n${C_CYAN}[*] Найдено неработающих доменов Steam — автоматически проверяю переключение (ОБХОД <-> ИСКЛЮЧЕНИЯ)...${C_RESET}\n"
    local old_mode old_ok old_ms new_mode
    while IFS='|' read -r dom old_mode old_ok old_ms min_b lbl url; do
        [ -z "$dom" ] && continue
        if [ "$old_mode" = "EXCLUDE" ]; then
            new_mode="BYPASS"
        else
            new_mode="EXCLUDE"
        fi
        _steam_set_dom_mode "$dom" "$new_mode"
    done < "$flips_f"

    silent_reapply_zapret2
    sleep 2

    local need_rollback=0 fixed_cnt=0
    while IFS='|' read -r dom old_mode old_ok old_ms min_b lbl url; do
        [ -z "$dom" ] && continue
        if [ "$old_mode" = "EXCLUDE" ]; then
            new_mode="BYPASS"
        else
            new_mode="EXCLUDE"
        fi
        if _steam_verify_stable "$url" "$min_b"; then
            ok_cnt=$((ok_cnt + 1))
            fixed_cnt=$((fixed_cnt + 1))
            printf "  ${C_GREEN}[+] %s: %s -> %s (OK x2, %d мс)${C_RESET}\n" "$dom" "$old_mode" "$new_mode" "$LAST_TEST_MS"
            printf "%s (%s -> %s)\n" "$dom" "$old_mode" "$new_mode" >> "$changes_f"
        else
            # Flip did not fix reliably -> roll back to original mode
            if [ "$old_mode" = "BYPASS(IP)" ]; then
                remove_exact_from_list "$USER_HOSTS_EXCL_FILE" "$dom" >/dev/null 2>&1 || true
            elif [ "$old_mode" = "BYPASS" ]; then
                _steam_set_dom_mode "$dom" "BYPASS"
            else
                _steam_set_dom_mode "$dom" "EXCLUDE"
            fi
            need_rollback=1
            printf "  ${C_YELLOW}[-] %s: переключение в %s не помогло — возвращён в %s${C_RESET}\n" "$dom" "$new_mode" "$old_mode"
        fi
    done < "$flips_f"

    if [ "$need_rollback" = "1" ]; then
        silent_reapply_zapret2
    fi

    STEAM_LAST_OK="$ok_cnt"
    STEAM_LAST_TOT="$tot"
    rm -f "$targets_f" "$flips_f" "$changes_f"

    echo ""
    if [ "$ok_cnt" -eq "$tot" ]; then
        printf "${C_GREEN}[OK] Steam починен! Доступно %d/%d доменов (изменено правил: %d).${C_RESET}\n" "$ok_cnt" "$tot" "$fixed_cnt"
        return 0
    else
        printf "${C_YELLOW}[!] Steam: доступно %d/%d доменов (изменено правил: %d). Для оставшихся попробуйте сменить стратегию.${C_RESET}\n" "$ok_cnt" "$tot" "$fixed_cnt"
        return 1
    fi
}

# ==============================================================================
# AUTO SETUP (ONE-CLICK: INSTALL + FLAGS PROBE + HYBRID + YT/VIDEO + DISCORD + STEAM)
# ==============================================================================
auto_setup_all() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== АВТОНАСТРОЙКА Z2FLOW В 1 КЛИК (ГИБРИД + YOUTUBE + DISCORD + STEAM) ===${C_RESET}\n\n"
    print_quick_warnings

    local latest_tag cur_ver
    latest_tag=$(get_latest_zapret2_tag)

    if ! is_zapret2_installed; then
        printf "${C_CYAN}[1/6] zapret2 не установлен — устанавливаю последнюю версию...${C_RESET}\n"
        install_zapret2_latest || return 1
    else
        cur_ver=$(get_zapret2_version)
        local latest_num="${latest_tag#v}"
        if [ -n "$latest_num" ] && ! printf '%s' "$cur_ver" | grep -q "$latest_num"; then
            printf "${C_CYAN}[1/6] Найдено обновление zapret2 (%s -> %s) — обновляю...${C_RESET}\n" "$cur_ver" "$latest_tag"
            install_zapret2_latest || true
        else
            printf "${C_GREEN}[1/6] zapret2 актуален (%s).${C_RESET}\n" "$cur_ver"
        fi
    fi

    printf "\n${C_CYAN}[2/6] Синхронизирую Flowseal и включаю ускорение (FLOWOFFLOAD=hardware, Game=all, IP=any)...${C_RESET}\n"
    update_flowseal_assets || return 1
    GAME_FILTER_MODE="all"
    IPSET_MODE="any"
    save_settings
    apply_flow_offloading "hardware" 0

    printf "\n${C_CYAN}[3/6] Проверяю флаги вашего провайдера (:ip_id=zero и wssize) перед тестом стратегий...${C_RESET}\n"
    probe_dpi_flags 1 || true

    printf "\n${C_CYAN}[4/6] Тестирую стратегии (11 целей: YouTube + видео + Discord + UDP + сайты) и собираю ГИБРИД...${C_RESET}\n"
    local list_file="${CACHE_DIR}/strategies.list"
    local test_list="${CACHE_DIR}/bench_targets.list"
    local results_file="${CACHE_DIR}/bench_results.txt"
    local sorted_file="${CACHE_DIR}/bench_sorted.txt"

    write_quick_bench_list "$list_file" "$test_list"
    : > "$results_file"

    BENCH_GGC_HOST=""
    print_bench_header
    run_bench_batch "$test_list" "$results_file" "" 0
    sort -nr "$results_file" > "$sorted_file"

    local best_score best_ms best_strat
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    if [ "${best_score:-0}" -lt 10 ] 2>/dev/null; then
        printf "\n${C_YELLOW}[*] В быстром наборе лучший результат %s/11 — проверяю остальные стратегии...${C_RESET}\n" "${best_score:-0}"
        grep '^general' "$list_file" > "${CACHE_DIR}/all_general.list"
        run_bench_batch "${CACHE_DIR}/all_general.list" "$results_file" "$test_list" 1
        sort -nr "$results_file" > "$sorted_file"
        best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
        best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
        best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)
    fi

    # ALWAYS build Hybrid strategy from the best per-category blocks + enhanced Discord Voice (hyb_ttl4) + Game UDP!
    if select_category_winners "$sorted_file"; then
        printf "\n${C_CYAN}[*] Собираю вашу гибридную стратегию %s из лучших блоков...${C_RESET}\n" "$HYBRID_STRAT_NAME"
        printf "    • YouTube + видео: %s (%s)\n" "$HYB_YT_STRAT" "$HYB_YT_INFO"
        printf "    • Discord + голос: %s (%s)\n" "$HYB_DC_STRAT" "$HYB_DC_INFO"
        printf "    • Сайты / CDN / Игры: %s (%s)\n" "$HYB_WEB_STRAT" "$HYB_WEB_INFO"
        if generate_hybrid_bat "$HYB_YT_STRAT" "$HYB_DC_STRAT" "$HYB_WEB_STRAT" && convert_and_apply_bat "$HYBRID_STRAT_NAME" 1; then
            local h_row h_sc h_ms h_yt h_dc h_wb
            h_row=$(eval_one_strategy "$HYBRID_STRAT_NAME")
            h_sc=$(printf "%s" "$h_row" | cut -d'|' -f2)
            h_ms=$(printf "%s" "$h_row" | cut -d'|' -f3)
            h_yt=$(printf "%s" "$h_row" | cut -d'|' -f6)
            h_dc=$(printf "%s" "$h_row" | cut -d'|' -f8)
            h_wb=$(printf "%s" "$h_row" | cut -d'|' -f10)

            # Self-heal any regressed category from top single strategy
            if [ -n "$best_strat" ] && [ "${h_sc:-0}" -lt "${best_score:-0}" ] 2>/dev/null; then
                local r_yt="$HYB_YT_STRAT" r_dc="$HYB_DC_STRAT" r_wb="$HYB_WEB_STRAT"
                [ "${h_yt:-0}" -lt 3 ] 2>/dev/null && r_yt="$best_strat"
                [ "${h_dc:-0}" -lt 4 ] 2>/dev/null && r_dc="$best_strat"
                [ "${h_wb:-0}" -lt 4 ] 2>/dev/null && r_wb="$best_strat"
                if generate_hybrid_bat "$r_yt" "$r_dc" "$r_wb" && convert_and_apply_bat "$HYBRID_STRAT_NAME" 1; then
                    h_row=$(eval_one_strategy "$HYBRID_STRAT_NAME")
                    h_sc=$(printf "%s" "$h_row" | cut -d'|' -f2)
                    h_ms=$(printf "%s" "$h_row" | cut -d'|' -f3)
                fi
            fi

            if [ "${h_sc:-0}" -ge "${best_score:-0}" ] 2>/dev/null; then
                best_strat="$HYBRID_STRAT_NAME"
                best_score="$h_sc"
                best_ms="$h_ms"
            fi
        fi
    fi

    if [ -z "$best_strat" ]; then
        printf "${C_RED}[!] Не удалось подобрать стратегию.${C_RESET}\n"
        return 1
    fi
    convert_and_apply_bat "$best_strat" 1 >/dev/null 2>&1

    printf "\n${C_CYAN}[5/6] Финальная проверка YouTube + видеосерверов (*.googlevideo.com) и Discord + UDP...${C_RESET}\n"
    _eval_discord_targets
    local fin_dc="${DC_OK}/${DC_TOT}"
    printf "  Discord (Web/CDN/Файлы/Голос UDP): %s (%s)\n" "$fin_dc" "$DC_DET"
    if [ "${DC_OK:-0}" -lt "${DC_TOT:-4}" ]; then
        fix_discord_now 1 || true
        _eval_discord_targets
        fin_dc="${DC_OK}/${DC_TOT}"
    fi

    local ggcs
    ggcs=$(_discover_live_ggc_hosts)
    _eval_youtube_targets "$ggcs"
    local fin_yt="${YT_OK}/${YT_TOT}"
    printf "  YouTube + видео (*.googlevideo.com): %s (режим: %s)\n" "$fin_yt" "$YOUTUBE_WS_MODE"
    if [ "${YT_OK:-0}" -lt "${YT_TOT:-5}" ]; then
        fix_youtube_now 1 || true
        _eval_youtube_targets "$ggcs"
        fin_yt="${YT_OK}/${YT_TOT}"
    fi

    printf "\n${C_CYAN}[6/6] Финальная проверка и автопочинка Steam (11 доменов)...${C_RESET}\n"
    fix_steam_now 1 || true
    local fin_steam="${STEAM_LAST_OK:-0}/${STEAM_LAST_TOT:-11}"

    printf "\n${C_BOLD}${C_GREEN}=== АВТОНАСТРОЙКА ЗАВЕРШЕНА ===${C_RESET}\n"
    printf "  zapret2:        %s\n" "$(get_zapret2_version)"
    printf "  Стратегия:      %s (%s/11, %s мс)\n" "$(get_current_strategy)" "$best_score" "$best_ms"
    printf "  Флаги ТСПУ:     Без :ip_id=zero=%s | Видео YouTube=%s\n" \
        "$([ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")" "$YOUTUBE_WS_MODE"
    printf "  Ускорение:      %s\n" "$(get_flowoffload_status)"
    printf "  Проверки:       YouTube+видео=%s | Discord+UDP=%s | Steam=%s\n" "$fin_yt" "$fin_dc" "$fin_steam"
}

# ==============================================================================
# QUICK REPAIR: FIX YOUTUBE / FIX DISCORD / FIX BOTH
# ==============================================================================
_discover_live_ggc_hosts() {
    local found=""
    if command -v curl >/dev/null 2>&1; then
        found=$(curl -4 -sSL --connect-timeout 3 --max-time 8 "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>/dev/null \
            | grep -oE 'rr[0-9]+---sn-[a-z0-9-]+\.googlevideo\.com' | sort -u | head -n 3)
    fi
    local all="$found
rr1---sn-4g5ednsz.googlevideo.com
rr4---sn-4g5lznl6.googlevideo.com
rr3---sn-4g5ednks.googlevideo.com"
    printf "%s\n" "$all" | awk 'NF && !seen[$0]++' | head -n 5
}

_eval_youtube_targets() {
    # $1 = newline-separated GGC hosts; sets YT_OK, YT_TOT, YT_MS, YT_DET
    local ggcs="$1" h
    YT_OK=0; YT_TOT=0; YT_MS=0; YT_DET=""
    for h in www.youtube.com youtubei.googleapis.com i.ytimg.com $ggcs; do
        [ -z "$h" ] && continue
        YT_TOT=$((YT_TOT + 1))
        if test_one_url "https://${h}/generate_204" 0; then
            YT_OK=$((YT_OK + 1))
            YT_MS=$((YT_MS + LAST_TEST_MS))
            YT_DET="${YT_DET} +"
        else
            YT_MS=$((YT_MS + 4000))
            YT_DET="${YT_DET} -"
        fi
    done
}

fix_youtube_now() {
    local no_clear="${1:-0}"
    [ "$no_clear" != "1" ] && clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] zapret2 не установлен. Сначала запустите автонастройку (п. 1).${C_RESET}\n"
        return 1
    fi
    ensure_assets_present || return 1

    local sdir cur_strat
    sdir=$(strat_dir)
    cur_strat=$(get_current_strategy)
    if [ -z "$cur_strat" ] || [ ! -f "${sdir}/${cur_strat}" ]; then
        cur_strat="general (EXP).bat"
    fi

    printf "${C_BOLD}${C_CYAN}=== БЫСТРАЯ ПОЧИНКА YOUTUBE И ВИДЕОСЕРВЕРОВ (*.googlevideo.com) ===${C_RESET}\n"
    printf "  Активная стратегия: ${C_CYAN}%s${C_RESET} | Текущий режим YouTube: ${C_CYAN}%s${C_RESET} | Без ip_id=0: ${C_CYAN}%s${C_RESET}\n\n" \
        "$cur_strat" "$YOUTUBE_WS_MODE" "$([ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")"

    printf "${C_CYAN}[*] Определяю живые видеосерверы *.googlevideo.com для вашего провайдера...${C_RESET}\n"
    local ggcs
    ggcs=$(_discover_live_ggc_hosts)
    printf "  Цели: www.youtube.com, youtubei, ytimg + %s\n\n" "$(printf "%s" "$ggcs" | tr '\n' ' ')"

    local orig_mode="$YOUTUBE_WS_MODE" orig_strip="${STRIP_IP_ID_ZERO:-0}"
    local best_mode="" best_strip="$orig_strip" best_ok=-1 best_ms=999999
    local m modes="multisplit multidisorder hostfakesplit ws-hfs ws-disorder ws-fake disabled"

    printf "%-16s | %-6s | %-7s | %s\n" "Режим YouTube" "Итог" "Время" "Детали (YT API IMG GGC...)"
    echo "-----------------+--------+---------+----------------------------------"

    for m in $modes; do
        YOUTUBE_WS_MODE="$m"
        if ! convert_and_apply_bat "$cur_strat" 1 >/dev/null 2>&1; then
            printf "%-16s | ${C_RED}FAIL${C_RESET}   |       - | ошибка запуска\n" "$m"
            continue
        fi
        sleep 1
        _eval_youtube_targets "$ggcs"
        local col="$C_RED"
        [ "$YT_OK" -eq "$YT_TOT" ] && col="$C_GREEN"
        [ "$YT_OK" -gt $((YT_TOT / 2)) ] && [ "$YT_OK" -lt "$YT_TOT" ] && col="$C_YELLOW"
        printf "%-16s | ${col}%2d/%-2d${C_RESET}  | %5dms |%s\n" "$m" "$YT_OK" "$YT_TOT" "$YT_MS" "$YT_DET"

        if [ "$YT_OK" -gt "$best_ok" ] || { [ "$YT_OK" -eq "$best_ok" ] && [ "$YT_MS" -lt "$best_ms" ]; }; then
            best_ok="$YT_OK"
            best_ms="$YT_MS"
            best_mode="$m"
            best_strip="${STRIP_IP_ID_ZERO:-0}"
        fi
        if [ "$YT_OK" -eq "$YT_TOT" ] && [ "$YT_TOT" -ge 5 ]; then
            break
        fi
    done

    # If :ip_id=zero stripping was OFF and video still didn't hit 100%, test clean multisplit WITH strip=1
    if [ "$best_ok" -lt "$YT_TOT" ] && [ "${orig_strip}" != "1" ]; then
        printf "${C_YELLOW}[*] Пробую убрать :ip_id=zero (возможно, провайдер начал его резать)...${C_RESET}\n"
        STRIP_IP_ID_ZERO="1"
        for m in multisplit multidisorder; do
            YOUTUBE_WS_MODE="$m"
            if convert_and_apply_bat "$cur_strat" 1 >/dev/null 2>&1; then
                sleep 1
                _eval_youtube_targets "$ggcs"
                printf "%-16s | %2d/%-2d  | %5dms |%s (без ip_id=0)\n" "$m" "$YT_OK" "$YT_TOT" "$YT_MS" "$YT_DET"
                if [ "$YT_OK" -gt "$best_ok" ] || { [ "$YT_OK" -eq "$best_ok" ] && [ "$YT_MS" -lt "$best_ms" ]; }; then
                    best_ok="$YT_OK"; best_ms="$YT_MS"; best_mode="$m"; best_strip="1"
                fi
                [ "$YT_OK" -eq "$YT_TOT" ] && break
            fi
        done
    fi

    if [ -z "$best_mode" ] || [ "$best_ok" -le 0 ]; then
        YOUTUBE_WS_MODE="$orig_mode"
        STRIP_IP_ID_ZERO="$orig_strip"
        save_settings
        convert_and_apply_bat "$cur_strat" 1 >/dev/null 2>&1 || true
        printf "\n${C_RED}[!] Ни один профиль YouTube не ответил. Попробуйте «Собрать гибрид» или «blockcheck2».${C_RESET}\n"
        return 1
    fi

    YOUTUBE_WS_MODE="$best_mode"
    STRIP_IP_ID_ZERO="$best_strip"
    save_settings
    convert_and_apply_bat "$cur_strat" 1 >/dev/null 2>&1
    printf "\n${C_GREEN}[OK] YouTube починен! Включён режим '%s' (%d/%d, %d мс, без ip_id=0=%s) на стратегии '%s'.${C_RESET}\n" \
        "$best_mode" "$best_ok" "$YT_TOT" "$best_ms" "$([ "$best_strip" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")" "$cur_strat"
    return 0
}

_eval_discord_targets() {
    # Sets DC_OK, DC_TOT, DC_MS, DC_DET (Web, CDN, Files, Voice UDP STUN)
    DC_OK=0; DC_TOT=4; DC_MS=0; DC_DET=""
    if test_one_url "https://discord.com" 10000; then
        DC_OK=$((DC_OK+1)); DC_MS=$((DC_MS+LAST_TEST_MS)); DC_DET="Web+"
    else
        DC_MS=$((DC_MS+4000)); DC_DET="Web-"
    fi
    if test_one_url "https://cdn.discordapp.com" 0; then
        DC_OK=$((DC_OK+1)); DC_MS=$((DC_MS+LAST_TEST_MS)); DC_DET="$DC_DET CDN+"
    else
        DC_MS=$((DC_MS+4000)); DC_DET="$DC_DET CDN-"
    fi
    if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then
        DC_OK=$((DC_OK+1)); DC_MS=$((DC_MS+LAST_TEST_MS)); DC_DET="$DC_DET Files+"
    else
        DC_MS=$((DC_MS+4000)); DC_DET="$DC_DET Files-"
    fi
    if test_udp_stun; then
        DC_OK=$((DC_OK+1)); DC_DET="$DC_DET VoiceUDP+"
    else
        DC_MS=$((DC_MS+2000)); DC_DET="$DC_DET VoiceUDP-"
    fi
}

fix_discord_now() {
    local no_clear="${1:-0}"
    [ "$no_clear" != "1" ] && clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] zapret2 не установлен. Сначала запустите автонастройку (п. 1).${C_RESET}\n"
        return 1
    fi
    ensure_assets_present || return 1

    local sdir cur_strat orig_strat
    sdir=$(strat_dir)
    cur_strat=$(get_current_strategy)
    orig_strat="$cur_strat"

    printf "${C_BOLD}${C_CYAN}=== БЫСТРАЯ ПОЧИНКА DISCORD (WEB + CDN + ФАЙЛЫ + ГОЛОС UDP) ===${C_RESET}\n"
    printf "  Текущая стратегия: ${C_CYAN}%s${C_RESET}\n\n" "$cur_strat"

    local cand_list="" s
    [ -n "$cur_strat" ] && [ -f "${sdir}/${cur_strat}" ] && cand_list="${cur_strat}"
    for s in "$HYBRID_STRAT_NAME" "general (EXP).bat" "general (ALT13).bat" "general (ALT9).bat" "general (ALT3).bat" "general (SIMPLE FAKE).bat" "general (ALT11).bat"; do
        [ -f "${sdir}/${s}" ] || continue
        printf "%s\n" "$cand_list" | grep -Fxq -- "$s" && continue
        cand_list="${cand_list}
${s}"
    done

    printf "%-32s | %-5s | %-7s | %s\n" "Стратегия" "Итог" "Время" "Детали"
    echo "---------------------------------+-------+---------+------------------------------"

    local best_s="" best_ok=-1 best_ms=999999
    local tmp_list="/tmp/z2_fixdc.list"
    printf "%s\n" "$cand_list" | awk 'NF' > "$tmp_list"

    while IFS= read -r s; do
        [ -z "$s" ] && continue
        if [ "$s" != "$(get_current_strategy)" ] || ! is_zapret2_running; then
            if ! convert_and_apply_bat "$s" 1 >/dev/null 2>&1; then
                printf "%-32s | ${C_RED}FAIL${C_RESET}  |       - | ошибка запуска\n" "$s"
                continue
            fi
            sleep 1
        fi
        _eval_discord_targets
        local col="$C_RED"
        [ "$DC_OK" -eq "$DC_TOT" ] && col="$C_GREEN"
        [ "$DC_OK" -eq 3 ] && col="$C_YELLOW"
        printf "%-32s | ${col}%d/%d${C_RESET}   | %5dms | %s\n" "$s" "$DC_OK" "$DC_TOT" "$DC_MS" "$DC_DET"

        if [ "$DC_OK" -gt "$best_ok" ] || { [ "$DC_OK" -eq "$best_ok" ] && [ "$DC_MS" -lt "$best_ms" ]; }; then
            best_ok="$DC_OK"
            best_ms="$DC_MS"
            best_s="$s"
        fi
        if [ "$DC_OK" -eq "$DC_TOT" ]; then
            break
        fi
    done < "$tmp_list"
    rm -f "$tmp_list"

    if [ -z "$best_s" ] || [ "$best_ok" -le 0 ]; then
        [ -n "$orig_strat" ] && [ -f "${sdir}/${orig_strat}" ] && convert_and_apply_bat "$orig_strat" 1 >/dev/null 2>&1 || true
        printf "\n${C_RED}[!] Не удалось подобрать рабочую стратегию для Discord.${C_RESET}\n"
        return 1
    fi

    ACTIVE_STRATEGY="$best_s"
    save_settings
    convert_and_apply_bat "$best_s" 1 >/dev/null 2>&1
    printf "\n${C_GREEN}[OK] Discord починен! Активная стратегия: '%s' (%d/%d, %d мс).${C_RESET}\n" \
        "$best_s" "$best_ok" "$DC_TOT" "$best_ms"
    return 0
}

fix_both_now() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== КОМПЛЕКСНАЯ ПОЧИНКА: DISCORD + YOUTUBE ===${C_RESET}\n\n"
    local rc_dc=0 rc_yt=0
    fix_discord_now 1 || rc_dc=$?
    echo ""
    printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n\n"
    fix_youtube_now 1 || rc_yt=$?
    echo ""
    printf "${C_BOLD}${C_GREEN}=== ИТОГ ПОЧИНКИ ===${C_RESET}\n"
    printf "  Стратегия:     %s\n" "$(get_current_strategy)"
    printf "  Режим YouTube: %s\n" "$YOUTUBE_WS_MODE"
    printf "  Статус:        Discord=%s | YouTube=%s\n" \
        "$([ "$rc_dc" = "0" ] && echo "OK" || echo "WARN")" \
        "$([ "$rc_yt" = "0" ] && echo "OK" || echo "WARN")"
    [ "$rc_dc" = "0" ] && [ "$rc_yt" = "0" ]
}

fix_all_now() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== КОМПЛЕКСНАЯ ПОЧИНКА: DISCORD + YOUTUBE + STEAM (ВСЁ СРАЗУ) ===${C_RESET}\n\n"
    local rc_dc=0 rc_yt=0 rc_st=0
    fix_discord_now 1 || rc_dc=$?
    echo ""
    printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n\n"
    fix_youtube_now 1 || rc_yt=$?
    echo ""
    printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n\n"
    fix_steam_now 1 || rc_st=$?
    echo ""
    printf "${C_BOLD}${C_GREEN}=== ИТОГ КОМПЛЕКСНОЙ ПОЧИНКИ ===${C_RESET}\n"
    printf "  Стратегия:     %s\n" "$(get_current_strategy)"
    printf "  Видео YouTube: %s | Без :ip_id=zero: %s\n" "$YOUTUBE_WS_MODE" "$([ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")"
    printf "  Статус:        Discord=%s | YouTube=%s | Steam=%s (%s/%s)\n" \
        "$([ "$rc_dc" = "0" ] && echo "OK" || echo "WARN")" \
        "$([ "$rc_yt" = "0" ] && echo "OK" || echo "WARN")" \
        "$([ "$rc_st" = "0" ] && echo "OK" || echo "WARN")" \
        "${STEAM_LAST_OK:-0}" "${STEAM_LAST_TOT:-11}"
    [ "$rc_dc" = "0" ] && [ "$rc_yt" = "0" ] && [ "$rc_st" = "0" ]
}

menu_quick_fix() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== БЫСТРАЯ ПОЧИНКА: YOUTUBE / DISCORD / STEAM / ВСЁ ===${C_RESET}\n"
        printf "  Стратегия: ${C_CYAN}%s${C_RESET} | Видео YouTube: ${C_CYAN}%s${C_RESET} | Без ip_id=0: ${C_CYAN}%s${C_RESET}\n\n" \
            "$(get_current_strategy)" "$YOUTUBE_WS_MODE" "$([ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")"
        printf "  ${C_GREEN}1. Починить видео YouTube${C_RESET} (подбор рабочего обхода видеосерверов + проверка)\n"
        printf "  ${C_CYAN}2. Починить Discord${C_RESET} (сайт, картинки, файлы и голосовой чат UDP)\n"
        printf "  ${C_CYAN}3. Починить Steam${C_RESET} (магазин, профили, CDN — автоподбор обхода и исключений)\n"
        printf "  ${C_YELLOW}4. Починить ВСЁ сразу${C_RESET} (YouTube + Discord + Steam)\n"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) fix_youtube_now; pause ;;
            2) fix_discord_now; pause ;;
            3) fix_steam_now; pause ;;
            4) fix_all_now; pause ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# SUBMENU 4: TESTS, HYBRID BUILDER & DIAGNOSTICS
# ==============================================================================
menu_tests_and_diagnostics() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА РАБОТЫ, STEAM, ФЛАГИ И СБОРКА ГИБРИДА ===${C_RESET}\n"
        printf "  Стратегия: ${C_CYAN}%s${C_RESET} | Игры: ${C_CYAN}%s(%s)${C_RESET} | YouTube: ${C_CYAN}%s${C_RESET}\n\n" \
            "$(get_current_strategy)" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-flowseal}" "$YOUTUBE_WS_MODE"

        echo "  1. Проверить стратегии Flowseal (быстрый тест: YouTube + видео + Discord + UDP + сайты)"
        printf "  ${C_CYAN}2. Собрать СВОЮ гибридную стратегию (лучшее для YouTube, Discord и сайтов)${C_RESET}\n"
        printf "  ${C_GREEN}3. Проверить и починить Steam (автоподбор обход/исключения для 11 доменов)${C_RESET}\n"
        echo "  4. Проверить Google и видеосерверы YouTube (*.googlevideo.com)"
        echo "  5. Проверить игры и голос (серверы Европы, порты, UDP-пакеты, пинг)"
        printf "  ${C_YELLOW}6. Проверить флаги провайдера (:ip_id=zero и wssize — A/B тест)${C_RESET}\n"
        echo "  7. Проверить конкретный сайт или IP (напрямую или нужен обход)"
        echo "  8. Диагностика роутера (конфликты, ускорение, память) / 9. Автоподбор игр"
        printf "  ${C_YELLOW}10. [Расширенное] Подбор под провайдера (blockcheck2) / 11. Пробив своего адреса${C_RESET}\n"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) run_benchmark_menu ;;
            2) menu_hybrid_builder ;;
            3) fix_steam_now; pause ;;
            4) clear_screen; run_google_check; pause ;;
            5)
                clear_screen
                printf "${C_BOLD}Выполняю проверку игр и UDP-пакетов...${C_RESET}\n\n"
                run_games_check 0
                if [ "$IPSET_MODE" != "any" ]; then
                    printf "\n${C_YELLOW}Подсказка: сейчас охват IP=%s. Для зарубежных игровых серверов лучше «все зарубежные IP (any)».${C_RESET}\n" "$IPSET_MODE"
                fi
                pause
                ;;
            6) probe_dpi_flags; pause ;;
            7) menu_probe_target ;;
            8) run_diagnostics; pause ;;
            9) auto_tune_game_filter; pause ;;
            10) menu_blockcheck2_builder ;;
            11) menu_blockcheck2_target ;;
            0|"") break ;;
        esac
    done
}

# ==============================================================================
# SUBMENU 5: BYPASS, GAME & ACCELERATION SETTINGS
# ==============================================================================
menu_settings() {
    while true; do
        clear_screen
        local dbg_state="ВЫКЛ" strip_state="ВЫКЛ (как в .bat)"
        [ "$(get_debug_log_enabled)" = "1" ] && dbg_state="ВКЛ"
        [ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && strip_state="ВКЛ (убирается)"

        printf "${C_BOLD}${C_CYAN}=== НАСТРОЙКИ ОБХОДА И УСКОРЕНИЯ ===${C_RESET}\n"
        printf "${C_GRAY}(все изменения автоматически применяются к zapret2)${C_RESET}\n\n"
        printf "  1. Видео YouTube (обход видеосерверов)     [%s]\n" "$YOUTUBE_WS_MODE"
        printf "  2. Обход для игр (игровые порты)           [%s]\n" "$GAME_FILTER_MODE"
        printf "  3. Режим UDP-пакетов для игр               [%s]\n" "${GAME_UDP_STRATEGY:-flowseal}"
        printf "  4. Какие сайты и IP обходить               [%s]\n" "$IPSET_MODE"
        printf "  5. Флаг :ip_id=zero (автопроверка/обрезка) [%s]\n" "$strip_state"
        printf "  6. Дальность фейк-пакетов (TTL)            [%s]\n" "$(get_ttl_label)"
        printf "  7. Ускорение интернета (Flow Offloading)   [%s]\n" "$(get_flowoffload_status)"
        printf "  8. Журнал отладки (Debug-лог для LuCI)     [%s]\n" "$dbg_state"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch="" sub=""
        ask_input ch
        case "$ch" in
            1)
                echo ""
                echo "  Как обходить видеосерверы YouTube (*.googlevideo.com):"
                echo "    1) multisplit    — Рекомендуется (быстрый, работает на ПК/ТВ/телефоне)"
                echo "    2) multidisorder — Альтернативный чистый режим без ip_id=zero и wssize"
                echo "    3) hostfakesplit — Подмена домена без сжатия окна"
                echo "    4) ws-hfs        — Усиленный (RFC 7323 wssize + hostfakesplit)"
                echo "    5) ws-disorder   — wssize + multidisorder"
                echo "    6) ws-disorder2  — wssize + multidisorder2"
                echo "    7) ws-fake       — wssize + fake + multidisorder"
                echo "    8) disabled      — Оставить как в самой стратегии .bat"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) YOUTUBE_WS_MODE="multisplit"; silent_reapply_zapret2 ;;
                    2) YOUTUBE_WS_MODE="multidisorder"; silent_reapply_zapret2 ;;
                    3) YOUTUBE_WS_MODE="hostfakesplit"; silent_reapply_zapret2 ;;
                    4) YOUTUBE_WS_MODE="ws-hfs"; silent_reapply_zapret2 ;;
                    5) YOUTUBE_WS_MODE="ws-disorder"; silent_reapply_zapret2 ;;
                    6) YOUTUBE_WS_MODE="ws-disorder2"; silent_reapply_zapret2 ;;
                    7) YOUTUBE_WS_MODE="ws-fake"; silent_reapply_zapret2 ;;
                    8) YOUTUBE_WS_MODE="disabled"; silent_reapply_zapret2 ;;
                esac
                ;;
            2)
                echo ""
                echo "  Обход игровых портов (1024-65535):"
                echo "    1) all      — TCP + UDP (максимальная совместимость с играми)"
                echo "    2) tcp      — Только TCP"
                echo "    3) udp      — Только UDP"
                echo "    4) disabled — Выключить"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) GAME_FILTER_MODE="all"; silent_reapply_zapret2 ;;
                    2) GAME_FILTER_MODE="tcp"; silent_reapply_zapret2 ;;
                    3) GAME_FILTER_MODE="udp"; silent_reapply_zapret2 ;;
                    4) GAME_FILTER_MODE="disabled"; silent_reapply_zapret2 ;;
                esac
                ;;
            3)
                case "${GAME_UDP_STRATEGY:-flowseal}" in
                    flowseal)  GAME_UDP_STRATEGY="quic_ttl3" ;;
                    quic_ttl3) GAME_UDP_STRATEGY="stun_d2" ;;
                    *)         GAME_UDP_STRATEGY="flowseal" ;;
                esac
                silent_reapply_zapret2
                ;;
            4)
                echo ""
                echo "  Какие сайты и IP отправлять в обход:"
                echo "    1) any    — Все зарубежные IP (рекомендуется для сайтов и игр)"
                echo "    2) loaded — Только подсети из списка Flowseal"
                echo "    3) none   — Только по списку доменов"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) IPSET_MODE="any"; silent_reapply_zapret2 ;;
                    2) IPSET_MODE="loaded"; silent_reapply_zapret2 ;;
                    3) IPSET_MODE="none"; silent_reapply_zapret2 ;;
                esac
                ;;
            5)
                echo ""
                echo "  Управление флагом :ip_id=zero (и проверка wssize):"
                echo "    1) Автопроверка провайдера сейчас (сначала проверит, режет ли провайдер)"
                echo "    2) Всегда убирать :ip_id=zero (ВКЛ — если провайдер его режет)"
                echo "    3) Не трогать :ip_id=zero (ВЫКЛ — оставить как в оригинале Flowseal)"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) probe_dpi_flags; pause ;;
                    2) STRIP_IP_ID_ZERO="1"; silent_reapply_zapret2 ;;
                    3) STRIP_IP_ID_ZERO="0"; silent_reapply_zapret2 ;;
                esac
                ;;
            6)
                echo ""
                echo "  Дальность фейк-пакетов (TTL):"
                echo "    1) ttl5    — 5 хопов (рекомендуется на большинстве провайдеров)"
                echo "    2) autottl — Автоподбор по расстоянию до сервера"
                echo "    3) custom  — Задать своё число (1..19)"
                echo "    4) off     — Не добавлять (чистая стратегия .bat)"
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
            7)
                echo ""
                echo "  Ускорение интернета (Flow Offloading):"
                echo "    1) hardware в zapret2 + выкл в fw4 (Рекомендуется: полная скорость)"
                echo "    2) software в zapret2 + выкл в fw4 (Программное ускорение)"
                echo "    3) none     — Выключить везде"
                printf "  Выбор: "
                ask_input sub
                case "$sub" in
                    1) apply_flow_offloading "hardware" 1 ;;
                    2) apply_flow_offloading "software" 1 ;;
                    3) apply_flow_offloading "none" 1 ;;
                esac
                ;;
            8)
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
            local ts file paths="" p lf
            ts=$(date +%Y%m%d_%H%M%S)
            file="${bdir}/zapret2_${ts}.tar.gz"
            for p in /etc/config/zapret2 /etc/z2flow /opt/zapret2/files/fake/flowseal /opt/zapret2/ipset/flowseal \
                "$USER_HOSTS_FILE" "$USER_HOSTS_EXCL_FILE" "$USER_IP_FILE" "$USER_IP_EXCL_FILE"; do
                [ -e "$p" ] && paths="${paths} ${p}"
            done
            for lf in "${Z2_LUA}"/*.lua; do
                [ -f "$lf" ] || continue
                case "$(basename "$lf")" in
                    zapret-*.lua) continue ;;
                    *) paths="${paths} ${lf}" ;;
                esac
            done
            if [ -n "$paths" ] && tar -czf "$file" $paths 2>/dev/null; then
                printf "${C_GREEN}[OK] Бэкап сохранён: %s${C_RESET}\n" "$file"
            else
                rm -f "$file"
                printf "${C_RED}[!] Ошибка создания бэкапа (проверьте свободное место).${C_RESET}\n"
            fi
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
                if tar -xzf "$f" -C / 2>/dev/null; then
                    load_settings
                    if is_zapret2_installed; then
                        /opt/zapret2/sync_config.sh >/dev/null 2>&1 || true
                        /etc/init.d/zapret2 restart >/dev/null 2>&1 || true
                    fi
                    printf "${C_GREEN}[OK] Восстановлено из %s${C_RESET}\n" "$(basename "$f")"
                else
                    printf "${C_RED}[!] Ошибка распаковки бэкапа %s.${C_RESET}\n" "$(basename "$f")"
                fi
                pause
            fi
            ;;
    esac
}

install_self_binary() {
    clear_screen
    printf "${C_CYAN}[*] Обновляю /usr/bin/z2flow с GitHub...${C_RESET}\n"
    local tmp_dl="/usr/bin/z2flow.dl.tmp" tmp_new="/usr/bin/z2flow.new"
    if http_get "$Z2FLOW_SELF_URL" "$tmp_dl" && [ -s "$tmp_dl" ]; then
        tr -d '\r' < "$tmp_dl" > "$tmp_new"
        rm -f "$tmp_dl"
        if head -n 1 "$tmp_new" | grep -q '^#!/bin/sh' && grep -q 'Z2FLOW_VERSION=' "$tmp_new" && sh -n "$tmp_new" 2>/dev/null; then
            chmod +x "$tmp_new"
            mv -f "$tmp_new" "/usr/bin/z2flow"
            printf "${C_GREEN}[OK] Готово! Теперь менеджер запускается командой: z2flow${C_RESET}\n"
        else
            rm -f "$tmp_new"
            printf "${C_RED}[!] Скачанный файл повреждён или не прошёл проверку sh -n — обновление отменено!${C_RESET}\n"
        fi
    else
        rm -f "$tmp_dl" "$tmp_new"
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

compare_semver() {
    # Returns 0 (true) if $2 (remote) > $1 (local), else 1
    awk -v loc="$1" -v rem="$2" 'BEGIN {
        gsub(/^[^0-9]*/, "", loc); gsub(/^[^0-9]*/, "", rem)
        nl = split(loc, l, /[^0-9]+/); nr = split(rem, r, /[^0-9]+/)
        m = (nl > nr ? nl : nr); if (m < 3) m = 3
        for (i = 1; i <= m; i++) {
            li = (i <= nl ? l[i] + 0 : 0)
            ri = (i <= nr ? r[i] + 0 : 0)
            if (ri > li) exit 0
            if (ri < li) exit 1
        }
        exit 1
    }'
}

ask_yes_no_strict() {
    # $1 = prompt; returns 0 on yes, 1 on no/EOF
    local prompt="$1" ans=""
    while true; do
        printf "%s" "$prompt"
        if ! ask_input ans; then
            echo ""
            return 1
        fi
        if is_yes "$ans"; then return 0; fi
        if is_no  "$ans"; then return 1; fi
        printf "${C_GRAY}  Пожалуйста, введите y (да) или n (нет).${C_RESET}\n"
    done
}

check_startup_self_update() {
    local skip_check="${1:-0}"
    [ "$skip_check" = "1" ] && return 0

    printf "${C_GRAY}[*] Проверяю обновления z2flow...${C_RESET}\n"
    local remote_ver=""
    if command -v curl >/dev/null 2>&1; then
        remote_ver=$(curl -fsSL --connect-timeout 2 --max-time 4 "${Z2FLOW_SELF_URL}?t=$(date +%s)" 2>/dev/null \
            | head -n 15 | sed -n 's/^Z2FLOW_VERSION="\([^"]*\)".*/\1/p' | head -n 1)
    elif command -v wget >/dev/null 2>&1; then
        remote_ver=$(wget -q -T 4 -O - "${Z2FLOW_SELF_URL}?t=$(date +%s)" 2>/dev/null \
            | head -n 15 | sed -n 's/^Z2FLOW_VERSION="\([^"]*\)".*/\1/p' | head -n 1)
    fi

    if [ -n "$remote_ver" ] && compare_semver "$Z2FLOW_VERSION" "$remote_ver"; then
        clear_screen
        printf "${C_BOLD}${C_YELLOW}============================================================${C_RESET}\n"
        printf "${C_BOLD}${C_YELLOW}   ДОСТУПНО ОБНОВЛЕНИЕ Z2FLOW!${C_RESET}\n"
        printf "   Установлена: ${C_CYAN}v%s${C_RESET}  ->  Новая версия: ${C_GREEN}v%s${C_RESET}\n" "$Z2FLOW_VERSION" "$remote_ver"
        printf "${C_BOLD}${C_YELLOW}============================================================${C_RESET}\n\n"
        if ask_yes_no_strict "Обновить z2flow сейчас? [y/n]: "; then
            install_self_binary
            if [ -x /usr/bin/z2flow ]; then
                printf "${C_CYAN}[*] Перезапускаю z2flow в новую версию v%s...${C_RESET}\n" "$remote_ver"
                sleep 1
                exec /usr/bin/z2flow --no-update-check
            fi
            pause
        fi
    fi
}

# ==============================================================================
# COMPACT MAIN MENU (7 CLEAN SECTIONS)
# ==============================================================================
show_menu() {
    check_startup_self_update "${1:-0}"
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
        printf "  Параметры:   YouTube=%s | Игры=%s(%s) | IP=%s | Без ip_id=0:%s | TTL=%s\n" \
            "$YOUTUBE_WS_MODE" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-flowseal}" "$IPSET_MODE" \
            "$([ "${STRIP_IP_ID_ZERO:-0}" = "1" ] && echo "ВКЛ" || echo "ВЫКЛ")" "$TTL_MODE"
        if [ "$(get_debug_log_enabled)" = "1" ]; then
            printf "  Отладка:     ${C_YELLOW}Debug-лог ВКЛ (отключите после проверки в п.5 -> п.8)${C_RESET}\n"
        fi
        print_quick_warnings
        printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n"

        printf "  ${C_GREEN}1. Автонастройка в 1 клик (гибрид + тест флагов + YouTube/Discord/Steam)${C_RESET}\n"
        printf "  ${C_YELLOW}2. Починить YouTube / Discord / Steam / Всё (быстрое восстановление)${C_RESET}\n"
        echo "  3. Выбрать стратегию вручную (Flowseal или своя гибридная)"
        echo "  4. Проверка работы, Steam, флаги провайдера и сборка гибрида"
        echo "  5. Настройки обхода (видео YouTube, игры, сайты, защита пакетов)"
        echo "  6. Мои сайты и IP (добавить в обход или в исключения)"
        echo "  7. Обновления, бэкап и управление zapret2"
        echo "  0. Выход"
        printf "${C_CYAN}============================================================${C_RESET}\n"
        printf "Выберите пункт (0-7): "
        local choice=""
        if ! ask_input choice; then
            echo ""
            exit 0
        fi

        case "$choice" in
            1) auto_setup_all; pause ;;
            2) menu_quick_fix ;;
            3) menu_select_strategy ;;
            4) menu_tests_and_diagnostics ;;
            5) menu_settings ;;
            6) menu_user_domains ;;
            7) menu_service ;;
            0) clear_screen; exit 0 ;;
        esac
    done
}

# Non-interactive CLI subcommands
init_dirs
load_settings

case "${1:-}" in
    "")                   show_menu 0 ;;
    --no-update-check)    show_menu 1 ;;
    -h|--help)
        echo "z2flow v${Z2FLOW_VERSION} — Flowseal -> OpenWrt zapret2 Manager"
        echo "Использование: z2flow [опция]"
        echo "  (без аргументов)          интерактивное меню"
        echo "  --auto                    автонастройка в 1 клик (гибрид + флаги + YT/DC/Steam)"
        echo "  --fix-youtube             быстрая починка YouTube (*.googlevideo.com)"
        echo "  --fix-discord             быстрая починка Discord (Web/CDN/Файлы/Голос)"
        echo "  --fix-steam               проверка и автопочинка Steam (11 доменов: обход/исключения)"
        echo "  --fix-both                комплексная починка YouTube + Discord"
        echo "  --fix-all                 комплексная починка YouTube + Discord + Steam"
        echo "  --probe-flags             автопроверка флагов провайдера (:ip_id=zero и wssize)"
        echo "  --apply <стратегия.bat>   применить указанную стратегию"
        echo "  --list                    список доступных стратегий"
        echo "  --hybrid [quick|full]     собрать свою гибридную стратегию"
        echo "  --blockcheck2 [fast|deep] [keep|apply]"
        echo "  --blockcheck2-target <host[:port]> [fast|deep]"
        echo "  --games | --google        проверка игр/EU и сервисов Google/YouTube"
        echo "  --probe <host[:port]>     сравнить Напрямую / Обычная / Игровая"
        echo "  --add-bypass <dom|ip>     добавить в приоритетный обход"
        echo "  --add-exclude <dom|ip>    добавить в исключения"
        echo "  --update-assets | --update-exclude"
        echo "  --doctor | --status"
        ;;
    --auto)               auto_setup_all ;;
    --fix-youtube)        fix_youtube_now ;;
    --fix-discord)        fix_discord_now ;;
    --fix-steam)          fix_steam_now ;;
    --fix-both)           fix_both_now ;;
    --fix-all)            fix_all_now ;;
    --probe-flags)        probe_dpi_flags ;;
    --hybrid)             run_hybrid_cli "${2:-quick}" ;;
    --blockcheck2)        run_blockcheck2_builder "${2:-fast}" 0 "${3:-keep}" ;;
    --blockcheck2-target) run_blockcheck2_target "${2:-}" "${3:-fast}" 0 ;;
    --games)              run_games_check 0 ;;
    --google)             run_google_check ;;
    --probe)              run_probe_target "${2:-}" 0 ;;
    --add-bypass)         add_to_user_bypass "${2:-}" ;;
    --add-exclude)        add_to_user_exclude "${2:-}" ;;
    --update-assets)      update_flowseal_assets && silent_reapply_zapret2 ;;
    --update-exclude)     update_exclude_from_repo && silent_reapply_zapret2 ;;
    --doctor)             run_diagnostics ;;
    --list)               ensure_assets_present && cat "${CACHE_DIR}/strategies.list" ;;
    --apply)
        if [ -z "${2:-}" ]; then
            printf "${C_RED}[!] Укажите имя стратегии: z2flow --apply 'general (EXP).bat'${C_RESET}\n"
            exit 1
        fi
        ensure_assets_present && convert_and_apply_bat "$2" 0
        ;;
    --status)
        echo "version=${Z2FLOW_VERSION}"
        echo "installed=$(is_zapret2_installed && echo 1 || echo 0)"
        echo "running=$(is_zapret2_running && echo 1 || echo 0)"
        echo "strategy=$(get_current_strategy)"
        echo "offload=$(get_flowoffload_status)"
        echo "youtube_mode=${YOUTUBE_WS_MODE}"
        echo "strip_ip_id_zero=${STRIP_IP_ID_ZERO:-0}"
        echo "ttl_mode=${TTL_MODE}"
        echo "debug_log=$(get_debug_log_enabled)"
        ;;
    *)
        printf "${C_RED}[!] Неизвестная опция: %s (см. z2flow --help)${C_RESET}\n" "$1"
        exit 1
        ;;
esac
