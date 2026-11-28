#!/bin/sh
set -e

FOREGROUND="false"
if [ "${1:-}" = "--foreground" ] || [ "${MOVIEPILOT_FOREGROUND:-}" = "1" ]; then
    FOREGROUND="true"
fi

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
ALPINE_DIR="$ROOT_DIR/scripts/alpine"

# 1. 检查并自动修复 /dev/shm 共享内存（Android Chroot 常见缺失）
if [ ! -d "/dev/shm" ]; then
    echo "==> 检测到 /dev/shm 不存在，正在创建并尝试挂载 tmpfs..."
    mkdir -p /dev/shm
    mount -t tmpfs -o size=64M tmpfs /dev/shm 2>/dev/null || true
elif ! grep -q " /dev/shm " /proc/mounts 2>/dev/null; then
    echo "==> 挂载 /dev/shm tmpfs 共享内存..."
    mount -t tmpfs -o size=64M tmpfs /dev/shm 2>/dev/null || true
fi

# 2. 导出运行路径、前端目录与独立 Python / uv PATH
export ROOT_DIR
export PATH="$ROOT_DIR/python/bin:$PATH"
export PYTHONPATH="$ROOT_DIR"
export PYTHONUNBUFFERED="1"
export CONFIG_DIR="${CONFIG_DIR:-$ROOT_DIR/config}"
export FRONTEND_PATH="${FRONTEND_PATH:-$ROOT_DIR/public}"
export PORT="${PORT:-3001}"
export NGINX_PORT="${NGINX_PORT:-3000}"

PYTHON_BIN="$ROOT_DIR/python/bin/python3"
if [ ! -x "$PYTHON_BIN" ]; then
    echo "错误：未在 $ROOT_DIR/python/bin/ 找到内置 Python 解释器！" >&2
    exit 1
fi

mkdir -p "$CONFIG_DIR" "$CONFIG_DIR/logs" "$CONFIG_DIR/temp"

# 3. 首次运行生成默认 app.env（关闭不兼容 musl 的应用内自更新）
if [ ! -f "$CONFIG_DIR/app.env" ] && [ ! -f "$ROOT_DIR/app.env" ]; then
    echo "==> 首次运行，生成默认 $CONFIG_DIR/app.env 配置文件..."
    RANDOM_TOKEN="$("$PYTHON_BIN" -c 'import secrets; print(secrets.token_urlsafe(18))')"
    cat <<EOF > "$CONFIG_DIR/app.env"
# MoviePilot 运行环境变量 (Android Chroot Alpine)
PORT=$PORT
NGINX_PORT=$NGINX_PORT
SUPERUSER=admin
SUPERUSER_PASSWORD=adminadmin
API_TOKEN=$RANDOM_TOKEN
COOKIECLOUD_ENABLE_LOCAL=true
# 禁用应用内自更新，避免上游 release 覆盖 Alpine musl 适配层与 CJK 扩展
MOVIEPILOT_AUTO_UPDATE=false
EOF
fi

# 4. 检查并在需要时清理陈旧 PID 文件
if [ -f "$CONFIG_DIR/backend.pid" ]; then
    PID=$(cat "$CONFIG_DIR/backend.pid")
    if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
        echo "警告：MoviePilot 后端服务已经在运行中 (PID: $PID)"
        exit 0
    fi
    rm -f "$CONFIG_DIR/backend.pid"
fi

echo "================================================="
echo "   正在启动 MoviePilot 服务端 (Alpine musl)       "
echo "================================================="
echo "项目根目录:   $ROOT_DIR"
echo "配置目录:     $CONFIG_DIR"
echo "前端目录:     $FRONTEND_PATH"
echo "Web 访问端口: $NGINX_PORT"
echo "后端 API 端口: $PORT"
if command -v uv >/dev/null 2>&1; then
    echo "内置 uv 版本: $(uv --version)"
fi

cd "$ROOT_DIR"

if [ "$FOREGROUND" = "true" ]; then
    # 容器 / 前台守护模式
    "$PYTHON_BIN" "$ALPINE_DIR/frontend_server.py" \
        --port "$NGINX_PORT" \
        --backend-port "$PORT" \
        --static-dir "$FRONTEND_PATH" &
    FRONTEND_PID=$!
    echo "$FRONTEND_PID" > "$CONFIG_DIR/frontend.pid"

    trap 'kill "$FRONTEND_PID" 2>/dev/null || true; rm -f "$CONFIG_DIR/frontend.pid" "$CONFIG_DIR/backend.pid"' EXIT INT TERM
    exec "$PYTHON_BIN" -m app.main
fi

# 5. 后台启动后端
nohup "$PYTHON_BIN" -m app.main > "$CONFIG_DIR/logs/backend.stdout.log" 2>&1 &
BACKEND_PID=$!
echo "$BACKEND_PID" > "$CONFIG_DIR/backend.pid"
echo "==> 后端服务已启动 (PID: $BACKEND_PID)"

# 6. 启动前端服务（优先 Nginx，备选内置轻量代理）
if command -v nginx >/dev/null 2>&1; then
    echo "==> 检测到系统已安装 Nginx，配置并启动 Nginx 前端反代..."
    sed -e "s|\${CONFIG_DIR}|$CONFIG_DIR|g" \
        -e "s|\${ROOT_DIR}|$ROOT_DIR|g" \
        -e "s|\${PORT}|$PORT|g" \
        -e "s|\${NGINX_PORT}|$NGINX_PORT|g" \
        "$ALPINE_DIR/nginx.conf.template" > "$CONFIG_DIR/nginx.conf"

    nginx -c "$CONFIG_DIR/nginx.conf"
    echo "==> Nginx 前端服务已启动"
else
    echo "==> 未安装 Nginx，启动内置轻量前端代理服务 (零额外依赖)..."
    nohup "$PYTHON_BIN" "$ALPINE_DIR/frontend_server.py" \
        --port "$NGINX_PORT" \
        --backend-port "$PORT" \
        --static-dir "$FRONTEND_PATH" > "$CONFIG_DIR/logs/frontend.stdout.log" 2>&1 &
    FRONTEND_PID=$!
    echo "$FRONTEND_PID" > "$CONFIG_DIR/frontend.pid"
    echo "==> 前端服务已启动 (PID: $FRONTEND_PID)"
fi

# 7. 快速存活校验
sleep 2
if ! kill -0 "$BACKEND_PID" 2>/dev/null; then
    echo "错误：后端进程启动后异常退出，请查看日志: $CONFIG_DIR/logs/backend.stdout.log" >&2
    exit 1
fi

echo "================================================="
echo "MoviePilot 启动成功！"
echo "访问地址: http://<你的设备IP>:$NGINX_PORT"
echo "默认账号: admin"
echo "默认密码: adminadmin"
echo "查看状态: $ROOT_DIR/status.sh"
echo "查看日志: tail -f $CONFIG_DIR/logs/backend.stdout.log"
echo "================================================="
