# Инструменты проекта

Каталог организован по назначению. Команды запускаются из корня репозитория; каждый исполняемый скрипт самостоятельно определяет корень проекта, поэтому смена текущего каталога не требуется.

## Структура

```text
scripts/
├── application/       # сборка, установка зависимостей, запуск и проверка приложения
├── ci/                # CI/release supply-chain policy и SBOM
├── engineering/       # инструменты управления разработкой и инженерными реестрами
└── tests/
    ├── application/   # тесты поведения app-скриптов
    ├── ci/            # тесты CI/release policy
    └── engineering/   # регрессионные тесты project/PEMS
```

### `application/` — жизненный цикл приложения

- `install-deps.sh` — устанавливает системные development-зависимости и Rust toolchain, закреплённый в `rust-toolchain.toml`; не меняет глобальный toolchain пользователя.
- `build.sh` — выполняет обычную `cargo build --release --workspace`. Если `Cargo.lock` отсутствует, Cargo сам разрешает зависимости и создаёт его.
- `run.sh` — запускает собранный GUI или передаёт аргументы приложению (`--validate`, `--service` и другие).
- `verify.sh` — сначала выполняет обычную сборку, чтобы Cargo создал lockfile при необходимости, затем запускает rustfmt, Clippy, unit tests и release build с зафиксированным в этом запуске графом зависимостей.

Обычный запуск:

```bash
./scripts/application/install-deps.sh
./scripts/application/build.sh
./scripts/application/run.sh
```

Проверка алгоритма без GUI:

```bash
./scripts/application/run.sh --validate
./scripts/application/run.sh --validate --validation-width 1920 --validation-height 1080
```

Полная проверка Rust-кода:

```bash
./scripts/application/verify.sh
```

### `ci/` — CI/CD и цепочка поставки

- `supply-chain.sh check` — статически проверяет GitHub Actions permissions, закрепление actions по SHA, порядок dependency resolution и обязательные security/release gates.
- `sbom.sh` + `sbom.jq` — формируют SPDX SBOM по Cargo metadata. Перед запуском должен существовать `Cargo.lock`, созданный обычной Cargo-командой.

CI/release сначала выполняют обычный `cargo build --workspace`. На чистом checkout Cargo создаёт lockfile из workspace manifests и настроек Cargo; последующие проверки в рамках того же job используют `--locked`, чтобы не менять уже разрешённый граф зависимостей.

### `engineering/` — управление разработкой

- `project.sh` — цели, план, задачи, зависимости, история и контекст работ.
- `pems.sh` — требования, риски, findings, controls, decisions, changes, incidents, audits, evidence и dependency workflow.
- `policy.sh` — конфигурируемая политика PEMS.
- `evidence.sh` — происхождение, SHA-256 целостность и review evidence.
- `recovery.sh` — резервирование, восстановление и миграция состояния `.project/`.

Эти инструменты не требуются для сборки, запуска или проверки самого приложения.

### `tests/` — регрессионные проверки инструментов

- `tests/application/` — проверка нативного Cargo lockfile lifecycle в build-скрипте и диагностики запуска.
- `tests/ci/` — негативные и позитивные проверки supply-chain policy.
- `tests/engineering/` — быстрые изолированные тесты project/PEMS: транзакции, аудит, traceability и policy. Длительный тест восстановления и замены состояния запускается отдельно (`test-resilience.sh`).
- `tests/run-all.sh` — запускает три основных набора. Расширенный recovery/resilience integration test выполняется отдельно.

Команды:

```bash
./scripts/tests/application/run-all.sh
./scripts/tests/ci/run-all.sh
./scripts/tests/engineering/run-all.sh
./scripts/tests/engineering/test-resilience.sh
./scripts/tests/run-all.sh
```
