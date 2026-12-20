# z2flow v2.2 — Flowseal → OpenWrt zapret2 Manager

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

В меню выберите **пункт 13** (*Установить / обновить команду `z2flow` в `/usr/bin/z2flow`*) — после этого менеджер запускается короткой командой:

```sh
z2flow
```

---

## Возможности v2.2

- **Автоматическая настройка в 1 клик (пункт 1):**
  - сама устанавливает последний релиз `1andrevich/zapret2-openwrt` (или обновляет при выходе новой версии);
  - скачивает все стратегии `.bat`, списки доменов/IP, фейковые `.bin` и Lua-скрипты одним потоком (`codeload.github.com`, **0 запросов к GitHub API**, загрузка за 1–2 секунды);
  - включает правильный `Flow Offloading` (`hardware` внутри `zapret2`, глобальный в `fw4` отключает);
  - тестирует стратегии (включая зарубежные серверы **FACEIT CS2**) и автоматически применяет самую результативную и быструю.
- **Тест и автоподбор под зарубежные серверы FACEIT CS2 (пункт 5, в Game Filter и `--faceit`):**
  - проверяет все **12 реальных пинг-маяков `*.eu.ping.faceit.com`** (`finland`, `germany-1`, `germany-2`, `sweden`, `netherlands`, `france`, `uk`, `kazakhstan`, `moscow`, `yekaterinburg`, `novosibirsk`, `vladivostok`), а также `FACEIT Anti-Cheat WS`, `Hiperz :8443` и реальный **UDP STUN (`3478/19302`)**;
  - включает **фикс браузерного пинга FACEIT (`QUIC UDP/443 reject`)**: серверы `*.eu.ping.faceit.com` отдают `Alt-Svc: h3=":443"`, из-за чего браузер переключает замер пинга на `UDP 443 (QUIC)` и виснет на Финляндии и Германии-2; роутер мгновенно (`< 1 мс`) отвечает `ICMP Port Unreachable` на `UDP 443` для маяков FACEIT, переводя браузер на быстрый `TCP/HTTP2`, а для TCP/TLS применяет чистый профиль без `seqovl`-ретрансмитов;
  - умеет отличать **DPI-блокировку** от **IP-блокировки провайдером на уровне `TCP SYN`** (например, OVH `135.125.*` на `germany-1`);
  - автоматически сравнивает режимы `Game Filter` (`tcp`, `faceit-cs2` с UDP-портами CS2/STUN `3478,27000-27250`, `disabled`, `all`) и тихо применяет самый быстрый.
- **Тихое автоприменение всех настроек:**
  - после смены `Game Filter`, `IPSet Filter`, `YouTube WS`, `TTL` или своих доменов `z2flow` сразу в фоне пересобирает конфиг и тихо перезапускает `zapret2`.
- **Умный тест стратегий (9 целей + тай-брейк по скорости в мс):**
  - проверяет `YouTube`, `ytimg`, `Discord`, `Discord CDN`, `Discord Files`, **2 проверки обхода 16 КБ-лимита ТСПУ** (`Cloudflare 87 КБ` + `Hetzner 26 КБ`), **зарубежные узлы FACEIT EU** и `ya.ru`;
  - при равном счёте автоматически выбирает стратегию с **наименьшим суммарным временем отклика в мс**.
- **Умные режимы TTL фейков (`ttl5` / `autottl` / `custom` / `off`):**
  - поддержка как фиксированного `ip_ttl`, так и адаптивного `ip_autottl=-2,3-20` для TCP с автоматическим fallback на фиксированный `ip_ttl` для первого UDP-пакета (`QUIC` / `Discord Voice`).
- **Управление своими доменами прямо из меню (пункт 7):**
  - добавление и удаление своих доменов для обхода (`list-general-user.txt`) и доменов-исключений (`list-exclude-user.txt` — банки, игры, RU-сервисы) с тихим автоприменением.
- **Встроенная диагностика конфликтов (`--doctor`, пункт 10):**
  - автоматически предупреждает, если трафик YouTube/Discord перехватывается в **FakeIP (`198.18.x.x`)** сторонними клиентами (`Tachyon`, `Podkop`, `Forkop`, `Steer`, `HomeProxy`, `Passwall`), если в `fw4` включён конфликтующий глобальный оффлоад, или если заканчивается место в `/overlay`.
- **Защита роутеров с маленькой флеш-памятью (`< 3 МБ` свободного `/overlay`):**
  - автоматически переносит тяжёлые кэши и `ipset-all` в `/tmp` (RAM), не забивая флеш.

---

## Пункты меню

```text
 1. Автоматическая настройка (установить/обновить + подобрать лучшую)
 2. Установить / Обновить / Удалить zapret2 (1andrevich/zapret2-openwrt)
 3. Выбрать и поставить стратегию из Flowseal
 4. Тест стратегий на роутере (рейтинг + FACEIT EU + скорость)
 5. FACEIT CS2 (тест зарубежных серверов и автоподбор Game Filter)
 6. Настроить Flow Offloading (hardware / software / none)
 7. Мои домены (добавить в обход / в исключения)
 8. Обновить стратегии, листы, фейки и Lua-скрипты Flowseal
 9. Настройки конвертера (GameFilter / IPSet / YT-WS / AutoTTL)
10. Диагностика роутера (проверка FakeIP, fw4, памяти)
11. Бэкап / Восстановление стратегии
12. Перезапустить zapret2
13. Установить / обновить команду 'z2flow' в /usr/bin/z2flow
```

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --faceit                         # Проверка всех 7 зарубежных узлов и UDP STUN для FACEIT CS2
z2flow --doctor                         # Диагностика роутера и конфликтов (FakeIP / fw4 / память)
z2flow --status                         # Статус zapret2, стратегии, TTL и Flow Offloading
z2flow --list                           # Список доступных стратегий Flowseal (естественная сортировка)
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
