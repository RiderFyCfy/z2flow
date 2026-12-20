# z2flow — Flowseal → OpenWrt zapret2 Manager

Интерактивный консольный менеджер и конвертер стратегий из [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) для роутеров OpenWrt на базе [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) (`nfqws2`).

Работает на стандартном BusyBox `/bin/sh` (`ash`), поддерживает **`apk`** (OpenWrt 24.10+/25.12+) и **`opkg`**, не требует Python или `jq`.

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

В меню выберите **пункт 10** (*Установить / обновить команду `z2flow` локально в `/usr/bin/z2flow`*) — после этого менеджер можно запускать короткой командой:

```sh
z2flow
```

---

## Возможности

- **Автоматическая настройка в 1 клик (пункт 1):**
  - сама устанавливает последний релиз `1andrevich/zapret2-openwrt` (или обновляет, если вышла новая версия);
  - скачивает все актуальные списки доменов/IP, фейковые `.bin` и Lua-скрипты из Flowseal;
  - включает правильный `Flow Offloading` (`hardware` внутри `zapret2`, глобальный в `fw4` отключает);
  - тестирует стратегии на вашем провайдере и автоматически применяет лучшую.
- **Установка / обновление / удаление `zapret2`:** автоматически определяет архитектуру роутера (`DISTRIB_ARCH`) и пакетный менеджер (`apk` / `opkg`).
- **Конвертер `.bat` → OpenWrt `nfqws2`:**
  - загружает все актуальные стратегии `general*.bat` с GitHub Flowseal;
  - поддерживает `Game Filter` (`disabled` / `tcp` / `udp` / `all`), `IPSet Filter` (`any` / `loaded` / `none`), `YouTube WS` (`ws-disorder` / `ws-disorder2` / `ws-fake` / `disabled`) и авто-адаптацию `ip_ttl=5` для Linux/OpenWrt.
- **Встроенный тест стратегий на роутере:** проверяет реальную доступность `YouTube`, `ytimg`, `Discord`, `Discord CDN`, `Discord Files`, `portwatch-vi.xyz` (проверка обхода 16 КБ-лимита ТСПУ) и `ya.ru`, строит рейтинг и предлагает применить победителя.
- **Управление Flow Offloading:** корректное переключение между `hardware`, `software` и `none` внутри `zapret2` без поломки DPI-обхода.
- **Локальный бэкап и восстановление** стратегий в `/root/z2flow_backups/`.

---

## Пункты меню

```text
1. Автоматическая настройка (установить/обновить + подобрать и поставить лучшую)
2. Установить / Обновить / Удалить zapret2 (1andrevich/zapret2-openwrt)
3. Выбрать и поставить стратегию из Flowseal (GitHub)
4. Тест стратегий на роутере (подобрать лучшую)
5. Настроить Flow Offloading (hardware / software / none)
6. Обновить листы, фейки (.bin) и Lua-скрипты Flowseal
7. Настройки конвертера (GameFilter / IPSet / YT-WS / TTL5)
8. Бэкап / Восстановление стратегии
9. Перезапустить zapret2
10. Установить / обновить команду 'z2flow' локально в /usr/bin/z2flow
```

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --status                         # Статус zapret2, стратегии и Flow Offloading
z2flow --list                           # Список доступных стратегий Flowseal
z2flow --update-assets                  # Обновить листы, .bin и Lua-скрипты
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
