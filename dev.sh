#!/usr/bin/env bash
# Режим разработки: backend (:8787) + прокси трафика (:8788) и frontend next dev (:5173) работают вместе.
# frontend /api проксируется на backend; Ctrl-C завершает всё.
#
# Способ с единым бинарником (с встроенным frontend) см. в разделе «Единый бинарник» в README, этот скрипт не используется.
set -euo pipefail
cd "$(dirname "$0")"

# При выходе завершить все дочерние процессы внутри этой группы процессов (backend + frontend).
cleanup() { kill 0 2>/dev/null || true; }
trap cleanup EXIT INT TERM

# backend (обычный go run, без встроенного frontend); количество рабочих агентов в «Системных настройках».
go run ./cmd/artex -addr :8787 -proxy 127.0.0.1:8788 &

# frontend с горячей перезагрузкой (Vite/Next dev сервер, /api проксируется на :8787).
( cd web && npm run dev ) &

echo "[dev] backend :8787 / прокси :8788 / frontend http://localhost:5173  (Ctrl-C для выхода)"
wait
