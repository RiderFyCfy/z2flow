# z2flow v2.8 — Flowseal → OpenWrt zapret2 Manager & Hybrid Builder

Компактный консольный менеджер, конструктор гибридных стратегий и конвертер [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) для роутеров OpenWrt на базе [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) (`nfqws2`).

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

В меню выберите **`6. Сервис и обновления` → `6. Установить / обновить команду 'z2flow'`** — после этого менеджер запускается короткой командой:

```sh
z2flow
```

---

## Компактное главное меню (6 разделов)

```text
 1. Автоматическая настройка (в 1 клик: установка + подбор лучшей)
 2. Выбрать стратегию (Flowseal или собранная гибридная)
 3. Тесты, сборка своей гибридной стратегии и диагностика
 4. Настройки обхода и игр (GameFilter, IPSet, YouTube, TTL, Offload)
 5. Мои домены и IP (список обхода и список исключений)
 6. Сервис и обновления (обновить листы, бэкап, zapret2, z2flow)
 0. Выход
```

---

## Возможности v2.8

- **Единые стандартные пути списков `zapret2` (общие с LuCI):**
  - Обход (домены): `/opt/zapret2/ipset/zapret-hosts-user.txt`
  - Исключения (домены): `/opt/zapret2/ipset/zapret-hosts-user-exclude.txt`
  - Обход (IP/CIDR): `/opt/zapret2/ipset/zapret-ip-user.txt`
  - Исключения (IP/CIDR): `/opt/zapret2/ipset/zapret-ip-user-exclude.txt`
- **Список исключений напрямую из вашего репозитория GitHub (`zapret-hosts-user-exclude.txt`):**
  - автоматически скачивается в `/opt/zapret2/ipset/zapret-hosts-user-exclude.txt` при синхронизации (`п. 1`, `п. 6 -> п. 1`, `п. 6 -> п. 2` или `z2flow --update-exclude`);
  - при недоступности GitHub используется резервный `list-exclude.txt` из архива Flowseal (если файл пуст);
  - при добавлении домена/IP через **`п. 5`** конфликты разрешаются автоматически.

- **Конструктор СВОЕЙ гибридной стратегии (`custom (HYBRID BEST).bat`, `п. 3 -> п. 2` или `--hybrid`):**
  - во время теста стратегий `z2flow` отдельно замеряет успешность и скорость (в мс) по 3 независимым направлениям: **YouTube/Google**, **Discord (Web + CDN + файлы + голос)** и **Сайты / CDN >16 КБ / EU-серверы**;
  - автоматически собирает единую гибридную стратегию `custom (HYBRID BEST).bat`, вырезая **лучший блок для YouTube** из первой стратегии-победителя, **лучший блок для Discord** из второй и **лучший блок для сайтов/CDN/игр** из третьей;
  - сразу проверяет собранный гибрид на всех 9 целях и сохраняет его в список стратегий (не затирается при обновлении Flowseal).
- **Умное управление своими доменами и IP без конфликтов (`п. 5`, `--add-bypass`, `--add-exclude`):**
  - поддерживает **и домены, и IP / CIDR-подсети** как для обхода, так и для исключений;
  - **авторазрешение конфликтов:** при добавлении адреса в обход он автоматически удаляется из ваших исключений (и наоборот — при добавлении в исключения автоматически удаляется из вашего обхода);
  - **приоритет над базовыми исключениями:** если вы добавили свой сайт (даже в зоне `.ru`) в список обхода, создаётся приоритетный профиль `User_Bypass`, который пробивает его несмотря на зону `ru` в `zapret-hosts-user-exclude.txt`, а точные совпадения при добавлении автоматически переносятся между списками;
  - прямо из меню **Проверки IP или домена (`--probe`)** можно в 1 клик добавить проверенный адрес в **обход** или в **исключения**.
- **Автоматическая настройка в 1 клик (`п. 1` или `--auto`):**
  - ставит/обновляет `1andrevich/zapret2-openwrt`, синхронизирует архив Flowseal за 1–2 секунды, включает `FLOWOFFLOAD=hardware` (`fw4=0/0`), подбирает стратегию (а если ни одна готовая не выбила `9/9` — автоматически собирает гибрид из лучших блоков!).
- **Стабильная работа Google, YouTube Shorts и Smart TV (`*.googlevideo.com`):**
  - профиль `hostfakesplit` (`tcp_ts=-600000`, `repeats=4`) работает и на ближних 3-хоповых кэш-серверах GGC внутри сети провайдера, и на дальних зарубежных CDN.

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --hybrid                         # Собрать и включить гибридную стратегию (из 8 лучших)
z2flow --hybrid full                    # Собрать гибридную стратегию из ВСЕХ стратегий Flowseal
z2flow --add-bypass example.ru          # Добавить домен или IP/CIDR в приоритетный обход
z2flow --add-exclude 1.2.3.4            # Добавить домен или IP/CIDR в список исключений
z2flow --games                          # Универсальный тест игровой связности
z2flow --google                         # Проверка всех сервисов Google и *.googlevideo.com
z2flow --probe example.com              # Сравнить: напрямую vs обычная vs игровая
z2flow --doctor                         # Диагностика роутера и конфликтов (FakeIP / fw4 / память)
z2flow --status                         # Статус zapret2, стратегии, YouTube, TTL и Offloading
z2flow --list                           # Список доступных стратегий (включая гибридную)
z2flow --update-assets                  # Синхронизировать стратегии, листы, .bin и Lua одним архивом
z2flow --update-exclude                 # Обновить только список исключений из репозитория z2flow
z2flow --apply "general (EXP).bat"      # Сконвертировать и применить конкретную стратегию
```

---

## Благодарности

- [bol-van/zapret2](https://github.com/bol-van/zapret2) — ядро `nfqws2`
- [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) — пакеты `zapret2` и `luci-app-zapret2` для OpenWrt
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — стратегии, списки, фейки и Lua-скрипты
