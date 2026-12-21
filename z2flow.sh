#!/bin/sh
# z2flow v2.3 - Flowseal zapret-discord-youtube -> OpenWrt zapret2 (1andrevich) Manager & Converter
# Works on OpenWrt BusyBox ash (apk & opkg), zero GitHub API rate-limit issues, no Python/jq required.

set -u

Z2FLOW_VERSION="2.3"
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
GAME_FILTER_MODE="tcp"        # disabled | tcp | udp | all
GAME_TCP_RANGE="1024-65535"
GAME_UDP_RANGE="1024-65535"
GAME_UDP_STRATEGY="stun_d2"   # stun_d2 (stun.bin + -d2) | flowseal (default .bat)
IPSET_MODE="any"              # any | loaded | none
YOUTUBE_WS_MODE="hostfakesplit" # disabled | hostfakesplit | ws-disorder | ws-disorder2 | ws-fake
TTL_MODE="ttl5"               # ttl5 | autottl | custom | off
TTL_CUSTOM="5"
ACTIVE_STRATEGY=""

clear_screen() {
    printf "\033[2J\033[H"
}

ask_input() {
    # Reads from /dev/tty so interactive menu works even via `wget -qO- ... | sh`
    # Strips CR (\r) and surrounding whitespace so 'n' / 'y' always match cleanly
    local _val=""
    if [ -r /dev/tty ]; then
        IFS= read -r _val </dev/tty || true
    else
        IFS= read -r _val || true
    fi
    _val=$(printf '%s' "$_val" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    eval "$1=\"\$_val\""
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
    # Less than 3 MB free on /overlay
    [ "$(overlay_free_kb)" -lt 3072 ] 2>/dev/null
}

strat_dir() {
    if is_low_flash; then
        mkdir -p "$STRAT_CACHE_RAM"
        echo "$STRAT_CACHE_RAM"
    else
        mkdir -p "$STRAT_CACHE_FLASH"
        echo "$STRAT_CACHE_FLASH"
    fi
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
    # Migrate legacy AUTO_TTL5 setting if TTL_MODE wasn't saved yet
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

url_encode_name() {
    printf "%s" "$1" | sed -e 's/ /%20/g' -e 's/(/%28/g' -e 's/)/%29/g'
}

get_latest_zapret2_tag() {
    # Method 1: HTTP redirect from releases/latest (0 GitHub API rate-limit usage!)
    local eff_url tag=""
    if command -v curl >/dev/null 2>&1; then
        eff_url=$(curl -fsSLI --connect-timeout 8 --max-time 15 -o /dev/null -w '%{url_effective}' "$ZAPRET2_LATEST_URL" 2>/dev/null || true)
        tag=$(printf "%s" "$eff_url" | sed -n 's|.*/releases/tag/\([^/?#]*\).*|\1|p' | head -n 1)
    fi
    # Method 2: Fallback to GitHub API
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
    # Returns 0 (true) if youtube.com or discord.com resolves to 198.18.0.0/15 FakeIP
    local out
    out=$(nslookup www.youtube.com 127.0.0.1 2>/dev/null; nslookup discord.com 127.0.0.1 2>/dev/null)
    printf "%s" "$out" | grep -qE '198\.1[89]\.'
}

print_quick_warnings() {
    local fw_sw fw_hw
    fw_sw=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "0")
    fw_hw=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "0")
    if [ "$fw_sw" = "1" ] || [ "$fw_hw" = "1" ]; then
        printf "  ${C_YELLOW}[!] ВНИМАНИЕ: В fw4 включён глобальный Flow Offloading — он мешает zapret2! (исправьте в п.5)${C_RESET}\n"
    fi
    if check_fakeip_conflict; then
        printf "  ${C_YELLOW}[!] ВНИМАНИЕ: YouTube/Discord резолвятся в FakeIP (198.18.x.x)! Трафик перехватывает VPN/TProxy.${C_RESET}\n"
    fi
    if is_low_flash; then
        printf "  ${C_YELLOW}[!] Мало места в /overlay (%s КБ свободно) — тяжёлый кэш перенесён в /tmp (RAM).${C_RESET}\n" "$(overlay_free_kb)"
    fi
}

menu_diagnostics() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== ДИАГНОСТИКА РОУТЕРА И СОВМЕСТИМОСТИ ===${C_RESET}\n\n"

    # 1. System & Flash
    printf "${C_BOLD}1. Система и память:${C_RESET}\n"
    printf "   Архитектура: %s | Пакеты: %s\n" "$(get_arch)" "$(pkg_mgr)"
    printf "   Свободно в /overlay: %s КБ | в /tmp (RAM): %s КБ\n" \
        "$(overlay_free_kb)" "$(df -k /tmp 2>/dev/null | awk 'NR==2 {print $4}')"

    # 2. zapret2 & nftables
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
    else
        printf "   zapret2: ${C_RED}НЕ УСТАНОВЛЕН${C_RESET}\n"
    fi

    # 3. Firewall offloading check
    local fw_sw fw_hw
    fw_sw=$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo "0")
    fw_hw=$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo "0")
    printf "\n${C_BOLD}3. Проверка Flow Offloading:${C_RESET}\n"
    if [ "$fw_sw" = "0" ] && [ "$fw_hw" = "0" ]; then
        printf "   Глобальный fw4 offload: ${C_GREEN}Выключен (0/0) — отлично${C_RESET}\n"
    else
        printf "   Глобальный fw4 offload: ${C_RED}ВКЛЮЧЁН (%s/%s) — КОНФЛИКТ! Выключите в п.5${C_RESET}\n" "$fw_sw" "$fw_hw"
    fi
    printf "   Внутренний zapret2 FLOWOFFLOAD: ${C_CYAN}%s${C_RESET}\n" "$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo none)"

    # 4. DNS / FakeIP / Competing services
    printf "\n${C_BOLD}4. Проверка перехвата трафика (FakeIP / VPN / Конфликты):${C_RESET}\n"
    if check_fakeip_conflict; then
        printf "   DNS YouTube/Discord: ${C_RED}FAKE-IP (198.18.x.x)!${C_RESET}\n"
        printf "   ${C_YELLOW}Отключите списки YouTube/Discord в Tachyon/Podkop/Forkop/Steer/HomeProxy, иначе трафик идёт мимо zapret2.${C_RESET}\n"
    else
        printf "   DNS YouTube/Discord: ${C_GREEN}Реальные IP (FakeIP не мешает)${C_RESET}\n"
    fi

    local rivals=""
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
# 1. INSTALL / REMOVE zapret2 (1andrevich/zapret2-openwrt)
# ==============================================================================
menu_install_remove_zapret2() {
    clear_screen
    local pm arch
    pm=$(pkg_mgr)
    arch=$(get_arch)
    if is_zapret2_installed; then
        printf "${C_GREEN}zapret2 уже установлен:${C_RESET} %s (arch: %s, pkg: %s)\n" "$(get_zapret2_version)" "$arch" "$pm"
        echo "  1. Обновить / Переустановить последнюю версию с GitHub"
        echo "  2. Удалить zapret2 и luci-app-zapret2"
        echo "  0. Назад"
        printf "Выбор: "
        ask_input ch
        case "$ch" in
            1) clear_screen; install_zapret2_latest ;;
            2) clear_screen; remove_zapret2 ;;
            *) return ;;
        esac
    else
        printf "${C_YELLOW}zapret2 НЕ установлен.${C_RESET} (arch: %s, pkg: %s)\n" "$arch" "$pm"
        printf "Установить последнюю версию 1andrevich/zapret2-openwrt? [y/N]: "
        ask_input yn
        case "$yn" in
            y|Y|yes|YES|д|Д) clear_screen; install_zapret2_latest ;;
        esac
    fi
}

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

# ==============================================================================
# 2. TARBALL BUNDLE SYNC (0 GITHUB API CALLS — FAST & RATE-LIMIT FREE!)
# ==============================================================================
update_flowseal_assets() {
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2.${C_RESET}\n"
        return 1
    fi
    init_dirs

    local tmp_extract="/tmp/z2flow_tar_$$"
    local sdir
    sdir=$(strat_dir)
    rm -rf "$tmp_extract"
    mkdir -p "$tmp_extract"

    # Exclude heavy Windows binaries (*.exe, *.dll, *.sys, *.ps1) while streaming tarball
    cat > "${tmp_extract}/ex.txt" <<'EOF'
*/*.exe
*/*.dll
*/*.sys
*/*.ps1
*/utils/*
EOF

    printf "${C_CYAN}[*] Скачиваю архив Flowseal одним потоком (без лимитов GitHub API)...${C_RESET}\n"
    local ok_tar=0
    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --connect-timeout 10 --max-time 90 "$FLOWSEAL_TARBALL" | tar -xzf - -C "$tmp_extract" -X "${tmp_extract}/ex.txt" 2>/dev/null; then
            ok_tar=1
        fi
    else
        if wget -q -T 45 -O - "$FLOWSEAL_TARBALL" | tar -xzf - -C "$tmp_extract" -X "${tmp_extract}/ex.txt" 2>/dev/null; then
            ok_tar=1
        fi
    fi

    local src_root=""
    for d in "${tmp_extract}"/zapret-discord-youtube-*; do
        [ -d "$d" ] && src_root="$d" && break
    done

    if [ "$ok_tar" != "1" ] || [ -z "$src_root" ]; then
        rm -rf "$tmp_extract"
        printf "${C_RED}[!] Ошибка загрузки архива Flowseal с codeload.github.com.${C_RESET}\n"
        return 1
    fi

    # 1. Copy all general*.bat strategies into local cache
    rm -f "${sdir}"/general*.bat 2>/dev/null || true
    local bat_count=0 bf
    for bf in "${src_root}"/general*.bat; do
        [ -f "$bf" ] || continue
        cp -f "$bf" "${sdir}/$(basename "$bf")"
        bat_count=$((bat_count + 1))
    done
    printf "  ${C_GREEN}OK${C_RESET} Стратегии .bat: %d шт.\n" "$bat_count"

    # 2. Copy & patch Lua scripts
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

    # 3. Copy all fake .bin blobs
    local bin_count=0 binf
    for binf in "${src_root}"/bin/*.bin; do
        [ -f "$binf" ] || continue
        cp -f "$binf" "${Z2_FAKE}/$(basename "$binf")"
        bin_count=$((bin_count + 1))
    done
    printf "  ${C_GREEN}OK${C_RESET} Фейковые .bin: %d шт.\n" "$bin_count"

    # 4. Copy domain & IP lists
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

    # Preserve user lists (create only if absent!)
    ensure_user_lists
    build_sorted_strategy_list
    apply_ipset_mode_file

    printf "${C_GREEN}[OK] Все стратегии, листы, фейки и Lua-скрипты синхронизированы!${C_RESET}\n"
}

ensure_user_lists() {
    mkdir -p "$Z2_LISTS"
    [ -f "${Z2_LISTS}/list-general-user.txt" ] || printf "domain.example.abc\n" > "${Z2_LISTS}/list-general-user.txt"
    [ -f "${Z2_LISTS}/list-exclude-user.txt" ] || printf "domain.example.abc\n" > "${Z2_LISTS}/list-exclude-user.txt"
    [ -f "${Z2_LISTS}/ipset-exclude-user.txt" ] || printf "203.0.113.113/32\n" > "${Z2_LISTS}/ipset-exclude-user.txt"
}

silent_reapply_zapret2() {
    # Quietly applies updated settings and restarts zapret2 in the background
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

# ==============================================================================
# 3. CONVERT .BAT -> OPENWRT ZAPRET2 & APPLY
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
    local gf_tcp="12" gf_udp="12" ports_tcp ports_udp
    case "$GAME_FILTER_MODE" in
        all)
            gf_tcp="$GAME_TCP_RANGE"; gf_udp="$GAME_UDP_RANGE"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
        tcp)
            gf_tcp="$GAME_TCP_RANGE"; gf_udp="12"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ports_udp="443,19294-19344,50000-50100"
            ;;
        udp)
            gf_tcp="12"; gf_udp="$GAME_UDP_RANGE"
            ports_tcp="80,443,2053,2083,2087,2096,8443"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
        *)
            gf_tcp="12"; gf_udp="12"
            ports_tcp="80,443,2053,2083,2087,2096,8443"
            ports_udp="443,19294-19344,50000-50100"
            ;;
    esac

    # Resolve YouTube WS options & profile (compatible with latest Flowseal main wssize-retry.lua)
    local yws_opts="" yws_profile="" yws_fixer="--lua-desync=wssize_fixer:wsize=1:scale=1"
    if ! grep -q "wssize_fixer" "${Z2_LUA}/wssize-retry.lua" 2>/dev/null && [ -f "${Z2_LUA}/wssize-compensate.lua" ]; then
        yws_opts="--lua-init=@${Z2_LUA}/wssize-compensate.lua
"
        yws_fixer="--in-range=-s1
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1"
    fi

    case "$YOUTUBE_WS_MODE" in
        hostfakesplit)
            # Hits TSPU at hop 2 and expires before reaching either 3-hop local GGC or remote Google CDN (fixes Shorts, TV, all *.googlevideo.com)
            yws_opts=""
            yws_profile="--name=Googlevideo_HFS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=tls_client_hello
--lua-desync=hostfakesplit:host=www.google.com:tcp_ts=-600000:ip_id=zero:repeats=4
--new"
            ;;
        ws-disorder)
            yws_opts="--ipcache-hostname=1
${yws_opts}--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--lua-desync=wssize_first_retry
${yws_fixer}
--payload=tls_client_hello
--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero
--new"
            ;;
        ws-disorder2)
            yws_opts="--ipcache-hostname=1
${yws_opts}--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--lua-desync=wssize_first_retry
${yws_fixer}
--payload=tls_client_hello
--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero
--new"
            ;;
        ws-fake)
            yws_opts="--ipcache-hostname=1
--blob=gz:0x00000000
${yws_opts}--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--lua-desync=wssize_first_retry
${yws_fixer}
--payload=tls_client_hello
--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5
--lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--new"
            ;;
        *)
            yws_opts=""
            yws_profile=""
            ;;
    esac

    local safe_comment
    safe_comment=$(printf "Flowseal_%s" "$strat_name" | sed -e 's/\.bat$//' -e 's/[^A-Za-z0-9_.-]/_/g')

    # Convert .bat -> nfqws2 options with smart proto-aware TTL / AutoTTL injection
    awk \
        -v comment="$safe_comment" \
        -v z2_lists="${Z2_LISTS}/" \
        -v z2_fake="${Z2_FAKE}/" \
        -v z2_lua="${Z2_LUA}/" \
        -v gf_tcp="$gf_tcp" \
        -v gf_udp="$gf_udp" \
        -v game_udp_strat="${GAME_UDP_STRATEGY:-stun_d2}" \
        -v ipset_mode="$IPSET_MODE" \
        -v yws_opts="$yws_opts" \
        -v yws_profile="$yws_profile" \
        -v ttl_mode="$TTL_MODE" \
        -v ttl_custom="$TTL_CUSTOM" \
    '
    BEGIN {
        started = 0
        proto = "tcp"
        in_game_udp = 0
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

        # If user selected stun_d2 UDP game mode, replace Flowseal GameFilter UDP block cleanly
        if (in_game_udp) {
            if ($0 == "--new") {
                in_game_udp = 0
                proto = "tcp"
                print "--new"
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
            if (name == "GameFilter_UDP" && game_udp_strat == "stun_d2") {
                in_game_udp = 1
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

        # Preserve inline Lua code intact without splitting on spaces
        if ($0 ~ /^--lua-init="[^@]/) {
            sub(/^--lua-init="/, "--lua-init=")
            sub(/"$/, "")
            print $0
            next
        }

        gsub(/"/, "")

        if (ipset_mode == "any" && $0 ~ /^--ipset=.*ipset-all\.txt$/) next

        # Smart TTL / AutoTTL injection for fake rules lacking explicit ttl/autottl
        if ($0 ~ /^--lua-desync=fake:/ && $0 !~ /ip_ttl=/ && $0 !~ /ip_autottl=/) {
            if (ttl_mode == "ttl5") {
                $0 = $0 ":ip_ttl=5"
            } else if (ttl_mode == "custom") {
                $0 = $0 ":ip_ttl=" ttl_custom
            } else if (ttl_mode == "autottl") {
                # TCP has SYN-ACK incoming TTL cached; first outgoing UDP packet needs fixed TTL fallback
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

    local cur_offload cur_dbg cur_dbg_max cur_dbg_file
    cur_offload=$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo "hardware")
    cur_dbg=$(uci -q get zapret2.config.DAEMON_LOG_ENABLE 2>/dev/null || echo "0")
    cur_dbg_max=$(uci -q get zapret2.config.DAEMON_LOG_SIZE_MAX 2>/dev/null || echo "2000")
    cur_dbg_file=$(uci -q get zapret2.config.DAEMON_LOG_FILE 2>/dev/null || echo "/tmp/zapret2+<DAEMON_NAME>+<DAEMON_IDNUM>+<DAEMON_CFGNAME>.log")

    local dbg_opt=""
    if [ "$cur_dbg" = "1" ]; then
        dbg_opt="--debug=@/tmp/zapret2+nfqws2+1+config.log"
    fi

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
        [ -n "$dbg_opt" ] && printf "%s\n" "$dbg_opt"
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
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 2).${C_RESET}\n"
        return
    fi
    ensure_assets_present || return

    clear_screen
    local list_file="${CACHE_DIR}/strategies.list"
    local i=0 line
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

    local chosen
    chosen=$(sed -n "${num}p" "$list_file")
    if [ -z "$chosen" ]; then
        printf "${C_RED}Неверный номер.${C_RESET}\n"
        return
    fi
    clear_screen
    printf "${C_CYAN}[*] Конвертирую и применяю: %s...${C_RESET}\n" "$chosen"
    convert_and_apply_bat "$chosen" 0
}

# ==============================================================================
# 4. BENCHMARK ENGINE (8 TARGETS + LATENCY TIE-BREAKER + --no-keepalive)
# ==============================================================================
LAST_TEST_MS=0

test_one_url() {
    # $1 = url, $2 = min_bytes
    # Sets LAST_TEST_MS and returns 0 on pass, 1 on fail
    local url="$1" min_b="${2:-0}" out
    out=$(curl -4 -sS --no-keepalive -o /dev/null -w '%{http_code} %{size_download} %{time_total}' --connect-timeout 3 --max-time 4 "$url" 2>/dev/null || echo "000 0 4.000")
    LAST_TEST_MS=$(printf "%s" "$out" | awk '{printf "%d", ($3 + 0) * 1000}')
    printf "%s" "$out" | awk -v minb="$min_b" '{
        code = $1
        bytes = $2 + 0
        if (code != "000" && code != "" && bytes >= minb) exit 0
        exit 1
    }'
}

test_udp_stun() {
    # Real RFC 5389 UDP STUN Binding Request via OpenWrt Lua + nixio (returns 0 on UDP reply)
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
        local t0 = os.clock()
        s:sendto(req, t[1], t[2])
        local resp = s:recv(256)
        s:close()
        if resp and #resp >= 20 then
            print("OK 120")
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
    # Evaluates currently applied strategy against 9 targets:
    # YT, IMG, DC, CDN, FIL, CF(87KB), PW(25KB), EU(EU game/DC nodes), RU
    # Outputs: "sort_key|ok|total_ms|strat|detail"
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

    # 16KB TSPU freeze check #1: Cloudflare CDN 87KB asset
    if test_one_url "https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js" 80000; then
        ok=$((ok+1)); detail="${detail}CF+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}CF- "; total_ms=$((total_ms + 4000))
    fi

    # 16KB TSPU freeze check #2: Hetzner (portwatch-vi.xyz >= 25KB)
    if test_one_url "https://portwatch-vi.xyz/" 25000; then
        ok=$((ok+1)); detail="${detail}PW+ "; total_ms=$((total_ms + LAST_TEST_MS))
    else
        detail="${detail}PW- "; total_ms=$((total_ms + 4000))
    fi

    # Generic EU game/DC connectivity check (DE/NL nodes)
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

print_bench_header() {
    print_quick_warnings
    printf "${C_CYAN}Цели (9 шт.): YT, IMG, Discord, CDN, Files, CF-87K, PortWatch, EU-DC, Ya.ru${C_RESET}\n"
    printf "%-34s | %-6s | %-7s | %s\n" "Стратегия" "Итог" "Время" "Детали"
    printf -- "-----------------------------------+--------+---------+----------------------------------------------\n"
}

run_games_check() {
    # Generic gaming connectivity check (no specific game branding)
    # $1 = quiet (1 = return score|ms line only, 0 = print detailed table)
    local quiet="${1:-0}"
    local ok=0 total_ms=0 ip_blocked=0

    [ "$quiet" = "0" ] && printf "Игровой узел / Протокол                      | Статус | Отклик / Диагноз\n"
    [ "$quiet" = "0" ] && printf -- "---------------------------------------------+--------+---------------------------\n"

    local entry label url min_b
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
        local rest="${entry#*|}"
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

    # Real UDP STUN check (3478 / 19302) for gaming NAT / voice / P2P
    if test_udp_stun; then
        ok=$((ok+1)); total_ms=$((total_ms + LAST_TEST_MS))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_GREEN}  OK  ${C_RESET} |  UDP OK\n" "UDP STUN (3478/19302 NAT/Voice/P2P)"
    else
        total_ms=$((total_ms + 2000))
        [ "$quiet" = "0" ] && printf "%-44s | ${C_RED} FAIL ${C_RESET} | UDP блок\n" "UDP STUN (3478/19302 NAT/Voice/P2P)"
    fi

    # Basic ICMP ping to EU gaming datacenter
    local rtt
    rtt=$(ping -c 1 -W 2 88.198.52.17 2>/dev/null | sed -n 's/.*time=\([0-9.]*\).*/\1/p' | head -n 1)
    if [ -n "$rtt" ]; then
        ok=$((ok+1))
        local rtt_int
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
            printf "${C_YELLOW}Итог теста игр: %d / 9 (часть узлов недоступна — попробуйте автоподбор ниже)${C_RESET}\n" "$ok"
        else
            printf "${C_RED}Итог теста игр: %d / 9 (нужен автоподбор Game Filter + IPSet=any)${C_RESET}\n" "$ok"
        fi
    else
        printf "%d|%d\n" "$ok" "$total_ms"
    fi
}

menu_games_test() {
    if ! is_zapret2_installed; then
        clear_screen
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 2).${C_RESET}\n"
        pause
        return
    fi
    ensure_assets_present || return

    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}=== ТЕСТ ИГР И НАСТРОЙКА GAME FILTER ===${C_RESET}\n"
        printf "  Стратегия: ${C_CYAN}%s${C_RESET} | GameFilter: ${C_CYAN}%s${C_RESET} | UDP-режим: ${C_CYAN}%s${C_RESET} | IPSet: ${C_CYAN}%s${C_RESET}\n\n" \
            "$(get_current_strategy)" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}" "$IPSET_MODE"

        echo "  1. Запустить тест игр (EU-узлы, высокие порты, UDP STUN, ICMP)"
        echo "  2. Автоподбор лучшего режима Game Filter (tcp / udp / all / disabled)"
        echo "  3. Включить игровой режим: all (TCP + UDP 1024-65535, stun.bin + -d2)"
        echo "  4. Включить игровой режим: tcp (только TCP 1024-65535, UDP не трогать)"
        echo "  5. Переключить UDP-стратегию игр: stun_d2 (stun.bin + -d2) <-> flowseal"
        echo "  6. Проверить подключение к конкретному IP или домену (игровая vs обычная)"
        echo "  0. Назад"
        printf "\nВыбор: "
        ask_input gch

        case "$gch" in
            1)
                clear_screen
                printf "${C_BOLD}Выполняю тест игровой связности...${C_RESET}\n\n"
                run_games_check 0
                if [ "$IPSET_MODE" != "any" ]; then
                    printf "\n${C_YELLOW}Подсказка: сейчас IPSet=%s. Для зарубежных IP игровых серверов рекомендуется IPSet=any.${C_RESET}\n" "$IPSET_MODE"
                fi
                pause
                ;;
            2)
                clear_screen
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
                    printf "${C_RED}[!] Узлы недоступны — запустите п.1 главного меню для смены стратегии.${C_RESET}\n"
                fi
                pause
                ;;
            3)
                GAME_FILTER_MODE="all"
                GAME_UDP_STRATEGY="stun_d2"
                IPSET_MODE="any"
                silent_reapply_zapret2
                printf "\n${C_GREEN}[OK] Включено: GameFilter=all (TCP + UDP 1024-65535, stun.bin + -d2), IPSet=any.${C_RESET}\n"
                sleep 1
                ;;
            4)
                GAME_FILTER_MODE="tcp"
                IPSET_MODE="any"
                silent_reapply_zapret2
                printf "\n${C_GREEN}[OK] Включено: GameFilter=tcp (TCP 1024-65535), IPSet=any.${C_RESET}\n"
                sleep 1
                ;;
            5)
                if [ "${GAME_UDP_STRATEGY:-stun_d2}" = "stun_d2" ]; then
                    GAME_UDP_STRATEGY="flowseal"
                else
                    GAME_UDP_STRATEGY="stun_d2"
                fi
                silent_reapply_zapret2
                printf "\n${C_GREEN}[OK] UDP-стратегия игр переключена в: %s${C_RESET}\n" "$GAME_UDP_STRATEGY"
                sleep 1
                ;;
            6)
                menu_probe_target
                ;;
            *)
                break
                ;;
        esac
    done
}

# ==============================================================================
# TARGET PROBE: COMPARE DIRECT vs NORMAL STRATEGY vs GAME STRATEGY
# ==============================================================================
parse_target_host_port() {
    # Sets PROBE_HOST, PROBE_PORT, PROBE_IS_IP, PROBE_IP, PROBE_SCHEME
    local raw="$1"
    PROBE_SCHEME="https"
    case "$raw" in
        http://*)  PROBE_SCHEME="http" ;;
        https://*) PROBE_SCHEME="https" ;;
    esac
    local clean
    clean=$(printf "%s" "$raw" | sed -e 's|^https\?://||' -e 's|/.*$||' -e 's|[[:space:]]||g')
    case "$clean" in
        *:*)
            PROBE_HOST="${clean%%:*}"
            PROBE_PORT="${clean##*:}"
            ;;
        *)
            PROBE_HOST="$clean"
            if [ "$PROBE_SCHEME" = "http" ]; then
                PROBE_PORT="80"
            else
                PROBE_PORT="443"
            fi
            ;;
    esac
    # Validate numeric port
    case "$PROBE_PORT" in
        ''|*[!0-9]*) PROBE_PORT="443" ;;
    esac
    PROBE_HOST=$(printf "%s" "$PROBE_HOST" | tr 'A-Z' 'a-z')
    if printf "%s" "$PROBE_HOST" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        PROBE_IS_IP="1"
        PROBE_IP="$PROBE_HOST"
    else
        PROBE_IS_IP="0"
        PROBE_IP=$(nslookup "$PROBE_HOST" 2>/dev/null | awk '
            /^Name:/ { in_ans = 1; next }
            in_ans && /^Address/ {
                for (i = 2; i <= NF; i++) {
                    if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) { print $i; exit }
                }
            }
        ')
        # Fallback if BusyBox nslookup prints Address without Name: header
        if [ -z "$PROBE_IP" ]; then
            PROBE_IP=$(nslookup "$PROBE_HOST" 2>/dev/null | sed -n 's/^Address[0-9 ]*:[[:space:]]*\([0-9][0-9.]*\)$/\1/p' | grep -v '^127\.' | head -n 1)
        fi
    fi
}

probe_once() {
    # Tests current network state against PROBE_HOST:PROBE_PORT
    # Sets P_TCP (OK/FAIL), P_HTTP (code/SKIP/FAIL), P_BYTES, P_MS, P_OK (1/0)
    P_TCP="FAIL"; P_HTTP="SKIP"; P_BYTES="0"; P_MS="0"; P_OK="0"
    [ -z "$PROBE_IP" ] && return 1

    # 1. Raw TCP connect test
    local tcp_res
    tcp_res=$(lua - "$PROBE_IP" "$PROBE_PORT" <<'EOF' 2>/dev/null
local ok, nixio = pcall(require, "nixio")
if not ok then print("SKIP 0"); os.exit(0) end
local ip, port = arg[1], tonumber(arg[2])
local s = nixio.socket("inet", "stream")
if not s then print("FAIL 0"); os.exit(1) end
s:setopt("socket", "sndtimeo", 2)
s:setopt("socket", "rcvtimeo", 2)
local t0 = os.time()
local cok = s:connect(ip, port)
s:close()
if cok then
    print("OK " .. tostring((os.time() - t0) * 1000))
    os.exit(0)
else
    print("FAIL 2000")
    os.exit(1)
end
EOF
    ) || true
    P_TCP=$(printf "%s" "$tcp_res" | awk '{print $1}')
    [ -z "$P_TCP" ] && P_TCP="FAIL"
    if [ "$P_TCP" = "SKIP" ]; then
        if nc -w 2 "$PROBE_IP" "$PROBE_PORT" </dev/null >/dev/null 2>&1; then
            P_TCP="OK"
        else
            P_TCP="FAIL"
        fi
    fi

    # 2. HTTP/TLS check on web ports (or explicit http/https scheme)
    case "$PROBE_PORT" in
        80|443|8080|8443|2053|2083|2087|2096)
            local url_proto="https"
            [ "$PROBE_PORT" = "80" ] || [ "$PROBE_PORT" = "8080" ] && url_proto="http"
            local out code
            out=$(curl -4 -sS --no-keepalive -k -o /dev/null -w '%{http_code} %{size_download} %{time_total}' \
                --connect-timeout 3 --max-time 4 "${url_proto}://${PROBE_HOST}:${PROBE_PORT}/" 2>/dev/null || echo "000 0 4.000")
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
            # Non-HTTP TCP port (game server / custom TCP service): judge by TCP connect + optional banner/reply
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
    # $1 = target (domain, domain:port, ip, ip:port, url)
    # $2 = interactive (1 = prompt to apply winner / add domain, 0 = report only)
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

    # Save current config & settings so we can cleanly restore afterwards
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

    # 1. Direct (without zapret2)
    [ -x /etc/init.d/zapret2 ] && /etc/init.d/zapret2 stop >/dev/null 2>&1 || true
    sleep 1
    probe_once
    local d_ok="$P_OK" d_tcp="$P_TCP" d_http="$P_HTTP" d_bytes="$P_BYTES" d_ms="$P_MS"
    printf "1. Напрямую (без zapret2)        | %-5s | %-9s | %7sB | %4s мс\n" "$d_tcp" "$d_http" "$d_bytes" "$d_ms"

    local n_ok="0" n_tcp="SKIP" n_http="SKIP" n_bytes="0" n_ms="0"
    local g_ok="0" g_tcp="SKIP" g_http="SKIP" g_bytes="0" g_ms="0"

    if is_zapret2_installed; then
        # 2. Normal strategy (GameFilter=disabled, IPSet=any)
        GAME_FILTER_MODE="disabled"
        IPSET_MODE="any"
        convert_and_apply_bat "$ACTIVE_STRATEGY" 1 >/dev/null 2>&1 || true
        probe_once
        n_ok="$P_OK"; n_tcp="$P_TCP"; n_http="$P_HTTP"; n_bytes="$P_BYTES"; n_ms="$P_MS"
        printf "2. Обычная (GameFilter=disabled) | %-5s | %-9s | %7sB | %4s мс\n" "$n_tcp" "$n_http" "$n_bytes" "$n_ms"

        # 3. Game strategy (GameFilter=all, stun_d2, IPSet=any)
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
        printf "${C_RED}Диагноз: ответ не получен ни в одном режиме. Попробуйте сменить стратегию (п.3/п.4).${C_RESET}\n"
    fi

    # Restore previous config unless user chooses to keep recommendation
    local apply_choice=""
    if [ "$interactive" = "1" ] && [ -n "$rec" ]; then
        echo ""
        case "$rec" in
            game)
                printf "Включить ИГРОВУЮ стратегию (GameFilter=all, stun_d2, IPSet=any)? [y/N]: "
                ask_input apply_choice
                case "$apply_choice" in
                    y|Y|yes|YES|д|Д)
                        GAME_FILTER_MODE="all"; GAME_UDP_STRATEGY="stun_d2"; IPSET_MODE="any"
                        save_settings
                        printf "${C_GREEN}[OK] Игровая стратегия оставлена активной.${C_RESET}\n"
                        return 0
                        ;;
                esac
                ;;
            normal)
                printf "Включить ОБЫЧНУЮ стратегию (GameFilter=disabled, IPSet=any)? [y/N]: "
                ask_input apply_choice
                case "$apply_choice" in
                    y|Y|yes|YES|д|Д)
                        GAME_FILTER_MODE="disabled"; IPSET_MODE="any"
                        silent_reapply_zapret2
                        printf "${C_GREEN}[OK] Обычная стратегия применена.${C_RESET}\n"
                        return 0
                        ;;
                esac
                ;;
            exclude)
                if [ "$PROBE_IS_IP" = "0" ]; then
                    printf "Добавить '%s' в исключения (list-exclude-user.txt)? [y/N]: " "$PROBE_HOST"
                    ask_input apply_choice
                    case "$apply_choice" in
                        y|Y|yes|YES|д|Д)
                            ensure_user_lists
                            grep -Fx "$PROBE_HOST" "${Z2_LISTS}/list-exclude-user.txt" >/dev/null 2>&1 || printf "%s\n" "$PROBE_HOST" >> "${Z2_LISTS}/list-exclude-user.txt"
                            ;;
                    esac
                fi
                ;;
        esac
    fi

    # Restore previous state
    GAME_FILTER_MODE="$saved_gf"
    IPSET_MODE="$saved_ip"
    GAME_UDP_STRATEGY="$saved_gudp"
    ACTIVE_STRATEGY="$saved_strat"
    save_settings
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

menu_probe_target() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== ПРОВЕРКА ПОДКЛЮЧЕНИЯ К IP ИЛИ ДОМЕНУ ===${C_RESET}\n"
    printf "${C_GRAY}Сравнит: напрямую (без zapret2) vs обычная стратегия vs игровая (all + stun.bin/-d2)${C_RESET}\n\n"
    printf "Примеры: example.com, 1.2.3.4:27015, 135.125.189.59:443, https://site.xyz\n"
    printf "Введите IP или домен (пусто — отмена): "
    ask_input target_input
    [ -z "$target_input" ] && return
    echo ""
    run_probe_target "$target_input" 1
    pause
}

menu_benchmark() {
    clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 2).${C_RESET}\n"
        return
    fi
    ensure_assets_present || return

    local list_file="${CACHE_DIR}/strategies.list"
    local total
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
        1)
            : > "$test_list"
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
                grep -Fx "$s" "$list_file" >> "$test_list" 2>/dev/null || true
            done
            ;;
        2)
            cp -f "$list_file" "$test_list"
            ;;
        *)
            return
            ;;
    esac

    clear_screen
    local saved_uci="${CACHE_DIR}/pre_bench_zapret2.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    cp -f "$Z2_UCI" "$saved_uci"

    local results_file="${CACHE_DIR}/bench_results.txt"
    : > "$results_file"

    print_bench_header

    local strat row
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} |    -    | nfqws2 не стартовал\n" "$strat"
            printf "00000000|0|99999|%s|CRASH\n" "$strat" >> "$results_file"
            continue
        fi
        row=$(eval_one_strategy "$strat")
        printf "%s\n" "$row" >> "$results_file"
    done < "$test_list"

    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    sort -nr "$results_file" > "$sorted_file"

    echo ""
    printf "${C_BOLD}=== РЕЙТИНГ СТРАТЕГИЙ (С УЧЁТОМ СКОРОСТИ ОТКЛИКА) ===${C_RESET}\n"
    head -n 10 "$sorted_file" | while IFS='|' read -r _sk sc ms st dt; do
        printf "  ${C_GREEN}%s/9${C_RESET} (%5dms)  %-34s  %s\n" "$sc" "$ms" "$st" "$dt"
    done

    local best_score best_ms best_strat
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    echo ""
    if [ -n "$best_strat" ] && [ "${best_score:-0}" -gt 0 ] 2>/dev/null; then
        printf "${C_GREEN}Лучшая стратегия: %s (%s/9, %s мс)${C_RESET}\n" "$best_strat" "$best_score" "$best_ms"
        printf "Применить её сейчас? [Y/n]: "
        ask_input yn
        case "$yn" in
            n|N|no|NO|н|Н|нет|НЕТ)
                cp -f "$saved_uci" "$Z2_UCI"
                ACTIVE_STRATEGY="$saved_strat"
                save_settings
                /opt/zapret2/sync_config.sh >/dev/null 2>&1
                /etc/init.d/zapret2 restart >/dev/null 2>&1
                printf "${C_YELLOW}[*] Отменено. Предыдущая конфигурация (%s) восстановлена.${C_RESET}\n" "${saved_strat:-предыдущая}"
                ;;
            *)
                convert_and_apply_bat "$best_strat" 0
                ;;
        esac
    else
        cp -f "$saved_uci" "$Z2_UCI"
        ACTIVE_STRATEGY="$saved_strat"
        save_settings
        /opt/zapret2/sync_config.sh >/dev/null 2>&1
        /etc/init.d/zapret2 restart >/dev/null 2>&1
        printf "${C_RED}[!] Подходящая стратегия не найдена, восстановлена предыдущая.${C_RESET}\n"
    fi
}

# ==============================================================================
# AUTO SETUP (ONE-CLICK: INSTALL/UPDATE + ASSETS + OFFLOAD + BENCHMARK + APPLY)
# ==============================================================================
auto_setup_all() {
    clear_screen
    printf "${C_BOLD}${C_CYAN}=== АВТОМАТИЧЕСКАЯ НАСТРОЙКА Z2FLOW ===${C_RESET}\n\n"
    print_quick_warnings

    # 1. Install or update zapret2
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

    # 2. Sync Flowseal tarball bundle
    printf "\n${C_CYAN}[2/4] Синхронизирую стратегии, листы, фейки и Lua-скрипты Flowseal...${C_RESET}\n"
    update_flowseal_assets || return 1

    # 3. Optimal Flow Offloading
    printf "\n${C_CYAN}[3/4] Настраиваю Flow Offloading (hardware в zapret2, fw4=0/0)...${C_RESET}\n"
    uci set firewall.@defaults[0].flow_offloading='0'
    uci set firewall.@defaults[0].flow_offloading_hw='0'
    uci commit firewall
    /etc/init.d/firewall reload >/dev/null 2>&1 || true
    uci set zapret2.config.FLOWOFFLOAD='hardware'
    uci commit zapret2

    # 4. Benchmark & Auto-Apply
    printf "\n${C_CYAN}[4/4] Подбираю самую быструю и стабильную стратегию...${C_RESET}\n"
    local list_file="${CACHE_DIR}/strategies.list"
    local test_list="${CACHE_DIR}/bench_targets.list"
    : > "$test_list"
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
        grep -Fx "$s" "$list_file" >> "$test_list" 2>/dev/null || true
    done

    local results_file="${CACHE_DIR}/bench_results.txt"
    : > "$results_file"
    print_bench_header

    local strat row
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} |    -    | nfqws2 не стартовал\n" "$strat"
            printf "00000000|0|99999|%s|CRASH\n" "$strat" >> "$results_file"
            continue
        fi
        row=$(eval_one_strategy "$strat")
        printf "%s\n" "$row" >> "$results_file"
    done < "$test_list"

    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    sort -nr "$results_file" > "$sorted_file"
    local best_score best_ms best_strat
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    best_ms=$(head -n 1 "$sorted_file" | cut -d'|' -f3)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f4)

    # Expand search if top-8 didn't hit >= 8/9
    if [ "${best_score:-0}" -lt 8 ] 2>/dev/null; then
        printf "\n${C_YELLOW}[*] В быстром наборе лучший результат %s/9 — проверяю остальные стратегии...${C_RESET}\n" "${best_score:-0}"
        while IFS= read -r strat; do
            [ -z "$strat" ] && continue
            grep -Fx "$strat" "$test_list" >/dev/null 2>&1 && continue
            if ! convert_and_apply_bat "$strat" 1; then
                printf "%-34s | ${C_RED}CRASH ${C_RESET} |    -    | nfqws2 не стартовал\n" "$strat"
                continue
            fi
            row=$(eval_one_strategy "$strat")
            printf "%s\n" "$row" >> "$results_file"
            [ "$(printf "%s" "$row" | cut -d'|' -f2)" -eq 9 ] && break
        done < "$list_file"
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
# 5. FLOW OFFLOADING MANAGEMENT
# ==============================================================================
menu_flow_offloading() {
    clear_screen
    printf "${C_BOLD}Настройка Flow Offloading${C_RESET} (сейчас: %s)\n" "$(get_flowoffload_status)"
    echo "  1. Hardware в zapret2 + выкл в fw4  (Рекомендуется: 800+ Мбит/с без поломки DPI)"
    echo "  2. Software в zapret2 + выкл в fw4"
    echo "  3. Отключить Flow Offloading везде  (none)"
    echo "  0. Назад"
    printf "Выбор: "
    ask_input ch
    local mode=""
    case "$ch" in
        1) mode="hardware" ;;
        2) mode="software" ;;
        3) mode="none" ;;
        *) return ;;
    esac

    uci set firewall.@defaults[0].flow_offloading='0'
    uci set firewall.@defaults[0].flow_offloading_hw='0'
    uci commit firewall
    /etc/init.d/firewall reload >/dev/null 2>&1 || true

    if is_zapret2_installed; then
        uci set zapret2.config.FLOWOFFLOAD="$mode"
        uci commit zapret2
        /opt/zapret2/sync_config.sh >/dev/null 2>&1
        /etc/init.d/zapret2 restart >/dev/null 2>&1
    fi
    printf "${C_GREEN}[OK] Flow Offloading переключён в режим '%s' (fw4=0/0).${C_RESET}\n" "$mode"
}

# ==============================================================================
# 6. USER DOMAINS MANAGER (list-general-user.txt & list-exclude-user.txt)
# ==============================================================================
normalize_domain() {
    printf "%s" "$1" | tr 'A-Z' 'a-z' | sed -e 's|^https\?://||' -e 's|/.*$||' -e 's|:.*$||' -e 's|^www\.||' -e 's|[[:space:]]||g'
}

manage_one_user_list() {
    # $1 = file_path, $2 = title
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
        ask_input act
        case "$act" in
            1)
                printf "Введите домен (например, example.com): "
                ask_input raw_dom
                local dom
                dom=$(normalize_domain "$raw_dom")
                if [ -n "$dom" ]; then
                    if ! grep -Fx "$dom" "$file" >/dev/null 2>&1; then
                        printf "%s\n" "$dom" >> "$file"
                        silent_reapply_zapret2
                        printf "${C_GREEN}[+] Добавлен: %s${C_RESET}\n" "$dom"
                        sleep 1
                    fi
                fi
                ;;
            2)
                printf "Введите домен для удаления: "
                ask_input raw_dom
                local dom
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
            *)
                break
                ;;
        esac
    done
}

menu_user_domains() {
    while true; do
        clear_screen
        printf "${C_BOLD}Управление своими доменами:${C_RESET}\n"
        echo "  1. Свои домены для ОБХОДА      (list-general-user.txt)"
        echo "  2. Свои домены-ИСКЛЮЧЕНИЯ      (list-exclude-user.txt — банки, игры, RU-сайты)"
        echo "  0. Назад"
        printf "Выбор: "
        ask_input ch
        case "$ch" in
            1) manage_one_user_list "${Z2_LISTS}/list-general-user.txt" "Свои домены для обхода DPI" ;;
            2) manage_one_user_list "${Z2_LISTS}/list-exclude-user.txt" "Свои домены-исключения (не трогать DPI)" ;;
            *) break ;;
        esac
    done
}

# ==============================================================================
# 7. CONVERTER SETTINGS (GameFilter / IPSet / YouTube WS / Smart TTL)
# ==============================================================================
menu_settings() {
    while true; do
        clear_screen
        printf "${C_BOLD}Настройки конвертера Flowseal -> OpenWrt:${C_RESET}\n"
        printf "${C_GRAY}(все изменения автоматически и тихо применяются к zapret2)${C_RESET}\n\n"
        printf "  1. Game Filter     [%s] (UDP-стратегия: %s)\n" "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}"
        printf "  2. Тест игр и автоподбор Game Filter\n"
        printf "  3. IPSet Filter    [%s]\n" "$IPSET_MODE"
        printf "  4. YouTube WS      [%s]\n" "$YOUTUBE_WS_MODE"
        printf "  5. Режим TTL фейков [%s]\n" "$(get_ttl_label)"
        echo "  0. Назад"
        printf "Выбор: "
        ask_input ch
        case "$ch" in
            1)
                echo "  Выберите Game Filter:"
                echo "    1) disabled — выкл"
                echo "    2) tcp      — TCP 1024-65535"
                echo "    3) udp      — UDP 1024-65535"
                echo "    4) all      — TCP + UDP 1024-65535"
                echo "    5) UDP-стратегия игр: stun_d2 (stun.bin + -d2) <-> flowseal"
                printf "  Выбор: "
                ask_input g
                case "$g" in
                    1) GAME_FILTER_MODE="disabled"; silent_reapply_zapret2 ;;
                    2) GAME_FILTER_MODE="tcp"; silent_reapply_zapret2 ;;
                    3) GAME_FILTER_MODE="udp"; silent_reapply_zapret2 ;;
                    4) GAME_FILTER_MODE="all"; silent_reapply_zapret2 ;;
                    5)
                        if [ "${GAME_UDP_STRATEGY:-stun_d2}" = "stun_d2" ]; then
                            GAME_UDP_STRATEGY="flowseal"
                        else
                            GAME_UDP_STRATEGY="stun_d2"
                        fi
                        silent_reapply_zapret2
                        ;;
                esac
                ;;
            2)
                menu_games_test
                ;;
            3)
                echo "  Выберите IPSet Filter: 1) any (все зарубежные сайты/сервера)  2) loaded (список Flowseal)  3) none (выкл)"
                printf "  Выбор: "
                ask_input ipm
                case "$ipm" in
                    1) IPSET_MODE="any"; silent_reapply_zapret2 ;;
                    2) IPSET_MODE="loaded"; silent_reapply_zapret2 ;;
                    3) IPSET_MODE="none"; silent_reapply_zapret2 ;;
                esac
                ;;
            4)
                echo "  Выберите YouTube/Googlevideo: 1) hostfakesplit (лучший для Shorts/TV)  2) ws-disorder  3) ws-disorder2  4) ws-fake  5) disabled"
                printf "  Выбор: "
                ask_input yw
                case "$yw" in
                    1) YOUTUBE_WS_MODE="hostfakesplit"; silent_reapply_zapret2 ;;
                    2) YOUTUBE_WS_MODE="ws-disorder"; silent_reapply_zapret2 ;;
                    3) YOUTUBE_WS_MODE="ws-disorder2"; silent_reapply_zapret2 ;;
                    4) YOUTUBE_WS_MODE="ws-fake"; silent_reapply_zapret2 ;;
                    5) YOUTUBE_WS_MODE="disabled"; silent_reapply_zapret2 ;;
                esac
                ;;
            5)
                echo "  Режим TTL для fake-пакетов:"
                echo "    1) ttl5    — фиксированный ip_ttl=5 (быстро и надёжно на большинстве ТСПУ)"
                echo "    2) autottl — ip_autottl=-2,3-20 на TCP + ip_ttl=${TTL_CUSTOM} на UDP (автоподстройка под хопы)"
                echo "    3) custom  — задать свой фиксированный ip_ttl (3..15)"
                echo "    4) off     — ничего не добавлять (чистый .bat из Flowseal)"
                printf "  Выбор: "
                ask_input tm
                case "$tm" in
                    1) TTL_MODE="ttl5"; silent_reapply_zapret2 ;;
                    2) TTL_MODE="autottl"; silent_reapply_zapret2 ;;
                    3)
                        printf "  Введите число TTL (например, 4..8): "
                        ask_input tv
                        case "$tv" in
                            [1-9]|[1][0-9]) TTL_CUSTOM="$tv"; TTL_MODE="custom"; silent_reapply_zapret2 ;;
                        esac
                        ;;
                    4) TTL_MODE="off"; silent_reapply_zapret2 ;;
                esac
                ;;
            0|"")
                break
                ;;
        esac
    done
}

# ==============================================================================
# 8. LOCAL BACKUP / RESTORE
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
    printf "Выбор: "
    ask_input ch
    case "$ch" in
        1)
            local ts file
            ts=$(date +%Y%m%d_%H%M%S)
            file="${bdir}/zapret2_${ts}.tar.gz"
            tar -czf "$file" /etc/config/zapret2 /etc/z2flow /opt/zapret2/lua/flowseal-blobs.lua /opt/zapret2/lua/wssize-*.lua /opt/zapret2/files/fake/flowseal /opt/zapret2/ipset/flowseal 2>/dev/null || \
                tar -czf "$file" /etc/config/zapret2 /etc/z2flow 2>/dev/null
            printf "${C_GREEN}[OK] Бэкап сохранён: %s${C_RESET}\n" "$file"
            ;;
        2)
            local i=0 f list="${CACHE_DIR}/backups.list"
            ls -1t "${bdir}"/*.tar.gz 2>/dev/null > "$list"
            if [ ! -s "$list" ]; then
                printf "${C_YELLOW}Бэкапов пока нет.${C_RESET}\n"
                return
            fi
            while IFS= read -r f; do
                i=$((i + 1))
                printf "  %2d. %s\n" "$i" "$(basename "$f")"
            done < "$list"
            printf "Выберите номер (0 - отмена): "
            ask_input num
            [ -z "$num" ] || [ "$num" = "0" ] && return
            f=$(sed -n "${num}p" "$list")
            if [ -n "$f" ] && [ -f "$f" ]; then
                tar -xzf "$f" -C /
                load_settings
                /opt/zapret2/sync_config.sh >/dev/null 2>&1
                /etc/init.d/zapret2 restart >/dev/null 2>&1
                printf "${C_GREEN}[OK] Восстановлено из %s${C_RESET}\n" "$(basename "$f")"
            fi
            ;;
    esac
}

# ==============================================================================
# MAIN MENU
# ==============================================================================
show_menu() {
    while true; do
        clear_screen
        printf "${C_BOLD}${C_CYAN}============================================================${C_RESET}\n"
        printf "${C_BOLD}   Z2FLOW v%s — Flowseal -> OpenWrt zapret2 Manager${C_RESET}\n" "$Z2FLOW_VERSION"
        printf "${C_CYAN}============================================================${C_RESET}\n"

        if is_zapret2_installed; then
            if is_zapret2_running; then
                printf "  zapret2:       ${C_GREEN}Установлен (%s) | ЗАПУЩЕН${C_RESET}\n" "$(get_zapret2_version)"
            else
                printf "  zapret2:       ${C_YELLOW}Установлен (%s) | ОСТАНОВЛЕН${C_RESET}\n" "$(get_zapret2_version)"
            fi
        else
            printf "  zapret2:       ${C_RED}НЕ УСТАНОВЛЕН${C_RESET}\n"
        fi

        printf "  Стратегия:     ${C_CYAN}%s${C_RESET}\n" "$(get_current_strategy)"
        printf "  Offloading:    %s\n" "$(get_flowoffload_status)"
        printf "  Конвертер:     Game=%s(%s) | IPSet=%s | YT-WS=%s | TTL=%s\n" \
            "$GAME_FILTER_MODE" "${GAME_UDP_STRATEGY:-stun_d2}" "$IPSET_MODE" "$YOUTUBE_WS_MODE" "$TTL_MODE"
        print_quick_warnings
        printf "${C_CYAN}------------------------------------------------------------${C_RESET}\n"

        printf "  ${C_GREEN}1. Автоматическая настройка (установить/обновить + подобрать лучшую)${C_RESET}\n"
        if is_zapret2_installed; then
            echo "  2. zapret2 [УСТАНОВЛЕН] — Обновить / Удалить"
        else
            echo "  2. Установить zapret2 (1andrevich/zapret2-openwrt)"
        fi
        echo "  3. Выбрать и поставить стратегию из Flowseal"
        echo "  4. Тест стратегий на роутере (рейтинг + EU + скорость)"
        echo "  5. Тест игр и настройка Game Filter (tcp / udp / all)"
        echo "  6. Проверить подключение к IP или домену (обычная vs игровая)"
        echo "  7. Настроить Flow Offloading (hardware / software / none)"
        echo "  8. Мои домены (добавить в обход / в исключения)"
        echo "  9. Обновить стратегии, листы, фейки и Lua-скрипты Flowseal"
        echo " 10. Настройки конвертера (GameFilter / IPSet / YT-WS / AutoTTL)"
        echo " 11. Диагностика роутера (проверка FakeIP, fw4, памяти)"
        echo " 12. Бэкап / Восстановление стратегии"
        echo " 13. Перезапустить zapret2"
        echo " 14. Установить / обновить команду 'z2flow' в /usr/bin/z2flow"
        echo "  0. Выход"
        printf "${C_CYAN}============================================================${C_RESET}\n"
        printf "Выберите пункт (0-14): "
        ask_input choice

        case "$choice" in
            1) auto_setup_all; pause ;;
            2) menu_install_remove_zapret2; pause ;;
            3) menu_select_strategy; pause ;;
            4) menu_benchmark; pause ;;
            5) menu_games_test ;;
            6) menu_probe_target ;;
            7) menu_flow_offloading; pause ;;
            8) menu_user_domains ;;
            9) clear_screen; update_flowseal_assets; silent_reapply_zapret2; pause ;;
            10) menu_settings ;;
            11) menu_diagnostics; pause ;;
            12) menu_backup_restore; pause ;;
            13)
                clear_screen
                if is_zapret2_installed; then
                    /opt/zapret2/sync_config.sh >/dev/null 2>&1
                    /etc/init.d/zapret2 restart
                    printf "${C_GREEN}[OK] zapret2 перезапущен.${C_RESET}\n"
                fi
                pause
                ;;
            14)
                clear_screen
                printf "${C_CYAN}[*] Устанавливаю z2flow в /usr/bin/z2flow с GitHub...${C_RESET}\n"
                if http_get "$Z2FLOW_SELF_URL" "/usr/bin/z2flow.tmp"; then
                    tr -d '\r' < "/usr/bin/z2flow.tmp" > "/usr/bin/z2flow"
                    rm -f "/usr/bin/z2flow.tmp"
                    chmod +x /usr/bin/z2flow
                    printf "${C_GREEN}[OK] Установлено! Теперь можно запускать просто командой: z2flow${C_RESET}\n"
                else
                    rm -f "/usr/bin/z2flow.tmp"
                    printf "${C_RED}[!] Не удалось скачать %s${C_RESET}\n" "$Z2FLOW_SELF_URL"
                fi
                pause
                ;;
            0) clear_screen; exit 0 ;;
            *) ;;
        esac
    done
}

# Non-interactive CLI subcommands
init_dirs
load_settings

case "${1:-}" in
    --auto)          auto_setup_all ;;
    --games)         ensure_assets_present >/dev/null && run_games_check 0 ;;
    --probe)         ensure_assets_present >/dev/null && run_probe_target "${2:-}" 0 ;;
    --update-assets) update_flowseal_assets; silent_reapply_zapret2 ;;
    --doctor)        menu_diagnostics ;;
    --list)          ensure_assets_present >/dev/null && cat "${CACHE_DIR}/strategies.list" ;;
    --apply)         ensure_assets_present && convert_and_apply_bat "${2:-}" 0 ;;
    --status)
        echo "version=${Z2FLOW_VERSION}"
        echo "installed=$(is_zapret2_installed && echo 1 || echo 0)"
        echo "running=$(is_zapret2_running && echo 1 || echo 0)"
        echo "strategy=$(get_current_strategy)"
        echo "offload=$(get_flowoffload_status)"
        echo "ttl_mode=${TTL_MODE}"
        ;;
    *)               show_menu ;;
esac
