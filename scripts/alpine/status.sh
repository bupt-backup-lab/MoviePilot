#!/bin/sh
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/version.py" ]; then
    ROOT_DIR="$SCRIPT_DIR"
elif [ -f "$SCRIPT_DIR/../version.py" ]; then
    ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
elif [ -f "$SCRIPT_DIR/../../version.py" ]; then
    ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
else
    ROOT_DIR="$SCRIPT_DIR"
fi
CONFIG_DIR="${CONFIG_DIR:-$ROOT_DIR/config}"
PYTHON_BIN="$ROOT_DIR/python/bin/python3"
UV_BIN="$ROOT_DIR/python/bin/uv"

echo "================================================="
echo "           MoviePilot 服务运行状态               "
echo "================================================="

if [ -f "$ROOT_DIR/version.py" ]; then
    APP_VER="$(grep "APP_VERSION" "$ROOT_DIR/version.py" | cut -d"'" -f2)"
    echo "后端版本: ${APP_VER:-unknown}"
fi
if [ -f "$ROOT_DIR/public/version.txt" ]; then
    echo "前端版本: $(cat "$ROOT_DIR/public/version.txt")"
fi
if [ -x "$PYTHON_BIN" ]; then
    echo "Python:   $("$PYTHON_BIN" --version 2>&1)"
fi
if [ -x "$UV_BIN" ]; then
    echo "uv:       $("$UV_BIN" --version 2>&1)"
fi

backend_running=false
frontend_running=false

if [ -f "$CONFIG_DIR/backend.pid" ]; then
    PID=$(cat "$CONFIG_DIR/backend.pid")
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        echo "后端状态: [运行中] (PID: $PID)"
        backend_running=true
    fi
fi
if [ "$backend_running" = false ]; then
    echo "后端状态: [已停止]"
fi

if [ -f "$CONFIG_DIR/frontend.pid" ]; then
    PID=$(cat "$CONFIG_DIR/frontend.pid")
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        echo "前端状态: [内置服务运行中] (PID: $PID)"
        frontend_running=true
    fi
fi
if [ -f "$CONFIG_DIR/nginx.pid" ]; then
    PID=$(cat "$CONFIG_DIR/nginx.pid")
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        echo "前端状态: [Nginx 运行中] (PID: $PID)"
        frontend_running=true
    fi
fi
if [ "$frontend_running" = false ]; then
    echo "前端状态: [已停止]"
fi

echo "================================================="
