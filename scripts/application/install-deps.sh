#!/usr/bin/env bash
set -Eeuo pipefail

say() { printf '\n==> %s\n' "$*"; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
need_sudo=0
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then need_sudo=1; fi
run_root() {
  if (( need_sudo )); then
    if ! command -v sudo >/dev/null 2>&1; then
      echo "Нужен sudo или запуск от root." >&2
      exit 1
    fi
    sudo "$@"
  else
    "$@"
  fi
}

install_packages() {
  local manager="$1"; shift
  case "$manager" in
    apt) run_root apt-get update; run_root apt-get install -y "$@" ;;
    dnf) run_root dnf install -y "$@" ;;
    pacman) run_root pacman -Sy --needed --noconfirm "$@" ;;
    zypper) run_root zypper --non-interactive install "$@" ;;
    apk) run_root apk add "$@" ;;
    *) echo "Неподдерживаемый пакетный менеджер: $manager" >&2; exit 1 ;;
  esac
}

say "Установка системных зависимостей"
if command -v apt-get >/dev/null 2>&1; then
  install_packages apt build-essential pkg-config clang libclang-dev libxcb1-dev libxrandr-dev libdbus-1-dev libpipewire-0.3-dev libwayland-dev libegl-dev libgbm-dev libxkbcommon-dev libssl-dev curl git
elif command -v dnf >/dev/null 2>&1; then
  install_packages dnf gcc gcc-c++ make pkgconf-pkg-config clang clang-devel dbus-devel pipewire-devel wayland-devel libxkbcommon-devel libxcb-devel libXrandr-devel mesa-libEGL-devel mesa-libgbm-devel openssl-devel curl git
elif command -v pacman >/dev/null 2>&1; then
  install_packages pacman base-devel pkgconf clang dbus pipewire wayland libxkbcommon libxcb libxrandr mesa openssl curl git
elif command -v zypper >/dev/null 2>&1; then
  install_packages zypper gcc gcc-c++ make pkg-config clang libclang-devel libdbus-1-devel libpipewire-0_3-devel libwayland-devel libxkbcommon-devel libxcb-devel libXrandr-devel Mesa-libEGL-devel Mesa-libgbm-devel libopenssl-devel curl git
elif command -v apk >/dev/null 2>&1; then
  install_packages apk build-base pkgconf clang llvm19-dev dbus-dev pipewire-dev wayland-dev libxkbcommon-dev libxcb-dev libxrandr-dev mesa-dev mesa-gbm-dev openssl-dev curl git
else
  echo "Не найден apt, dnf, pacman, zypper или apk. Установи build tools, pkg-config, clang, DBus, PipeWire, Wayland, XCB и EGL development headers вручную." >&2
  exit 1
fi

say "Установка закреплённого Rust toolchain проекта"
if ! command -v rustup >/dev/null 2>&1; then
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain none
fi
# shellcheck disable=SC1091
source "${CARGO_HOME:-$HOME/.cargo}/env"
TOOLCHAIN="$(sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$ROOT/rust-toolchain.toml")"
if [[ -z "$TOOLCHAIN" ]]; then
  echo "Не удалось прочитать channel из rust-toolchain.toml" >&2
  exit 1
fi
rustup toolchain install "$TOOLCHAIN" --profile minimal --component rustfmt --component clippy

say "Проверка Rust toolchain проекта"
rustup run "$TOOLCHAIN" rustc --version
rustup run "$TOOLCHAIN" cargo --version
printf '\nГлобальный Rust toolchain пользователя не изменён.\n'
printf 'Установка не выполняет сборку проекта. Для сборки запусти: ./scripts/application/build.sh\n'
printf 'После успешной сборки запуск GUI: ./scripts/application/run.sh\n'
