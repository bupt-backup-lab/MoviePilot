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

stop_pid_file() {
    label="$1"
    pid_file="$2"
    if [ ! -f "$pid_file" ]; then
        return 0
    fi
    pid="$(cat "$pid_file" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        echo "正在终止${label}进程 (PID: $pid)..."
        kill "$pid" 2>/dev/null || true
        i=0
        while [ "$i" -lt 10 ]; do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 1
            i=$((i + 1))
        done
        if kill -0 "$pid" 2>/dev/null; then
            echo "${label}未及时退出，执行强制终止 (PID: $pid)..."
            kill -9 "$pid" 2>/dev/null || true
        fi
    fi
    rm -f "$pid_file"
}

echo "==> 正在停止 MoviePilot 服务..."
stop_pid_file "后端" "$CONFIG_DIR/backend.pid"
stop_pid_file "内置前端代理" "$CONFIG_DIR/frontend.pid"
stop_pid_file "Nginx 前端" "$CONFIG_DIR/nginx.pid"
echo "==> MoviePilot 已完全停止。"
