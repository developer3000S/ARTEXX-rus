#!/usr/bin/env bash
# =============================================================================
# Скрипт сброса пароля администратора ARTEX
#
# Имя пользователя для входа фиксировано: ARTEX; пароль хранится в виде хеша bcrypt
# в таблице settings базы данных в ключе auth.password_hash. Этот скрипт подключается
# к базе, генерирует хеш bcrypt внутри базы с помощью pgcrypto и обновляет ключ —
# полностью совместимо с проверкой входа в бэкенде (golang.org/x/crypto/bcrypt).
#
# Два варианта развертывания:
#   local (по умолчанию) — на хосте напрямую подключаемся к базе через psql. Информация
#                          соединении берется по приоритету: аргументы командной строки >
#                          --dsn/$ARTEX_PG_DSN > database.* из config.json
#   docker        — через `docker compose exec` (или `docker exec`) внутри контейнера postgres
#                    (по умолчанию compose не открывает порт 5432 на хосте, поэтому подключаемся изнутри).
#
# Примеры использования:
#   ./reset-password.sh                          # локально, автоопределение подключения по config.json/окружению,交互式 ввода нового пароля
#   ./reset-password.sh -p 'NewPass!'            # локально, явное указание нового пароля
#   ./reset-password.sh --dsn postgres://u:p@h:5432/artex
#   ./reset-password.sh -H 127.0.0.1 -P 5433 -U autopentest -W pass -d artex
#   ./reset-password.sh -m docker                # развертывание в docker (чтение POSTGRES_* из .env)
#   ./reset-password.sh -m docker -c pg-контейнер --exec docker
#
# Безопасность: новый пароль передается через переменную окружения + psql \getenv (не попадает в аргументы процесса argv),
# и автоматически экранируется :'var' (защита от SQL-инъекций); пароль базы через PGPASSWORD, тоже не в argv.
# =============================================================================
set -euo pipefail

PASS_KEY="auth.password_hash"
BCRYPT_COST=10

MODE=""            # local | docker (пусто = автоопределение)
DSN=""
HOST="" PORT="" USER="" DBPASS="" DBNAME="" SSLMODE=""
CONFIG=""
CONTAINER=""       # имя сервиса/контейнера postgres в docker-режиме (по умолчанию postgres)
EXEC_KIND=""       # compose | docker (какой способ exec использовать в docker-режиме; пусто = авто)
NEWPASS=""
ASSUME_YES=0

die() { echo "Ошибка: $*" >&2; exit 1; }
info() { echo "· $*" >&2; }

usage() { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

# ---- Парсинг аргументов -------------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -m|--mode)        MODE="${2:-}"; shift 2 ;;
    --dsn)            DSN="${2:-}"; shift 2 ;;
    -H|--host)        HOST="${2:-}"; shift 2 ;;
    -P|--port)        PORT="${2:-}"; shift 2 ;;
    -U|--user)        USER="${2:-}"; shift 2 ;;
    -W|--db-password) DBPASS="${2:-}"; shift 2 ;;
    -d|--dbname)      DBNAME="${2:-}"; shift 2 ;;
    --sslmode)        SSLMODE="${2:-}"; shift 2 ;;
    --config)         CONFIG="${2:-}"; shift 2 ;;
    -c|--container)   CONTAINER="${2:-}"; shift 2 ;;
    --exec)           EXEC_KIND="${2:-}"; shift 2 ;;
    -p|--new-password) NEWPASS="${2:-}"; shift 2 ;;
    -y|--yes)         ASSUME_YES=1; shift ;;
    -h|--help)        usage ;;
    *) die "Неизвестный параметр: $1 (-h для справки)" ;;
  esac
done

# ---- Чтение database.* из config.json (только для local-режима, при отсутствии явных параметров)-----
# Приоритет у python3 (более надежно); без python3 возвращаем grep (config.json аккуратный, построчно).
read_config_json() {
  local path="$1"
  [[ -f "$path" ]] || return 1
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$path" <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1])).get("database", {})
except Exception:
    sys.exit(1)
# Поддерживаем прямую dsn или раздельные поля
if d.get("dsn"):
    print("DSN\t" + d["dsn"]); sys.exit(0)
for k in ("host","port","user","password","dbname","sslmode"):
    if d.get(k) is not None:
        print(k.upper() + "\t" + str(d[k]))
PY
  else
    # Минимальный запасной вариант: по каждому ключу grep (значение — строка или число)
    local k
    for k in host port user password dbname sslmode; do
      local v
      v=$(grep -oE "\"$k\"[[:space:]]*:[[:space:]]*(\"[^\"]*\"|[0-9]+)" "$path" 2>/dev/null \
            | head -1 | sed -E "s/.*:[[:space:]]*//; s/^\"//; s/\"$//") || true
      [[ -n "$v" ]] && echo -e "${k^^}\t$v"
    done
  fi
}

apply_config_fields() {
  local line key val
  while IFS=$'\t' read -r key val; do
    [[ -z "$key" ]] && continue
    case "$key" in
      DSN)      [[ -z "$DSN" ]] && DSN="$val" ;;
      HOST)     [[ -z "$HOST" ]] && HOST="$val" ;;
      PORT)     [[ -z "$PORT" ]] && PORT="$val" ;;
      USER)     [[ -z "$USER" ]] && USER="$val" ;;
      PASSWORD) [[ -z "$DBPASS" ]] && DBPASS="$val" ;;
      DBNAME)   [[ -z "$DBNAME" ]] && DBNAME="$val" ;;
      SSLMODE)  [[ -z "$SSLMODE" ]] && SSLMODE="$val" ;;
    esac
  done
}

# ---- Автоопределить режим ---------------------------------------------------------
if [[ -z "$MODE" ]]; then
  if [[ -n "$DSN$HOST$USER$DBNAME" || -n "${ARTEX_PG_DSN:-}" || -f "${CONFIG:-config.json}" ]]; then
    MODE="local"
  elif command -v docker >/dev/null 2>&1 && [[ -f docker-compose.yml ]]; then
    MODE="docker"
  else
    MODE="local"
  fi
fi
info "Режим развертывания: $MODE"

# ---- Сбор нового пароля -----------------------------------------------------------
if [[ -z "$NEWPASS" ]]; then
  read -r -s -p "Введите новый пароль (пользователь фиксирован: ARTEX): " NEWPASS; echo >&2
  [[ -n "$NEWPASS" ]] || die "Пароль не может быть пустым"
  read -r -s -p "Введите пароль еще раз для подтверждения: " NEWPASS2; echo >&2
  [[ "$NEWPASS" == "$NEWPASS2" ]] || die "Пароли не совпадают"
fi
[[ -n "$NEWPASS" ]] || die "Пароль не может быть пустым"

# Передаем пароль в psql через переменную окружения (\getenv считывает, не попадая в argv/ps)
export ARTEX_RESET_NEWPASS="$NEWPASS"

# В базе генерируем bcrypt и делаем upsert; пароль автоматически экранируется :'newpw'. CREATE EXTENSION идемпотентно,
# если у роли базы нет прав на создание расширения, здесь будет ошибка (подсказка см. в ветке run).
SQL=$(cat <<SQL
\\set ON_ERROR_STOP on
\\getenv newpw ARTEX_RESET_NEWPASS
CREATE EXTENSION IF NOT EXISTS pgcrypto;
INSERT INTO settings(key, value)
VALUES ('$PASS_KEY', crypt(:'newpw', gen_salt('bf', $BCRYPT_COST)))
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
SQL
)

# ---- Выполнение -----------------------------------------------------------------
if [[ "$MODE" == "local" ]]; then
  # Приоритет подключения: аргументы командной строки > --dsn/$ARTEX_PG_DSN > config.json
  if [[ -z "$DSN" && -z "$HOST$USER$DBNAME" ]]; then
    [[ -n "${ARTEX_PG_DSN:-}" ]] && DSN="$ARTEX_PG_DSN"
  fi
  if [[ -z "$DSN" && -z "$HOST$USER$DBNAME" ]]; then
    cfg="${CONFIG:-config.json}"
    if [[ -f "$cfg" ]]; then
      info "Чтение конфигурации базы из $cfg"
      apply_config_fields < <(read_config_json "$cfg")
    fi
  fi

  command -v psql >/dev/null 2>&1 || die "psql не найден на хосте (установите postgresql-client, или используйте -m docker)"

  declare -a PSQL_ARGS=()
  if [[ -n "$DSN" ]]; then
    PSQL_ARGS=("$DSN")
    target="$DSN"
  else
    [[ -n "$USER"   ]] || die "Отсутствует пользователь базы (-U) или действительный config.json/DSN"
    [[ -n "$DBNAME" ]] || die "Отсутствует имя базы (-d) или действительный config.json/DSN"
    HOST="${HOST:-127.0.0.1}"; PORT="${PORT:-5432}"; SSLMODE="${SSLMODE:-disable}"
    PSQL_ARGS=(-h "$HOST" -p "$PORT" -U "$USER" -d "$DBNAME")
    [[ -n "$SSLMODE" ]] && export PGSSLMODE="$SSLMODE"
    [[ -n "$DBPASS" ]] && export PGPASSWORD="$DBPASS"
    target="$USER@$HOST:$PORT/$DBNAME"
  fi

  info "Целевая база: $target"
  if [[ "$ASSUME_YES" -ne 1 ]]; then
    read -r -p "Подтвердить сброс пароля ARTEX в этой базе? [y/N] " ans
    [[ "$ans" == "y" || "$ans" == "Y" ]] || die "Отменено"
  fi

  if ! printf '%s\n' "$SQL" | psql "${PSQL_ARGS[@]}" -v ON_ERROR_STOP=1 -q >/dev/null; then
    die "Запись не удалась. При ошибке прав/отсутствия pgcrypto используйте роль с правами на создание расширения или выполните вручную CREATE EXTENSION pgcrypto."
  fi

else
  # ---- docker ----
  command -v docker >/dev/null 2>&1 || die "Дocker не найден"
  CONTAINER="${CONTAINER:-postgres}"

  # Выбор способа exec: приоритет docker compose exec (имя сервиса), иначе docker exec (имя контейнера)
  if [[ -z "$EXEC_KIND" ]]; then
    if docker compose version >/dev/null 2>&1 && [[ -f docker-compose.yml ]]; then
      EXEC_KIND="compose"
    else
      EXEC_KIND="docker"
    fi
  fi

  # Учетные данные для psql внутри контейнера: приоритет аргументов, затем .env POSTGRES_*, иначе defaults compose (artex)
  if [[ -f .env ]]; then
    # shellcheck disable=SC1091
    set -a; . ./.env; set +a
  fi
  DUSER="${USER:-${POSTGRES_USER:-artex}}"
  DNAME="${DBNAME:-${POSTGRES_DB:-artex}}"
  [[ -n "$DBPASS" ]] && export PGPASSWORD="$DBPASS"
  [[ -z "${PGPASSWORD:-}" && -n "${POSTGRES_PASSWORD:-}" ]] && export PGPASSWORD="$POSTGRES_PASSWORD"

  info "Цель: контейнер $CONTAINER, psql -U $DUSER -d $DNAME (exec=$EXEC_KIND)"
  if [[ "$ASSUME_YES" -ne 1 ]]; then
    read -r -p "Подтвердить сброс пароля ARTEX в базе этого контейнера? [y/N] " ans
    [[ "$ans" == "y" || "$ans" == "Y" ]] || die "Отменено"
  fi

  # -e только с именем без значения → наследуется из текущей среды, пароль не попадает в аргументы docker-команды.
  declare -a EXEC_CMD
  if [[ "$EXEC_KIND" == "compose" ]]; then
    EXEC_CMD=(docker compose exec -T -e ARTEX_RESET_NEWPASS -e PGPASSWORD "$CONTAINER"
              psql -U "$DUSER" -d "$DNAME" -v ON_ERROR_STOP=1 -q)
  else
    EXEC_CMD=(docker exec -i -e ARTEX_RESET_NEWPASS -e PGPASSWORD "$CONTAINER"
              psql -U "$DUSER" -d "$DNAME" -v ON_ERROR_STOP=1 -q)
  fi

  if ! printf '%s\n' "$SQL" | "${EXEC_CMD[@]}" >/dev/null; then
    die "Запись не удалась. Проверьте имя контейнера (-c), учетные данные базы (.env POSTGRES_*), и наличие у роли прав на pgcrypto."
  fi
fi

unset ARTEX_RESET_NEWPASS
echo "✓ Пароль администратора ARTEX сброшен. Используйте пользователя ARTEX + новый пароль для входа (перезапуск сервиса не требуется)."
