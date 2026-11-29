# Памятка: изолированная VM `agy-gauntlet` для Google Antigravity CLI (`agy`)

> **Развёртывание на новом Mac (Apple Silicon) с нуля:** см. пошаговую инструкцию [SETUP-NEW-MAC.md](SETUP-NEW-MAC.md) и идемпотентный скрипт [bootstrap-mac.sh](bootstrap-mac.sh). Полный справочник команд: [COMMANDS.md](COMMANDS.md).

## 1. Архитектура и иерархия каталогов

* **VM:** `agy-gauntlet` (Lima `vmType: vz`, Ubuntu 24.04 LTS ARM64, `12 vCPU / 14 GiB RAM / 120 GiB ext4`, `mounts: []` — домашний каталог Mac не монтируется).
* **Модель разрешений и защита от 60s EOF:**
  * На хостовом Mac (`./bootstrap-mac.sh`): `"toolPermission": "request-review"` + 86 доменов документации (`--host-mac`), глобальный `~/.gemini/GEMINI.md` (лимит `<= 120` строк на вызов `write_to_file` / `replace_file_content`) и постоянный `LaunchDaemon` `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (`keepidle=25000`, `keepintvl=10000`).
  * Внутри VM (`agy-coord`, `agy-exec`): `"toolPermission": "always-proceed"`, `"agentMode": "accept-edits"`, полный список `permissions.deny` (защита набора `gauntlet/` и деструктивных `git`/`gh`), глобальный `~/.gemini/GEMINI.md` (`<= 120` строк на вызов), расширенный allowlist штатных утилит в `~/.claude/settings.json` и `/etc/sysctl.d/99-gauntlet.conf` (TCP keepalive 25s/10s).
* **Контуры внутри VM** (`chmod 0700`, без `sudo`, раздельные `~/.gemini`, `~/.gradle`, `~/.config/gauntlet/host.properties`, `gnome-keyring`):
  * **`agy-coord` (координатор серий):**
    * `/home/agy-coord/projects/<repo>/coordinator` — клон основной ветки
    * `/home/agy-coord/projects/<repo>/plan/plan.md` — план серии (вне git)
    * `/home/agy-coord/projects/<repo>/plan/coordinator-prompt{,-claude,-codex}.ready.md` — готовые стартовые промпты координатора (общий `plan.md`, генерируются на лету через `agy-vm prompt`)
    * `/home/agy-coord/projects/<repo>/plan/precheck/` — задания и `.ndjson`-отчёты карточек `precheck-*`
    * `/home/agy-coord/projects/<repo>/pc-*` и `verify` — временные `git worktree` карточек и проверки после мержа
  * **`agy-exec` (исполнитель шагов):**
    * `/home/agy-exec/projects/<repo>/main` — базовый чистый клон
    * `/home/agy-exec/projects/<repo>/step-<id>` — изолированные `git worktree` рабочих шагов (параллелизм задаётся динамически через `~/.config/gauntlet/host.properties`)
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
```

### Инициализация нового проекта (Gauntlet или обычного Java / Node / TS)
```zsh
agy-vm init <owner>/project-a                # клон в оба контура + host.properties (0600) + промпт координатора + прогрев Gradle
agy-vm init <owner>/project-b                # второй и последующие проекты (работают параллельно в своих каталогах)
```
Если в репозитории присутствует `gauntlet/hooks/host_sizing.py`, команда `agy-vm init` автоматически генерирует `~/.config/gauntlet/host.properties` (`--emit-properties --target-layer user --profile safe`, права `0600`) в обоих контурах (`agy-coord` и `agy-exec`).

> **Проект по умолчанию:** если в VM инициализирован **один** репозиторий, его имя можно не указывать (`agy-vm coord`, `agy-vm step s01 ...`). Если проектов несколько, передавайте `<repo>` первым аргументом или задайте свой проект по умолчанию в `~/.zshrc` / `~/.config/agy-vm/config`:
> ```zsh
> export AGY_DEFAULT_OWNER="<owner>"
> export AGY_DEFAULT_REPO="project-a"
> ```

### Работа с координатором серии (`agy-coord`, в `tmux` + `--remote-control`)
```zsh
# 1. Скопировать готовый промпт координатора из VM прямо в буфер обмена macOS (Cmd+V):
agy-vm prompt [repo]                # для Antigravity (например: agy-vm prompt project-a)
agy-vm prompt --claude [repo]       # стартовый промпт координатора для Claude Code CLI (общий plan.md)
agy-vm prompt --codex [repo]        # стартовый промпт координатора для Codex CLI (общий plan.md)

# 2. Открыть или вернуться в tmux-сессию координатора (по умолчанию Gemini 4 Carbon, High):
agy-vm coord [repo]                 # Gemini 4 Carbon, High (например: agy-vm coord project-a)
agy-vm coord neon xhigh             # проект по умолчанию на Gemini 4 Neon (XHigh)
agy-vm coord project-b carbon high  # явный выбор проекта, модели и effort

# Возобновление беседы после перезагрузки VM (если tmux-сессия была закрыта):
agy-vm coord [repo] -c              # последняя беседа
agy-vm coord [repo] -r <CONV_ID>    # конкретная беседа по ID
```

### Открытие и возврат в рабочий шаг исполнителя (`agy-exec`, в `tmux` + `--remote-control`)
> **Правило пустого старта:** `agy-vm step`, `agy-vm claude-exec` и `agy-vm codex-exec` для любого репозитория **всегда** открывают чистую интерактивную сессию с пустым полем ввода (без передачи промпта аргументом CLI и без `$(cat ...)` — контуры `agy-coord` и `agy-exec` изолированы правами `0700`). Координатор выводит готовый промпт шага целиком одним блоком кода в чат — скопируйте его и вставьте вручную в открывшееся окно исполнителя.

```zsh
# Новый шаг в проекте по умолчанию (или единственном проекте VM) — Gemini 4 Neon (High):
agy-vm step s01 task/s01-feature high

# Новый шаг повышенной сложности (транзакции, блокировки, брокер, конкурентность — XHigh):
agy-vm step s01 task/s01-feature xhigh

# Новый шаг на Gemini 4 Carbon (High):
agy-vm step s01 task/s01-feature high carbon

# Новый шаг в конкретном репозитории (при работе с несколькими проектами):
agy-vm step project-b m01 feat/initial-impl high

# Мгновенный возврат в уже открытый шаг (присоединяется к живому tmux или запускает agy -c):
agy-vm step s01 -c
agy-vm step project-b m01 -c
agy-vm step s01 -r <CONVERSATION_ID>
```

### Обслуживание рабочих копий, резервные Claude Code, Codex CLI, Grok и shell
```zsh
agy-vm auth claude [coord|exec|both] [--console]  # авторизация резервного Claude Code CLI
agy-vm auth grok [coord|exec|both] [--key]        # авторизация Grok Build (grok login в ~/.grok или --key в keyring)
agy-vm auth codex [coord|exec|both] [--key]       # авторизация OpenAI Codex CLI (--device-auth или --key через stdin)
agy-vm claude-coord [repo] [model] [effort]       # сессия координатора на Claude Code (по умолч. opus, high)
agy-vm claude-exec [repo] <id> [branch] [effort]  # сессия исполнителя в step-<id> на Claude Code (по умолч. opus, high)
agy-vm codex-coord [repo] [model] [effort] [-c|-r <id>]          # координатор на Codex (gpt-6.2-astra, high; или agy-vm coord --codex ...)
agy-vm codex-exec [repo] <step> [branch] [effort] [model] [-c|-r <id>] # исполнитель на Codex (gpt-6.2-sol, high; или agy-vm step --codex ...)
agy-vm review --<fable|opus|astra|grok> [owner/]repo <PR>        # независимое read-only ревью PR в изолированном worktree (--copy/--list/--clean)
agy-vm trust [repo]                               # обновить trustedWorkspaces (agy) и точечное доверие в ~/.codex/config.toml
agy-vm shell coord                                # интерактивный bash под agy-coord
agy-vm shell exec                                 # интерактивный bash под agy-exec
agy-vm shell admin                                # сервисный пользователь Lima (с sudo для apt / системных работ)
```

> **Примечание по Codex CLI (`~/.codex/config.toml`):** в пользовательском конфиге намеренно **не** задаются `sandbox_mode` и `[sandbox_workspace_write]` (чтобы работал проектный профиль `default_permissions = "gauntlet"` из `.codex/config.toml`), а доверие `trust_level = "trusted"` выдаётся точечно только для `coordinator`, `main` и конкретных `step-*` (временные worktree внешних read-only карточек не наследуют доверие). Команды `codex-coord` и `codex-exec` запускают `codex` и `codex resume` с флагом `--no-daemon` (убирает модальное окно `Running without the shared background server` в Codex 0.172.0).

### Быстрые клавиши `tmux` внутри сессий `coord-*` / `step-*`
* **`Ctrl+B`, затем `D`** — отсоединиться от `tmux`-сессии (сессия `agy`/`claude`/`codex` и фоновые гейты продолжают работать внутри VM).
* **`/exit` (или `Ctrl+D`)** — штатно завершить CLI и закрыть `tmux`-сессию.
