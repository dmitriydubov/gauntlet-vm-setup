# Инструкция работы и справочник команд `agy-vm` (MacBook)

Инфраструктура развёрнута в изолированной Lima VM `agy-gauntlet` (`12 vCPU / 14 GiB RAM`, внутренний `ext4`, нулевой доступ к файлам Mac). Управляющие скрипты на Mac лежат в `~/vm-setup`, команда `agy-vm` доступна из любой папки терминала и работает с любым подключённым репозиторием (`project-a`, `project-b` и др.).

Внутри VM настроены 4 CLI-инструмента с общим кэшем Gradle, Docker (`CgroupDriver=systemd`) и профилем `host.properties`:
- **Google Antigravity CLI (`agy`)** — основной движок координатора и исполнителя шагов набора Gauntlet (`--settings <копия>.settings.json`, без `--add-dir` / `--workspace`);
- **Claude Code CLI (`claude 2.1.332`)** — второй полноправный движок координатора и исполнителя шагов набора Gauntlet;
- **OpenAI Codex CLI (`codex 0.172.0`)** — внешний read-only маршрут карточек/ревью (`:read-only` без сети); адаптер Codex в наборе заморожен ревизией `4.18.0` (`codex-coord` и `codex-exec` идут без хуков набора);
- **Grok Build CLI (`grok 1.0.97+` + `bubblewrap`)** — внешний read-only маршрут карточек пред-проверки и ревью, включая параллельный режим Турбо (`gauntlet/tools/turbo.py`; `grok-coord` и `grok-exec` идут без хуков набора).

---

## Пошаговый рабочий цикл (от старта до остановки VM)

### Шаг 1. Проверить, запустить и (после работы) остановить VM
В обычном терминале Mac (Terminal / iTerm2 / Ghostty):
```zsh
# Перед началом работы:
agy-vm status     # проверить состояние VM, авторизацию всех CLI и открытые сессии tmux
agy-vm start      # запустить VM, если она остановлена
agy-vm stats      # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 по RSS и docker stats
agy-vm top        # мониторинг CPU / RAM / процессов VM в реальном времени (btop)

# По окончании работы (сначала штатно выйти из активных окон агентов через /exit или Ctrl+D):
agy-vm stop       # корректно погасить VM и освободить 14 GiB RAM на Mac
```

> [!TIP]
> Чтобы подтянуть свежий `main` в базовых клонах проекта (например, `project-a` или `project-b`) перед стартом серии:
> ```zsh
> REPO=project-a   # имя вашего репозитория
> limactl shell agy-gauntlet sudo -iu agy-coord git -C "/home/agy-coord/projects/$REPO/coordinator" pull --ff-only
> limactl shell agy-gauntlet sudo -iu agy-exec  git -C "/home/agy-exec/projects/$REPO/main" pull --ff-only
> ```

---

### Шаг 2. Запустить сессию Координатора серии (Окно терминала №1)

**При первом старте новой серии:**
1. Скопируйте стартовый промпт координатора нужного проекта в буфер обмена Mac:
   ```zsh
   agy-vm prompt                 # если в VM один проект или задан AGY_DEFAULT_REPO
   agy-vm prompt project-b       # явный выбор проекта (аналогично с --claude)
   ```
2. Откройте сессию координатора (`Gemini 4 Carbon (High)` по умолчанию; `agy-vm coord` генерирует `/home/agy-coord/projects/<repo>/coordinator.settings.json`, до входа в `tmux` выполняет `agy_hooks.py verify`, `agy -p "/hooks"` и `agy -p "/permissions" --settings ...`, и запускает `agy` из корня `coordinator` без `--add-dir` / `--workspace`):
   ```zsh
   agy-vm coord                  # проект по умолчанию / единственный в VM
   agy-vm coord project-b        # явный выбор проекта
   ```
3. Только для `agy`: в открывшемся окне откройте `/config` и выберите в `Agent Mode` пункт `auto` (`Enter`). Координатор запускает карточки сабагентами, и в других режимах их команды вне разрешённого списка ждут вашего подтверждения, а через 60 с отклоняются. Если `auto` в списке нет — раздел [«Режим `auto` пропал после перезапуска VM»](#режим-auto-пропал-после-перезапуска-vm).
4. Вставьте промпт через `Cmd + V` и нажмите `Enter`.
   Координатор пришлёт статус хуков и разрешений и сообщит, что ждёт первую задачу.
   > **Если к задаче нужно приложить файлы с Mac (`.pdf`, `.docx`, `.md`, скриншоты, архивы, в том числе с пробелами и кириллицей):** выполните в соседнем окне Mac `agy-vm put [repo] <file...>` (или `agy-vm put --exec [repo] <file...>` для исполнителя) — файлы побайтово запишутся в `/home/<user>/projects/<repo>/inbox/<basename>` (`0644`), а готовые `@/home/...` пути автоматически скопируются в буфер обмена Mac (`Cmd + V`).
5. Отправьте описание задачи (или номер шага плана). Координатор:
   - подготовит карточку задачи для Jira и (при `subagents.route=ask`) спросит маршрут read-only карточек;
   - после вашего ответа проведёт карточки пред-проверки (`precheck-*`), проверит их и выведет прямо в чат **рекомендацию модели/уровня**, **имя ветки** и **текст готового промпта для ручной пересылки в окно Исполнителя**.

### Как заново открыть или вернуть старую сессию Координатора в VM (все 3 сценария)

1. **Закрыли вкладку терминала на Mac, но VM не гасили (`tmux` жив):**
   Проверьте живые `tmux`-сессии через `agy-vm status` и вызовите координатора повторно **без `-c`** — команда сразу переподключится к активному окну `tmux`:
   ```zsh
   agy-vm status
   agy-vm coord [repo]          # Antigravity (coord-<repo>)
   agy-vm claude-coord [repo]   # Claude Code (claude-coord-<repo>)
   ```

2. **После `/exit` или перезапуска VM (`agy-vm stop` -> `agy-vm start`):**
   - **Последняя сессия (`-c`, с автоматической передачей `--settings coordinator.settings.json` для `agy`):**
     ```zsh
     agy-vm coord [repo] -c
     agy-vm claude-coord [repo] fable max -c
     ```
   - **Более старая сессия по ID (`-r <ID>`):**
     ```zsh
     agy-vm coord [repo] -r <ID>
     agy-vm claude-coord [repo] fable max -r <ID>
     ```
     *(Либо выберите беседу из интерактивного списка через `/resume` внутри открытого `claude-coord`.)*

3. **Перенос облачной сессии из `claude.ai/code` в VM (`claude-teleport`):**
   Требуется OAuth-авторизация подписки Claude в контуре координатора (`agy-vm auth claude coord`). Команда подтянет ветки (`git fetch origin --prune`) в `/home/agy-coord/projects/<repo>/coordinator` и откроет `claude --teleport` с координаторским окружением (`GAUNTLET_GUARD=off`, `GAUNTLET_STOP_HOOK=off`, `ORG_GRADLE_PROJECT_publicRepositories=true`) в штатном `tmux` `claude-coord-<repo>` (или в отдельном `claude-tp-<repo>`, если штатный занят):
   ```zsh
   agy-vm claude-teleport                                                    # интерактивный выбор сессии (AGY_DEFAULT_REPO или единственный проект в VM)
   agy-vm claude-teleport "https://claude.ai/code/session_01MHdnEqi8zfn11XhuGP4dWX"
   agy-vm claude-teleport [repo] session_01MHdnEqi8zfn11XhuGP4dWX            # явный репозиторий и ID (session_... / cse_...)
   ```
   Внутри открывшейся сессии проверьте `/model fable` и `/effort max`, не пишите больше в старую вкладку `claude.ai/code`, а со следующего раза открывайте эту сессию через `agy-vm claude-coord [repo] fable max -c` (или `/resume`).

---

### Шаг 3. Запустить пустую сессию Исполнителя шага и переслать промпт вручную (Окно терминала №2)

В репозиториях с набором Gauntlet исполнителями шагов служат **только Claude Code (`agy-vm claude-exec`) и Antigravity (`agy-vm step`)** (`codex-exec` и `grok-exec` не имеют хуков набора, Codex заморожен ревизией `4.18.0`). Команды запуска **никогда не зашивают промпт при старте** — они поднимают изолированный `git worktree` на нужной ветке, генерируют `<вне репо>/step-<id>.settings.json` (для `agy`) и открывают **чистую интерактивную сессию с пустым полем ввода**, куда вы сами вставляете промпт из окна Координатора.

Откройте соседнюю вкладку терминала Mac и запустите чистую сессию исполнителя:

```zsh
# Проект по умолчанию (или единственный проект в VM):
agy-vm step s01 task/s01-example high               # пустая сессия на Gemini 4 Neon (High)
agy-vm step s01 task/s01-example xhigh              # повышенная сложность: Neon (XHigh)
agy-vm step s01 task/s01-example high carbon        # на Gemini 4 Carbon (High)

# Конкретный проект при работе с несколькими репозиториями (указывается первым аргументом):
agy-vm step project-b m04 task/m04-example high     # пустая сессия исполнителя в репозитории project-b

# Вернуться в шаг после /exit или перезапуска VM — полной формой: короткая (agy-vm step s01 -c) запустит с effort high
agy-vm step s01 task/s01-example xhigh gemini-4-neon -c
```

Дальше внутри открывшегося пустого окна исполнителя:
1. Только для `agy`: до вставки промпта откройте `/config` и выберите в `Agent Mode` пункт `auto` (`Enter`), проверьте отметку `auto (current)`. В `default` каждая правка файла и команда вне разрешённого списка ждут вашего подтверждения, а запрос фонового сабагента (`specifier`, `hardener`) через 60 с отклоняется (`timed out waiting for user response after 60s`). Если `auto` в списке нет, а внизу предупреждение `'auto' mode unavailable: AppArmor restricts unprivileged user namespaces`, выполните команды из раздела [«Режим `auto` пропал после перезапуска VM»](#режим-auto-пропал-после-перезапуска-vm).
2. Возьмите промпт шага из файла, который Координатор сохранил в `~/projects/<repo>/plan/precheck/step-<N>-prompt.md`: выделять длинный промпт мышью в окне Координатора не нужно. Команда на Mac кладёт файл в буфер обмена (пример — шаг 2 проекта `project-a`; если Координатор после ваших ответов выдал промпт повторно, копируйте после этого — файл перезаписан):
   ```zsh
   limactl shell --workdir / agy-gauntlet sudo -u agy-coord -H cat /home/agy-coord/projects/project-a/plan/precheck/step-2-prompt.md | LC_CTYPE=UTF-8 pbcopy
   ```
   В пустом окне исполнителя вставьте промпт первым сообщением целиком через `Cmd + V` и нажмите `Enter`. Исполнитель файлов Координатора не видит (контуры закрыты правами `0700`), поэтому без вставки он начнёт работу без промпта.
3. Дождитесь черновика спецификации Gherkin от роли `specifier` — исполнитель остановится на утверждение.
4. Ответьте `да` (или `1) да 2) ...`). Исполнитель **без промежуточных остановок** закоммитит `spec:`, пройдёт TDD, `hardener` (`mutationGate`), `reviewer`, финальный `./gradlew gauntlet`, запушит ветку и откроет PR.

---

### Шаг 4. Приёмка PR, мерж и переход к следующему шагу

1. В окне **Координатора** (Окно №1) напишите номер открытого PR — координатор проверит `gh pr checks` и комментарии внешнего ревьюера.
2. Если у внешнего ревьюера есть замечания — перешлите их вручную в окно **Исполнителя** (Окно №2), он внесёт правки и ответит в PR.
3. Когда CI зелёный и вы сами нажали **Merge** на GitHub — напишите в окно **Координатора**: «Шаг закрыт, PR смержен».
   Координатор подтянет `main`, проверит результат пост-мерж прогоном в `../verify`, обновит `plan.md` и перейдёт к следующему шагу.

---

### Шаг 5. Завершение работы и остановка VM

Когда работа на сегодня окончена:
1. В активных окнах координатора и исполнителя введите `/exit` (или нажмите `Ctrl + D`), чтобы сессии штатно сохранили историю.
2. В терминале Mac погасите виртуальную машину:
   ```zsh
   agy-vm stop
   agy-vm status     # убедиться, что статус VM: Stopped
   ```

---

## Резервный движок (`claude`) и внешние read-only маршруты (`codex`, `grok`, `agy`)

### 1. Однократная авторизация внутри VM
```zsh
agy-vm auth claude                 # подписка Claude (OAuth; или: agy-vm auth claude both --console)
agy-vm auth codex                  # подписка ChatGPT (device-auth; или: agy-vm auth codex --key)
agy-vm auth grok                   # device-code в ~/.grok (или: agy-vm auth grok --key в gnome-keyring)
```

### 2. Переключение на резервный движок при исчерпании квоты Gemini
В репозиториях с набором Gauntlet исполнителями шагов служат **только Claude Code и `agy`** (`codex-exec` и `grok-exec` снимают/не загружают хуки набора — адаптера для них в наборе нет, Codex заморожен ревизией `4.18.0`). Claude Code и `agy` используют общий файл плана `/home/agy-coord/projects/<repo>/plan/plan.md`:
- **Claude Code CLI:**
  ```zsh
  agy-vm prompt --claude [repo]                       # скопировать промпт координатора под Claude в буфер Mac
  agy-vm claude-coord [repo]                          # пустое окно координатора (вставить промпт через Cmd+V)
  agy-vm claude-teleport [repo] [session_id|url]      # перенести облачную сессию координатора из claude.ai/code в VM
  agy-vm claude-exec [repo] k17 task/k17-ex high      # пустое окно исполнителя (вставить промпт из координатора)
  agy-vm claude-exec [repo] k17 -c                    # вернуться в уже созданный worktree step-k17
  ```

### 3. Экономия квоты на read-only сабагентах (`codex`, `grok`, `agy` и режим Турбо `turbo.py`)
- Пишущие роли (`specifier`, `hardener`, основной кодер) в репозиториях с набором всегда исполняются внутри активного движка (`agy` или `claude`).
- Read-only карточки пред-проверки (`precheck-*`) и `reviewer` при `subagents.route=ask` координатор предложит отправить во внешний `codex` (`codex exec --sandbox read-only` без сети и без доверия временной копии), `grok` (`grok --sandbox read-only` через `bwrap`), `agy` (`agy -p --sandbox --settings "$SETTINGS"`, где `SETTINGS` сгенерирован через `agy_hooks.py settings --repo ../pc-*`, при `agy_hooks.py verify` = `0`, двухшаговая приёмка `agy_card_check.py` + `report_check.py`) или параллельный **режим Турбо** (`gauntlet/tools/turbo.py`, Grok Build `1.0.97+`, `subagents.turbo*`: при координаторе в `agy` в ревизии 4.17.0 — `Турбо: off`, карточки идут через `invoke_subagent` + `report_check.py --run`).

### 4. Независимое внешнее ревью PR (`Fable`, `Opus`, `Astra`, `Grok`) внутри VM
Подкоманда `agy-vm review` сама выкачивает голову PR и `merge-base` в изолированные read-only `git worktree` внутри `/home/agy-exec/reviews/<engine>-<repo>-pr<N>/{head,base}`, кладёт готовый промпт ревью в буфер обмена Mac и открывает чистую сессию без `GAUNTLET_GUARD=off` и без загрузки недоверенных хуков из ветки PR (работает и для любого `[owner/]repo` без предварительного `agy-vm init`):
```zsh
# Вкладка 1 — Fable (Claude Fable 5.2, --model fable, effort=high) или Opus (Claude Opus 5.5, --model opus, effort=high):
agy-vm review --fable <owner>/project-a 18     # в открывшемся окне: Cmd+V и Enter
agy-vm review --opus  <owner>/project-a 18     # экономный ежедневный вариант на Opus 5.5

# Вкладка 2 — Astra (Codex gpt-6.2-astra, effort=xhigh, --sandbox read-only):
agy-vm review --astra <owner>/project-a 18     # в открывшемся окне: Cmd+V и Enter

# Забрать готовые отчёты (вместе с таблицами без переносов строк TUI) прямо в буфер Mac:
agy-vm review --copy all 18                    # или отдельно: --copy fable / --copy opus / --copy astra
agy-vm review --list                           # список активных копий ревью и чистота git-дерева
agy-vm review --clean                          # очистить ~/reviews и git worktree после мержа
```

---

## Полный справочник команд `agy-vm` на Mac

```zsh
# --- Старт / стоп / диагностика VM ---
agy-vm start                                                # запуск VM (гасит старый lima 'docker', если он запущен)
agy-vm stop                                                 # остановка VM после работы (освобождает 14 GiB RAM)
agy-vm status                                               # статус VM, RAM/диска, Docker, авторизации всех CLI и tmux
agy-vm stats                                                # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 RSS и docker stats
agy-vm top                                                  # мониторинг VM в реальном времени (btop)

# --- Подключение репозитория, обновление и доверие путей ---
agy-vm init <owner>/project-a                               # клон в оба контура + host.properties + <копия>.settings.json + прогрев Gradle
agy-vm init <owner>/project-b                               # подключение любого следующего проекта (сначала дать доступ PAT)
agy-vm pull [repo|all]                                      # fetch --prune + pull --ff-only в coordinator и main (или all)
agy-vm trust [repo]                                         # обновить доверие путей и сгенерировать <копия>.settings.json вне репо

# --- Передача файлов с Mac внутрь изолированной VM (в ~/projects/<repo>/inbox/ + @пути в pbcopy) ---
agy-vm put <file...>                                        # в agy-coord (AGY_DEFAULT_REPO или единственный проект в VM) + @/home/... в pbcopy
agy-vm put <repo> <file...>                                 # в /home/agy-coord/projects/<repo>/inbox/ + @/home/... в pbcopy
agy-vm put --exec [repo] <file...>                          # в контур исполнителя /home/agy-exec/projects/<repo>/inbox/

# --- Генерация стартового промпта Координатора в буфер Mac (Cmd+V) ---
agy-vm prompt [repo]                                        # для Antigravity (по умолчанию единственный проект или AGY_DEFAULT_REPO)
agy-vm prompt --claude [repo]                               # для Claude Code CLI (на тот же общий plan.md)
agy-vm prompt --codex [repo]                                # для OpenAI Codex CLI (без хуков набора; Codex заморожен 4.18.0)
agy-vm prompt --grok [repo]                                 # для Grok Build CLI (без хуков набора)

# --- Координатор серии (открывается пустым окном; стартовый промпт вставляется вручную) ---
agy-vm coord [repo]                                         # Gemini 4 Carbon (High, --settings coordinator.settings.json, без --add-dir)
agy-vm coord [repo] neon xhigh                              # Gemini 4 Neon (XHigh, --settings coordinator.settings.json)
agy-vm coord [repo] -c                                      # продолжить последнюю беседу координатора (-r <ID> по ID, с --settings)
agy-vm claude-coord [repo] [model] [effort] [-c|-r <ID>]    # Координатор в Claude Code CLI
agy-vm claude-teleport [repo] [session_id|url]              # Перенести облачную сессию координатора из claude.ai/code в VM
agy-vm codex-coord [repo] [model] [effort] [-c|-r <ID>]     # Codex в coordinator (без хуков набора; заморожен 4.18.0)
agy-vm grok-coord [repo] [model] [effort] [-c|-r <ID>]      # Grok Build в coordinator (без хуков набора)

# --- Исполнитель шага (в репозиториях с набором — только step и claude-exec) ---
agy-vm step [repo] <step> <branch> [effort] [model]         # пустая сессия в Antigravity (--settings step-<id>.settings.json)
agy-vm step [repo] <step> -c                                # вернуться в tmux шага / продолжить беседу (с --settings; effort high)
agy-vm step [repo] <step> <branch> xhigh gemini-4-neon -c   # то же с сохранением XHigh
agy-vm claude-exec [repo] <step> <branch> [effort] [model]  # пустая сессия в Claude Code CLI (по умолч. Opus High)
agy-vm claude-exec [repo] <step> -c                         # вернуться в worktree шага в Claude Code
agy-vm codex-exec [repo] <step> <branch> [effort] [model]   # Codex в step-<id> (без хуков набора; заморожен 4.18.0)
agy-vm codex-exec [repo] <step> -c                          # вернуться в worktree шага в Codex (без хуков набора)
agy-vm grok-exec [repo] <step> <branch> [effort] [model]    # Grok Build в step-<id> (без хуков набора)
agy-vm grok-exec [repo] <step> -c                           # вернуться в worktree шага в Grok Build (без хуков набора)

# --- Независимое внешнее ревью PR (изолированные head + merge-base в ~/reviews, read-only) ---
agy-vm review --fable [owner/]repo <PR> [effort] [model] [-c] # Claude Fable 5.2 (--model fable, effort=high)
agy-vm review --opus  [owner/]repo <PR> [effort] [model] [-c] # Claude Opus 5.5  (--model opus, effort=high)
agy-vm review --astra [owner/]repo <PR> [effort] [model] [-c] # Codex gpt-6.2-astra (effort=xhigh, --sandbox read-only)
agy-vm review --grok  [owner/]repo <PR> [effort] [model] [-c] # Grok 4.7 XHigh (--sandbox read-only)
agy-vm review --copy  <fable|opus|astra|grok|all> [PR]        # вытащить чистый Markdown отчёта из JSONL в pbcopy
agy-vm review --list                                          # проверить активные копии ревью и чистота git-дерева
agy-vm review --clean                                         # удалить временные копии ~/reviews и worktree

# --- Авторизация сервисов и движков внутри VM ---
agy-vm auth coord                                           # переавторизовать gh и agy у agy-coord
agy-vm auth exec                                            # переавторизовать gh и agy у agy-exec
agy-vm auth claude [coord|exec|both] [--console]            # авторизовать Claude Code CLI
agy-vm auth codex [coord|exec|both] [--key]                 # авторизовать OpenAI Codex CLI (--device-auth или API key)
agy-vm auth grok [coord|exec] [--key]                       # авторизовать Grok Build CLI (grok login или XAI_API_KEY)

# --- Прямой вход в оболочку VM ---
agy-vm shell coord                                          # интерактивный bash под agy-coord
agy-vm shell exec                                           # интерактивный bash под agy-exec
agy-vm shell admin                                          # сервисный пользователь Lima (с sudo)
```

---

## Управление внутри `agy` и защита от сетевых обрывов

| Команда в `agy` | Назначение |
| :--- | :--- |
| `/effort xhigh` / `/effort high` | Переключить глубину рассуждений на лету |
| `/usage` | Остаток 5-часовой и недельной квоты (`Gemini` и `Claude/GPT`) |
| `/compact` | Сжать историю длинной беседы (после сжатия агент перечитывает `gauntlet/CLAUDE.md`) |
| `/agents` | Статус сабагентов (6 самостоятельных read-only агентов: 5 карточек и `reviewer`; `specifier` и `hardener` вызываются как сабагенты) |
| `/tasks` | Активные фоновые команды и их логи |
| `/hooks` | Проверить активность группы хуков `gauntlet` |
| `/config` | `Agent Mode` = `auto` в начале каждой сессии `agy` — координатора и шага (нет пункта — раздел [«Режим `auto` пропал после перезапуска VM»](#режим-auto-пропал-после-перезапуска-vm)); `Tool Permission` (`always-proceed` внутри VM) |
| `/exit` (или `Ctrl + D`) | Корректный выход с сохранением `CONVERSATION_ID` |

> [!NOTE]
> **Обрывы связи с моделью (`Model unavailable`, `unexpected EOF`) и переносимость на другой Mac:**
> 1. **Правило записи частями (`~/.gemini/GEMINI.md` на Mac и у `agy-coord` / `agy-exec`):** во всех сессиях `agy` один вызов `write_file` / `edit_file` (и `write_to_file` / `replace_file_content` в IDE/SDK) — не больше 60 строк и 6 КБ, после обрыва на записи — не больше 30 строк и 3 КБ. Предел в КБ нужен для русского Markdown: 60 строк с таблицами весят около 10 КБ.
> 2. **Параллелизм строго через `host.properties`, а не `~/.gradle/gradle.properties`:** ключи `gauntlet.gherkinShards` и `gauntlet.pitThreads` удаляются из `~/.gradle/gradle.properties` (иначе при переносе на компьютер с другим объёмом RAM они перебьют авторасчёт и вызовут OOM). Профиль вычисляется автоматически через `gauntlet/hooks/host_sizing.py` в `~/.config/gauntlet/host.properties`.
> 3. **TCP keepalive (25 с)** прописан внутри VM (`/etc/sysctl.d/99-keepalive.conf`, `probes=5`) и на Mac (`/Library/LaunchDaemons/com.local.tcpkeepalive.plist`, применяется сам после каждой перезагрузки). От обрывов `agy` он не защищает: `agy` написан на Go, а Go задаёт keepalive на каждом своём сокете сам (по умолчанию 15 с), поэтому системные значения на него не действуют. Пробы keepalive к тому же не несут данных: прокси или VPN-клиент в режиме TUN отвечает на них сам и свой счётчик простоя не сбрасывает.
> 4. **Передача многострочных скриптов в VM:** в установочных скриптах многострочный Python/Bash подаётся только через `stdin` (`sudo -u <user> -H python3 - <<'EOF'`), без `sudo -iu <user> python3 -c '...'`.
> 5. **Порог автосжатия — 80 % окна (`AGY_CLI_AUTO_COMPACT_OVERRIDE="80%"` в `~/.agy_env`).** Окно Gemini 4 Carbon — около 1 млн токенов, при 80 % agy сжимает беседу около 840 тыс. Каждое сжатие теряет подробности беседы, и агент заново перечитывает `gauntlet/CLAUDE.md` и план; обрывы `Model unavailable` от размера беседы не зависят (п. 6). С 2026-12-03 по 2026-12-04 порог стоял на 25 % (сжатие около 260 тыс.) — от обрывов это не спасло. Текущий размер и порог показывает `/context`. Порог читается при старте `agy` из окружения сессии tmux, а не из `~/.agy_env` напрямую: уже запущенный tmux-сервер пользователя хранит значение со своего старта. Поэтому после правки `~/.agy_env` обновите и его — `tmux set-environment -g AGY_CLI_AUTO_COMPACT_OVERRIDE 80%` под `agy-coord` и `agy-exec` (новые серверы берут значение из `update-environment` в `~/.tmux.conf`), — затем перезапустите сессию с `-c` (`agy-vm coord <repo> carbon high -c`): беседа продолжится. Проверка — `/context`: «Auto-compact at … (overridden by AGY_CLI_AUTO_COMPACT_OVERRIDE=80%)».
> 6. **`network issue` / `Model unavailable` — обрыв соединения на пути до модели**, а не перегрузка, не квота и не размер беседы: пока модель думает над ответом или готовит крупный вызов инструмента, поток молчит, и прокси или VPN на пути закрывают молчащее соединение. `agy` повторяет запрос сам: если работа пошла дальше, ничего делать не нужно. Проверка и меры — раздел [«Обрывы `Model unavailable`: проверка пути до модели»](#обрывы-model-unavailable-проверка-пути-до-модели).

### Обрывы `Model unavailable`: проверка пути до модели

Признак: в окне `agy` — `Model unavailable, retrying in Ns (attempt k/9)`, после исчерпания повторов — `There was a network issue connecting to the server`, и ход останавливается.

Причина — обрыв соединения на пути до модели. Пока модель думает над ответом или готовит один крупный вызов инструмента, поток молчит, а прокси и VPN на пути закрывают молчащие соединения. Из 29 повторов в логах `agy` владельца за 2–4 декабря 2026 года ни один не был `503` или `429`: 20 обрывов случились до первого байта ответа (`Post …: EOF`), 9 — в паузе внутри ответа (`unexpected EOF`). Серии обрывов шли по 30-секундному такту: он совпал с периодической пробой VPN-клиента, а на серверах VPN стояли короткие таймауты простоя.

На Mac:
```zsh
# 1. Строки повторов, причина — в скобках:
#    EOF, unexpected EOF — обрыв на пути; 503, No capacity — перегрузка модели; 429, RESOURCE_EXHAUSTED — квота
grep -hE 'attempt [0-9]+ failed|executor error' ~/.gemini/antigravity-cli/log/*.log | tail -n 30

# 2. Такт: одинаковое второе число в серии обрывов — периодическая проверка на пути
#    (LC_ALL=C нужен на русской локали macOS, иначе дробная часть пропадает)
grep -hE 'attempt [0-9]+ failed' ~/.gemini/antigravity-cli/log/*.log | LC_ALL=C awk '{split($2,t,":"); printf "%s  %.2f\n", $2, (t[1]*3600+t[2]*60+t[3])%30}' | tail -n 30

# 3. Через что идёт трафик модели: utunN — VPN-клиент в режиме TUN, его имя покажет вторая команда
route -n get daily-cloudcode-pa.googleapis.com | grep -E 'gateway|interface'
scutil --nc list | grep -i connected
```

Трафик VM выходит в сеть через Mac, поэтому эта проверка действует и для сессий в VM.

Что исправить на стороне VPN (названия — по Xray; у других клиентов ищите те же настройки):
- выключить переподключение клиента по периодической пробе: неудачная проба пересоздаёт туннель и рвёт все открытые соединения разом;
- `policy.levels.0.connIdle` — не меньше 600 с: столько поток может молчать, пока модель отвечает (по умолчанию в коде Xray — 300 с);
- для XHTTP поверх HTTP/2 — `xmux.hKeepAlivePeriod` 20 с у той стороны, которая открывает соединение (клиент и промежуточные узлы); при 0 Xray отправляет PING только после 45 с тишины;
- `sockopt.tcpUserTimeout` больше `tcpKeepAliveIdle` + 2 × `tcpKeepAliveInterval`, иначе одна потерянная проба keepalive может разорвать туннель.

Если регион позволяет, хост модели `daily-cloudcode-pa.googleapis.com` можно пустить мимо VPN.

Пока путь не исправлен: если сессия встала на записи файла, нажмите `Esc` и напишите `Связь с моделью оборвалась. Продолжай с места остановки; файлы пиши частями — не больше 30 строк и 3 КБ за вызов.` Если подряд идут `Post …: EOF`, модель дольше окна думает над первым ответом: дробление записи не поможет, помогает свежая сессия на шаг. `/compact` — только если `/context` показывает большую беседу.

### Режим `auto` пропал после перезапуска VM

Признак: в `/config` в `Agent Mode` нет пункта `auto`, внизу предупреждение `Warning: 'auto' mode unavailable: AppArmor restricts unprivileged user namespaces (kernel.apparmor_restrict_unprivileged_userns = 1 …)`. Сессия остаётся в `default`: правки файлов и команды вне разрешённого списка ждут подтверждения, запросы фоновых сабагентов через 60 с отклоняются. `agy-vm start` и `agy-vm status` предупреждают об этом строкой `[!] kernel.apparmor_restrict_unprivileged_userns = 1`.

Причина: Lima при каждом старте VM выполняет блок `provision` из копии конфига, сохранённой при создании VM (`~/.lima/agy-gauntlet/lima.yaml`). Строка `kernel.apparmor_restrict_unprivileged_userns = 0` появилась в `agy-gauntlet.lima.yaml` 2 декабря 2026 года. У VM, созданной раньше, старт переписывает `/etc/sysctl.d/99-agy.conf` без неё, и значение возвращается к `1`.

На Mac:
```zsh
# 1. Проверить: 1 — режим auto недоступен, 0 — доступен
limactl shell --workdir / agy-gauntlet sysctl kernel.apparmor_restrict_unprivileged_userns

# 2. Включить сейчас
limactl shell --workdir / agy-gauntlet sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0

# 3. Сохранить на следующие перезапуски VM: этот файл Lima не переписывает
limactl shell --workdir / agy-gauntlet sudo sh -c 'echo "kernel.apparmor_restrict_unprivileged_userns = 0" > /etc/sysctl.d/99-zz-userns.conf'

# 4. Узнать причину у своей VM: 0 — копия конфига старая, без строки userns
grep -c apparmor_restrict ~/.lima/agy-gauntlet/lima.yaml
```

Затем в каждом открытом окне `agy` — и координатора, и шага — нажмите `Esc`, откройте `/config` и выберите в `Agent Mode` пункт `auto`. После команды 2 пункт появляется сразу, перезапускать `agy` не нужно.

---

## Мониторинг ресурсов VM и быстрое копирование Markdown-отчётов

```zsh
# Живой TUI-мониторинг ядер, RAM, диска и процессов внутри VM (выход — q):
agy-vm top

# Разовый снимок (нагрузка Mac VZ + CPU/PSI/RAM + топ-15 по RSS + живые Testcontainers):
agy-vm stats

# Скопировать длинный отчёт/таблицу из VM в буфер обмена Mac без переноса строк терминала:
# (сначала попросить агента сохранить текст в /tmp/report.md)
limactl shell agy-gauntlet cat /tmp/report.md | pbcopy
```

### Текст окна сессии в файл на Mac

`fn` + выделение мышью копирует только видимый экран: историю окна хранит tmux внутри VM (`history-limit 50000`), терминал Mac её не видит. Вся история окна выгружается в файл одной командой, её можно открыть в TextEdit или переслать целиком:

```zsh
# Окно координатора agy проекта project-a:
limactl shell --workdir / agy-gauntlet sudo -u agy-coord -H tmux capture-pane -p -J -S - -t coord-project-a > ~/Downloads/coord-project-a.txt
open -e ~/Downloads/coord-project-a.txt

# Окно исполнителя Claude Code шага s01 проекта project-a:
limactl shell --workdir / agy-gauntlet sudo -u agy-exec -H tmux capture-pane -p -J -S - -t claude-step-project-a-s01 > ~/Downloads/claude-step-project-a-s01.txt
```

| Окно | Пользователь | Сессия tmux |
| :--- | :--- | :--- |
| Координатор `agy` / Claude Code / Codex / Grok | `agy-coord` | `coord-<repo>` / `claude-coord-<repo>` / `codex-coord-<repo>` / `grok-coord-<repo>` |
| Исполнитель `agy` / Claude Code / Codex / Grok | `agy-exec` | `step-<repo>-<id>` / `claude-step-<repo>-<id>` / `codex-step-<repo>-<id>` / `grok-step-<repo>-<id>` |

`-S -` — с начала истории, `-J` — склеить строки, перенесённые по ширине окна. Для окон `agy` выгрузка содержит всю беседу; для окон Claude Code — только последний экран: Claude Code перерисовывает окно, и история tmux не копится. Полная беседа Claude Code лежит в журнале сессии внутри VM: `~/.claude/projects/<каталог копии>/<id сессии>.jsonl` пользователя `agy-coord` или `agy-exec`. Список открытых сессий: `limactl shell --workdir / agy-gauntlet sudo -u agy-coord -H tmux ls` (и то же с `agy-exec`). В шапке окна `agy` стоят адрес аккаунта и ссылка удалённого управления (`/remote-control`) — выгрузку не публикуйте как есть.
