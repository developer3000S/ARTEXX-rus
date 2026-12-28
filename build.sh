#!/usr/bin/env bash
# ARTEX — кроссплатформенный сборщик релизов.
#
# По умолчанию компилирует одну цель и встраивает уже экспортированный фронтенд.
# `./build.sh --release` компилирует и упаковывает все поддерживаемые десктоп/серверные цели.
#
# Переменные окружения:
#   ARTEX_TARGET_OS=linux             Одна целевая ОС в режиме одной цели.
#   ARTEX_TARGET_ARCH=amd64           Одна целевая архитектура в режиме одной цели.
#   ARTEX_TARGETS=linux/amd64,...     Список целей через запятую в режиме нескольких целей.
#   ARTEX_BUILD_VERSION=v0.3.3        Версия, встроенная в бинарный файл и имя архива.
#   ARTEX_OUTPUT=/path/to/artex       Явный путь к бинарнику в режиме одной цели.
#   ARTEX_OUTPUT_DIR=dist             Директория для путей бинарников по умолчанию.
#   ARTEX_PACKAGE=1                   Создавать zip-архив для каждой цели.
#   ARTEX_PACKAGE_DIR=dist            Директория для релизных архивов.
#   ARTEX_COMPRESS=off                Режим UPX: off, auto или required.
#   ARTEX_UPX_ARGS="--best --lzma"    Аргументы, передаваемые в UPX.
#   ARTEX_SKIP_FRONTEND=1             Повторно использовать server/webui/dist (для сборок из артефактов CI).
#   ARTEX_SKIP_NPM_CI=1               Пропустить npm ci при пересборке фронтенда.
#   ARTEX_GOSUMDB=sum.golang.org      База контрольных сумм Go.
set -euo pipefail

cd "$(cd "$(dirname "$0")" && pwd)"

info() { printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok() { printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*" >&2; }
die() { printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Использование:
  ./build.sh                         компиляция для текущей системы и архитектуры
  ./build.sh --target linux/amd64   компиляция одной целевой платформы
  ./build.sh --release               компиляция и упаковка всех поддерживаемых целей

Параметры:
  --release              сборка целей Linux、macOS、Windows в amd64/arm64 и создание zip
  --target OS/ARCH       установка одной цели, например windows/amd64
  --upx                  принудительное сжатие двоичных файлов с помощью UPX (может повлиять на совместимость с некоторыми средами Linux)
  --no-compress          не использовать UPX, только сжатие через Go-линковку и упаковка в zip
  --help                 показать справку

Множественные цели можно переопределить через ARTEX_TARGETS, например:
  ARTEX_TARGETS=linux/amd64,windows/amd64 ./build.sh --release
EOF
}

RELEASE_TARGETS_DEFAULT="linux/amd64,linux/arm64,darwin/amd64,darwin/arm64,windows/amd64"
ARTEX_RELEASE="${ARTEX_RELEASE:-0}"
ARTEX_COMPRESS="${ARTEX_COMPRESS:-off}"
ARTEX_PACKAGE="${ARTEX_PACKAGE:-0}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --release)
      ARTEX_RELEASE=1
      ARTEX_PACKAGE=1
      shift
      ;;
    --target)
      [ "$#" -ge 2 ] || die "--target требует параметр OS/ARCH"
      target_arg="$2"
      case "$target_arg" in
        */*)
          ARTEX_TARGET_OS="${target_arg%%/*}"
          ARTEX_TARGET_ARCH="${target_arg##*/}"
          ARTEX_TARGETS="$target_arg"
          ;;
        *) die "Цель должна быть в формате OS/ARCH, например linux/amd64" ;;
      esac
      shift 2
      ;;
    --no-compress)
      ARTEX_COMPRESS=0
      shift
      ;;
    --upx)
      ARTEX_COMPRESS=required
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *) die "Неизвестный параметр: $1 (используйте --help для справки)" ;;
  esac
done

command -v go >/dev/null 2>&1 || die "Go не обнаружен (для проекта требуется Go 1.26 или новее)"

ARTEX_GOSUMDB="${ARTEX_GOSUMDB:-sum.golang.org}"
if [ -z "${ARTEX_BUILD_VERSION:-}" ]; then
  if command -v git >/dev/null 2>&1 && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    ARTEX_BUILD_VERSION="$(git describe --tags --always --dirty)"
  else
    ARTEX_BUILD_VERSION="dev"
  fi
fi
# Теги релизов обычно передаются как v0.3.3; версию бинарника оставить согласованной.
ARTEX_BUILD_VERSION="${ARTEX_BUILD_VERSION#v}"
ARTEX_OUTPUT_DIR="${ARTEX_OUTPUT_DIR:-dist}"
ARTEX_PACKAGE_DIR="${ARTEX_PACKAGE_DIR:-$ARTEX_OUTPUT_DIR}"
ARTEX_UPX_ARGS="${ARTEX_UPX_ARGS:---best --lzma}"

if [ "${ARTEX_RELEASE}" = "1" ]; then
  ARTEX_TARGETS="${ARTEX_TARGETS:-$RELEASE_TARGETS_DEFAULT}"
else
  ARTEX_TARGET_OS="${ARTEX_TARGET_OS:-$(GOSUMDB="$ARTEX_GOSUMDB" go env GOOS)}"
  ARTEX_TARGET_ARCH="${ARTEX_TARGET_ARCH:-$(GOSUMDB="$ARTEX_GOSUMDB" go env GOARCH)}"
  ARTEX_TARGETS="${ARTEX_TARGETS:-${ARTEX_TARGET_OS}/${ARTEX_TARGET_ARCH}}"
fi

if [ "${ARTEX_SKIP_FRONTEND:-0}" = "1" ]; then
  [ -d server/webui/dist ] || die "ARTEX_SKIP_FRONTEND=1, но директории server/webui/dist не существует"
else
  command -v npm >/dev/null 2>&1 || die "npm не обнаружен (для статической сборки фронтенда требуется Node.js/npm)"
  command -v rsync >/dev/null 2>&1 || die "rsync не обнаружен"
  info "Сборка статических ресурсов фронтенда"
  if [ "${ARTEX_SKIP_NPM_CI:-0}" != "1" ]; then
    (cd web && npm ci)
  fi
  (cd web && npm run build:static)
  info "Синхронизация ресурсов фронтенда в server/webui/dist"
  mkdir -p server/webui/dist
  rsync -a --delete web/out/ server/webui/dist/
fi

compress_binary() {
  binary="$1"
  goos="$2"
  case "$ARTEX_COMPRESS" in
    0|off|false|none)
      info "Пропуск UPX: $binary"
      return 0
      ;;
    auto|required|true|1) ;;
    *) die "ARTEX_COMPRESS должен быть off, auto или required" ;;
  esac

  if ! command -v upx >/dev/null 2>&1; then
    if [ "$ARTEX_COMPRESS" = "required" ]; then
      die "ARTEX_COMPRESS=required, но upx не обнаружен"
    fi
    warn "upx не обнаружен, сохраняется результат сжатия линковщиком: $binary"
    return 0
  fi

  before=$(wc -c < "$binary" | tr -d ' ')
  upx_args="$ARTEX_UPX_ARGS"
  [ "$goos" = "darwin" ] && upx_args="$upx_args --force-macos"
  # shellcheck disable=SC2086
  if ! upx $upx_args -- "$binary"; then
    if [ "$ARTEX_COMPRESS" = "required" ]; then
      die "Сжатие через UPX не удалось: $binary"
    fi
    warn "UPX не поддерживает этот целевой формат, сохраняется несжатый бинарный: $binary"
    return 0
  fi
  after=$(wc -c < "$binary" | tr -d ' ')
  ok "Сжатие через UPX завершено: $binary (${before} -> ${after} байт)"
}

package_binary() {
  binary="$1"
  goos="$2"
  goarch="$3"
  package_name="artex-${ARTEX_BUILD_VERSION}-${goos}-${goarch}"
  package_root="${ARTEX_PACKAGE_DIR}/${package_name}"
  archive="${ARTEX_PACKAGE_DIR}/${package_name}.zip"

  command -v zip >/dev/null 2>&1 || die "Для упаковки требуется zip"
  rm -rf "$package_root" "$archive"
  mkdir -p "$package_root"
  cp "$binary" "$package_root/"
  # Скрипт наблюдения за запуском является основным входом: для обновления с одной кнопки на странице требуется, чтобы он перезапускал процесс после выхода,
  # напрямую запускать основной бинарный artex после обновления он никогда не запустится снова. Для целевой системы берется только соответствующая версия.
  if [ "$goos" = "windows" ]; then
    cp start.bat "$package_root/"
  else
    cp start.sh "$package_root/"
    chmod +x "$package_root/start.sh"
  fi
  cp -R skills "$package_root/"
  cp config.example.json "$package_root/"
  if [ -f README.md ]; then cp README.md "$package_root/"; fi
  (cd "$ARTEX_PACKAGE_DIR" && zip -q -r -9 "$(basename "$archive")" "$(basename "$package_root")")
  rm -rf "$package_root"
  ok "Релизный архив: $archive"
}

build_target() {
  target="$1"
  case "$target" in
    */*) ;;
    *) die "Неверная цель: $target (должна быть в формате OS/ARCH)" ;;
  esac
  goos="${target%%/*}"
  goarch="${target##*/}"
  case "$goos" in
    linux|darwin|windows) ;;
    *) die "Не поддерживаемая ОС: $goos (поддерживаются linux, darwin, windows)" ;;
  esac

  binary_name="artex"
  [ "$goos" = "windows" ] && binary_name="artex.exe"
  if [ -n "${ARTEX_OUTPUT:-}" ] && [ "$ARTEX_RELEASE" != "1" ]; then
    output="$ARTEX_OUTPUT"
  else
    output="${ARTEX_OUTPUT_DIR}/artex-${goos}-${goarch}/${binary_name}"
  fi
  mkdir -p "$(dirname "$output")"

  info "Компиляция ${goos}/${goarch}, версия ${ARTEX_BUILD_VERSION}"
  GOSUMDB="$ARTEX_GOSUMDB" \
  CGO_ENABLED=0 \
  GOOS="$goos" \
  GOARCH="$goarch" \
  go build \
    -tags embedui \
    -trimpath \
    -ldflags "-s -w -buildid= -X main.version=${ARTEX_BUILD_VERSION}" \
    -o "$output" \
    ./cmd/artex

  compress_binary "$output" "$goos"
  if command -v file >/dev/null 2>&1; then file "$output"; fi
  if [ "$ARTEX_PACKAGE" = "1" ]; then package_binary "$output" "$goos" "$goarch"; fi
  ok "Компиляция завершена: $output"
}

write_checksums() {
  [ "$ARTEX_PACKAGE" = "1" ] || return 0
  checksum_file="$ARTEX_PACKAGE_DIR/SHA256SUMS"
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$ARTEX_PACKAGE_DIR" && for archive in *.zip; do sha256sum "$archive"; done > "$(basename "$checksum_file")")
  elif command -v shasum >/dev/null 2>&1; then
    (cd "$ARTEX_PACKAGE_DIR" && for archive in *.zip; do shasum -a 256 "$archive"; done > "$(basename "$checksum_file")")
  else
    warn "sha256sum или shasum не обнаружены, пропускаем SHA256SUMS"
    return 0
  fi
  ok "Файл контрольных сумм: $checksum_file"
}

mkdir -p "$ARTEX_OUTPUT_DIR"
if [ "$ARTEX_PACKAGE" = "1" ]; then mkdir -p "$ARTEX_PACKAGE_DIR"; fi

old_ifs="$IFS"
IFS=','
read -r -a targets <<< "$ARTEX_TARGETS"
IFS="$old_ifs"
[ "${#targets[@]}" -gt 0 ] || die "ARTEX_TARGETS не может быть пустым"
for target in "${targets[@]}"; do
  target="${target//[[:space:]]/}"
  [ -n "$target" ] || continue
  build_target "$target"
done

if [ "$ARTEX_PACKAGE" = "1" ]; then
  write_checksums
  info "Релизные пакеты созданы в: $ARTEX_PACKAGE_DIR"
fi
