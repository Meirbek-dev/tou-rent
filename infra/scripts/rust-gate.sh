#!/bin/sh
# Rust-проверки на машине разработчика - до того, как поднимется стенд.
#
# Windows-хост нативные бинарники не линкует (A-003), поэтому cargo здесь
# запускается в контейнере. Контейнер берется не произвольным `podman run`,
# а сервисом `api` дев-стенда: у него уже описаны и монтирование workspace,
# и кеш-тома (tou-rent-cargo/-target/-rustup), и переменные окружения.
# Отдельная команда `podman run` их бы дублировала - и разошлась бы с compose
# при первой же правке одного из двух мест.
#
# --no-deps: базе тут взяться неоткуда и она не нужна. Запросы проверяются
# по offline-слепку `.sqlx` (SQLX_OFFLINE=true) - тому же, по которому
# собираются задания пайплайна без сервиса postgres. Свежесть слепка стережет
# `sqlx prepare --check` в CI.
#
# Кеш общий с сервисом api, поэтому после первого прогона проверка идет
# секунды, а не минуты: `cargo check --workspace --all-targets` на теплом
# кеше - около 15 с.
#
# Проверка называется словом, а не собирается из аргументов в package.json:
# составную команду («fmt, а следом clippy») там пришлось бы писать через
# `sh -c "... && ..."`, и `&&` съедала бы внешняя оболочка - вторая половина
# выполнялась бы на хосте, где cargo нет. Здесь склейка живет в одном месте.
#
# Использование: sh infra/scripts/rust-gate.sh <check|lint|fmt>
set -eu

cd "$(dirname "$0")/../.."

case "${1:-}" in
check) inner='cargo check --workspace --all-targets' ;;
lint) inner='cargo fmt --all --check && cargo clippy --workspace --all-targets -- -D warnings' ;;
fmt) inner='cargo fmt --all' ;;
*)
  echo "rust-gate: укажите проверку - check | lint | fmt" >&2
  exit 2
  ;;
esac

# Run native checks on Linux only when rustup has the exact release pinned by
# the repository. Otherwise use the dev container.
if [ "$(uname -s)" = Linux ] && command -v rustup >/dev/null 2>&1; then
  toolchain=$(awk -F '"' '/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"/ { print $2; exit }' rust-toolchain.toml)
  if [ -n "$toolchain" ] && cargo_path=$(rustup which --toolchain "$toolchain" cargo 2>/dev/null); then
    # Put the toolchain binaries ahead of any system Cargo on PATH.
    export PATH="${cargo_path%/*}:$PATH" SQLX_OFFLINE=true
    exec rustup run "$toolchain" sh -c "$inner"
  fi
fi

if ! command -v podman >/dev/null 2>&1; then
  echo "rust-gate: podman не найден - Rust на этом хосте не собирается (A-003)" >&2
  exit 1
fi

# Машина podman погашена - это не повод пропустить проверку молча: гейт,
# который не может отработать, обязан быть красным (регламент А.4).
if ! podman info >/dev/null 2>&1; then
  cat >&2 <<'EOF'
rust-gate: podman не отвечает - Rust-проверки не выполнены.
Поднимите машину: podman machine start
EOF
  exit 1
fi

exec podman compose -f infra/compose/docker-compose.dev.yml --profile api \
  run --rm --no-deps -e SQLX_OFFLINE=true api sh -c "$inner"
