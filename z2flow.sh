#!/bin/sh
# z2flow v2.4 - Flowseal zapret-discord-youtube -> OpenWrt zapret2 (1andrevich) Manager & Converter
# Works on OpenWrt BusyBox ash (apk & opkg), zero GitHub API rate-limit issues, no Python/jq required.

set -u

Z2FLOW_VERSION="2.4"
Z2FLOW_SELF_URL="https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/z2flow.sh"

FLOWSEAL_REPO="Flowseal/zapret-discord-youtube"
FLOWSEAL_BRANCH="main"
FLOWSEAL_RAW="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/${FLOWSEAL_BRANCH}"
FLOWSEAL_TARBALL="https://codeload.github.com/${FLOWSEAL_REPO}/tar.gz/refs/heads/${FLOWSEAL_BRANCH}"

ZAPRET2_LATEST_URL="https://github.com/1andrevich/zapret2-openwrt/releases/latest"
ZAPRET2_API="https://api.github.com/repos/1andrevich/zapret2-openwrt/releases/latest"

Z2_DIR="/opt/zapret2"
Z2_LUA="${Z2_DIR}/lua"
Z2_FAKE="${Z2_DIR}/files/fake/flowseal"
Z2_LISTS="${Z2_DIR}/ipset/flowseal"
Z2_UCI="/etc/config/zapret2"
Z2_DBG_LOG="/tmp/zapret2+nfqws2+1+config.log"

STATE_DIR="/etc/z2flow"
STATE_CFG="${STATE_DIR}/settings.conf"
CACHE_DIR="/tmp/z2flow_cache"
STRAT_CACHE_FLASH="${STATE_DIR}/strategies"
STRAT_CACHE_RAM="${CACHE_DIR}/strategies"
BACKUP_DIR="/root/z2flow_backups"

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
    # Reads from /dev/tty so interactive menu works even via `wget -qO- ... | sh`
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
    [ -d "$Z2_DIR" ] && mkdir -p "$Z2_LUA" "$Z2_FAKE" "$Z2_LISTS"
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
    elif [ "$pm" = "opkg" ]; then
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
    # $1 = saved_uci_path, $2 = was_running (1/0, defaults to 1)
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
    # $1 = mode (hardware | software | none), $2 = restart_zapret2 (1/0, default 1)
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
    if is_zapret2_installed; then
        return 0
    fi
    printf "${C_YELLOW}[!] Пакет zapret2 ещё не установлен.${C_RESET}\n"
    printf "Установить последнюю версию 1andrevich/zapret2-openwrt сейчас? [Y/n]: "
    local yn=""
    ask_input yn
    if is_no "$yn"; then
        return 1
    fi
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
# CONFLICT & HEALTH DIAGNOSTICS (FakeIP, fw4 offload, flash space, rivals)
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
# INSTALL / REMOVE zapret2 (1andrevich/zapret2-openwrt)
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
# TARBALL BUNDLE SYNC (0 GITHUB API CALLS — FAST & RATE-LIMIT FREE)
# ==============================================================================
ensure_user_lists() {
    mkdir -p "$Z2_LISTS"
    [ -f "${Z2_LISTS}/list-general-user.txt" ] || printf "domain.example.abc\n" > "${Z2_LISTS}/list-general-user.txt"
    [ -f "${Z2_LISTS}/list-exclude-user.txt" ] || printf "domain.example.abc\n" > "${Z2_LISTS}/list-exclude-user.txt"
    [ -f "${Z2_LISTS}/ipset-exclude-user.txt" ] || printf "203.0.113.113/32\n" > "${Z2_LISTS}/ipset-exclude-user.txt"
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

    ls -1 "$sdir" 2>/dev/null | grep '^general.*\.bat$' | awk '
    {
        name = $0
        key = name
        sub(/\.bat$/, "", key)
        if (key == "general") {
            printf "0000|%s\n", name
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
    for lst in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt; do
        if [ -f "${src_root}/lists/${lst}" ]; then
            tr -d '\r' < "${src_root}/lists/${lst}" > "${Z2_LISTS}/${lst}"
            printf "  ${C_GREEN}OK${C_RESET} lists/%s (%s строк)\n" "$lst" "$(wc -l < "${Z2_LISTS}/${lst}")"
        fi
    done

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
# CONVERT .BAT -> OPENWRT ZAPRET2 & APPLY
# ==============================================================================
convert_and_apply_bat() {
    local strat_name="$1"
    local quiet="${2:-0}"
    local sdir bat_file out_opt
    sdir=$(strat_dir)
    bat_file="${sdir}/${strat_name}"
    out_opt="${CACHE_DIR}/converted_opt.txt"

    if [ ! -s "$bat_file" ]; then
        local enc_name
        enc_name=$(url_encode_name "$strat_name")
        if ! http_get "${FLOWSEAL_RAW}/${enc_name}" "$bat_file"; then
            [ "$quiet" = "0" ] && printf "${C_RED}[!] Не удалось найти или скачать %s${C_RESET}\n" "$strat_name"
            return 1
        fi
    fi

    ensure_user_lists
    apply_ipset_mode_file

    # Resolve GameFilter ports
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

    # Resolve YouTube / Googlevideo profile (replaces redundant .bat Googlevideo block cleanly)
    local yws_opts="" yws_profile="" yws_extra_init="" yws_fixer="--lua-desync=wssize_fixer:wsize=1:scale=1"
    if ! grep -q "wssize_fixer" "${Z2_LUA}/wssize-retry.lua" 2>/dev/null && [ -f "${Z2_LUA}/wssize-compensate.lua" ]; then
        yws_extra_init="--lua-init=@${Z2_LUA}/wssize-compensate.lua
"
        yws_fixer="--in-range=-s1
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1"
    fi

    case "$YOUTUBE_WS_MODE" in
        hostfakesplit)
            # PAWS tcp_ts=-600000 + repeats=4 works on 3-hop local ISP GGC caches, YouTube API, and remote Google CDNs
            yws_profile="--name=Google_YouTube_HFS
--filter-tcp=443
--hostlist=${Z2_LISTS}/list-google.txt
--hostlist-domains=googlevideo.com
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
    '
    BEGIN {
        started = 0
        proto = "tcp"
        skip_mode = ""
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
                proto = "tcp"
            }
            next
        }

        if ($0 == "%YoutubeWSProfile%") {
            if (yws_profile != "") print yws_profile
            proto = "tcp"
            next
        }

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
            proto = "tcp"
            print "--new"
            next
        }

        if ($0 ~ /^--filter-udp=/ || $0 ~ /^--filter-l7=.*(quic|discord|stun|wireguard|dht)/ || $0 ~ /^--payload=.*(quic|discord|stun)/) proto = "udp"
        if ($0 ~ /^--filter-tcp=/ || $0 ~ /^--filter-l7=.*(tls|http)/ || $0 ~ /^--payload=.*(tls_client_hello|http_req)/) proto = "tcp"

        if ($0 ~ /^--name="/) {
            name = $0
            sub(/^--name="/, "", name)
            sub(/"$/, "", name)
            gsub(/[^A-Za-z0-9_.-]/, "_", name)

            # Avoid duplicate Googlevideo / Youtube TCP-443 profile when custom profile already covers them
            if (name == "Googlevideo" && yws_profile != "") {
                skip_mode = "swallow_new"
                next
            }
            if (name == "Youtube" && yws_mode == "hostfakesplit") {
                skip_mode = "swallow_new"
                next
            }

            # Replace Flowseal GameFilter_UDP with stun.bin + -d2 when stun_d2 is selected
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

            print "--name=" name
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

        n = split($0, parts, /[ \t]+/)
        for (i = 1; i <= n; i++) {
            if (parts[i] != "") print parts[i]
        }
    }
    ' "$bat_file" > "$out_opt"

    if [ ! -s "$out_opt" ]; then
        [ "$quiet" = "0" ] && printf "${C_RED}[!] Ошибка конвертации %s${C_RESET}\n" "$strat_name"
        return 1
    fi

    # Remove trailing --new if the skipped profile happened to be the last one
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
    local list_file="${CACHE_DIR}/strategies.list"
    local i=0 line num="" chosen=""
    printf "${C_BOLD}Доступные стратегии Flowseal:${C_RESET}\n"
    while IFS= read -r line; do
        i=$((i + 1))
        if [ "$line" = "$ACTIVE_STRATEGY" ]; then
            printf "  ${C_GREEN}%2d. * %s${C_RESET}\n" "$i" "$line"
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
# BENCHMARK & TEST ENGINE (STRATEGIES, GAMES, GOOGLE/GGC, TARGET PROBE)
# ==============================================================================
LAST_TEST_MS=0

test_one_url() {
    # $1 = url, $2 = min_bytes
    # Captures curl metrics cleanly even if body transfer hits max-time after min_bytes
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
    # 9 targets: YT, IMG, DC, CDN, FIL, CF(87KB), PW(25KB), EU(DE/NL), RU
    local strat="$1"
    local ok=0 total_ms=0 detail=""

    if test_one_url "https://www.youtube.com" 10000; then
        ok=$((ok+1)); detail="${detail}YT+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}YT- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" 1000; then
        ok=$((ok+1)); detail="${detail}IMG+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}IMG- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://discord.com" 10000; then
        ok=$((ok+1)); detail="${detail}DC+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}DC- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://cdn.discordapp.com" 0; then
        ok=$((ok+1)); detail="${detail}CDN+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}CDN- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then
        ok=$((ok+1)); detail="${detail}FIL+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}FIL- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js" 80000; then
        ok=$((ok+1)); detail="${detail}CF+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}CF- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://portwatch-vi.xyz/" 25000; then
        ok=$((ok+1)); detail="${detail}PW+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}PW- "; total_ms=$((total_ms + 4000))
    fi

    local eu_ms=0
    if test_one_url "https://fsn1-speed.hetzner.com/" 100; then
        eu_ms=$((eu_ms + LAST_TEST_MS))
        if test_one_url "https://mirror.nl.leaseweb.net/" 100; then
            eu_ms=$((eu_ms + LAST_TEST_MS))
            ok=$((ok+1)); detail="${detail}EU+ "; total_ms=$((total_ms + eu_ms / 2))
        else
            detail="${detail}EU- "; total_ms=$((total_ms + 4000))
        fi
    else
        detail="${detail}EU- "; total_ms=$((total_ms + 4000))
    fi

    if test_one_url "https://ya.ru" 0; then
        ok=$((ok+1)); detail="${detail}RU+"; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}RU-"; total_ms=$((total_ms + 4000))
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

    printf "%08d|%d|%d|%s|%s\n" "$sort_key" "$ok" "$total_ms" "$strat" "$detail"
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
    # $1 = input_list, $2 = results_file (appends), $3 = skip_list (optional), $4 = stop_on_9 (1/0)
    local in_list="$1" res_file="$2" skip_list="${3:-}" stop_on_9="${4:-0}"
    local strat row
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        if [ -n "$skip_list" ] && grep -Fx "$strat" "$skip_list" >/dev/null 2>&1; then
            continue
        fi
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} |    -    | nfqws2 не стартовал\n" "$strat"
            printf "00000000|0|99999|%s|CRASH\n" "$strat" >> "$res_file"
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
    total=$(wc -l < "$list_file")

    clear_screen
    printf "${C_BOLD}Тестирование стратегий на роутере:${C_RESET}\n"
    print_quick_warnings
    echo "  1. Быстрый тест (8 популярных: EXP, SIMPLE FAKE ALT2/ALT, ALT, ALT4, ALT11, FAKE TLS AUTO/ALT2)"
    echo "  2. Полный тест ВСЕХ стратегий (${total} шт., ~3-5 минут)"
    echo "  0. Назад"
    printf "Выбор: "
    ask_input mode

    local test_list="${CACHE_DIR}/bench_targets.list"
    case "$mode" in
        1) write_quick_bench_list "$list_file" "$test_list" ;;
        2) cp -f "$list_file" "$test_list" ;;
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
    head -n 10 "$sorted_file" | while IFS='|' read -r _sk sc ms st dt; do
        printf "  ${C_GREEN}%s/9${C_RESET} (%5dms)  %-34s  %s\n" "$sc" "$ms" "$st" "$dt"
    done

    local best_score best_ms best_strat yn=""
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    echo ""
    if [ -n "$best_strat" ] && [ "${best_score:-0}" -gt 0 ] 2>/dev/null; then
        printf "${C_GREEN}Лучшая стратегия: %s (%s/9, %s мс)${C_RESET}\n" "$best_strat" "$best_score" "$best_ms"
        printf "Применить её сейчас? [Y/n]: "
        ask_input yn
        if is_no "$yn"; then
            ACTIVE_STRATEGY="$saved_strat"
            save_settings
            restore_zapret2_uci "$saved_uci" "$was_running"
            printf "${C_YELLOW}[*] Отменено. Предыдущая конфигурация (%s) восстановлена.${C_RESET}\n" "${saved_strat:-предыдущая}"
        else
            rm -f "$saved_uci"
            convert_and_apply_bat "$best_strat" 0
        fi
    else
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        restore_zapret2_uci "$saved_uci" "$was_running"
        printf "${C_RED}[!] Подходящая стратегия не найдена, восстановлена предыдущая.${C_RESET}\n"
    fi
    pause
}

run_games_check() {
    # Generic gaming connectivity check (9 targets, no specific game branding)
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
    # Tests core Google services + YouTube + discovered/redirector *.googlevideo.com caches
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

    # Also test up to 4 real *.googlevideo.com nodes discovered in debug log (if available)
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

    # 1. Raw TCP connect test with curl fallback for millisecond accuracy
    local tcp_out
    tcp_out=$(curl -4 -sS --connect-timeout 2 --max-time 2 -o /dev/null -w '%{time_connect}' \
        "http://${PROBE_IP}:${PROBE_PORT}" 2>/dev/null || true)
    local conn_ms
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

    # 2. HTTP/TLS check on web ports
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
        printf "${C_YELLOW}Рекомендация: напрямую работает, а zapret2 мешает! Стоит добавить в исключения.${C_RESET}\n"
    else
        printf "${C_RED}Диагноз: ответ не получен ни в одном режиме. Попробуйте подобрать другую основную стратегию.${C_RESET}\n"
    fi

    local apply_choice=""
    if [ "$interactive" = "1" ] && [ -n "$rec" ]; then
        echo ""
        case "$rec" in
            game)
                printf "Оставить ИГРОВУЮ стратегию (GameFilter=all, stun_d2, IPSet=any)? [y/N]: "
                ask_input apply_choice
                if is_yes "$apply_choice"; then
                    rm -f "$saved_uci"
                    GAME_FILTER_MODE="all"; GAME_UDP_STRATEGY="stun_d2"; IPSET_MODE="any"
                    save_settings
                    printf "${C_GREEN}[OK] Игровая стратегия оставлена активной.${C_RESET}\n"
                    return 0
                fi
                ;;
            normal)
                printf "Применить ОБЫЧНУЮ стратегию (GameFilter=disabled, IPSet=any)? [y/N]: "
                ask_input apply_choice
                if is_yes "$apply_choice"; then
                    rm -f "$saved_uci"
                    GAME_FILTER_MODE="disabled"; IPSET_MODE="any"
                    silent_reapply_zapret2
                    printf "${C_GREEN}[OK] Обычная стратегия применена.${C_RESET}\n"
                    return 0
                fi
                ;;
            exclude)
                if [ "$PROBE_IS_IP" = "0" ]; then
                    printf "Добавить '%s' в исключения (list-exclude-user.txt)? [y/N]: " "$PROBE_HOST"
                    ask_input apply_choice
                    if is_yes "$apply_choice"; then
                        ensure_user_lists
                        grep -Fx "$PROBE_HOST" "${Z2_LISTS}/list-exclude-user.txt" >/dev/null 2>&1 || \
                            printf "%s\n" "$PROBE_HOST" >> "${Z2_LISTS}/list-exclude-user.txt"
                    fi
                fi
                ;;
        esac
    fi

    GAME_FILTER_MODE="$saved_gf"
    IPSET_MODE="$saved_ip"
    GAME_UDP_STRATEGY="$saved_gudp"
    ACTIVE_STRATEGY="$saved_strat"
    save_settings
    restore_zapret2_uci "$saved_uci" "$was_running"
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
        run_bench_batch "$list_file" "$results_file" "$test_list" 1
        sort -nr "$results_file" > "$sorted_file"
        best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
        best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
        best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)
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
# SUBMENU 3: TESTS & DIAGNOSTICS
# ==============================================================================
menu_tests_and_diagnostics() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== ТЕСТЫ И ДИАГНОСТИКА ===${C_RESET}\n"
        printf "  Стратегия: ${C_CYAN}%s${C_RESET} | GameFilter: ${C_CYAN}%s(%s)${C_RESET} | YT: ${C_CYAN}%s${C_RESET}\n\n" \
            "$(get_current_strategy)" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}" "$YOUTUBE_WS_MODE"

        echo "  1. Тест и рейтинг стратегий Flowseal (быстрый 8 шт. / полный все)"
        echo "  2. Тест игр (EU-узлы, высокие порты, UDP STUN, ICMP)"
        echo "  3. Автоподбор лучшего режима Game Filter для игр"
        echo "  4. Проверить подключение к своему IP или домену (напрямую vs обычная vs игровая)"
        echo "  5. Проверить сервисы Google и видеосерверы *.googlevideo.com"
        echo "  6. Диагностика роутера (FakeIP, fw4 offload, nftables, память)"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) run_benchmark_menu ;;
            2)
                clear_screen
                printf "${C_BOLD}Выполняю тест игровой связности...${C_RESET}\n\n"
                run_games_check 0
                if [ "$IPSET_MODE" != "any" ]; then
                    printf "\n${C_YELLOW}Подсказка: сейчас IPSet=%s. Для зарубежных игровых IP рекомендуется IPSet=any.${C_RESET}\n" "$IPSET_MODE"
                fi
                pause
                ;;
            3) auto_tune_game_filter; pause ;;
            4) menu_probe_target ;;
            5) clear_screen; run_google_check; pause ;;
            6) run_diagnostics; pause ;;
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
                echo "    5) disabled      — использовать стандартный профиль из .bat"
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
# SUBMENU 5: USER DOMAINS MANAGER
# ==============================================================================
normalize_domain() {
    printf "%s" "$1" | tr 'A-Z' 'a-z' | sed -e 's|^https\?://||' -e 's|/.*$||' -e 's|:.*$||' -e 's|^www\.||' -e 's|[[:space:]]||g'
}

manage_one_user_list() {
    local file="$1" title="$2"
    ensure_user_lists
    while true; do
        clear_screen
        printf "${C_BOLD}%s${C_RESET}\n" "$title"
        printf "${C_GRAY}Файл: %s${C_RESET}\n\n" "$file"
        local i=0 line
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            [ "$line" = "domain.example.abc" ] && continue
            case "$line" in \#*) continue ;; esac
            i=$((i + 1))
            printf "  %2d. %s\n" "$i" "$line"
        done < "$file"
        [ "$i" -eq 0 ] && printf "  ${C_GRAY}(список пуст)${C_RESET}\n"

        echo ""
        echo "  1. Добавить домен"
        echo "  2. Удалить домен"
        echo "  0. Назад"
        printf "Выбор: "
        local act="" raw_dom="" dom=""
        ask_input act
        case "$act" in
            1)
                printf "Введите домен (например, example.com): "
                ask_input raw_dom
                dom=$(normalize_domain "$raw_dom")
                if [ -n "$dom" ] && ! grep -Fx "$dom" "$file" >/dev/null 2>&1; then
                    printf "%s\n" "$dom" >> "$file"
                    silent_reapply_zapret2
                    printf "${C_GREEN}[+] Добавлен: %s${C_RESET}\n" "$dom"
                    sleep 1
                fi
                ;;
            2)
                printf "Введите домен для удаления: "
                ask_input raw_dom
                dom=$(normalize_domain "$raw_dom")
                if [ -n "$dom" ]; then
                    grep -Fxv "$dom" "$file" > "${file}.tmp" 2>/dev/null || true
                    [ -s "${file}.tmp" ] || printf "domain.example.abc\n" > "${file}.tmp"
                    mv -f "${file}.tmp" "$file"
                    silent_reapply_zapret2
                    printf "${C_YELLOW}[-] Удалён: %s${C_RESET}\n" "$dom"
                    sleep 1
                fi
                ;;
            *) break ;;
        esac
    done
}

menu_user_domains() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== МОИ ДОМЕНЫ (ОБХОД И ИСКЛЮЧЕНИЯ) ===${C_RESET}\n\n"
        echo "  1. Домены для ОБХОДА DPI       (list-general-user.txt)"
        echo "  2. Домены-ИСКЛЮЧЕНИЯ           (list-exclude-user.txt — банки, RU-сайты)"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) manage_one_user_list "${Z2_LISTS}/list-general-user.txt" "Свои домены для обхода DPI" ;;
            2) manage_one_user_list "${Z2_LISTS}/list-exclude-user.txt" "Свои домены-исключения (не трогать DPI)" ;;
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
            tar -czf "$file" /etc/config/zapret2 /etc/z2flow /opt/zapret2/lua/flowseal-blobs.lua /opt/zapret2/lua/wssize-*.lua /opt/zapret2/files/fake/flowseal /opt/zapret2/ipset/flowseal 2>/dev/null || \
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
        echo "  2. Перезапустить службу zapret2"
        echo "  3. Бэкап / Восстановление конфигурации"
        printf "  4. Пакет zapret2 [%s] — Установить / Обновить / Удалить\n" "$z2_label"
        echo "  5. Установить / обновить команду 'z2flow' в /usr/bin/z2flow"
        echo "  0. Назад"
        printf "\nВыбор: "
        local ch=""
        ask_input ch
        case "$ch" in
            1) clear_screen; update_flowseal_assets && silent_reapply_zapret2; pause ;;
            2)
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
            3) menu_backup_restore ;;
            4) menu_install_remove_zapret2 ;;
            5) install_self_binary; pause ;;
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
        echo "  2. Выбрать стратегию Flowseal (ручной выбор из списка)"
        echo "  3. Тесты и диагностика (рейтинг стратегий, игры, Google, IP/домен)"
        echo "  4. Настройки обхода и игр (GameFilter, IPSet, YouTube, TTL, Offload)"
        echo "  5. Мои домены (свой список обхода и исключений)"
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
    --games)         ensure_assets_present >/dev/null && run_games_check 0 ;;
    --google)        ensure_assets_present >/dev/null && run_google_check ;;
    --probe)         ensure_assets_present >/dev/null && run_probe_target "${2:-}" 0 ;;
    --update-assets) update_flowseal_assets && silent_reapply_zapret2 ;;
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
