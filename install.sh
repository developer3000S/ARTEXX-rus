#!/usr/bin/env bash
# Скрипт установки ARTEX: ① Всё в Docker  ② Локальная компиляция
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

info(){ printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m[!]\033[0m %s\n' "$*"; }
die(){  printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
ask(){  local p="$1" d="${2:-}" a; read -rp "$p${d:+ [$d]}: " a; echo "${a:-$d}"; }
rand(){ head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24; }

# ── Проверка / автоматическая установка Docker ───────────────────
ensure_docker(){
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    ok "Docker и docker compose обнаружены"; return
  fi
  warn "Docker / docker compose не обнаружены"
  case "$(uname -s)" in
    Linux)
      if [ "$(ask 'Автоматически установить Docker? (y/n)' y)" = y ]; then
        curl -fsSL https://get.docker.com | sh
        sudo usermod -aG docker "$USER" || true
        ok "Docker установлен (для изменения группы пользователя требуется повторный вход)"
      else
        die "Установите Docker самостоятельно и повторите попытку"
      fi ;;
    Darwin) die "Для macOS установите Docker Desktop: https://www.docker.com/products/docker-desktop/" ;;
    *)      die "Установите Docker самостоятельно и повторите попытку" ;;
  esac
}

# ── ① Всё в Docker ───────────────────────────────
install_docker(){
  ensure_docker
  if [ ! -f .env ]; then
    cp .env.example .env 2>/dev/null || true
    local pw key
    pw="$(ask 'Пароль Postgres (нажмите Enter для случайного))' "$(rand)")"
    key="$(ask 'ANTHROPIC_API_KEY (можно оставить пустым, настройка в UI)' '')"
    sed -i.bak "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=${pw}|" .env
    sed -i.bak "s|^ANTHROPIC_API_KEY=.*|ANTHROPIC_API_KEY=${key}|" .env
    rm -f .env.bak
    ok "Файл .env сгенерирован (POSTGRES_PASSWORD установлен)"
  else
    info "Используется существующий .env"
  fi
  info "Загрузка образов и запуск…"
  docker compose pull || true
  docker compose up -d
  ok "Запуск завершён → http://localhost:8787"
  info "Просмотр логов: docker compose logs -f artex"
}

# ── ② Локальная компиляция ──────────────────────────────
install_local(){
  echo "Выберите способ установки базы данных:"
  echo "  1) Подключиться к существующему PostgreSQL"
  echo "  2) Запустить PostgreSQL в Docker (требуется docker)"
  case "$(ask 'Выбор' 1)" in
    2)
      ensure_docker
      local pw; pw="$(ask 'Пароль Postgres (нажмите Enter для случайного) (vsignal)" "$(rand)")"
      docker run -d --name artex-pg -p 5432:5432 \
        -e POSTGRES_USER=artex -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB=artex \
        -v artex-pg:/var/lib/postgresql/data postgres:16-alpine
      DB_HOST=127.0.0.1 DB_PORT=5432 DB_USER=artex DB_PASS="$pw" DB_NAME=artex DB_SSL=disable ;;
    *)
      DB_HOST="$(ask 'Адрес базы данных' 127.0.0.1)"
      DB_PORT="$(ask 'Порт' 5432)"
      DB_USER="$(ask 'Пользователь' artex)"
      DB_PASS="$(ask 'Пароль' '')"
      DB_NAME="$(ask 'Имя базы данных' artex)"
      DB_SSL="$(ask 'sslmode (disable/require)' disable)" ;;
  esac

  # Генерация config.json
  cat > config.json <<JSON
{
  "database": {
    "host": "${DB_HOST}",
    "port": ${DB_PORT},
    "user": "${DB_USER}",
    "password": "${DB_PASS}",
    "dbname": "${DB_NAME}",
    "sslmode": "${DB_SSL}"
  }
}
JSON
  ok "Файл config.json сгенерирован"

  # Проверка окружения Go
  command -v go >/dev/null 2>&1 || die "Go не обнаружен,请先установите Go (>=1.26): https://go.dev/dl/"
  ok "Go: $(go version)"

  # Для встроенного фронтенда нужен node с生产-сборкой
  if command -v npm >/dev/null 2>&1; then
    info "Сборка статического продукта страниц…"
    ( cd web && npm ci && npm run build:static )
    rm -rf server/webui/dist && cp -r web/out server/webui/dist
    info "Компиляция единого бинарного файла со встроенным фронтендом…"
    CGO_ENABLED=0 go build -tags embedui -trimpath -o artex ./cmd/artex
  else
    warn "npm не обнаружен: будет скомпилирован бэкенд **без встроенного фронтенда** (фронтенд нужно запускать отдельно через npm run dev)"
    CGO_ENABLED=0 go build -o artex ./cmd/artex
  fi
  ok "Компиляция завершена → ./artex"

  info "Запуск… (Ctrl-C для выхода)"
  ./artex
}

echo "=============================="
echo "  Установка ARTEX"
echo "  1) Всё в Docker"
echo "  2) Локальный запуск (компилляция go)"
echo "=============================="
case "$(ask 'Выбор' 1)" in
  1) install_docker ;;
  2) install_local ;;
  *) die "Неверный выбор" ;;
esac
