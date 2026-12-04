# Памятка: изолированная VM `agy-gauntlet` для Google Antigravity CLI (`agy`)

> **Развёртывание на новом Mac (Apple Silicon) с нуля:** см. пошаговую инструкцию [SETUP-NEW-MAC.md](SETUP-NEW-MAC.md) и идемпотентный скрипт [bootstrap-mac.sh](bootstrap-mac.sh). Полный справочник команд: [COMMANDS.md](COMMANDS.md).

## 1. Архитектура и иерархия каталогов

* **VM:** `agy-gauntlet` (Lima `vmType: vz`, Ubuntu 24.04 LTS ARM64, `12 vCPU / 14 GiB RAM / 120 GiB ext4`, `mounts: []` — домашний каталог Mac не монтируется).
* **Инструментарий VM:** OpenJDK 21 + OpenJDK 25 (для проектов на Gradle 9.8+), Node.js 22 LTS + Corepack, системные библиотеки Chromium для Playwright, Docker Engine (`CgroupDriver=systemd`), `gh`, `btop`, `bubblewrap`, `ripgrep`, `poppler-utils`, `tmux`.
* **Модель разрешений и запись частями:**
  * На хостовом Mac (`./bootstrap-mac.sh`): `"toolPermission": "request-review"` + 86 доменов документации (`--host-mac`, удаление относительных путевых правил из `permissions.deny`), глобальный `~/.gemini/GEMINI.md` (не больше 60 строк и 6 КБ на вызов `write_file` / `edit_file`) и постоянный `LaunchDaemon` `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (`keepidle=25000`, `keepintvl=10000`; от обрывов `agy` не защищает — [COMMANDS.md](COMMANDS.md#обрывы-model-unavailable-проверка-пути-до-модели)).
  * Внутри VM (`agy-coord`, `agy-exec`): в пользовательском `~/.gemini/antigravity-cli/settings.json` хранятся только домашние абсолютные правила (`<HOME>/...`) и `command(...)` без относительных путей, а для каждой рабочей копии (`coordinator`, `main`, `step-<id>`, `pc-*`) вне репозитория генерируется `/home/<user>/projects/<repo>/<копия>.settings.json` (`0600`) командой `python3 -I gauntlet/adapters/antigravity/agy_hooks.py settings --repo <копия>` и передаётся через `--settings <файл>` во все запуски `agy` (включая `-c`, `-r`, `--conversation` и `/permissions`; решение 2.11). В `~/.claude/settings.json` — правила `Edit(...)` и `"DISABLE_AUTOUPDATER": "1"`, глобальный `~/.gemini/GEMINI.md` — не больше 60 строк и 6 КБ на вызов, `/etc/sysctl.d/99-keepalive.conf` (`time=25`, `intvl=10`, `probes=5`), `/etc/sysctl.d/99-gauntlet.conf` и локальный `agy-ipv4-dns.service` (`127.0.0.1:53`).
* **Контуры внутри VM** (`chmod 0700`, без `sudo`, раздельные `~/.gemini`, `~/.gradle`, `~/.config/gauntlet/host.properties`, `gnome-keyring`):
  * **`agy-coord` (координатор серий):**
    * `/home/agy-coord/projects/<repo>/coordinator` — клон основной ветки (`agy-vm coord` запускает `agy` из его корня **без** `--add-dir` и `--workspace`, иначе в `agy 1.5.22` не загружается `.agents/hooks.json`, и до старта `tmux` автоматически выполняет `agy_hooks.py verify`, `agy -p "/hooks"` и `agy -p "/permissions" --settings coordinator.settings.json`; решение 2.15)
    * `/home/agy-coord/projects/<repo>/coordinator.settings.json` и `pc-*.settings.json` — по-копийные файлы разрешений `agy` (вне git, `0600`)
    * `/home/agy-coord/projects/<repo>/plan/plan.md` — план серии (вне git; `preflight-coord.txt` — журнал стартовых `/hooks` и `/permissions`)
    * `/home/agy-coord/projects/<repo>/plan/coordinator-prompt{,-claude,-codex,-grok}.ready.md` — готовые стартовые промпты координатора (источник правил — файлы набора, без дублирующих зашитых блоков)
    * `/home/agy-coord/projects/<repo>/plan/precheck/` — задания и отчёты карточек `precheck-*`
    * `/home/agy-coord/projects/<repo>/inbox/` — входящие материалы с Mac (`.pdf`, `.docx`, `.md`, скриншоты, архивы; передаются через `agy-vm put`)
    * `/home/agy-coord/projects/<repo>/pc-*` и `verify` — временные `git worktree` карточек и проверки после мержа
  * **`agy-exec` (исполнитель шагов):**
    * `/home/agy-exec/projects/<repo>/main` — базовый чистый клон (`main.settings.json`)
    * `/home/agy-exec/projects/<repo>/step-<id>` — изолированные `git worktree` рабочих шагов + `/home/agy-exec/projects/<repo>/step-<id>.settings.json` (`0600`, `--settings` во всех запусках `agy`)
    * `/home/agy-exec/projects/<repo>/inbox/` — входящие файлы для сессии исполнителя (`agy-vm put --exec`)
* **Управляющий CLI на Mac:** [bin/agy-vm](bin/agy-vm) (симлинк `~/.local/bin/agy-vm`).

---

## 2. Ежедневные команды на Mac

### Управление VM и диагностика
```zsh
agy-vm start          # запустить agy-gauntlet (автоматически гасит фоновый lima 'docker', если он запущен)
agy-vm stop           # остановить agy-gauntlet
agy-vm status         # статус VM, памяти, Docker, авторизации gh/agy/claude/grok/codex и активных tmux-сессий; [!], если режим agy auto недоступен
agy-vm stats          # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 процессов по RSS и docker stats
agy-vm top            # мониторинг CPU / RAM / дисков / процессов внутри VM в реальном времени (btop)
agy-vm pull [repo|all] # подтянуть origin (fetch --prune + pull --ff-only) в coordinator и main (по умолч. AGY_DEFAULT_REPO или единственный проект в VM)
```

### Мультипроектная инициализация (Gauntlet, Java 21 / 25, Node / TS / Playwright)
Одна VM `agy-gauntlet` обслуживает несколько независимых репозиториев одновременно (например, `quorum-code` и любые другие). Каждый проект хранится в своих каталогах `/home/agy-coord/projects/<repo>/` и `/home/agy-exec/projects/<repo>/`:
```zsh
agy-vm init <owner>/<repo>               # клон в оба контура + host.properties (0600) + промпт + прогрев Gradle
agy-vm init <owner>/quorum-code          # пример: проект на JDK 25 / Gradle 9.8+ + Playwright
```
Если в репозитории присутствует `gauntlet/hooks/host_sizing.py`, команда `agy-vm init` автоматически генерирует `~/.config/gauntlet/host.properties` (`--emit-properties --target-layer user --profile safe`, права `0600`) в обоих контурах (`agy-coord` и `agy-exec`). Прогрев зависимостей Gradle выполняется нефатально (`|| true`), чтобы вспомогательные модули с закрытыми корпоративными репозиториями не прерывали инициализацию. В мультимодульном проекте подпроекты без `gauntlet.gradle` пропускают `gauntletInfo`.

> **Проект по умолчанию:** если в VM инициализирован **один** репозиторий, его имя можно не указывать (`agy-vm coord`, `agy-vm step s01 ...`). При работе с несколькими проектами передавайте `<repo>` аргументом (например, `quorum-code`) или задайте свой проект по умолчанию в `~/.zshrc` / `~/.config/agy-vm/config`:
> ```zsh
> export AGY_DEFAULT_OWNER="<owner>"
> export AGY_DEFAULT_REPO="quorum-code"
> ```

### Работа с координатором серии (`agy-coord`, в `tmux` + `--remote-control`)
```zsh
# 1. Скопировать готовый промпт координатора нужного проекта прямо в буфер обмена macOS (Cmd+V):
agy-vm prompt quorum-code           # для Antigravity
agy-vm prompt --claude <repo>       # стартовый промпт координатора для Claude Code CLI (общий plan.md)
agy-vm prompt --codex <repo>        # стартовый промпт координатора для Codex CLI (общий plan.md)
agy-vm prompt --grok <repo>         # стартовый промпт координатора для Grok Build (общий plan.md)

# 2. Открыть или вернуться в tmux-сессию координатора (по умолчанию Gemini 4 Carbon, High):
agy-vm coord quorum-code                    # Gemini 4 Carbon, High
agy-vm coord quorum-code neon xhigh         # Gemini 4 Neon, XHigh
agy-vm claude-coord quorum-code fable max   # координатор в Claude Code CLI
```

#### Как заново открыть или вернуть старую сессию Координатора в VM (все 3 сценария)
1. **Закрыли вкладку терминала на Mac, но VM не гасили (`tmux` жив):** проверьте сессии через `agy-vm status` и вызовите координатора повторно без `-c` (`agy-vm coord [repo]`, `agy-vm claude-coord [repo]`, `agy-vm codex-coord [repo]`, `agy-vm grok-coord [repo]`).
2. **После `/exit` или перезапуска VM:**
   - последняя сессия (`-c`): `agy-vm coord [repo] -c`, `agy-vm claude-coord [repo] fable max -c`, `agy-vm codex-coord [repo] -c`, `agy-vm grok-coord [repo] -c`;
   - более старая сессия по ID (`-r <ID>`): `agy-vm coord [repo] -r <ID>`, `agy-vm claude-coord [repo] fable max -r <ID>` (или выбор из списка через `/resume` внутри открытого `claude-coord` / `codex-coord`).
3. **Перенос облачной сессии из `claude.ai/code` в VM:** `agy-vm claude-teleport [repo] [session_id|url]` (требуется OAuth-авторизация `agy-vm auth claude coord`; после переноса проверить `/model fable` и `/effort max`, в старую браузерную вкладку больше не писать; со следующего раза сессия открывается штатно через `agy-vm claude-coord [repo] fable max -c`).

### Открытие и возврат в рабочий шаг исполнителя (`agy-exec`, в `tmux` + `--remote-control`)
> **Исполнители набора Gauntlet и правило пустого старта:** в репозиториях с набором Gauntlet исполнителями шага служат **только Claude Code (`agy-vm claude-exec`) и Antigravity (`agy-vm step`)** — для `codex-exec` и `grok-exec` адаптера в наборе нет (это сессии без хуков `guard` и `Stop`; Codex заморожен ревизией `4.18.0`). Команды запуска всегда открывают чистую интерактивную сессию с пустым полем ввода без передачи промпта аргументом CLI и без `$(cat ...)` (контуры `agy-coord` и `agy-exec` изолированы правами `0700`); для `agy-vm step` автоматически генерируется `/home/agy-exec/projects/<repo>/step-<id>.settings.json` и передаётся `--settings` во все вызовы `agy`, включая `-c`, `-r` и `--conversation`.

```zsh
# Новый шаг — штатный режим (Gemini 4 Neon, High):
agy-vm step quorum-code q01 feat/ui-flow high
agy-vm step quorum-code q02 feat/ui-search xhigh                    # повышенная сложность — XHigh

# Шаг на Gemini 4 Carbon (High):
agy-vm step <repo> <id> <branch> high carbon

# Вернуться в шаг после /exit или перезапуска VM — полной формой: короткая (agy-vm step quorum-code q02 -c) запустит с effort high
agy-vm step quorum-code q02 feat/ui-search xhigh gemini-4-neon -c
```
В окнах `agy` — и координатора, и шага — до вставки промпта откройте `/config` и выберите в `Agent Mode` пункт `auto`. Если его нет в списке, см. [COMMANDS.md, «Режим `auto` пропал после перезапуска VM»](COMMANDS.md#режим-auto-пропал-после-перезапуска-vm).

### Передача файлов с Mac внутрь изолированной VM (`agy-vm put`)
Так как домашний каталог Mac не монтируется в VM (`mounts: []`), для передачи ТЗ, `.pdf`, `.docx`, `.md`, скриншотов и архивов (включая имена с пробелами и кириллицей) используется потоковая подкоманда `agy-vm put`. Она побайтово передаёт файлы через `stdin` под целевым пользователем (`sudo -u agy-coord` или `agy-exec`, права `0644`, проверка `SHA-256`, без временных файлов от чужого `uid`) в `/home/<user>/projects/<repo>/inbox/<basename>` и сразу копирует список `@/home/...` путей в буфер обмена Mac (`pbcopy`) для вставки через `Cmd+V`:

```zsh
# В контур координатора agy-coord (если 1-й аргумент — файл на Mac, проект — AGY_DEFAULT_REPO или единственный в VM):
agy-vm put ~/Downloads/"ТЗ от заказчика.pdf"

# Несколько файлов и явное имя репозитория:
agy-vm put quorum-code ~/Downloads/spec.docx ~/Desktop/"Снимок экрана 1.png"

# В контур исполнителя agy-exec (/home/agy-exec/projects/<repo>/inbox/):
agy-vm put --exec quorum-code ~/Downloads/fixture.zip
```

### Независимое внешнее ревью PR из VM (`agy-vm review`)
Подкоманда `agy-vm review` (реализована в [bin/agy-vm-review](bin/agy-vm-review)) выкачивает голову PR и `merge-base` в изолированные read-only `git worktree` внутри `/home/agy-exec/reviews/<engine>-<repo>-pr<N>/{head,base}`, копирует готовый промпт ревью в буфер обмена Mac и открывает чистую read-only сессию (работает для любого `[owner/]repo` даже без предварительного `agy-vm init`). Если в доверенной базе `../base` есть `gauntlet/hooks/stop_gate.py`, промпт автоматически включает механические проверки Gauntlet `4.17.0` (`--diff-digest`, `prose_check.py`, `symbol_map.py`, `docs_registry.py`, `report_check.py --reviewer`) строго из `../base`, не запуская скрипты проверяемой ветки:

```zsh
# Запустить независимое ревью PR (в открывшемся окне: Cmd+V -> Enter):
agy-vm review --fable [owner/]repo <PR> [effort] [model]   # Claude Fable 5.2 (по умолч. fable, high)
agy-vm review --opus  [owner/]repo <PR> [effort] [model]   # Claude Opus 5.5  (по умолч. opus, high)
agy-vm review --astra [owner/]repo <PR> [effort] [model]   # Codex CLI        (по умолч. gpt-6.2-astra, xhigh, read-only)
agy-vm review --grok  [owner/]repo <PR> [effort] [model]   # Grok CLI         (по умолч. grok-4.7, xhigh, read-only)

# Продолжить существующую сессию ревью (без повторного fetch/сброса контекста):
agy-vm review --fable [owner/]repo <PR> -c
agy-vm review --astra [owner/]repo <PR> -c
agy-vm review --grok  [owner/]repo <PR> -c

# Скопировать полный Markdown-отчёт ревью (с таблицами без переносов TUI) в буфер обмена Mac:
agy-vm review --copy <fable|opus|astra|grok|all> [PR]

# Просмотр и очистка временных копий ревью в VM:
agy-vm review --list       # список каталогов в ~/reviews, SHA и чистота дерева
agy-vm review --clean      # удалить ~/reviews и выполнить git worktree prune
```

### Обслуживание рабочих копий, резервный Claude Code, внешние CLI и shell
```zsh
agy-vm auth claude [coord|exec|both] [--console]  # авторизация резервного Claude Code CLI
agy-vm auth grok [coord|exec|both] [--key]        # авторизация Grok Build (по умолч. both; grok login в ~/.grok или --key в keyring)
agy-vm auth codex [coord|exec|both] [--key]       # авторизация OpenAI Codex CLI (--device-auth или --key через stdin)
agy-vm claude-coord [repo] [model] [effort]       # сессия координатора на Claude Code (по умолч. opus, high)
agy-vm claude-teleport [repo] [session_id|url]    # перенос облачной сессии координатора из claude.ai/code в VM
agy-vm claude-exec [repo] <id> [branch] [effort]  # сессия исполнителя в step-<id> на Claude Code (по умолч. opus, high)
agy-vm codex-coord [repo] [model] [effort] [-c|-r <id>]          # Codex в coordinator (без хуков набора; заморожен 4.18.0)
agy-vm codex-exec [repo] <step> [branch] [effort] [model] [-c|-r <id>] # Codex в step-<id> (без хуков набора; не для Gauntlet-шагов)
agy-vm grok-coord [repo] [model] [effort] [-c|-r <id>]           # Grok Build в coordinator (без хуков набора)
agy-vm grok-exec [repo] <step> [branch] [effort] [model] [-c|-r <id>]  # Grok Build в step-<id> (без хуков набора; не для Gauntlet-шагов)
agy-vm review --<fable|opus|astra|grok> [owner/]repo <PR>        # независимое read-only ревью PR в изолированном worktree (--copy/--list/--clean)
agy-vm put [--exec] [repo] <file...>              # передать файлы с Mac в ~/projects/<repo>/inbox/ (0644) и скопировать @пути в pbcopy
agy-vm trust [repo]                               # обновить доверие путей и сгенерировать <копия>.settings.json вне репо
agy-vm shell coord                                # интерактивный bash под agy-coord
agy-vm shell exec                                 # интерактивный bash под agy-exec
agy-vm shell admin                                # сервисный пользователь Lima (с sudo для apt / системных работ)
```

> **Примечание по Codex и Grok Build в репозиториях с набором Gauntlet:** в репозиториях с набором исполнителями служат **только Claude Code и `agy`**. Команды `grok-exec` и `codex-exec` (а также `grok-coord` / `codex-coord`) запускаются без адаптера и хуков набора (`guard` и `Stop`); адаптер Codex заморожен ревизией `4.18.0`. В контуре Gauntlet `4.17.0` `codex` и `grok` применяются как внешние read-only маршруты карточек/ревью (`subagents.route`, `turbo.py`, `agy-vm review`).

### Быстрые клавиши `tmux` внутри сессий `coord-*` / `step-*`
* **`Ctrl+B`, затем `D`** — отсоединиться от `tmux`-сессии (сессия `agy`/`claude`/`codex` и фоновые гейты продолжают работать внутри VM).
* **`/exit` (или `Ctrl+D`)** — штатно завершить CLI и закрыть `tmux`-сессию.
