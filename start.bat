@echo off
rem Переключение консоли на UTF-8, иначе китайские символы в этом файле будут неверными в GBK-терминале.
chcp 65001 >nul 2>&1
rem Скрипт запуска и обслуживания ARTEX (Windows)
rem
rem Применение:
rem   start.bat                  запустить вForeground (Ctrl-C останавливает)
rem   start.bat -addr :9000      дополнительные параметры передаются artex
rem
rem Он делает только одну вещь: запускает artex.exe; после выхода процесса по коду выхода
rem решает, нужно ли повторять запуск.
rem
rem   0      нормальный выход пользователя        → выход из цикла
rem   75     запрос на перезагрузку              → сразу перезапустить (кликнули «обновить» или «откат» в интерфейсе)
rem   прочие ошибки                       → отложенный перезапуск (1→2→4… максимум 60 сек)
rem
rem Загрузка, проверка SHA256, замена не здесь — всё это делает сам artex при запуске
rem (package selfupdate). Скрипт остаётся максимально простым, см. комментарии в start.sh.

setlocal enabledelayedexpansion
cd /d "%~dp0"

set "BIN=artex.exe"
if not exist "%BIN%" (
	echo [artex] Не найден исполняемый файл %BIN% 1>&2
	exit /b 1
)

set "RESTART_CODE=75"
set "MAX_DELAY=60"
set /a delay=1

:loop
"%BIN%" %*
set "code=!ERRORLEVEL!"

if "!code!"=="0" (
	echo [artex] Корректный выход
	exit /b 0
)

if "!code!"=="%RESTART_CODE%" (
	rem Обновление/откат готовы: после перезапуска artex при старте выполнит смену.
	echo [artex] Запрос на перезагрузку (применить новую версию)…
	set /a delay=1
	goto loop
)

echo [artex] Аномальный выход ^(code=!code!^), !delay!s до перезапуска 1>&2
rem timeout в перенаправленной консоли может не сработать, используем ping в качестве запасного (задержка N секунд требует N+1 пингов).
set /a pings=!delay!+1
ping -n !pings! 127.0.0.1 >nul 2>&1
set /a delay=!delay!*2
if !delay! gtr %MAX_DELAY% set /a delay=%MAX_DELAY%
goto loop
