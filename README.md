# z2flow v2.0 — Flowseal → OpenWrt zapret2 Manager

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

В меню выберите **пункт 12** (*Установить / обновить команду `z2flow` в `/usr/bin/z2flow`*) — после этого менеджер запускается короткой командой:

```sh
z2flow
```

---

## Возможности v2.0

- **Автоматическая настройка в 1 клик (пункт 1):**
  - сама устанавливает последний релиз `1andrevich/zapret2-openwrt` (или обновляет при выходе новой версии);
  - скачивает все стратегии `.bat`, списки доменов/IP, фейковые `.bin` и Lua-скрипты одним потоком (`codeload.github.com`, **0 запросов к GitHub API**, загрузка за 1–2 секунды);
  - включает правильный `Flow Offloading` (`hardware` внутри `zapret2`, глобальный в `fw4` отключает);
  - тестирует стратегии и автоматически применяет самую результативную и быструю.
- **Умный тест стратегий с тай-брейком по скорости (мс):**
  - проверяет 8 независимых целей с `--no-keepalive`: `YouTube`, `ytimg`, `Discord`, `Discord CDN`, `Discord Files`, **2 проверки обхода 16 КБ-лимита ТСПУ** (`Cloudflare 87 КБ` + `Hetzner 26 КБ`) и `ya.ru`;
  - при равном счёте (например, несколько стратегий выбили `8/8`) автоматически выбирает стратегию с **наименьшим суммарным временем отклика в мс**.
- **Умные режимы TTL фейков (`ttl5` / `autottl` / `custom` / `off`):**
  - поддержка как фиксированного `ip_ttl`, так и адаптивного `ip_autottl=-2,3-20` для TCP с автоматическим fallback на фиксированный `ip_ttl` для первого UDP-пакета (`QUIC` / `Discord Voice`).
- **Управление своими доменами прямо из меню (пункт 6):**
  - добавление и удаление своих доменов для обхода (`list-general-user.txt`) и доменов-исключений (`list-exclude-user.txt` — банки, игры, RU-сервисы) с автоматическим перезапуском `zapret2`.
- **Встроенная диагностика конфликтов (`--doctor`, пункт 9):**
  - автоматически предупреждает, если трафик YouTube/Discord перехватывается в **FakeIP (`198.18.x.x`)** сторонними клиентами (`Tachyon`, `Podkop`, `Forkop`, `Steer`, `HomeProxy`, `Passwall`), если в `fw4` включён конфликтующий глобальный оффлоад, или если заканчивается место в `/overlay`.
- **Защита роутеров с маленькой флеш-памятью (`< 3 МБ` свободного `/overlay`):**
  - автоматически переносит тяжёлые кэши и `ipset-all` в `/tmp` (RAM), не забивая флеш.

---

## Пункты меню

```text
 1. Автоматическая настройка (установить/обновить + подобрать лучшую)
 2. Установить / Обновить / Удалить zapret2 (1andrevich/zapret2-openwrt)
 3. Выбрать и поставить стратегию из Flowseal
 4. Тест стратегий на роутере (рейтинг + замер скорости)
 5. Настроить Flow Offloading (hardware / software / none)
 6. Мои домены (добавить в обход / в исключения)
 7. Обновить стратегии, листы, фейки и Lua-скрипты Flowseal
 8. Настройки конвертера (GameFilter / IPSet / YT-WS / AutoTTL)
 9. Диагностика роутера (проверка FakeIP, fw4, памяти)
10. Бэкап / Восстановление стратегии
11. Перезапустить zapret2
12. Установить / обновить команду 'z2flow' в /usr/bin/z2flow
```

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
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
