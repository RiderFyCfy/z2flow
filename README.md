# z2flow v2.4 — Flowseal → OpenWrt zapret2 Manager

Компактный консольный менеджер и конвертер стратегий из [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) для роутеров OpenWrt на базе [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) (`nfqws2`).

Работает на стандартном BusyBox `/bin/sh` (`ash`), поддерживает **`apk`** (OpenWrt 24.10+/25.12+) и **`opkg`**, не зависит от лимитов GitHub API (60 req/h) и не требует Python или `jq`.

---

## Быстрый запуск с GitHub

Подключитесь к роутеру по SSH и выполните одну команду:

```sh
wget -qO- https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/z2flow.sh | sh
```

Или через `curl`:

```sh
curl -fsSL https://raw.githubusercontent.com/RiderFyCfy/z2flow/refs/heads/main/z2flow.sh | sh
```

### Локальная установка команды `z2flow`

В меню выберите **`6. Сервис и обновления` → `5. Установить / обновить команду 'z2flow'`** — после этого менеджер запускается короткой командой:

```sh
z2flow
```

---

## Компактное главное меню (6 разделов)

```text
 1. Автоматическая настройка (в 1 клик: установка + подбор лучшей)
 2. Выбрать стратегию Flowseal (ручной выбор из списка)
 3. Тесты и диагностика (рейтинг стратегий, игры, Google, IP/домен)
 4. Настройки обхода и игр (GameFilter, IPSet, YouTube, TTL, Offload)
 5. Мои домены (свой список обхода и исключений)
 6. Сервис и обновления (обновить листы, бэкап, zapret2, z2flow)
 0. Выход
```

---

## Возможности v2.4

- **Автоматическая настройка в 1 клик (`п. 1` или `--auto`):**
  - сама устанавливает последний релиз `1andrevich/zapret2-openwrt` (или обновляет при выходе новой версии);
  - скачивает все стратегии `.bat`, списки доменов/IP, фейковые `.bin` и Lua-скрипты одним потоком (`codeload.github.com`, **0 запросов к GitHub API**, загрузка за 1–2 секунды);
  - включает правильный `Flow Offloading` (`hardware` внутри `zapret2`, глобальный в `fw4` отключает);
  - тестирует стратегии и автоматически применяет самую результативную и быструю.
- **Стабильная работа Google, YouTube Shorts и Smart TV (`*.googlevideo.com`):**
  - режим `hostfakesplit` (`tcp_ts=-600000`) одинаково работает и на **ближних 3-хоповых кэш-серверах GGC внутри сети провайдера** (где фейки с `ip_ttl=5` долетают до сервера и ломают TLS), и на дальних зарубежных узлах Google CDN, автоматически заменяя дублирующий профиль `Googlevideo` из `.bat`.
- **Тесты и диагностика (`п. 3`):**
  - **Рейтинг стратегий** по 9 целям (`YouTube`, `ytimg`, `Discord`, `Discord CDN`, `Discord Files`, `Cloudflare 87 КБ`, `Hetzner 25 КБ`, `EU-DC`, `Ya.ru`) с выбором самой быстрой по задержке в мс;
  - **Тест игр и автоподбор `Game Filter`** (EU-узлы, высокие порты `:8443`, CDN `87 КБ`, реальный **UDP STUN `3478/19302`**, ICMP);
  - **Проверка любого IP или домена (`--probe`)** в 3 режимах: *напрямую (без `zapret2`)* vs *обычная стратегия* vs *игровая стратегия (`GameFilter=all` + `stun.bin/-d2`)*;
  - **Проверка сервисов Google и узлов `*.googlevideo.com` (`--google`)**;
  - **Диагностика роутера (`--doctor`)**: проверка перехвата в **FakeIP (`198.18.x.x`)**, конфликтов `fw4`, `nftables flowtable` и памяти `/overlay`.
- **Настройки обхода, игр и ускорения с тихим автоприменением (`п. 4`):**
  - `Game Filter` (`disabled` / `tcp` / `udp` / `all`), переключатель UDP-стратегии игр (`stun_d2` / `flowseal`), `IPSet Filter`, профиль `YouTube / *.googlevideo.com`, `TTL` (`ttl5` / `autottl` / `custom` / `off`), `Flow Offloading` и переключатель **Debug-лога `nfqws2`** для веб-панели LuCI.

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --games                          # Универсальный тест игровой связности
z2flow --google                         # Проверка всех сервисов Google и *.googlevideo.com
z2flow --probe example.com              # Сравнить: напрямую vs обычная vs игровая
z2flow --probe 1.2.3.4:27015            # Проверить конкретный игровой IP:PORT
z2flow --doctor                         # Диагностика роутера и конфликтов (FakeIP / fw4 / память)
z2flow --status                         # Статус zapret2, стратегии, YouTube, TTL и Offloading
z2flow --list                           # Список доступных стратегий Flowseal
z2flow --update-assets                  # Синхронизировать стратегии, листы, .bin и Lua одним архивом
z2flow --apply "general (EXP).bat"      # Сконвертировать и применить конкретную стратегию
```

---

## Как работает Flow Offloading

При использовании `zapret2` глобальный `Flow Offloading` в настройках OpenWrt Firewall (`fw4`) **должен быть выключен**, иначе ядро сбрасывает соединения в оффлоад раньше, чем `nfqws2` успевает обработать TLS/QUIC-хендшейк.

`z2flow` отключает глобальный оффлоад в `fw4` и включает `option FLOWOFFLOAD 'hardware'` **внутри самого `zapret2`** — в результате `zapret2` создаёт собственный `flowtable ft` с исключением первых пакетов (`tcp 1-20`, `udp 1-5`) для `nfqws2`, сохраняя максимальную скорость роутера.

---

## Благодарности

- [bol-van/zapret2](https://github.com/bol-van/zapret2) — ядро `nfqws2`
- [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) — пакеты `zapret2` и `luci-app-zapret2` для OpenWrt
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — стратегии, списки, фейки и Lua-скрипты
