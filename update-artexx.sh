#!/usr/bin/env bash
# Скрипт обновления ARTEX: ① Обновление Docker (загрузка нового образа и перезапуск)  ② Локальная компиляция (пересборка бинарного)
# В соответствии с install.sh: install отвечает за первичную установку, update — за обновление до новой версии.
# Миграция базы данных не требует ручного выполнения — artex при каждом запуске идемпотентно перезапускает schema.sql (включая ADD COLUMN/CREATE INDEX IF NOT EXISTS), поэтому «перезапуск — это миграция». Данные (том pgdata, ./data, ./skills) не затронуты.
set -euo pipefail
cd "$(cd "$(dirname "$0")" && pwd)"

info(){ printf '\033[36m[*]\033[0m %s\n' "$*"; }
ok(){   printf '\033[32m[+]\033[0m %s\n' "$*"; }
warn(){ printf '\033[33m[!]\033[0m %s\n' "$*"; }
die(){  printf '\033[31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
ask(){  local p="$1" d="${2:-}" a; read -rp "$p${d:+ [$d]}: " a; echo "${a:-$d}"; }

# ── Опционально: синхронизировать репозиторий с последним кодом (compose, скрипты, локальная компиляция исходников — всё обновляется через него) ────────
sync_repo(){
  [ -d .git ] && command -v git >/dev/null 2>&1 || { warn "Это не git-рабочая копия, пропускаем git pull"; return; }
  [ "$(ask 'Загрузить последний код (git pull --ff-only)? (y/n)' y)" = y ] || return
  if ! git pull --ff-only; then
    warn "git pull не смог сделать fast-forward (есть локальные изменения или форк ветки) — пожалуйста, обработайте вручную и повторите, в этот раз используем текущий код"
  fi
}

# ── ① Обновление Docker (загрузка нового образа и перезапуск) ───────────────────────────────
update_docker(){
  command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1 \
    || die "Docker / docker compose не обнаружены, сначала установите через ./install.sh"
  [ -f .env ] || die "Файл .env не найден, сначала выполните ./install.sh для первой установки"

  # Опционально: обновиться до указанной версии тега (если не заполнено, используется ARTEX_TAG из .env, по умолчанию latest)
  local tag; tag="$(ask 'Тег целевого образа (нажмите Enter, чтобы использовать .env / latest)' '')"
  if [ -n "$tag" ]; then
    if grep -q '^ARTEX_TAG=' .env; then
      sed -i.bak "s|^ARTEX_TAG=.*|ARTEX_TAG=${tag}|" .env && rm -f .env.bak
    else
      printf '\nARTEX_TAG=%s\n' "$tag" >> .env
    fi
    ok "ARTEX_TAG установлен в ${tag}"
  fi

  # Изменяем только artex: postgres фиксирован на 16-alpine, нет необходимости обновлять его вместе (это pointless потеря bandwidth, и при смене major версии могут быть проблемы с совместимостью). artex объявил depends_on postgres, поэтому при up с именем сервиса, если pg не запущен, он поднимется автоматически, если уже запущен — останется без пересоздания.
  info "Загрузка нового образа (только artex)…"
  docker compose pull artex
  info "Пересоздание и запуск (при перезапуске artex автоматически мигрирует schema)…"
  docker compose up -d artex
  ok "Обновление завершено → http://localhost:8787"
  info "Просмотр логов: docker compose logs -f artex"
  info "Очистка старых образов (опционально): docker image prune -f"
}

# ── ② Локальная компиляция (пересборка бинарного) ──────────────────────────────
update_local(){
  command -v go >/dev/null 2>&1 || die "Go не обнаружен (>=1.26): https://go.dev/dl/"
  [ -f config.json ] || warn "Файл config.json не найден — если это первая установка, используйте ./install.sh"
  ok "Go: $(go version)"

  if command -v npm >/dev/null 2>&1; then
    info "Пересборка статических ресурсов фронтенда…"
    ( cd web && npm ci && npm run build:static )
    rm -rf server/webui/dist && cp -r web/out server/webui/dist
    info "Пересборка единого бинарного со встроенным фронтендом…"
    CGO_ENABLED=0 go build -tags embedui -trimpath -o artex ./cmd/artex
  else
    warn "npm не обнаружен: будет скомпилирован бэкенд **без встроенного фронтенда** (frontend нужно запускать отдельно через npm run dev)"
    CGO_ENABLED=0 go build -o artex ./cmd/artex
  fi
  ok "Компиляция завершена → ./artex"
  warn "Пожалуйста, перезапустите запущенный процесс artex для применения изменений (при перезапуске автоматически мигрирует schema)"
}

echo "=============================="
echo "  Обновление ARTEX"
echo "  1) Обновление Docker (загрузка нового образа и перезапуск)"
echo "  2) Локальное обновление (пересборка go)"
echo "=============================="
case "$(ask 'Выбор' 1)" in
  1) sync_repo; update_docker ;;
  2) sync_repo; update_local ;;
  *) die "Неверный выбор" ;;
esac
