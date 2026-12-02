# Памятка: изолированная VM `agy-gauntlet` для Google Antigravity CLI (`agy`)

> **Развёртывание на новом Mac (Apple Silicon) с нуля:** см. пошаговую инструкцию [SETUP-NEW-MAC.md](SETUP-NEW-MAC.md) и идемпотентный скрипт [bootstrap-mac.sh](bootstrap-mac.sh). Полный справочник команд: [COMMANDS.md](COMMANDS.md).

## 1. Архитектура и иерархия каталогов

* **VM:** `agy-gauntlet` (Lima `vmType: vz`, Ubuntu 24.04 LTS ARM64, `12 vCPU / 14 GiB RAM / 120 GiB ext4`, `mounts: []` — домашний каталог Mac не монтируется).
* **Инструментарий VM:** OpenJDK 21 + OpenJDK 25 (для проектов на Gradle 9.8+), Node.js 22 LTS + Corepack, системные библиотеки Chromium для Playwright, Docker Engine (`CgroupDriver=systemd`), `gh`, `btop`, `bubblewrap`, `ripgrep`, `poppler-utils`, `tmux`.
* **Модель разрешений и защита от 60s EOF:**
  * На хостовом Mac (`./bootstrap-mac.sh`): `"toolPermission": "request-review"` + 86 доменов документации (`--host-mac`, очистка относительных путевых правил в `deny`), глобальный `~/.gemini/GEMINI.md` (лимит `<= 100` строк на вызов `write_file` / `edit_file`) и постоянный `LaunchDaemon` `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (`keepidle=25000`, `keepintvl=10000`).
  * Внутри VM (`agy-coord`, `agy-exec`): `"toolPermission": "always-proceed"`, `"agentMode": "accept-edits"`, строго абсолютные путевые правила `permissions.deny` под `agy 1.5.22` (обновляются по рабочим копиям в `generate-settings.py` и `agy-trust`; в `~/.claude/settings.json` — правила `Edit(...)` без устаревших `Write(...)` и `"DISABLE_AUTOUPDATER": "1"` в `"env"`), глобальный `~/.gemini/GEMINI.md` (`<= 100` строк на вызов), расширенный allowlist штатных утилит в `~/.claude/settings.json`, `/etc/sysctl.d/99-keepalive.conf` (`time=25`, `intvl=10`, `probes=5`), `/etc/sysctl.d/99-gauntlet.conf` (отключение немаршрутизируемого IPv6) и локальный `agy-ipv4-dns.service` (`127.0.0.1:53`, мгновенный `NODATA` на `AAAA` + `options timeout:1 attempts:2` без 4-секундных таймаутов поверх macOS TUN/VPN).
* **Контуры внутри VM** (`chmod 0700`, без `sudo`, раздельные `~/.gemini`, `~/.gradle`, `~/.config/gauntlet/host.properties`, `gnome-keyring`):
  * **`agy-coord` (координатор серий):**
    * `/home/agy-coord/projects/<repo>/coordinator` — клон основной ветки
    * `/home/agy-coord/projects/<repo>/plan/plan.md` — план серии (вне git)
    * `/home/agy-coord/projects/<repo>/plan/coordinator-prompt{,-claude,-codex,-grok}.ready.md` — готовые стартовые промпты координатора (общий `plan.md`, генерируются на лету через `agy-vm prompt`)
    * `/home/agy-coord/projects/<repo>/plan/precheck/` — задания и `.ndjson`-отчёты карточек `precheck-*`
    * `/home/agy-coord/projects/<repo>/inbox/` — входящие материалы с Mac (`.pdf`, `.docx`, `.md`, скриншоты, архивы; передаются через `agy-vm put`)
    * `/home/agy-coord/projects/<repo>/pc-*` и `verify` — временные `git worktree` карточек и проверки после мержа
  * **`agy-exec` (исполнитель шагов):**
    * `/home/agy-exec/projects/<repo>/main` — базовый чистый клон
    * `/home/agy-exec/projects/<repo>/step-<id>` — изолированные `git worktree` рабочих шагов (параллелизм задаётся динамически через `~/.config/gauntlet/host.properties`)
    * `/home/agy-exec/projects/<repo>/inbox/` — входящие файлы для сессии исполнителя (`agy-vm put --exec`)
* **Управляющий CLI на Mac:** [bin/agy-vm](bin/agy-vm) (симлинк `~/.local/bin/agy-vm`).

---

## 2. Ежедневные команды на Mac

### Управление VM и диагностика
```zsh
agy-vm start          # запустить agy-gauntlet (автоматически гасит фоновый lima 'docker', если он запущен)
agy-vm stop           # остановить agy-gauntlet
agy-vm status         # статус VM, памяти, Docker, авторизации gh/agy/claude/grok/codex и активных tmux-сессий
agy-vm stats          # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 процессов по RSS и docker stats
agy-vm top            # мониторинг CPU / RAM / дисков / процессов внутри VM в реальном времени (btop)
agy-vm pull [repo|all] # подтянуть origin (fetch --prune + pull --ff-only) в coordinator и main (по умолч. rvl-online)
```

### Мультипроектная инициализация (Gauntlet, Java 21 / 25, Node / TS / Playwright)
Одна VM `agy-gauntlet` обслуживает несколько независимых репозиториев одновременно (`rvl-online`, `medius`, `medsi-integration`, `quorum-code` и любые другие). Каждый проект хранится в своих каталогах `/home/agy-coord/projects/<repo>/` и `/home/agy-exec/projects/<repo>/`:
```zsh
agy-vm init <owner>/rvl-online           # клон в оба контура + host.properties (0600) + промпт + прогрев Gradle
agy-vm init <owner>/medius               # мультимодульный проект (подпроекты без gauntlet.gradle пропускают gauntletInfo)
agy-vm init <owner>/medsi-integration    # Java / интеграционный проект
agy-vm init <owner>/quorum-code          # проект на JDK 25 / Gradle 9.8+ + Playwright
```
Если в репозитории присутствует `gauntlet/hooks/host_sizing.py`, команда `agy-vm init` автоматически генерирует `~/.config/gauntlet/host.properties` (`--emit-properties --target-layer user --profile safe`, права `0600`) в обоих контурах (`agy-coord` и `agy-exec`). Прогрев зависимостей Gradle выполняется нефатально (`|| true`), чтобы вспомогательные модули с закрытыми корпоративными репозиториями не прерывали инициализацию.

> **Проект по умолчанию:** если в VM инициализирован **один** репозиторий, его имя можно не указывать (`agy-vm coord`, `agy-vm step s01 ...`). При работе с несколькими проектами передавайте `<repo>` аргументом (`rvl-online`, `medius`, `medsi-integration`, `quorum-code`) или задайте свой проект по умолчанию в `~/.zshrc` / `~/.config/agy-vm/config`:
> ```zsh
> export AGY_DEFAULT_OWNER="<owner>"
> export AGY_DEFAULT_REPO="rvl-online"
> ```

### Работа с координатором серии (`agy-coord`, в `tmux` + `--remote-control`)
```zsh
# 1. Скопировать готовый промпт координатора нужного проекта прямо в буфер обмена macOS (Cmd+V):
agy-vm prompt rvl-online            # для Antigravity (или: agy-vm prompt medius / medsi-integration / quorum-code)
agy-vm prompt --claude <repo>       # стартовый промпт координатора для Claude Code CLI (общий plan.md)
agy-vm prompt --codex <repo>        # стартовый промпт координатора для Codex CLI (общий plan.md)
agy-vm prompt --grok <repo>         # стартовый промпт координатора для Grok Build (общий plan.md)

# 2. Открыть или вернуться в tmux-сессию координатора (по умолчанию Gemini 4 Carbon, High):
agy-vm coord rvl-online             # Gemini 4 Carbon, High
agy-vm coord medius carbon high     # координатор для medius
agy-vm coord medsi-integration      # координатор для medsi-integration
agy-vm coord quorum-code neon xhigh # координатор для quorum-code на Gemini 4 Neon (XHigh)
```

#### Как заново открыть или вернуть старую сессию Координатора в VM (все 3 сценария)
1. **Закрыли вкладку терминала на Mac, но VM не гасили (`tmux` жив):** проверьте сессии через `agy-vm status` и вызовите координатора повторно без `-c` (`agy-vm coord [repo]`, `agy-vm claude-coord [repo]`, `agy-vm codex-coord [repo]`, `agy-vm grok-coord [repo]`).
2. **После `/exit` или перезапуска VM:**
   - последняя сессия (`-c`): `agy-vm coord [repo] -c`, `agy-vm claude-coord [repo] fable max -c`, `agy-vm codex-coord [repo] -c`, `agy-vm grok-coord [repo] -c`;
   - более старая сессия по ID (`-r <ID>`): `agy-vm coord [repo] -r <ID>`, `agy-vm claude-coord [repo] fable max -r <ID>` (или выбор из списка через `/resume` внутри открытого `claude-coord` / `codex-coord`).
3. **Перенос облачной сессии из `claude.ai/code` в VM:** `agy-vm claude-teleport [repo] [session_id|url]` (требуется OAuth-авторизация `agy-vm auth claude coord`; после переноса проверить `/model fable` и `/effort max`, в старую браузерную вкладку больше не писать; со следующего раза сессия открывается штатно через `agy-vm claude-coord [repo] fable max -c`).

### Открытие и возврат в рабочий шаг исполнителя (`agy-exec`, в `tmux` + `--remote-control`)
> **Правило пустого старта:** `agy-vm step`, `agy-vm claude-exec` и `agy-vm codex-exec` для любого репозитория **всегда** открывают чистую интерактивную сессию с пустым полем ввода (без передачи промпта аргументом CLI и без `$(cat ...)` — контуры `agy-coord` и `agy-exec` изолированы правами `0700`). Координатор выводит готовый промпт шага целиком одним блоком кода в чат — скопируйте его и вставьте вручную в открывшееся окно исполнителя.

```zsh
# Новый шаг в выбранном репозитории — штатный режим (Gemini 4 Neon, High):
agy-vm step rvl-online k17 task/k17-feature high
agy-vm step medius m04 task/m04-messaging high
agy-vm step medsi-integration s01 feat/integration high
agy-vm step quorum-code q01 feat/ui-flow xhigh      # повышенная сложность — XHigh

# Шаг на Gemini 4 Carbon (High):
agy-vm step <repo> <id> <branch> high carbon

# Мгновенный возврат в уже открытый шаг (присоединяется к живому tmux или запускает agy -c):
agy-vm step rvl-online k17 -c
agy-vm step medius m04 -c
agy-vm step <repo> <id> -r <CONVERSATION_ID>
```

### Передача файлов с Mac внутрь изолированной VM (`agy-vm put`)
Так как домашний каталог Mac не монтируется в VM (`mounts: []`), для передачи ТЗ, `.pdf`, `.docx`, `.md`, скриншотов и архивов (включая имена с пробелами и кириллицей) используется потоковая подкоманда `agy-vm put`. Она побайтово передаёт файлы через `stdin` под целевым пользователем (`sudo -u agy-coord` или `agy-exec`, права `0644`, проверка `SHA-256`, без временных файлов от чужого `uid`) в `/home/<user>/projects/<repo>/inbox/<basename>` и сразу копирует список `@/home/...` путей в буфер обмена Mac (`pbcopy`) для вставки через `Cmd+V`:

```zsh
# В контур координатора agy-coord (если 1-й аргумент — файл на Mac, берётся AGY_DEFAULT_REPO=rvl-online):
agy-vm put ~/Downloads/"ТЗ от заказчика.pdf"

# Несколько файлов и явное имя репозитория:
agy-vm put medius ~/Downloads/spec.docx ~/Desktop/"Снимок экрана 1.png"

# В контур исполнителя agy-exec (/home/agy-exec/projects/<repo>/inbox/):
agy-vm put --exec rvl-online ~/Downloads/fixture.zip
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

### Обслуживание рабочих копий, резервные Claude Code, Codex CLI, Grok Build и shell
```zsh
agy-vm auth claude [coord|exec|both] [--console]  # авторизация резервного Claude Code CLI
agy-vm auth grok [coord|exec|both] [--key]        # авторизация Grok Build (по умолч. both; grok login в ~/.grok или --key в keyring)
agy-vm auth codex [coord|exec|both] [--key]       # авторизация OpenAI Codex CLI (--device-auth или --key через stdin)
agy-vm claude-coord [repo] [model] [effort]       # сессия координатора на Claude Code (по умолч. opus, high)
agy-vm claude-teleport [repo] [session_id|url]    # перенос облачной сессии координатора из claude.ai/code в VM
agy-vm claude-exec [repo] <id> [branch] [effort]  # сессия исполнителя в step-<id> на Claude Code (по умолч. opus, high)
agy-vm codex-coord [repo] [model] [effort] [-c|-r <id>]          # координатор на Codex (gpt-6.2-astra, high; или agy-vm coord --codex ...)
agy-vm codex-exec [repo] <step> [branch] [effort] [model] [-c|-r <id>] # исполнитель на Codex (gpt-6.2-sol, high; или agy-vm step --codex ...)
agy-vm grok-coord [repo] [model] [effort] [-c|-r <id>]           # координатор на Grok Build (grok-4.7, xhigh; или agy-vm coord --grok ...)
agy-vm grok-exec [repo] <step> [branch] [effort] [model] [-c|-r <id>]  # исполнитель на Grok Build (grok-4.7, high; или agy-vm step --grok ...)
agy-vm review --<fable|opus|astra|grok> [owner/]repo <PR>        # независимое read-only ревью PR в изолированном worktree (--copy/--list/--clean)
agy-vm put [--exec] [repo] <file...>              # передать файлы с Mac в ~/projects/<repo>/inbox/ (0644) и скопировать @пути в pbcopy
agy-vm trust [repo]                               # обновить доверие путей (agy, Claude, Codex и Grok trusted_folders.toml)
agy-vm shell coord                                # интерактивный bash под agy-coord
agy-vm shell exec                                 # интерактивный bash под agy-exec
agy-vm shell admin                                # сервисный пользователь Lima (с sudo для apt / системных работ)
```

> **Примечание по Codex CLI (`~/.codex/config.toml`):** в пользовательском конфиге намеренно **не** задаются `sandbox_mode` и `[sandbox_workspace_write]` (чтобы работал проектный профиль `default_permissions = "gauntlet"` из `.codex/config.toml`), а доверие `trust_level = "trusted"` выдаётся точечно только для `coordinator`, `main` и конкретных `step-*` (временные worktree внешних read-only карточек не наследуют доверие). Команды `codex-coord` и `codex-exec` запускают `codex` и `codex resume` с флагом `--no-daemon` (убирает модальное окно `Running without the shared background server` в Codex 0.172.0).

### Быстрые клавиши `tmux` внутри сессий `coord-*` / `step-*`
* **`Ctrl+B`, затем `D`** — отсоединиться от `tmux`-сессии (сессия `agy`/`claude`/`codex` и фоновые гейты продолжают работать внутри VM).
* **`/exit` (или `Ctrl+D`)** — штатно завершить CLI и закрыть `tmux`-сессию.
