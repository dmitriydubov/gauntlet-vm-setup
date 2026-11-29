# Инструкция работы и справочник команд `agy-vm` (MacBook)

Инфраструктура развёрнута в изолированной Lima VM `agy-gauntlet` (`12 vCPU / 14 GiB RAM`, внутренний `ext4`, нулевой доступ к файлам Mac). Управляющие скрипты на Mac лежат в `~/vm-setup`, команда `agy-vm` доступна из любой папки терминала и работает с любым подключённым репозиторием (`project-a`, `project-b` и др.).

Внутри VM настроены 4 CLI-инструмента с общим кэшем Gradle, Docker (`CgroupDriver=systemd`) и профилем `host.properties`:
- **Google Antigravity CLI (`agy`)** — основной движок координатора и исполнителя;
- **Claude Code CLI (`claude 2.1.332`)** — резервный движок координатора и исполнителя;
- **OpenAI Codex CLI (`codex 0.172.0`)** — внешний read-only маршрут карточек/ревью (`:read-only` без сети) и третий резервный движок координатора/исполнителя (`--no-daemon`);
- **Grok Build CLI (`grok 1.0.92` + `bubblewrap`)** — внешний read-only маршрут карточек пред-проверки и ревью.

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
   agy-vm prompt project-b       # явный выбор проекта (аналогично с --claude или --codex)
   ```
2. Откройте сессию координатора (`Gemini 4 Carbon (High)` по умолчанию):
   ```zsh
   agy-vm coord                  # проект по умолчанию / единственный в VM
   agy-vm coord project-b        # явный выбор проекта
   ```
3. В открывшемся пустом окне вставьте промпт через `Cmd + V` и нажмите `Enter`.
   Координатор пришлёт статус хуков и разрешений и сообщит, что ждёт первую задачу.
4. Отправьте описание задачи (или номер шага плана). Координатор:
   - подготовит карточку задачи для Jira и (при `subagents.route=ask`) спросит маршрут read-only карточек (`свои`, `codex` или `grok`);
   - после вашего ответа запустит параллельные карточки пред-проверки (`precheck-*`), проверит их и выведет прямо в чат **рекомендацию модели/уровня**, **имя ветки** и **текст готового промпта для ручной пересылки в окно Исполнителя**.

**При возврате к уже идущей серии (после сна или перезагрузки Mac):**
```zsh
agy-vm coord -c                  # или: agy-vm coord project-b -c
```

---

### Шаг 3. Запустить пустую сессию Исполнителя шага и переслать промпт вручную (Окно терминала №2)

Команды запуска исполнителя (`agy-vm step`, `agy-vm claude-exec`, `agy-vm codex-exec`) **никогда не зашивают промпт при старте** — они только поднимают изолированный `git worktree` на нужной ветке и открывают **чистую интерактивную сессию с пустым полем ввода**, куда вы сами вставляете промпт из окна Координатора (или любой свой промпт для любого подключённого проекта).

Откройте соседнюю вкладку терминала Mac и запустите чистую сессию исполнителя:

```zsh
# Проект по умолчанию (или единственный проект в VM):
agy-vm step s01 task/s01-example high               # пустая сессия на Gemini 4 Neon (High)
agy-vm step s01 task/s01-example xhigh              # повышенная сложность: Neon (XHigh)
agy-vm step s01 task/s01-example high carbon        # на Gemini 4 Carbon (High)

# Конкретный проект при работе с несколькими репозиториями (указывается первым аргументом):
agy-vm step project-b m04 task/m04-example high     # пустая сессия исполнителя в репозитории project-b
```

Дальше внутри открывшегося пустого окна исполнителя:
1. Скопируйте готовый промпт шага из чата Координатора (или возьмите свой текст задачи), вставьте через `Cmd + V` и нажмите `Enter`.
2. Дождитесь черновика спецификации Gherkin от роли `specifier` — исполнитель остановится на утверждение.
3. Ответьте `да` (или `1) да 2) ...`). Исполнитель **без промежуточных остановок** закоммитит `spec:`, пройдёт TDD, `hardener` (`mutationGate`), `reviewer`, финальный `./gradlew gauntlet`, запушит ветку и откроет PR.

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

## Резервные движки (`claude`, `codex`) и внешние read-only маршруты (`codex`, `grok`)

### 1. Однократная авторизация внутри VM
```zsh
agy-vm auth claude                 # подписка Claude (OAuth; или: agy-vm auth claude both --console)
agy-vm auth codex                  # подписка ChatGPT (device-auth; или: agy-vm auth codex --key)
agy-vm auth grok                   # device-code в ~/.grok (или: agy-vm auth grok --key в gnome-keyring)
```

### 2. Переключение на резервный движок при исчерпании квоты Gemini
Все три движка используют общий файл плана `/home/agy-coord/projects/<repo>/plan/plan.md`, а исполнитель так же открывается **с пустым полем ввода** под ручную вставку промпта:
- **Claude Code CLI:**
  ```zsh
  agy-vm prompt --claude [repo]                       # скопировать промпт координатора под Claude в буфер Mac
  agy-vm claude-coord [repo]                          # пустое окно координатора (вставить промпт через Cmd+V)
  agy-vm claude-exec [repo] k17 task/k17-ex high      # пустое окно исполнителя (вставить промпт из координатора)
  agy-vm claude-exec [repo] k17 -c                    # вернуться в уже созданный worktree step-k17
  ```
- **OpenAI Codex CLI** (`--no-daemon`):
  ```zsh
  agy-vm prompt --codex [repo]                                # скопировать промпт координатора под Codex
  agy-vm codex-coord [repo]                                   # пустое окно координатора (вставить через Cmd+V)
  agy-vm codex-exec [repo] k17 task/k17-ex                    # пустое окно исполнителя на gpt-6.2-sol (high)
  agy-vm codex-exec [repo] k17 task/k17-ex xhigh gpt-6.2-astra # пустое окно исполнителя на gpt-6.2-astra (xhigh)
  agy-vm codex-exec [repo] k17 -c                             # вернуться в шаг / продолжить сессию
  ```

### 3. Экономия квоты на read-only сабагентах (`codex` или `grok`)
- Пишущие роли (`specifier`, `hardener`, основной кодер) всегда исполняются внутри активного движка (`agy`, `claude` или `codex`).
- Read-only карточки пред-проверки (`precheck-*`) и `reviewer` при `subagents.route=ask` координатор предложит отправить во внешний `codex` (`codex exec --sandbox read-only` без сети и без доверия временной копии) или `grok` (`grok --sandbox read-only` через `bwrap`).

---

## Полный справочник команд `agy-vm` на Mac

```zsh
# --- Старт / стоп / диагностика VM ---
agy-vm start                                                # запуск VM (гасит старый lima 'docker', если он запущен)
agy-vm stop                                                 # остановка VM после работы (освобождает 14 GiB RAM)
agy-vm status                                               # статус VM, RAM/диска, Docker, авторизации всех CLI и tmux
agy-vm stats                                                # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 RSS и docker stats
agy-vm top                                                  # мониторинг VM в реальном времени (btop)

# --- Подключение репозитория и доверие путей ---
agy-vm init <owner>/project-a                               # клон в оба контура + host.properties + прогрев Gradle
agy-vm init <owner>/project-b                               # подключение любого следующего проекта (сначала дать доступ PAT)
agy-vm trust [repo]                                         # обновить trustedWorkspaces (agy) и точечное доверие ~/.codex

# --- Генерация стартового промпта Координатора в буфер Mac (Cmd+V) ---
agy-vm prompt [repo]                                        # для Antigravity (по умолчанию единственный проект или AGY_DEFAULT_REPO)
agy-vm prompt --claude [repo]                               # для Claude Code CLI (на тот же общий plan.md)
agy-vm prompt --codex [repo]                                # для OpenAI Codex CLI (на тот же общий plan.md)

# --- Координатор серии (открывается пустым окном; стартовый промпт вставляется вручную) ---
agy-vm coord [repo]                                         # Gemini 4 Carbon (High)
agy-vm coord [repo] neon xhigh                              # Gemini 4 Neon (XHigh)
agy-vm coord [repo] -c                                      # продолжить последнюю беседу координатора (-r <ID> по ID)
agy-vm claude-coord [repo] [model] [effort] [-c|-r <ID>]    # Координатор в Claude Code CLI
agy-vm codex-coord [repo] [model] [effort] [-c|-r <ID>]     # Координатор в OpenAI Codex CLI

# --- Исполнитель шага (всегда открывается пустым окном; промпт шага пересылается вручную) ---
agy-vm step [repo] <step> <branch> [effort] [model]         # пустая сессия в Antigravity (по умолч. Neon High)
agy-vm step [repo] <step> -c                                # вернуться в tmux шага / продолжить беседу
agy-vm claude-exec [repo] <step> <branch> [effort] [model]  # пустая сессия в Claude Code CLI (по умолч. Opus High)
agy-vm claude-exec [repo] <step> -c                         # вернуться в worktree шага в Claude Code
agy-vm codex-exec [repo] <step> <branch> [effort] [model]   # пустая сессия в Codex CLI (по умолч. gpt-6.2-sol High)
agy-vm codex-exec [repo] <step> -c                          # вернуться в worktree шага в Codex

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
| `/agents` | Статус сабагентов (`specifier`, `hardener`, `reviewer`) |
| `/tasks` | Активные фоновые команды и их логи |
| `/hooks` | Проверить активность группы хуков `gauntlet` |
| `/config` | Проверить / переключить `Tool Permission` (`always-proceed` внутри VM) |
| `/exit` (или `Ctrl + D`) | Корректный выход с сохранением `CONVERSATION_ID` |

> [!NOTE]
> **Профилактика `Model unavailable` (`unexpected EOF` на 60s) при работе через VPN:**
> 1. Внутри VM `net.ipv4.tcp_keepalive_time=25` прописан постоянно в `/etc/sysctl.d/99-gauntlet.conf`, а на Mac `./bootstrap-mac.sh` ставит постоянный `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (`keepidle=25000`, `keepintvl=10000`). Проверить: `sysctl net.inet.tcp.keepidle net.inet.tcp.keepintvl`.
> 2. Глобальный `~/.gemini/GEMINI.md` (на Mac и в обоих контурах VM) ограничивает вызовы `write_to_file` / `replace_file_content` до 120 строк.
> 3. Не копите 200+ шагов в одной сессии без `/compact` (для исполнителя шага это выполняется само собой — каждый шаг открывается в свежей пустой сессии `agy-vm step`).
