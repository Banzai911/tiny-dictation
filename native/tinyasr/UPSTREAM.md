# tinyasr — vendored copy

`native/tinyasr` is an unmodified copy of the [tinyasr](https://github.com/dkaraush/tinyasr)
library. It does the speech recognition; everything else in this repository is the macOS app.

- **Commit:** `074a32767c4e9a1088355399156372b38ee09354` (3 December 2026,
  "Polish, Czech, Slovak language model").
- **License:** GPL-3.0-or-later, see `LICENSE` next to this file.
- **Changes:** none. `src/`, `include/` and `Cargo.toml` match upstream byte for byte;
  upstream has no `Cargo.lock`, it was generated locally; `target/` and `models/` are not in git.

The models (`models/*.gz`) are not stored here: `scripts/fetch-models.sh` downloads them at
the same commit and verifies SHA-256.

## Why a copy and not a git submodule

`git clone` and `./scripts/build.sh` work without `--recursive`; tinyasr has no external Rust
dependencies, so the build needs no network (except for the models).

## Updating

1. Replace `src/`, `include/`, `Cargo.toml` with the files of the new tinyasr commit.
2. Update the commit hash here and in `scripts/fetch-models.sh`.
3. If the models changed, recompute SHA-256 in `scripts/fetch-models.sh`.
4. Rebuild: `(cd native/tinyasr && cargo build --release --features c-api)`.

The API header is `include/tinyasr.h`; the copy used by Swift is `Sources/TinyDictation/tinyasr.h`.
