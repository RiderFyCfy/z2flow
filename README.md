# z2flow v2.3 — Flowseal → OpenWrt zapret2 Manager

Интерактивный консольный менеджер и конвертер стратегий из [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) для роутеров OpenWrt на базе [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) (`nfqws2`).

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

В меню выберите **пункт 14** (*Установить / обновить команду `z2flow` в `/usr/bin/z2flow`*) — после этого менеджер запускается короткой командой:

```sh
z2flow
```

---

## Возможности v2.3

- **Автоматическая настройка в 1 клик (пункт 1):**
  - сама устанавливает последний релиз `1andrevich/zapret2-openwrt` (или обновляет при выходе новой версии);
  - скачивает все стратегии `.bat`, списки доменов/IP, фейковые `.bin` и Lua-скрипты одним потоком (`codeload.github.com`, **0 запросов к GitHub API**, загрузка за 1–2 секунды);
  - включает правильный `Flow Offloading` (`hardware` внутри `zapret2`, глобальный в `fw4` отключает);
  - тестирует стратегии и автоматически применяет самую результативную и быструю.
- **Тест игр и настройка Game Filter (пункт 5 и `--games`):**
  - универсальная проверка игровой связности без привязки к конкретным играм: EU-узлы, высокие порты TCP (`:8443`), CDN (`87 КБ`), реальный **UDP STUN (`3478/19302`)** и ICMP-маршрут;
  - автоподбор режима `Game Filter` (`tcp` / `udp` / `all` / `disabled`);
  - переключаемая UDP-стратегия для игр: **`stun_d2`** (`stun.bin` + `--out-range=-d2`, порт `1024-65535`) или стандартная из `.bat` **`flowseal`**.
- **Проверка подключения к любому IP или домену (пункт 6 и `--probe`):**
  - принимает домен, IP, `IP:PORT` или URL (`https://...`);
  - автоматически сравнивает **3 режима**: **напрямую (без `zapret2`)**, **обычная стратегия (`GameFilter=disabled`)** и **игровая стратегия (`GameFilter=all` + `stun.bin/-d2`)**;
  - показывает TCP SYN, HTTP/TLS-код, размер ответа, время отклика и даёт рекомендацию (с возможностью сразу применить подходящий режим или добавить домен в исключения).
- **Тихое автоприменение всех настроек:**
  - после смены `Game Filter`, UDP-стратегии игр, `IPSet Filter`, `YouTube WS`, `TTL` или своих доменов `z2flow` сразу в фоне пересобирает конфиг и тихо перезапускает `zapret2`.
- **Умный тест стратегий (9 целей + тай-брейк по скорости в мс):**
  - проверяет `YouTube`, `ytimg`, `Discord`, `Discord CDN`, `Discord Files`, **2 проверки обхода 16 КБ-лимита ТСПУ** (`Cloudflare 87 КБ` + `Hetzner 26 КБ`), **EU-узлы** и `ya.ru`;
  - при равном счёте автоматически выбирает стратегию с **наименьшим суммарным временем отклика в мс**.
- **Умные режимы TTL фейков (`ttl5` / `autottl` / `custom` / `off`):**
  - поддержка как фиксированного `ip_ttl`, так и адаптивного `ip_autottl=-2,3-20` для TCP с автоматическим fallback на фиксированный `ip_ttl` для первого UDP-пакета.
- **Управление своими доменами прямо из меню (пункт 8):**
  - добавление и удаление своих доменов для обхода (`list-general-user.txt`) и доменов-исключений (`list-exclude-user.txt`) с тихим автоприменением.
- **Встроенная диагностика конфликтов (`--doctor`, пункт 11):**
  - проверяет перехват в **FakeIP (`198.18.x.x`)**, глобальный `fw4 flow_offloading`, таблицу `inet zapret2` / `flowtable ft` и свободное место в `/overlay`.
- **Защита роутеров с маленькой флеш-памятью (`< 3 МБ` свободного `/overlay`):**
  - автоматически переносит тяжёлые кэши и `ipset-all` в `/tmp` (RAM).

---

## Пункты меню

```text
 1. Автоматическая настройка (установить/обновить + подобрать лучшую)
 2. Установить / Обновить / Удалить zapret2 (1andrevich/zapret2-openwrt)
 3. Выбрать и поставить стратегию из Flowseal
 4. Тест стратегий на роутере (рейтинг + EU + скорость)
 5. Тест игр и настройка Game Filter (tcp / udp / all)
 6. Проверить подключение к IP или домену (обычная vs игровая)
 7. Настроить Flow Offloading (hardware / software / none)
 8. Мои домены (добавить в обход / в исключения)
 9. Обновить стратегии, листы, фейки и Lua-скрипты Flowseal
10. Настройки конвертера (GameFilter / IPSet / YT-WS / AutoTTL)
11. Диагностика роутера (проверка FakeIP, fw4, памяти)
12. Бэкап / Восстановление стратегии
13. Перезапустить zapret2
14. Установить / обновить команду 'z2flow' в /usr/bin/z2flow
```

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --games                          # Универсальный тест игровой связности
z2flow --probe example.com              # Сравнить: напрямую vs обычная vs игровая
z2flow --probe 1.2.3.4:27015            # Проверить конкретный игровой IP:PORT
z2flow --doctor                         # Диагностика роутера и конфликтов (FakeIP / fw4 / память)
z2flow --status                         # Статус zapret2, стратегии, TTL и Flow Offloading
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
