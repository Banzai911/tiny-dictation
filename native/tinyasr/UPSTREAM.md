# tinyasr — вендорная копия

Каталог `native/tinyasr` — копия библиотеки [tinyasr](https://github.com/dkaraush/tinyasr)
без изменений. Она распознаёт речь, всё остальное в репозитории — приложение для macOS.

- **Коммит:** `074a32767c4e9a1088355399156372b38ee09354` (3 декабря 2026,
  «Polish, Czech, Slovak language model»).
- **Лицензия:** GPL-3.0-or-later, текст в `LICENSE` рядом.
- **Что изменено:** ничего. `src/`, `include/`, `Cargo.toml` и `Cargo.lock` совпадают
  с upstream побайтово; `target/` и `models/` в git не попадают.

Модели (`models/*.gz`) в репозитории не хранятся: их скачивает `scripts/fetch-models.sh`
по этому же коммиту с проверкой SHA-256.

## Почему копия, а не git submodule

Так `git clone` и `./scripts/build.sh` работают без `--recursive`; у tinyasr нет внешних
Rust-зависимостей, поэтому сборка не требует сети (кроме моделей).

## Как обновить

1. Заменить `src/`, `include/`, `Cargo.toml`, `Cargo.lock` файлами нового коммита tinyasr.
2. Обновить хеш коммита здесь и в `scripts/fetch-models.sh`.
3. Если модели обновились — пересчитать SHA-256 в `scripts/fetch-models.sh`
   (`shasum -a 256 models/*.gz`).
4. Пересобрать: `(cd native/tinyasr && cargo build --release --features c-api)`.

Заголовок API — `include/tinyasr.h`, копия для Swift лежит в
`Sources/TinyDictation/tinyasr.h`.
