# RetinaForge 0.1.27

RetinaForge — самостоятельный экспериментальный инструмент для преобразования визуального входа в сенсорные представления, пригодные для исследования событийных и нейроморфных систем.

Проект развивается независимо от SNN Framework и не содержит зависимости от конкретной нейросети. Его задача — получать изображение из внешнего источника, выполнять настраиваемую сенсорную обработку и предоставлять результат через GUI или внешний интерфейс.

## Текущее состояние

- Захват изображения с V4L2-камеры и экрана.
- Кадровая эмуляция ON/OFF-событий на основе изменения логарифмической яркости.
- Headless service mode с NDJSON-потоком и локальным Unix control socket.
- Настройка фотометрических параметров и пространственного внимания.
- Детерминированная проверка событийной модели на искусственных кадрах.
- Исследовательская документация находится на начальной стадии заполнения.

В этой переходной версии внутренние имена Rust-пакетов, исполняемого файла и runtime-конфигурации сохраняют `event-camera` для совместимости с существующими командами и путями.

## Быстрый запуск

```bash
./scripts/application/install-deps.sh
./scripts/application/build.sh
./scripts/application/run.sh
```

`Cargo.lock` не требуется заранее. При его отсутствии Cargo самостоятельно разрешает зависимости по `Cargo.toml` и настройкам workspace и создаёт lockfile. Проект закрепляет Rust 1.89.0 и использует `resolver.incompatible-rust-versions = "fallback"`, чтобы предпочитать версии зависимостей, совместимые с объявленным MSRV. Ни один проектный скрипт не загружает, не синтезирует и не переписывает lockfile.

После первой сборки проверь созданный `Cargo.lock`. Для воспроизводимых последующих сборок исполняемого приложения его следует включить в собственный коммит. Это обычный файл, создаваемый Cargo, а не внешний baseline.

Полная локальная проверка Rust-кода:

```bash
./scripts/application/verify.sh
```

Проверка математической согласованности кадровой модели:

```bash
./scripts/application/run.sh --validate
./scripts/application/run.sh --validate --validation-width 1920 --validation-height 1080
```

## Документация

- [Содержание документации](docs/README.md)
- [Определение проекта и границы ответственности](docs/00-project-definition.md)
- [Методология исследований](docs/01-research-methodology.md)
- [Архитектура](docs/02-system-architecture.md)
- [Сенсорные модели](docs/03-sensor-models.md)
- [Каталог алгоритмов](docs/04-algorithm-catalog.md)
- [Проектирование экспериментов](docs/05-experiment-design.md)
- [Оценка качества и производительности](docs/06-evaluation-and-benchmarks.md)
- [Решения и дорожная карта](docs/07-decisions-and-roadmap.md)
- [Разработка и проверка](docs/08-development-and-validation.md)
- [Управление работами и исследовательский процесс](docs/09-workflow.md)
- [Практическое руководство по использованию](docs/10-usage-guide.md)
- [Инженерное управление проектом](docs/11-engineering-management-system.md)

## Управление задачами

```bash
./scripts/engineering/project.sh status
./scripts/engineering/project.sh validate
./scripts/engineering/project.sh task list
```

Подробности: [docs/09-workflow.md](docs/09-workflow.md).

## Инженерное управление проектом

```bash
./scripts/engineering/project.sh init
./scripts/engineering/project.sh status
./scripts/engineering/project.sh validate
./scripts/engineering/pems.sh report
./scripts/engineering/pems.sh validate
./scripts/engineering/pems.sh policy validate
./scripts/engineering/pems.sh policy release-check
./scripts/tests/engineering/run-all.sh
```

`project.sh` управляет целями, планом и задачами; `pems.sh` — требованиями, рисками, находками аудита, контрольными процедурами, решениями, изменениями, инцидентами, доказательствами, аудитами и событийными зависимостями. Эти инструменты не требуются для обычной сборки или запуска приложения. См. [PEMS guide](docs/11-engineering-management-system.md).

## Структура инструментов

Назначение скриптов и полный список команд описаны в [scripts/README.md](scripts/README.md). Основные регрессионные наборы запускаются отдельно; расширенная проверка восстановления выполняется отдельной командой:

```bash
./scripts/tests/run-all.sh
./scripts/tests/engineering/test-resilience.sh
```
