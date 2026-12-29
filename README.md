# z2flow v2.15 — Flowseal → OpenWrt zapret2 Manager & Hybrid Builder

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

## Понятное главное меню (7 разделов)

```text
 1. Автонастройка в 1 клик (поставить всё и подобрать лучшую)
 2. Починить YouTube / Discord / Оба (быстрое восстановление)
 3. Выбрать стратегию вручную (Flowseal или своя гибридная)
 4. Проверка работы и сборка своей стратегии (видео, UDP, гибрид)
 5. Настройки обхода (видео YouTube, игры, сайты, защита пакетов)
 6. Мои сайты и IP (добавить в обход или в исключения)
 7. Обновления, бэкап и управление zapret2
 0. Выход
```

---

## Возможности v2.15

- **Защита от обрезки `:ip_id=zero` во всех стратегиях (`STRIP_IP_ID_ZERO=1` по умолчанию) и профиль YouTube `multisplit`:**
  - провайдеры (ТСПУ) начали резать пакеты с `:ip_id=zero` и `wssize` на видеосерверах `*.googlevideo.com` — теперь конвертер по умолчанию автоматически очищает `:ip_id=zero` во всех `--lua-desync` правилах (можно переключить в `п. 5 -> п. 5`);
  - профилем YouTube по умолчанию стал чистый **`multisplit`** (`multisplit:pos=1,midsld:seqovl=1` + `Youtube_Quic_Drop` без `:ip_id=zero`, без `wssize` и без `fake`), прошедший 100% проверок на локальных/EU GGC, YouTube, Discord, Cloudflare 87 КБ и PortWatch (а также не зависящий от TCP Timestamps на Windows/ТВ/телефонах).

- **Расширенный быстрый тест на 11 целей — теперь проверяет и видео YouTube (`VID`), и UDP-пакеты (`UDP`):**
  - помимо `YT`, `IMG`, `DC`, `CDN`, `FIL`, `CF-87K`, `PW`, `EU`, `RU`, бенчмарк автоматически определяет живой видеосервер `*.googlevideo.com` вашего провайдера (`VID`) и тестирует прохождение UDP-пакетов голоса/игр (`UDP` STUN `3478/19302`);
  - если стратегия ломает видео YouTube или режет UDP — это сразу видно в таблице (`VID-` / `UDP-`), и автоподбор её не выберет.

- **Упрощённые, понятные для людей пункты меню + быстрая починка YouTube / Discord / Оба (`п. 2` или `--fix-youtube`, `--fix-discord`, `--fix-both`):**
  - **Починить видео YouTube:** определяет живые видеосерверы `*.googlevideo.com`, перебирает профили (`multisplit`, `multidisorder`, `hostfakesplit`, `ws-hfs`, `ws-disorder`, `ws-fake`, `disabled`) и включает рабочий;
  - **Починить Discord:** проверяет `discord.com`, `cdn.discordapp.com`, вложения и голосовой `UDP STUN (3478/19302)`, подбирая рабочую стратегию;
  - **Починить Оба:** комплексно восстанавливает и Discord, и YouTube в 1 клик.

- **Надёжность, аудит BusyBox `ash` и исправления v2.13:**
  - устранены GNU-специфичные regex `\?` в `sed` (на OpenWrt musl BusyBox ссылки `https://...` больше не обрезались в `https`), добавлена строгая валидация IPv4-октетов (`0..255`), CIDR (`0..32`), отсечение `?query`/`#hash` и защита от дефисов/пустых аргументов;
  - `update_exclude_from_repo` теперь объединяет список исключений с GitHub и ваши личные исключения, автоматически удаляя домены из приоритетного списка обхода;
  - `is_zapret2_running` переведён на `pidof nfqws2` (нет ложных срабатываний на просмотр логов), `overlay_free_kb` переведён на POSIX `df -Pk`, `install_self_binary` проверяет синтаксис `sh -n` перед атомарной заменой, добавлены `--help`, чистый выход при EOF и корректная отмена `blockcheck2` по `Ctrl+C`;
  - усилена отказоустойчивость конвертера и бэкапа: проверка `tar`, защита при отсутствии `wssize-retry.lua`, сохранение портов Discord при узких игровых диапазонах, перенос `--ipcache-*` в гибриде и уважение `IPSET_MODE` / `TTL_MODE` в `GameFilter_UDP`.

- **Профиль YouTube / `*.googlevideo.com` нового поколения (`ws-hfs` + `Youtube_Quic_Drop`):**
  - устранены подвисания и таймауты на дальних видеосерверах Google GGC и в браузерах с крупным PQ TLS 1.3 ClientHello: используется связка `wssize_first_retry` + `wssize_strip_scale` (RFC 7323) + `wssize:wsize=1` + `hostfakesplit:nofake2` (`repeats=4`);
  - в отличие от стандартного `wssize:wsize=1:scale=1`, снятие опции `TCP Window Scale` на `SYN` согласует `scale=0` (64 КБ) у обеих сторон, благодаря чему скорость 4K-потоков не падает при переходе соединения на аппаратный `FLOWOFFLOAD=hardware`;
  - добавлен точечный профиль `Youtube_Quic_Drop` (UDP 443 только для доменов YouTube/Googlevideo), который мгновенно переводит браузер и Smart TV с зависающего HTTP/3 QUIC на стабильный TCP 443.

- **Улучшенный UDP-профиль Discord Voice (`hyb_ttl4`) и GameFilter UDP (`quic_4pda + ACTIVE_GAME`, `ip_ttl=3`):**
  - расширен диапазон портов `Discord Voice` (`19294-19344,50000-65535`) и убран лишний `udplen` (не действовавший на короткие голосовые пакеты `<1200B`);
  - мульти-фейк `quic_4pda + ACTIVE_DISCORD + quic_google2` с `ip_ttl=4` исключает утечку фейков на 4-хоповые серверы (`garb=0`), снижая потери UDP на Discord Voice и Google STUN в 2.4–3.2 раза;
  - в `GameFilter UDP` по умолчанию больше не подменяется `stun_d2` (который вызывал rate-limit на 4-хоповых STUN-серверах Cloudflare `:3478`): добавлен режим `quic_ttl3` и сохранение родного профиля `.bat` (`flowseal`).

- **[ЭКСПЕРИМЕНТАЛЬНО] Конструктор стратегии под вашего провайдера через `blockcheck2` (`п. 4 -> п. 8` или `--blockcheck2`):**
  - по очереди прогоняет `blockcheck2.sh` отдельно для **YouTube** (включая обнаруженные `*.googlevideo.com`), отдельно для **Discord** (Web + CDN + вложения + подбор UDP-профиля голосовых каналов по `STUN 3478/19302`), отдельно для **CDN / сайтов** и отдельно для **Игр** (`GameFilter TCP` по EU-узлам + бинарный `--payload=unknown` + подбор `GameFilter UDP` по `:3478` и высокому порту `:8443`);
  - автоматически собирает готовую стратегию `custom (BLOCKCHECK2).bat` и проверяет **каждый домен и игровой узел отдельно (27 проверок)**;
  - использует безопасный `DESYNC_MARK=0x40000000` (во временной копии `blockcheck2.sh`, без конфликта с параллельными TProxy-демонами и без правки системных файлов);
  - поддерживает **быстрый** (`fast`, ~2 мин) и **глубокий** (`deep`, ~6–12 мин) режимы и автоматически возвращает предыдущую стратегию при отмене.

- **[ЭКСПЕРИМЕНТАЛЬНО] Пробив своего домена или IP через `blockcheck2` (`п. 4 -> п. 9` или `--blockcheck2-target`):**
  - позволяет точечно прогнать `blockcheck2.sh` по любому домену, URL с путём, IP-адресу или нестандартному порту (`:80`, `:443`, `:8080`, `:8443`, `:2053` и др.);
  - для голых IP автоматически передаёт `CURL_OPT="-k"` и проверяет стратегии без зависимости от SNI; при отсутствии результата на TLS 1.2 автоматически пробует TLS 1.3; для не-HTTP TCP-портов автоматически переключается на проверку Напрямую / Обычная / Игровая;
  - сразу после пробива позволяет в 1 клик добавить адрес в **список обхода**, в **список исключений** или повторить проверку в **глубоком режиме**.

- **Единые стандартные пути списков `zapret2` (общие с LuCI):**
  - Обход (домены): `/opt/zapret2/ipset/zapret-hosts-user.txt`
  - Исключения (домены): `/opt/zapret2/ipset/zapret-hosts-user-exclude.txt`
  - Обход (IP/CIDR): `/opt/zapret2/ipset/zapret-ip-user.txt`
  - Исключения (IP/CIDR): `/opt/zapret2/ipset/zapret-ip-user-exclude.txt`
- **Список исключений напрямую из вашего репозитория GitHub (`zapret-hosts-user-exclude.txt`):**
  - автоматически скачивается в `/opt/zapret2/ipset/zapret-hosts-user-exclude.txt` при синхронизации (`п. 1`, `п. 7 -> п. 1`, `п. 7 -> п. 2` или `z2flow --update-exclude`);
  - при недоступности GitHub используется резервный `list-exclude.txt` из архива Flowseal (если файл пуст);
  - при добавлении домена/IP через **`п. 6`** конфликты разрешаются автоматически.

- **Конструктор СВОЕЙ гибридной стратегии (`custom (HYBRID BEST).bat`, `п. 4 -> п. 2` или `--hybrid`):**
  - во время теста стратегий `z2flow` отдельно замеряет успешность и скорость (в мс) по 3 независимым направлениям: **YouTube/Google + видео**, **Discord (Web + CDN + файлы + голос UDP)** и **Сайты / CDN >16 КБ / EU-серверы**;
  - автоматически собирает единую гибридную стратегию `custom (HYBRID BEST).bat`, вырезая **лучший блок для YouTube** из первой стратегии-победителя, **лучший блок для Discord** из второй и **лучший блок для сайтов/CDN/игр** из третьей;
  - сразу проверяет собранный гибрид на всех 11 целях и сохраняет его в список стратегий (не затирается при обновлении Flowseal).
- **Умное управление своими доменами и IP без конфликтов (`п. 6`, `--add-bypass`, `--add-exclude`):**
  - поддерживает **и домены, и IP / CIDR-подсети** как для обхода, так и для исключений;
  - **авторазрешение конфликтов:** при добавлении адреса в обход он автоматически удаляется из ваших исключений (и наоборот — при добавлении в исключения автоматически удаляется из вашего обхода);
  - **приоритет над базовыми исключениями:** если вы добавили свой сайт (даже в зоне `.ru`) в список обхода, создаётся приоритетный профиль `User_Bypass`, который пробивает его несмотря на зону `ru` в `zapret-hosts-user-exclude.txt`, а точные совпадения при добавлении автоматически переносятся между списками;
  - прямо из меню **Проверки IP или домена (`--probe`)** можно в 1 клик добавить проверенный адрес в **обход** или в **исключения**.
- **Автоматическая настройка в 1 клик (`п. 1` или `--auto`):**
  - ставит/обновляет `1andrevich/zapret2-openwrt`, синхронизирует архив Flowseal за 1–2 секунды, включает `FLOWOFFLOAD=hardware` (`fw4=0/0`), включает защиту `STRIP_IP_ID_ZERO=1` и профиль YouTube `multisplit`, подбирает стратегию по 11 целям (а если ни одна готовая не выбила `11/11` — автоматически собирает гибрид из лучших блоков!).
- **Стабильная работа Google, YouTube Shorts, 4K и Smart TV (`*.googlevideo.com`):**
  - по умолчанию используется чистый `multisplit` (`multisplit:pos=1,midsld:seqovl=1` + `Youtube_Quic_Drop`, без `:ip_id=zero` и `wssize`, совместим с `FLOWOFFLOAD=hardware` и всеми устройствами); при желании доступны также `multidisorder`, `hostfakesplit` и `ws-hfs` (`п. 5 -> п. 1`).

---

## Быстрые CLI-команды (без меню)

```sh
z2flow --auto                           # Полная автонастройка в 1 команду
z2flow --fix-youtube                    # Быстрая починка YouTube и *.googlevideo.com
z2flow --fix-discord                    # Быстрая починка Discord (Web/CDN/Файлы/Голос)
z2flow --fix-both                       # Комплексная починка YouTube + Discord (оба)
z2flow --hybrid                         # Собрать и включить гибридную стратегию (из 8 лучших)
z2flow --hybrid full                    # Собрать гибридную стратегию из ВСЕХ стратегий Flowseal
z2flow --blockcheck2                    # [Эксп.] Собрать custom (BLOCKCHECK2).bat (YT+DC+CDN+Игры, тест без смены)
z2flow --blockcheck2 fast apply         # [Эксп.] Собрать и сразу активировать custom (BLOCKCHECK2).bat
z2flow --blockcheck2 deep apply         # [Эксп.] Глубокий прогон стандартных скриптов blockcheck2
z2flow --blockcheck2-target site.xyz    # [Эксп.] Пробить свой домен или IP[:port] через blockcheck2 (fast)
z2flow --blockcheck2-target 1.1.1.1:443 deep  # [Эксп.] Глубокий пробив своего IP/домена через blockcheck2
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
z2flow --help                           # Справка по всем CLI-командам
```

---

## Благодарности

- [bol-van/zapret2](https://github.com/bol-van/zapret2) — ядро `nfqws2`
- [1andrevich/zapret2-openwrt](https://github.com/1andrevich/zapret2-openwrt) — пакеты `zapret2` и `luci-app-zapret2` для OpenWrt
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — стратегии, списки, фейки и Lua-скрипты
