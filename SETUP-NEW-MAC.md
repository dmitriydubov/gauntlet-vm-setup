# Развёртывание изолированной VM `agy-gauntlet` с нуля на новом Mac (Apple Silicon)

Эта инструкция позволяет за 10–15 минут поднять воспроизводимое окружение для работы с Google Antigravity CLI (`agy`), Claude Code CLI (`claude`), OpenAI Codex CLI (`codex`) и Grok Build CLI (`grok`) по методу Gauntlet на любом новом Mac с процессором Apple Silicon (`arm64`).

---

## 0. Предпосылки на новом Mac

Установите базовые инструменты на хостовой macOS:

```zsh
# 1. Xcode Command Line Tools (git, python3 и т.д.)
xcode-select --install

# 2. Homebrew (если ещё не установлен)
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

# 3. Lima >= 2.0 (виртуализация Apple Virtualization.framework — vmType: vz)
brew install lima
limactl --version

# 4. (Опционально) Antigravity CLI на самом Mac
curl -fsSL https://antigravity.google/cli/install.sh | bash

# 5. Добавить ~/.local/bin в PATH (если ещё не добавлено)
grep -q '\.local/bin' ~/.zshrc 2>/dev/null || echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```

---

## 1. Клонирование репозитория `vm-setup`

```zsh
git clone https://github.com/dmitriydubov/gauntlet-vm-setup.git ~/vm-setup
cd ~/vm-setup
```

> Каталог `~/vm-setup` не хранит токенов, ключей и секретов — всё чувствительное хранится только внутри изолированной VM в `gnome-keyring` и файлах `0600` раздельных пользователей `agy-coord` / `agy-exec`.

---

## 2. Подбор `cpus` / `memory` в `agy-gauntlet.lima.yaml` под RAM вашего Mac

Перед первым запуском `./bootstrap-mac.sh` отредактируйте `cpus`, `memory` и при необходимости `disk` в [`agy-gauntlet.lima.yaml`](agy-gauntlet.lima.yaml) под объём оперативной памяти вашего Mac:

| RAM на Mac | Рекомендуемый `cpus` | Рекомендуемый `memory` | `disk` | Ожидаемый профиль `host.properties` (`safe`) |
| :--- | :---: | :---: | :---: | :--- |
| **16 GiB** | `6` – `8` | `"8GiB"` (или `"10GiB"`, если закрыты тяжёлые IDE/браузер) | `"100GiB"` | `gherkin.shards=1–2`, `pit.threads=4–6` |
| **24 GiB** *(по умолчанию)* | `10` – `12` | `"14GiB"` | `"120GiB"` | `gherkin.shards=3`, `pit.threads=8–10` |
| **36+ GiB** (36 / 48 / 64 GiB) | `12` – `14` | `"20GiB"` – `"24GiB"` | `"150GiB"` | `gherkin.shards=4`, `pit.threads=10–12` |

> [!TIP]
> **Автоматический подбор параллелизма Gauntlet:** вручную угадывать число шардов не нужно. При каждом `agy-vm init <owner/repo>`, если в репозитории есть `gauntlet/hooks/host_sizing.py`, скрипт автоматически пересчитает безопасные значения под фактические CPU и RAM вашей VM и запишет `~/.config/gauntlet/host.properties` (`--emit-properties --target-layer user --profile safe`, права `0600`) в обоих контурах (`agy-coord` и `agy-exec`).
>
> Если вы поменяете `cpus` / `memory` в уже существующей VM (`limactl edit agy-gauntlet`), просто перезапустите VM (`agy-vm stop && agy-vm start`) и повторите `agy-vm init <owner>/<repo>` — `host.properties` обновится автоматически.

---

## 3. Автоматическая настройка Mac и провижининг VM

Запустите идемпотентный скрипт bootstrap из корня репозитория:

```zsh
cd ~/vm-setup
./bootstrap-mac.sh
```

Скрипт безопасно (и повторно запускаемо без разрушения существующей VM) выполнит:
1. Проверит наличие `limactl`, `python3` и `agy` на Mac.
2. Настроит хостовый Mac:
   - `~/.gemini/antigravity-cli/settings.json` через `scripts/generate-settings.py --host-mac` (`.bak`-копия `0600`, `"toolPermission": "request-review"`, 86 доменов документации, удаление любых относительных путевых правил из `deny`);
   - глобальный `~/.gemini/GEMINI.md` с правилом записи частями (не больше 60 строк и 6 КБ за один вызов `write_file` / `edit_file`, крупный файл — каркас и дописывание в тех же пределах).
3. Установит постоянный `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (`net.inet.tcp.keepidle=25000`, `net.inet.tcp.keepintvl=10000`) и сразу применит параметры через `sysctl` (флаг `--skip-keepalive` позволяет пропустить этот шаг).
4. Создаст симлинк `~/vm-setup/bin/agy-vm -> ~/.local/bin/agy-vm`.
5. Создаст и запустит VM `agy-gauntlet` из `agy-gauntlet.lima.yaml` (`mounts: []`, `hostLoopback: false`, `forwardAgent: false` — полная изоляция от диска и сети Mac).
6. Передаст скрипты провижининга в `/usr/local/share/agy-setup` внутри VM и выполнит:
   - `provision-system.sh`: `sysctl` (включая TCP keepalive, `inotify` и отключение немаршрутизируемого IPv6 в `99-gauntlet.conf`), приоритет IPv4 в `/etc/gai.conf`, локальный `agy-ipv4-dns.service` + `options timeout:1 attempts:2` (убирает 4-секундные задержки `AAAA` поверх macOS TUN/VPN), OpenJDK 21 + 25, Node.js 22 LTS + Corepack, Docker Engine (`CgroupDriver=systemd`), `gh`, `btop`, `bubblewrap`, `ripgrep`, `poppler-utils`, `tmux`, `gnome-keyring`, `@xai-official/grok`, `@openai/codex`, изолированных пользователей без `sudo` (`agy-coord`, `agy-exec`, `chmod 0700`) и утилиты `/usr/local/bin/agy-{unlock-keyring,trust,as,card-check}`;
   - `preload-images.sh`: предзагрузка Docker-образов Testcontainers (`postgres`, `rabbitmq`, `ryuk`, `minio`) + проверка `docker pause/unpause` и запуска RabbitMQ на ARM64;
   - `setup-user.sh coord` и `setup-user.sh exec`: установка нативных `agy` и `claude`, очистка `~/.gradle/gradle.properties` от жёстко зашитых `gauntlet.gherkinShards` / `gauntlet.pitThreads`, генерация пользовательского `~/.gemini/antigravity-cli/settings.json` только с домашними абсолютными правилами (`<HOME>/...`) и `command(...)` без относительных путей (по-копийные `<REPO>/...` правила генерируются вне репо через `agy_hooks.py settings --repo <копия>` и передаются с `--settings`), `"DISABLE_AUTOUPDATER": "1"` и `Edit(...)` в `~/.claude/settings.json`, и запись глобального `~/.gemini/GEMINI.md` (не больше 60 строк и 6 КБ за вызов) в обоих контурах.

> Если нужно обновить только настройки хостового Mac и симлинк без провижининга VM:
> ```zsh
> ./bootstrap-mac.sh --host-only
> ```

---

## 4. Создание Fine-grained GitHub PAT

Для авторизации `gh` внутри VM создайте **Fine-grained personal access token** на GitHub (`Settings -> Developer settings -> Personal access tokens -> Fine-grained tokens -> Generate new token`):

* **Token name:** например, `agy-gauntlet-vm`
* **Expiration:** 30–90 дней (рекомендуется регулярная ротация)
* **Resource owner:** ваш аккаунт GitHub или организация (`<owner>`)
* **Repository access:** **Only select repositories** — выберите только нужные рабочие репозитории (например, `project-a`, `project-b`)
* **Repository permissions:**

| Право (Repository permission) | Уровень доступа | Зачем нужно |
| :--- | :---: | :--- |
| **Contents** | **Read and write** | `git clone/fetch/push`, создание веток для шагов |
| **Pull requests** | **Read and write** | `gh pr create`, `gh pr view`, `gh pr comment` |
| **Actions** | **Read-only** | `gh run list`, `gh run view`, `gh pr checks` |
| **Commit statuses** | **Read-only** | Чтение статусов CI-проверок на PR |
| **Metadata** | **Read-only** *(обязательно)* | Базовый доступ к API репозитория |

> [!WARNING]
> **НЕ выдавайте** права `Administration`, `Workflows` (Read and write), `Environments`, `Secrets`, `Variables` или `Delete repositories`. Запрет на `gh pr merge` и переписывание истории дополнительно закреплён на уровне `permissions.deny` внутри VM, но принцип минимальных прав в PAT остаётся обязательным слоем защиты.

---

## 5. Ручная авторизация внутри VM

После завершения `./bootstrap-mac.sh` выполните интерактивный вход (токен PAT и OAuth-сессии сохранятся раздельно в `gnome-keyring` / домашних каталогах `agy-coord` и `agy-exec`):

```zsh
# 1. Обязательно: GitHub CLI (Fine-grained PAT -> HTTPS) + Antigravity CLI (OAuth)
agy-vm auth coord
agy-vm auth exec

# 2. Опционально: резервные движки и внешние read-only маршруты сабагентов
agy-vm auth claude                 # Claude Code CLI (подписка OAuth; или: agy-vm auth claude both --console)
agy-vm auth codex                  # OpenAI Codex CLI (--device-auth; или: agy-vm auth codex --key)
agy-vm auth grok                   # Grok Build CLI (grok login; или: agy-vm auth grok --key в keyring)

# 3. Проверить состояние VM, Docker, памяти и всех авторизаций
agy-vm status
```

---

## 6. Обрывы связи с моделью: запись частями и TCP keepalive

Пока модель думает над ответом или готовит один крупный вызов инструмента, поток к ней молчит, а прокси и VPN на пути закрывают молчащие соединения (`Model unavailable` / `unexpected EOF`). Причину ищут и устраняют на стороне сети — [COMMANDS.md, «Обрывы `Model unavailable`: проверка пути до модели»](COMMANDS.md#обрывы-model-unavailable-проверка-пути-до-модели). Скрипты `./bootstrap-mac.sh` и `scripts/setup-user.sh` дополнительно настраивают правило записи частями и TCP keepalive:

### 6.1. Глобальное правило `~/.gemini/GEMINI.md` (Mac + оба контура VM)
На хостовом Mac (`./bootstrap-mac.sh`) и внутри VM у `agy-coord` / `agy-exec` (`scripts/setup-user.sh`) записывается `~/.gemini/GEMINI.md` (права `0600`): один вызов `write_file` / `edit_file` (и `write_to_file` / `replace_file_content` в IDE/SDK) — не больше 60 строк и 6 КБ, крупный файл — каркас и дописывание в тех же пределах, после обрыва на записи — до 30 строк и 3 КБ. Правило сокращает самое долгое молчание внутри ответа — генерацию крупного вызова, — но не ожидание первого ответа модели.

### 6.2. TCP keepalive (VM + macOS `LaunchDaemon`)
Системный keepalive на `agy` не действует: Go задаёт keepalive на каждом своём сокете сам (по умолчанию 15 с). Пробы keepalive не несут данных, поэтому прокси или VPN-клиент в режиме TUN отвечает на них сам и свой счётчик простоя не сбрасывает. Настройка оставлена для программ, которые включают keepalive без своих значений.

1. **Внутри VM** параметры прописаны постоянно в `/etc/sysctl.d/99-keepalive.conf`:
   ```ini
   net.ipv4.tcp_keepalive_time = 25
   net.ipv4.tcp_keepalive_intvl = 10
   net.ipv4.tcp_keepalive_probes = 5
   ```
2. **На самом Mac (хост)** `./bootstrap-mac.sh` автоматически устанавливает постоянный `/Library/LaunchDaemons/com.local.tcpkeepalive.plist` (переживает перезагрузки macOS) и сразу применяет значения через `sysctl`. Если нужно проверить или поставить вручную:
   ```zsh
   # Проверка текущих значений (ожидается 25000 и 10000):
   sysctl net.inet.tcp.keepidle net.inet.tcp.keepintvl

   # Разовое ручное применение:
   sudo sysctl -w net.inet.tcp.keepidle=25000 net.inet.tcp.keepintvl=10000

   # Ручная установка LaunchDaemon (если запускали ./bootstrap-mac.sh --skip-keepalive):
   sudo tee /Library/LaunchDaemons/com.local.tcpkeepalive.plist >/dev/null <<'EOF'
   <?xml version="1.0" encoding="UTF-8"?>
   <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
   <plist version="1.0">
   <dict>
     <key>Label</key>
     <string>com.local.tcpkeepalive</string>
     <key>ProgramArguments</key>
     <array>
       <string>/usr/sbin/sysctl</string>
       <string>-w</string>
       <string>net.inet.tcp.keepidle=25000</string>
       <string>net.inet.tcp.keepintvl=10000</string>
     </array>
     <key>RunAtLoad</key>
     <true/>
   </dict>
   </plist>
   EOF
   sudo chown root:wheel /Library/LaunchDaemons/com.local.tcpkeepalive.plist
   sudo chmod 0644 /Library/LaunchDaemons/com.local.tcpkeepalive.plist
   sudo launchctl bootstrap system /Library/LaunchDaemons/com.local.tcpkeepalive.plist
   ```

---

## 7. Подключение проектов и мульти-проектный цикл (`project-a` и `project-b`)

Одна VM `agy-gauntlet` обслуживает сразу несколько независимых репозиториев. Каждый проект получает собственные каталоги `/home/agy-coord/projects/<repo>/` и `/home/agy-exec/projects/<repo>/`, отдельные `plan/plan.md` и раздельные `tmux`-сессии.

### Шаг 7.1. Инициализация репозиториев

```zsh
# Первый проект:
agy-vm init <owner>/project-a

# Второй проект (предварительно добавьте его в Fine-grained PAT):
agy-vm init <owner>/project-b
```

Если в VM подключён только **один** репозиторий, имя `<repo>` в командах `agy-vm prompt` / `coord` / `step` можно опускать. При работе с несколькими проектами либо передавайте `<repo>` первым аргументом, либо задайте проект по умолчанию локально (вне git) в `~/.zshrc` или `~/.config/agy-vm/config`:

```zsh
export AGY_DEFAULT_OWNER="<owner>"
export AGY_DEFAULT_REPO="project-a"
```

Для каждого репозитория `agy-vm init` автоматически:
- клонирует проект в `agy-coord` (`coordinator`) и `agy-exec` (`main`);
- прописывает доверие в `agy`, `claude`, `~/.codex/config.toml` и `~/.grok/trusted_folders.toml` и генерирует вне репозитория `<копия>.settings.json` (`0600`) через `agy_hooks.py settings --repo <копия>` (`agy-trust`);
- при наличии `gauntlet/hooks/host_sizing.py` генерирует `~/.config/gauntlet/host.properties` (`0600`) в обоих контурах;
- прогоняет `agy_hooks.py verify` (или `selftest`), `agy -p '/hooks'` и `agy -p '/permissions' --settings <файл>`, а затем прогревает кэш зависимостей Gradle;
- формирует стартовые промпты координатора (источник правил — файлы набора, без зашитых дублирующих блоков).

### Шаг 7.2. Мульти-проектный цикл с пустым окном исполнителя

> [!IMPORTANT]
> **Исполнители набора Gauntlet и правило пустого старта:**
> - В репозиториях с набором Gauntlet исполнителями шагов служат **только Claude Code (`agy-vm claude-exec`) и Antigravity (`agy-vm step`)**; `codex-exec` и `grok-exec` идут без хуков набора (`guard` и `Stop`), адаптер Codex заморожен ревизией `4.18.0`.
> - Контуры `agy-coord` (где хранятся `plan/plan.md` и `plan/precheck/step-<N>-prompt.md`) и `agy-exec` изолированы правами ОС (`chmod 0700`): исполнитель физически не имеет доступа к файлам координатора.
> - Команды запуска исполнителя **всегда** открывают чистую интерактивную сессию с пустым полем ввода — передача промпта аргументом CLI (включая `-p`, `--prompt`, `$(cat ...)` или позиционный текст) заблокирована; для `agy` во все вызовы (включая `-c`, `-r`, `--conversation`) передаётся `--settings <вне репо>/<копия>.settings.json`, а `agy-vm coord` запускается без `--add-dir` / `--workspace`.
> - Координатор по правилу `agy-vm prompt` выводит готовый промпт шага **целиком одним блоком кода прямо в чат**. Владелец копирует этот блок и вручную вставляет (`Cmd+V` -> `Enter`) в открывшееся пустое окно исполнителя.

#### Пример 1: работа над `project-a`
```zsh
# Вкладка 1 — Координатор project-a:
agy-vm prompt project-a                 # скопировать стартовый промпт координатора в буфер Mac
agy-vm coord project-a                  # проверит verify + /hooks + /permissions --settings и откроет coord-project-a
# (альтернатива на Claude Code: agy-vm prompt --claude project-a && agy-vm claude-coord project-a)

# Вкладка 2 — Исполнитель шага project-a (открывается ПУСТЫМ, затем Cmd+V промпта из чата координатора):
agy-vm step project-a s01 task/s01-example high
# (или на Claude Code: agy-vm claude-exec project-a s01 task/s01-example high)

# Возврат в уже созданный шаг (с автоматическим --settings step-s01.settings.json):
agy-vm step project-a s01 -c
```

#### Пример 2: параллельная работа над `project-b`
```zsh
# Вкладка 3 — Координатор project-b:
agy-vm prompt project-b                 # скопировать стартовый промпт координатора project-b в буфер Mac
agy-vm coord project-b                  # открыть tmux-сессию coord-project-b (Cmd+V -> Enter)
# (альтернатива на Claude Code: agy-vm prompt --claude project-b && agy-vm claude-coord project-b)

# Вкладка 4 — Исполнитель шага project-b (открывается ПУСТЫМ, затем Cmd+V промпта из чата координатора):
agy-vm step project-b m01 feat/m01-example high
# (или на Claude Code: agy-vm claude-exec project-b m01 feat/m01-example high)

# Возврат в уже созданный шаг project-b:
agy-vm step project-b m01 -c
```

---

## 8. Ежедневное управление и обновление

```zsh
agy-vm start          # запустить VM (гасит фоновый lima 'docker', если он запущен)
agy-vm status         # статус VM, памяти, Docker, авторизаций и активных tmux-сессий
agy-vm stats          # снимок CPU/RAM (Mac + VM), PSI, free -h, топ-15 процессов по RSS и docker stats
agy-vm top            # мониторинг CPU / RAM / дисков / процессов VM в реальном времени (btop)
agy-vm stop           # остановить VM после работы и вернуть RAM хостовому Mac
agy-vm put [--exec] [repo] <file...> # передать файлы с Mac в ~/projects/<repo>/inbox/ (0644) + @пути в pbcopy
agy-vm trust [repo]   # пересобрать trustedWorkspaces, <копия>.settings.json и точечное доверие ~/.codex/config.toml
```

Если вы обновили репозиторий `~/vm-setup` (`git pull`), повторно прогоните `./bootstrap-mac.sh` — он идемпотентно обновит настройки Mac, скрипты внутри VM и конфиги обоих пользователей, не удаляя клонированные проекты, историю сессий и сохранённые авторизации.
