#!/bin/sh
# z2flow - Flowseal zapret-discord-youtube -> OpenWrt zapret2 (1andrevich) Manager & Converter
# Works on OpenWrt BusyBox ash (apk & opkg), no Python/jq required.

set -u

FLOWSEAL_REPO="Flowseal/zapret-discord-youtube"
FLOWSEAL_BRANCH="main"
FLOWSEAL_RAW="https://raw.githubusercontent.com/${FLOWSEAL_REPO}/${FLOWSEAL_BRANCH}"
FLOWSEAL_API="https://api.github.com/repos/${FLOWSEAL_REPO}/contents"
ZAPRET2_API="https://api.github.com/repos/1andrevich/zapret2-openwrt/releases/latest"

Z2_DIR="/opt/zapret2"
Z2_LUA="${Z2_DIR}/lua"
Z2_FAKE="${Z2_DIR}/files/fake/flowseal"
Z2_LISTS="${Z2_DIR}/ipset/flowseal"
Z2_UCI="/etc/config/zapret2"

STATE_DIR="/etc/z2flow"
STATE_CFG="${STATE_DIR}/settings.conf"
CACHE_DIR="/tmp/z2flow_cache"
BACKUP_DIR="/root/z2flow_backups"

Z2FLOW_SELF_URL="https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/z2flow.sh"

# Colors
C_RESET="\033[0m"
C_BOLD="\033[1m"
C_RED="\033[31m"
C_GREEN="\033[32m"
C_YELLOW="\033[33m"
C_CYAN="\033[36m"
C_GRAY="\033[90m"

# Default converter settings
GAME_FILTER_MODE="tcp"       # disabled | tcp | udp | all
GAME_TCP_RANGE="1024-65535"
GAME_UDP_RANGE="1024-65535"
IPSET_MODE="any"             # any | loaded | none
YOUTUBE_WS_MODE="ws-disorder" # disabled | ws-disorder | ws-disorder2 | ws-fake
AUTO_TTL5="1"                # 1 = add ip_ttl=5 to fake without ttl, 0 = raw Flowseal
ACTIVE_STRATEGY=""

init_dirs() {
    mkdir -p "$STATE_DIR" "$CACHE_DIR" "$BACKUP_DIR"
    [ -d "$Z2_DIR" ] && mkdir -p "$Z2_LUA" "$Z2_FAKE" "$Z2_LISTS"
}

load_settings() {
    if [ -f "$STATE_CFG" ]; then
        # shellcheck disable=SC1090
        . "$STATE_CFG"
    fi
}

save_settings() {
    mkdir -p "$STATE_DIR"
    cat > "$STATE_CFG" <<EOF
GAME_FILTER_MODE='${GAME_FILTER_MODE}'
GAME_TCP_RANGE='${GAME_TCP_RANGE}'
GAME_UDP_RANGE='${GAME_UDP_RANGE}'
IPSET_MODE='${IPSET_MODE}'
YOUTUBE_WS_MODE='${YOUTUBE_WS_MODE}'
AUTO_TTL5='${AUTO_TTL5}'
ACTIVE_STRATEGY='${ACTIVE_STRATEGY}'
EOF
}

clear_screen() {
    printf "\033[2J\033[H"
}

ask_input() {
    # Reads from /dev/tty so interactive menu works even via `wget -qO- ... | sh`
    # Also strips CR (\r) and surrounding whitespace so 'n' / 'y' always match cleanly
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
    if [ -z "$arch" ]; then
        arch=$(uname -m)
    fi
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

http_get() {
    # $1 = url, $2 = output_file
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 --max-time 60 -H "User-Agent: z2flow-openwrt" -o "$out" "$url"
    else
        wget -q -T 30 -O "$out" "$url"
    fi
}

url_encode_name() {
    # Encode spaces and parentheses for raw.githubusercontent.com
    printf "%s" "$1" | sed -e 's/ /%20/g' -e 's/(/%28/g' -e 's/)/%29/g'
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
            y|Y|yes|YES) clear_screen; install_zapret2_latest ;;
        esac
    fi
}

install_zapret2_latest() {
    local pm arch ext tag_json tag z2_pkg luci_pkg url_base
    pm=$(pkg_mgr)
    arch=$(get_arch)
    [ "$pm" = "apk" ] && ext="apk" || ext="ipk"

    echo ""
    printf "${C_CYAN}[*] Получаю последний релиз 1andrevich/zapret2-openwrt...${C_RESET}\n"
    tag_json="${CACHE_DIR}/z2_release.json"
    if ! http_get "$ZAPRET2_API" "$tag_json"; then
        printf "${C_RED}[!] Не удалось обратиться к GitHub API.${C_RESET}\n"
        return 1
    fi
    tag=$(tr ',' '\n' < "$tag_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
    if [ -z "$tag" ]; then
        printf "${C_RED}[!] Не удалось определить версию релиза.${C_RESET}\n"
        return 1
    fi
    printf "${C_GREEN}[+] Найдена версия: %s (архитектура: %s, формат: .%s)${C_RESET}\n" "$tag" "$arch" "$ext"

    z2_pkg="zapret2_${arch}.${ext}"
    luci_pkg="luci-app-zapret2.${ext}"
    url_base="https://github.com/1andrevich/zapret2-openwrt/releases/download/${tag}"

    printf "${C_CYAN}[*] Скачиваю %s...${C_RESET}\n" "$z2_pkg"
    if ! http_get "${url_base}/${z2_pkg}" "/tmp/${z2_pkg}"; then
        printf "${C_RED}[!] Ошибка скачивания %s (возможно, архитектура %s не поддерживается).${C_RESET}\n" "$z2_pkg" "$arch"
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
# 2. DOWNLOAD ASSETS (LISTS, LUA, FAKE BLOBS) FROM FLOWSEAL
# ==============================================================================
update_flowseal_assets() {
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 1).${C_RESET}\n"
        return 1
    fi
    init_dirs

    printf "${C_CYAN}[*] Скачиваю Lua-скрипты Flowseal...${C_RESET}\n"
    local lua_json="${CACHE_DIR}/lua_contents.json" lua_files lf
    if http_get "${FLOWSEAL_API}/lua" "$lua_json" 2>/dev/null; then
        lua_files=$(tr ',' '\n' < "$lua_json" | sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\.lua\)".*/\1/p' | sort -u)
        for lf in $lua_files; do
            case "$lf" in
                zapret-*.lua|blobs.lua) continue ;;
            esac
            if http_get "${FLOWSEAL_RAW}/lua/${lf}" "${CACHE_DIR}/${lf}" 2>/dev/null; then
                tr -d '\r' < "${CACHE_DIR}/${lf}" > "${Z2_LUA}/${lf}"
                printf "  ${C_GREEN}OK${C_RESET} lua/%s\n" "$lf"
            fi
        done
    fi

    # Download blobs.lua and patch search folders to our OpenWrt fake dir
    if http_get "${FLOWSEAL_RAW}/lua/blobs.lua" "${CACHE_DIR}/blobs.lua"; then
        tr -d '\r' < "${CACHE_DIR}/blobs.lua" | \
            sed 's|local folders = { "", "bin/" }|local folders = { "/opt/zapret2/files/fake/flowseal/", "/opt/zapret2/files/fake/" }|' \
            > "${Z2_LUA}/flowseal-blobs.lua"
        printf "  ${C_GREEN}OK${C_RESET} lua/flowseal-blobs.lua\n"
    else
        printf "  ${C_RED}ERR${C_RESET} не удалось скачать lua/blobs.lua\n"
        return 1
    fi

    # Parse every .bin referenced in flowseal-blobs.lua and download missing/updated ones
    printf "${C_CYAN}[*] Скачиваю фейковые .bin файлы Flowseal...${C_RESET}\n"
    local bins bin count=0 fail=0
    bins=$(sed -n 's/.*"\([^"]*\.bin\)".*/\1/p' "${Z2_LUA}/flowseal-blobs.lua" | sort -u)
    for bin in $bins; do
        if http_get "${FLOWSEAL_RAW}/bin/${bin}" "${Z2_FAKE}/${bin}.tmp"; then
            mv -f "${Z2_FAKE}/${bin}.tmp" "${Z2_FAKE}/${bin}"
            count=$((count + 1))
        else
            rm -f "${Z2_FAKE}/${bin}.tmp"
            fail=$((fail + 1))
            printf "  ${C_YELLOW}WARN${C_RESET} не удалось скачать bin/%s\n" "$bin"
        fi
    done
    printf "  ${C_GREEN}OK${C_RESET} загружено .bin: %d (ошибок: %d)\n" "$count" "$fail"

    # Download lists
    printf "${C_CYAN}[*] Скачиваю списки доменов и IP из Flowseal...${C_RESET}\n"
    for lst in list-general.txt list-google.txt list-exclude.txt ipset-exclude.txt; do
        if http_get "${FLOWSEAL_RAW}/lists/${lst}" "${CACHE_DIR}/${lst}"; then
            tr -d '\r' < "${CACHE_DIR}/${lst}" > "${Z2_LISTS}/${lst}"
            printf "  ${C_GREEN}OK${C_RESET} lists/%s (%s строк)\n" "$lst" "$(wc -l < "${Z2_LISTS}/${lst}")"
        else
            printf "  ${C_YELLOW}WARN${C_RESET} не удалось скачать lists/%s\n" "$lst"
        fi
    done

    # Download full ipset-all.txt backup for 'loaded' mode
    if http_get "${FLOWSEAL_RAW}/lists/ipset-all.txt" "${CACHE_DIR}/ipset-all.txt"; then
        tr -d '\r' < "${CACHE_DIR}/ipset-all.txt" > "${Z2_LISTS}/ipset-all.loaded.txt"
        printf "  ${C_GREEN}OK${C_RESET} lists/ipset-all.txt (%s строк)\n" "$(wc -l < "${Z2_LISTS}/ipset-all.loaded.txt")"
    fi

    # Ensure user lists exist (nfqws2 fails if a referenced file is missing)
    [ -f "${Z2_LISTS}/list-general-user.txt" ] || printf "# user domains\n" > "${Z2_LISTS}/list-general-user.txt"
    [ -f "${Z2_LISTS}/list-exclude-user.txt" ] || printf "# user exclude domains\n" > "${Z2_LISTS}/list-exclude-user.txt"
    [ -f "${Z2_LISTS}/ipset-exclude-user.txt" ] || printf "203.0.113.113/32\n" > "${Z2_LISTS}/ipset-exclude-user.txt"

    apply_ipset_mode_file
    printf "${C_GREEN}[OK] Все листы, фейки и Lua-скрипты обновлены!${C_RESET}\n"
}

apply_ipset_mode_file() {
    mkdir -p "$Z2_LISTS"
    case "$IPSET_MODE" in
        any)
            : > "${Z2_LISTS}/ipset-all.txt"
            ;;
        none)
            printf "203.0.113.113/32\n" > "${Z2_LISTS}/ipset-all.txt"
            ;;
        loaded)
            if [ -s "${Z2_LISTS}/ipset-all.loaded.txt" ]; then
                cp -f "${Z2_LISTS}/ipset-all.loaded.txt" "${Z2_LISTS}/ipset-all.txt"
            else
                : > "${Z2_LISTS}/ipset-all.txt"
            fi
            ;;
    esac
}

ensure_assets_present() {
    if [ ! -f "${Z2_LUA}/flowseal-blobs.lua" ] || [ ! -f "${Z2_LISTS}/list-general.txt" ] || [ ! -f "${Z2_FAKE}/ACTIVE_DISCORD_UDP.bin" ]; then
        printf "${C_YELLOW}[*] Файлы Flowseal ещё не загружены, скачиваю автоматически...${C_RESET}\n"
        update_flowseal_assets
    fi
}

# ==============================================================================
# 3. FETCH STRATEGY LIST & CONVERT .BAT -> OPENWRT ZAPRET2
# ==============================================================================
fetch_strategy_list() {
    local list_file="${CACHE_DIR}/strategies.list"
    local json_file="${CACHE_DIR}/repo_contents.json"
    if ! http_get "$FLOWSEAL_API" "$json_file"; then
        if [ -s "$list_file" ]; then
            printf "${C_YELLOW}[!] GitHub API недоступен, использую кэш стратегий.${C_RESET}\n"
            return 0
        fi
        printf "${C_RED}[!] Не удалось получить список стратегий с GitHub.${C_RESET}\n"
        return 1
    fi
    # Extract all general*.bat names from compact JSON and apply natural human sort
    # Order: general.bat -> ALT, ALT2..ALT14 -> EXP -> FAKE TLS AUTO, ALT, ALT2.. -> SIMPLE FAKE, ALT, ALT2..
    tr ',' '\n' < "$json_file" | \
        sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\(general[^"]*\.bat\)".*/\1/p' | \
        sort -u | \
        awk '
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
            # Base name without ALT sorts before ALT, ALT before ALT2..ALT14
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
    if [ ! -s "$list_file" ]; then
        printf "${C_RED}[!] Список .bat стратегий пуст.${C_RESET}\n"
        return 1
    fi
    return 0
}

convert_and_apply_bat() {
    # $1 = strategy filename (e.g. "general (SIMPLE FAKE ALT2).bat")
    # $2 = quiet (1 to suppress verbose output during benchmark)
    local strat_name="$1"
    local quiet="${2:-0}"
    local enc_name bat_file out_opt
    enc_name=$(url_encode_name "$strat_name")
    bat_file="${CACHE_DIR}/${strat_name}.bat"
    out_opt="${CACHE_DIR}/converted_opt.txt"

    if [ ! -s "$bat_file" ]; then
        if ! http_get "${FLOWSEAL_RAW}/${enc_name}" "$bat_file"; then
            [ "$quiet" = "0" ] && printf "${C_RED}[!] Не удалось скачать %s${C_RESET}\n" "$strat_name"
            return 1
        fi
    fi

    apply_ipset_mode_file

    # Resolve GameFilter ports
    local gf_tcp="12" gf_udp="12" ports_tcp ports_udp
    case "$GAME_FILTER_MODE" in
        all)
            gf_tcp="$GAME_TCP_RANGE"
            gf_udp="$GAME_UDP_RANGE"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
        tcp)
            gf_tcp="$GAME_TCP_RANGE"
            gf_udp="12"
            ports_tcp="80,443,${GAME_TCP_RANGE}"
            ports_udp="443,19294-19344,50000-50100"
            ;;
        udp)
            gf_tcp="12"
            gf_udp="$GAME_UDP_RANGE"
            ports_tcp="80,443,2053,2083,2087,2096,8443"
            ports_udp="443,${GAME_UDP_RANGE}"
            ;;
        *)
            gf_tcp="12"
            gf_udp="12"
            ports_tcp="80,443,2053,2083,2087,2096,8443"
            ports_udp="443,19294-19344,50000-50100"
            ;;
    esac

    # Resolve YouTube WS options & profile
    local yws_opts="" yws_profile=""
    case "$YOUTUBE_WS_MODE" in
        ws-disorder)
            yws_opts="--ipcache-hostname=1
--lua-init=@${Z2_LUA}/wssize-compensate.lua
--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--in-range=-s1
--lua-desync=wssize_first_retry
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1
--payload=tls_client_hello
--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero
--new"
            ;;
        ws-disorder2)
            yws_opts="--ipcache-hostname=1
--lua-init=@${Z2_LUA}/wssize-compensate.lua
--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--in-range=-s1
--lua-desync=wssize_first_retry
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1
--payload=tls_client_hello
--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero
--new"
            ;;
        ws-fake)
            yws_opts="--ipcache-hostname=1
--blob=gz:0x00000000
--lua-init=@${Z2_LUA}/wssize-compensate.lua
--lua-init=@${Z2_LUA}/wssize-retry.lua"
            yws_profile="--name=GooglevideoWS
--filter-tcp=443
--hostlist-domains=googlevideo.com
--payload=all
--in-range=-s1
--lua-desync=wssize_first_retry
--lua-desync=wssize_compensate
--in-range=x
--lua-desync=wssize:wsize=1:scale=1
--payload=tls_client_hello
--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5
--lua-desync=multidisorder:pos=1,midsld:ip_id=zero
--new"
            ;;
    esac

    local safe_comment
    safe_comment=$(printf "Flowseal_%s" "$strat_name" | sed -e 's/\.bat$//' -e 's/[^A-Za-z0-9_.-]/_/g')

    # Convert .bat -> nfqws2 options using awk (POSIX/BusyBox compatible)
    awk \
        -v comment="$safe_comment" \
        -v z2_lists="${Z2_LISTS}/" \
        -v z2_fake="${Z2_FAKE}/" \
        -v z2_lua="${Z2_LUA}/" \
        -v gf_tcp="$gf_tcp" \
        -v gf_udp="$gf_udp" \
        -v ipset_mode="$IPSET_MODE" \
        -v yws_opts="$yws_opts" \
        -v yws_profile="$yws_profile" \
        -v auto_ttl5="$AUTO_TTL5" \
    '
    BEGIN {
        started = 0
        print "--comment=" comment
        if (yws_opts != "") print yws_opts
    }
    {
        gsub(/\r/, "")
        if (!started) {
            if ($0 ~ /winws2\.exe/) {
                started = 1
            }
            next
        }
        # Trim leading/trailing spaces and trailing ^
        sub(/^[ \t]+/, "")
        sub(/[ \t]*\^[ \t]*$/, "")
        sub(/[ \t]+$/, "")
        if ($0 == "") next

        # Expand %YoutubeWSProfile%
        if ($0 == "%YoutubeWSProfile%") {
            if (yws_profile != "") print yws_profile
            next
        }

        # Replace Windows env vars
        gsub(/%LISTS%/, z2_lists)
        gsub(/%BIN%/, z2_fake)
        gsub(/%LUA%/, z2_lua)
        gsub(/%GameFilterTCP%/, gf_tcp)
        gsub(/%GameFilterUDP%/, gf_udp)

        # Skip already-loaded zapret2 core lua scripts
        if ($0 ~ /zapret-lib\.lua/ || $0 ~ /zapret-antidpi\.lua/ || $0 ~ /zapret-auto\.lua/) next

        # Redirect blobs.lua to patched flowseal-blobs.lua
        if ($0 ~ /blobs\.lua/) {
            print "--lua-init=@" z2_lua "flowseal-blobs.lua"
            next
        }

        # Normalize --name="Foo Bar" -> --name=Foo_Bar
        if ($0 ~ /^--name="/) {
            name = $0
            sub(/^--name="/, "", name)
            sub(/"$/, "", name)
            gsub(/[^A-Za-z0-9_.-]/, "_", name)
            print "--name=" name
            next
        }

        # Strip quotes around file paths
        gsub(/"/, "")

        # In ipset_mode == any, drop --ipset=...ipset-all.txt so IP profiles match all non-excluded IPs
        if (ipset_mode == "any" && $0 ~ /^--ipset=.*ipset-all\.txt$/) {
            next
        }

        # Optional Linux/OpenWrt ip_ttl=5 adaptation for fake rules without explicit ttl/autottl
        if (auto_ttl5 == "1" && $0 ~ /^--lua-desync=fake:/ && $0 !~ /ip_ttl=/ && $0 !~ /ip_autottl=/) {
            $0 = $0 ":ip_ttl=5"
        }

        # Split multi-flag lines like "--hostlist=a --hostlist=b" cleanly onto separate lines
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

    # Preserve current FLOWOFFLOAD setting
    local cur_offload
    cur_offload=$(uci -q get zapret2.config.FLOWOFFLOAD 2>/dev/null || echo "hardware")

    # Write clean /etc/config/zapret2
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
	option DAEMON_LOG_ENABLE '0'
	option DAEMON_LOG_SIZE_MAX '2000'
	option DAEMON_LOG_FILE '/tmp/zapret2+<DAEMON_NAME>+<DAEMON_IDNUM>+<DAEMON_CFGNAME>.log'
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
	option FILTER_MARK ''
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
        if [ "$quiet" = "0" ]; then
            printf "${C_GREEN}[OK] Стратегия '%s' сконвертирована и запущена!${C_RESET}\n" "$strat_name"
        fi
        return 0
    else
        if [ "$quiet" = "0" ]; then
            printf "${C_RED}[!] nfqws2 не запустился после применения '%s'. Проверьте логи.${C_RESET}\n" "$strat_name"
        fi
        return 1
    fi
}

menu_select_strategy() {
    clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 1).${C_RESET}\n"
        return
    fi
    ensure_assets_present || return
    printf "${C_CYAN}[*] Загружаю список стратегий Flowseal с GitHub...${C_RESET}\n"
    fetch_strategy_list || return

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
# 4. BENCHMARK / TEST STRATEGIES DIRECTLY ON ROUTER
# ==============================================================================
test_one_url() {
    # $1 = url, $2 = min_bytes (0 = any HTTP code > 000)
    local url="$1" min_b="${2:-0}" out code bytes
    out=$(curl -4 -sS -o /dev/null -w '%{http_code} %{size_download}' --connect-timeout 3 --max-time 4 "$url" 2>/dev/null || echo "000 0")
    code=$(echo "$out" | awk '{print $1}')
    bytes=$(echo "$out" | awk '{print $2}')
    [ -z "$code" ] && code="000"
    [ -z "$bytes" ] && bytes="0"
    if [ "$code" != "000" ] && [ "$bytes" -ge "$min_b" ] 2>/dev/null; then
        return 0
    fi
    return 1
}

menu_benchmark() {
    clear_screen
    if ! is_zapret2_installed; then
        printf "${C_RED}[!] Сначала установите zapret2 (пункт 1).${C_RESET}\n"
        return
    fi
    ensure_assets_present || return
    fetch_strategy_list || return

    local list_file="${CACHE_DIR}/strategies.list"
    local total
    total=$(wc -l < "$list_file")

    clear_screen
    printf "${C_BOLD}Тестирование стратегий на роутере:${C_RESET}\n"
    echo "  1. Быстрый тест (популярные: SIMPLE FAKE ALT2, ALT, ALT4, ALT11, FAKE TLS AUTO, EXP)"
    echo "  2. Полный тест ВСЕХ стратегий (${total} шт., займёт ~3-5 минут)"
    echo "  0. Назад"
    printf "Выбор: "
    ask_input mode

    local test_list="${CACHE_DIR}/bench_targets.list"
    case "$mode" in
        1)
            : > "$test_list"
            for s in \
                "general (SIMPLE FAKE ALT2).bat" \
                "general (SIMPLE FAKE ALT).bat" \
                "general (ALT).bat" \
                "general (ALT4).bat" \
                "general (ALT11).bat" \
                "general (FAKE TLS AUTO).bat" \
                "general (FAKE TLS AUTO ALT2).bat" \
                "general (EXP).bat"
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
    # Save current config so we can restore if user cancels
    local saved_uci="${CACHE_DIR}/pre_bench_zapret2.uci"
    local saved_strat="$ACTIVE_STRATEGY"
    cp -f "$Z2_UCI" "$saved_uci"

    local results_file="${CACHE_DIR}/bench_results.txt"
    : > "$results_file"

    printf "${C_CYAN}Тестируемые цели (7 шт.): YT, YT-Img, Discord, DC-CDN, DC-Files, PortWatch(>=25KB), Ya.ru${C_RESET}\n"
    printf "%-34s | %-6s | %s\n" "Стратегия" "Итог" "Детали"
    printf -- "-----------------------------------+--------+--------------------------------------\n"

    local strat ok detail
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} | nfqws2 не стартовал\n" "$strat"
            printf "0|%s|CRASH\n" "$strat" >> "$results_file"
            continue
        fi

        ok=0
        detail=""
        if test_one_url "https://www.youtube.com" 10000; then ok=$((ok+1)); detail="${detail}YT+ "; else detail="${detail}YT- "; fi
        if test_one_url "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" 1000; then ok=$((ok+1)); detail="${detail}IMG+ "; else detail="${detail}IMG- "; fi
        if test_one_url "https://discord.com" 10000; then ok=$((ok+1)); detail="${detail}DC+ "; else detail="${detail}DC- "; fi
        if test_one_url "https://cdn.discordapp.com" 0; then ok=$((ok+1)); detail="${detail}CDN+ "; else detail="${detail}CDN- "; fi
        if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then ok=$((ok+1)); detail="${detail}FIL+ "; else detail="${detail}FIL- "; fi
        if test_one_url "https://portwatch-vi.xyz/" 25000; then ok=$((ok+1)); detail="${detail}PW+ "; else detail="${detail}PW- "; fi
        if test_one_url "https://ya.ru" 0; then ok=$((ok+1)); detail="${detail}RU+"; else detail="${detail}RU-"; fi

        if [ "$ok" -ge 6 ]; then
            printf "%-34s | ${C_GREEN}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        elif [ "$ok" -ge 4 ]; then
            printf "%-34s | ${C_YELLOW}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        else
            printf "%-34s | ${C_RED}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        fi
        printf "%d|%s|%s\n" "$ok" "$strat" "$detail" >> "$results_file"
    done < "$test_list"

    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    sort -nr "$results_file" > "$sorted_file"

    echo ""
    printf "${C_BOLD}=== РЕЙТИНГ СТРАТЕГИЙ (ЛУЧШИЕ СВЕРХУ) ===${C_RESET}\n"
    head -n 10 "$sorted_file" | while IFS='|' read -r sc st dt; do
        printf "  ${C_GREEN}%d/7${C_RESET}  %-34s  %s\n" "$sc" "$st" "$dt"
    done

    local best_strat best_score
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f1)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f2)

    echo ""
    if [ -n "$best_strat" ] && [ "$best_score" -gt 0 ] 2>/dev/null; then
        printf "${C_GREEN}Лучшая стратегия: %s (%s/7)${C_RESET}\n" "$best_strat" "$best_score"
        if [ "${AUTO_APPLY:-0}" = "1" ]; then
            convert_and_apply_bat "$best_strat" 0
            return 0
        fi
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

    # 1. Install or update zapret2 if newer release exists
    local tag_json="${CACHE_DIR}/z2_release.json" latest_tag="" cur_ver=""
    if http_get "$ZAPRET2_API" "$tag_json" 2>/dev/null; then
        latest_tag=$(tr ',' '\n' < "$tag_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)
    fi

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

    # 2. Update Flowseal lists, fake blobs and Lua scripts
    printf "\n${C_CYAN}[2/4] Обновляю листы, фейки (.bin) и Lua-скрипты Flowseal...${C_RESET}\n"
    update_flowseal_assets || return 1

    # 3. Configure optimal Flow Offloading (hardware in zapret2, off in fw4)
    printf "\n${C_CYAN}[3/4] Настраиваю Flow Offloading (hardware в zapret2, fw4=0/0)...${C_RESET}\n"
    uci set firewall.@defaults[0].flow_offloading='0'
    uci set firewall.@defaults[0].flow_offloading_hw='0'
    uci commit firewall
    /etc/init.d/firewall reload >/dev/null 2>&1 || true
    uci set zapret2.config.FLOWOFFLOAD='hardware'
    uci commit zapret2

    # 4. Run benchmark and auto-apply best strategy
    printf "\n${C_CYAN}[4/4] Подбираю лучшую стратегию для вашего провайдера...${C_RESET}\n"
    fetch_strategy_list || return 1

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

    printf "${C_CYAN}Тестируемые цели (7 шт.): YT, YT-Img, Discord, DC-CDN, DC-Files, PortWatch(>=25KB), Ya.ru${C_RESET}\n"
    printf "%-34s | %-6s | %s\n" "Стратегия" "Итог" "Детали"
    printf -- "-----------------------------------+--------+--------------------------------------\n"

    local strat ok detail
    while IFS= read -r strat; do
        [ -z "$strat" ] && continue
        if ! convert_and_apply_bat "$strat" 1; then
            printf "%-34s | ${C_RED}CRASH ${C_RESET} | nfqws2 не стартовал\n" "$strat"
            printf "0|%s|CRASH\n" "$strat" >> "$results_file"
            continue
        fi
        ok=0; detail=""
        if test_one_url "https://www.youtube.com" 10000; then ok=$((ok+1)); detail="${detail}YT+ "; else detail="${detail}YT- "; fi
        if test_one_url "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" 1000; then ok=$((ok+1)); detail="${detail}IMG+ "; else detail="${detail}IMG- "; fi
        if test_one_url "https://discord.com" 10000; then ok=$((ok+1)); detail="${detail}DC+ "; else detail="${detail}DC- "; fi
        if test_one_url "https://cdn.discordapp.com" 0; then ok=$((ok+1)); detail="${detail}CDN+ "; else detail="${detail}CDN- "; fi
        if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then ok=$((ok+1)); detail="${detail}FIL+ "; else detail="${detail}FIL- "; fi
        if test_one_url "https://portwatch-vi.xyz/" 25000; then ok=$((ok+1)); detail="${detail}PW+ "; else detail="${detail}PW- "; fi
        if test_one_url "https://ya.ru" 0; then ok=$((ok+1)); detail="${detail}RU+"; else detail="${detail}RU-"; fi

        if [ "$ok" -ge 6 ]; then
            printf "%-34s | ${C_GREEN}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        elif [ "$ok" -ge 4 ]; then
            printf "%-34s | ${C_YELLOW}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        else
            printf "%-34s | ${C_RED}%d / 7 ${C_RESET} | %s\n" "$strat" "$ok" "$detail"
        fi
        printf "%d|%s|%s\n" "$ok" "$strat" "$detail" >> "$results_file"
    done < "$test_list"

    local sorted_file="${CACHE_DIR}/bench_sorted.txt"
    sort -nr "$results_file" > "$sorted_file"
    local best_score best_strat
    best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f1)
    best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f2)

    # If top-8 didn't reach 6/7, automatically test remaining strategies too
    if [ "${best_score:-0}" -lt 6 ] 2>/dev/null; then
        printf "\n${C_YELLOW}[*] В быстром наборе лучший результат %s/7 — допроверяю остальные стратегии...${C_RESET}\n" "${best_score:-0}"
        while IFS= read -r strat; do
            [ -z "$strat" ] && continue
            grep -Fx "$strat" "$test_list" >/dev/null 2>&1 && continue
            if ! convert_and_apply_bat "$strat" 1; then
                printf "%-34s | ${C_RED}CRASH ${C_RESET} | nfqws2 не стартовал\n" "$strat"
                continue
            fi
            ok=0; detail=""
            if test_one_url "https://www.youtube.com" 10000; then ok=$((ok+1)); detail="${detail}YT+ "; else detail="${detail}YT- "; fi
            if test_one_url "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg" 1000; then ok=$((ok+1)); detail="${detail}IMG+ "; else detail="${detail}IMG- "; fi
            if test_one_url "https://discord.com" 10000; then ok=$((ok+1)); detail="${detail}DC+ "; else detail="${detail}DC- "; fi
            if test_one_url "https://cdn.discordapp.com" 0; then ok=$((ok+1)); detail="${detail}CDN+ "; else detail="${detail}CDN- "; fi
            if test_one_url "https://discord-attachments-uploads-prd.storage.googleapis.com" 0; then ok=$((ok+1)); detail="${detail}FIL+ "; else detail="${detail}FIL- "; fi
            if test_one_url "https://portwatch-vi.xyz/" 25000; then ok=$((ok+1)); detail="${detail}PW+ "; else detail="${detail}PW- "; fi
            if test_one_url "https://ya.ru" 0; then ok=$((ok+1)); detail="${detail}RU+"; else detail="${detail}RU-"; fi
            printf "%-34s | %d / 7  | %s\n" "$strat" "$ok" "$detail"
            printf "%d|%s|%s\n" "$ok" "$strat" "$detail" >> "$results_file"
            [ "$ok" -eq 7 ] && break
        done < "$list_file"
        sort -nr "$results_file" > "$sorted_file"
        best_score=$(head -n 1 "$sorted_file" | cut -d'|' -f1)
        best_strat=$(head -n 1 "$sorted_file" | cut -d'|' -f2)
    fi

    echo ""
    if [ -n "$best_strat" ]; then
        convert_and_apply_bat "$best_strat" 0
        printf "\n${C_BOLD}${C_GREEN}=== АВТОНАСТРОЙКА ЗАВЕРШЕНА ===${C_RESET}\n"
        printf "  zapret2:    %s\n" "$(get_zapret2_version)"
        printf "  Стратегия:  %s (%s/7)\n" "$best_strat" "$best_score"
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
# 6. CONVERTER SETTINGS (GameFilter / IPSet / YouTube WS / Auto TTL5)
# ==============================================================================
menu_settings() {
    while true; do
        clear_screen
        printf "${C_BOLD}Настройки конвертера Flowseal -> OpenWrt:${C_RESET}\n"
        printf "  1. Game Filter     [%s] (TCP: %s, UDP: %s)\n" "$GAME_FILTER_MODE" "$GAME_TCP_RANGE" "$GAME_UDP_RANGE"
        printf "  2. IPSet Filter    [%s]\n" "$IPSET_MODE"
        printf "  3. YouTube WS      [%s]\n" "$YOUTUBE_WS_MODE"
        printf "  4. Auto ip_ttl=5   [%s]\n" "$([ "$AUTO_TTL5" = "1" ] && echo "enabled" || echo "disabled")"
        echo "  0. Назад"
        printf "Выбор: "
        ask_input ch
        case "$ch" in
            1)
                echo "  Выберите Game Filter: 1) disabled  2) tcp  3) udp  4) all"
                printf "  Выбор: "
                ask_input g
                case "$g" in
                    1) GAME_FILTER_MODE="disabled" ;;
                    2) GAME_FILTER_MODE="tcp" ;;
                    3) GAME_FILTER_MODE="udp" ;;
                    4) GAME_FILTER_MODE="all" ;;
                esac
                save_settings
                ;;
            2)
                echo "  Выберите IPSet Filter: 1) any (все сайты)  2) loaded (список Flowseal)  3) none (выкл)"
                printf "  Выбор: "
                ask_input ipm
                case "$ipm" in
                    1) IPSET_MODE="any" ;;
                    2) IPSET_MODE="loaded" ;;
                    3) IPSET_MODE="none" ;;
                esac
                save_settings
                apply_ipset_mode_file
                ;;
            3)
                echo "  Выберите YouTube WS: 1) ws-disorder  2) ws-disorder2  3) ws-fake  4) disabled"
                printf "  Выбор: "
                ask_input yw
                case "$yw" in
                    1) YOUTUBE_WS_MODE="ws-disorder" ;;
                    2) YOUTUBE_WS_MODE="ws-disorder2" ;;
                    3) YOUTUBE_WS_MODE="ws-fake" ;;
                    4) YOUTUBE_WS_MODE="disabled" ;;
                esac
                save_settings
                ;;
            4)
                if [ "$AUTO_TTL5" = "1" ]; then AUTO_TTL5="0"; else AUTO_TTL5="1"; fi
                save_settings
                ;;
            0|"")
                break
                ;;
        esac
    done
}

# ==============================================================================
# 7. LOCAL BACKUP / RESTORE
# ==============================================================================
menu_backup_restore() {
    clear_screen
    printf "${C_BOLD}Бэкап / Восстановление конфигурации zapret2:${C_RESET}\n"
    echo "  1. Сохранить бэкап текущей стратегии в ${BACKUP_DIR}"
    echo "  2. Восстановить из бэкапа"
    echo "  0. Назад"
    printf "Выбор: "
    ask_input ch
    case "$ch" in
        1)
            local ts file
            ts=$(date +%Y%m%d_%H%M%S)
            file="${BACKUP_DIR}/zapret2_${ts}.tar.gz"
            tar -czf "$file" /etc/config/zapret2 /etc/z2flow /opt/zapret2/lua/flowseal-blobs.lua /opt/zapret2/lua/wssize-*.lua /opt/zapret2/files/fake/flowseal /opt/zapret2/ipset/flowseal 2>/dev/null || \
                tar -czf "$file" /etc/config/zapret2 /etc/z2flow 2>/dev/null
            printf "${C_GREEN}[OK] Бэкап сохранён: %s${C_RESET}\n" "$file"
            ;;
        2)
            local i=0 f list="${CACHE_DIR}/backups.list"
            ls -1t "${BACKUP_DIR}"/*.tar.gz 2>/dev/null > "$list"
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
        printf "${C_BOLD}${C_CYAN}========================================================${C_RESET}\n"
        printf "${C_BOLD}   Z2FLOW — Flowseal -> OpenWrt zapret2 Manager${C_RESET}\n"
        printf "${C_CYAN}========================================================${C_RESET}\n"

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
        printf "  Конвертер:     Game=%s | IPSet=%s | YT-WS=%s | TTL5=%s\n" \
            "$GAME_FILTER_MODE" "$IPSET_MODE" "$YOUTUBE_WS_MODE" "$AUTO_TTL5"
        printf "${C_CYAN}--------------------------------------------------------${C_RESET}\n"

        printf "  ${C_GREEN}1. Автоматическая настройка (установить/обновить + подобрать и поставить лучшую)${C_RESET}\n"
        if is_zapret2_installed; then
            echo "  2. zapret2 [УСТАНОВЛЕН] — Обновить / Удалить"
        else
            echo "  2. Установить zapret2 (1andrevich/zapret2-openwrt)"
        fi
        echo "  3. Выбрать и поставить стратегию из Flowseal (GitHub)"
        echo "  4. Тест стратегий на роутере (подобрать лучшую)"
        echo "  5. Настроить Flow Offloading (hardware / software / none)"
        echo "  6. Обновить листы, фейки (.bin) и Lua-скрипты Flowseal"
        echo "  7. Настройки конвертера (GameFilter / IPSet / YT-WS / TTL5)"
        echo "  8. Бэкап / Восстановление стратегии"
        echo "  9. Перезапустить zapret2"
        echo " 10. Установить / обновить команду 'z2flow' локально в /usr/bin/z2flow"
        echo "  0. Выход"
        printf "${C_CYAN}========================================================${C_RESET}\n"
        printf "Выберите пункт (0-10): "
        ask_input choice

        case "$choice" in
            1) auto_setup_all; pause ;;
            2) menu_install_remove_zapret2; pause ;;
            3) menu_select_strategy; pause ;;
            4) menu_benchmark; pause ;;
            5) menu_flow_offloading; pause ;;
            6) clear_screen; update_flowseal_assets; pause ;;
            7) menu_settings ;;
            8) menu_backup_restore; pause ;;
            9)
                clear_screen
                if is_zapret2_installed; then
                    /opt/zapret2/sync_config.sh >/dev/null 2>&1
                    /etc/init.d/zapret2 restart
                    printf "${C_GREEN}[OK] zapret2 перезапущен.${C_RESET}\n"
                fi
                pause
                ;;
            10)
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

# Non-interactive CLI subcommands (for scripting / quick tests)
init_dirs
load_settings

case "${1:-}" in
    --auto)          auto_setup_all ;;
    --update-assets) update_flowseal_assets ;;
    --list)          fetch_strategy_list && cat "${CACHE_DIR}/strategies.list" ;;
    --apply)         ensure_assets_present && convert_and_apply_bat "${2:-}" 0 ;;
    --status)
        echo "installed=$(is_zapret2_installed && echo 1 || echo 0)"
        echo "running=$(is_zapret2_running && echo 1 || echo 0)"
        echo "strategy=$(get_current_strategy)"
        echo "offload=$(get_flowoffload_status)"
        ;;
    *)               show_menu ;;
esac
