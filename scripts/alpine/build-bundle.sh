#!/bin/sh
set -eu

OUTPUT_TAR="${1:-/workspace/dist/moviepilot-v3-alpine-aarch64.tar.gz}"
WORKSPACE="${WORKSPACE:-/workspace}"
STAGE_DIR="/tmp/bundle_stage"

PYTHON_RELEASE_TAG="${PYTHON_RELEASE_TAG:-20261124}"
PYTHON_VERSION="${PYTHON_VERSION:-3.14.10}"
UV_VERSION="${UV_VERSION:-latest}"

echo "==> [1/8] 初始化临时构建目录: $STAGE_DIR"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

echo "==> [2/8] 下载并解压 standalone Python ${PYTHON_VERSION} (aarch64-unknown-linux-musl)..."
PYTHON_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PYTHON_RELEASE_TAG}/cpython-${PYTHON_VERSION}%2B${PYTHON_RELEASE_TAG}-aarch64-unknown-linux-musl-install_only_stripped.tar.gz"
curl -fsSL --retry 3 --retry-delay 2 "$PYTHON_URL" -o /tmp/python.tar.gz
tar -xzf /tmp/python.tar.gz -C "$STAGE_DIR"
PYTHON_BIN="$STAGE_DIR/python/bin/python3"
test -x "$PYTHON_BIN"
echo "Python 就绪: $("$PYTHON_BIN" --version)"

echo "==> [3/8] 下载并安装 uv (aarch64-unknown-linux-musl, 版本: ${UV_VERSION})..."
if [ "$UV_VERSION" = "latest" ]; then
    UV_URL="https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-unknown-linux-musl.tar.gz"
else
    UV_URL="https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-aarch64-unknown-linux-musl.tar.gz"
fi
curl -fsSL --retry 3 --retry-delay 2 "$UV_URL" -o /tmp/uv.tar.gz
tar -xzf /tmp/uv.tar.gz -C /tmp
cp /tmp/uv-aarch64-unknown-linux-musl/uv /usr/local/bin/uv
cp /tmp/uv-aarch64-unknown-linux-musl/uv "$STAGE_DIR/python/bin/uv"
chmod +x /usr/local/bin/uv "$STAGE_DIR/python/bin/uv"
UV_ACTUAL_VERSION="$("$STAGE_DIR/python/bin/uv" --version)"
echo "uv 就绪: $UV_ACTUAL_VERSION"

echo "==> [4/8] 校验 uv.lock 并安装 runtime-standard 依赖 (过滤无 musl 轮子的无头浏览器)..."
cd "$WORKSPACE"
/usr/local/bin/uv lock --check
/usr/local/bin/uv export \
    --python "$PYTHON_BIN" \
    --locked \
    --no-default-groups \
    --group runtime-standard \
    --no-emit-project \
    --no-hashes > /tmp/requirements.txt

# 校验 uv 版本满足 pyproject.toml 要求，并过滤掉无 musl 支持的 playwright / cloakbrowser
"$PYTHON_BIN" - <<'PYEOF'
import tomllib
from pathlib import Path

with open("pyproject.toml", "rb") as f:
    pyproject = tomllib.load(f)

required_uv = ((pyproject.get("tool") or {}).get("uv") or {}).get("required-version", "")
print(f"pyproject.toml 声明的 uv 版本要求: {required_uv or '未限制'}")

excluded = {"playwright", "cloakbrowser"}
out_lines = []
with open("/tmp/requirements.txt", "r", encoding="utf-8") as fin:
    for line in fin:
        cleaned = line.strip()
        if not cleaned or cleaned.startswith("#") or cleaned.startswith("--"):
            continue
        pkg_part = cleaned.split(";", 1)[0].split("@", 1)[0].split("[", 1)[0]
        for sep in ("===", "==", "!=", "~=", ">=", "<=", ">", "<"):
            pkg_part = pkg_part.split(sep, 1)[0]
        pkg_name = pkg_part.strip().lower().replace("-", "_").replace(".", "_")
        if pkg_name in excluded:
            print(f"跳过无 musl 兼容的依赖: {cleaned}")
            continue
        out_lines.append(line)

Path("/tmp/requirements-musl.txt").write_text("".join(out_lines), encoding="utf-8")
PYEOF

/usr/local/bin/uv pip install --python "$PYTHON_BIN" --no-cache -r /tmp/requirements-musl.txt

# 注入带 .dist-info 元数据的无头浏览器兼容桩模块，保证 importlib.metadata 与 uv pip check 正常通过
SITE_PACKAGES="$("$PYTHON_BIN" -c 'import site; print(site.getsitepackages()[0])')"
export SITE_PACKAGES
"$PYTHON_BIN" - <<'PYEOF'
import os
import tomllib
from pathlib import Path

with open("uv.lock", "rb") as f:
    lock_data = tomllib.load(f)

versions = {}
for pkg in lock_data.get("package", []):
    name = pkg.get("name")
    if name in ("cloakbrowser", "playwright"):
        versions[name] = pkg["version"]

cloak_ver = versions.get("cloakbrowser", "0.6.5")
pw_ver = versions.get("playwright", "1.62.0")
site_pkg = Path(os.environ["SITE_PACKAGES"])

def write_file(rel: str, content: str) -> None:
    target = site_pkg / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(content, encoding="utf-8")

def write_dist_info(pkg_name: str, version: str, summary: str) -> None:
    dist_dir = f"{pkg_name}-{version}.dist-info"
    write_file(
        f"{dist_dir}/METADATA",
        f"Metadata-Version: 2.1\nName: {pkg_name}\nVersion: {version}\nSummary: {summary}\n",
    )
    write_file(
        f"{dist_dir}/WHEEL",
        "Wheel-Version: 1.0\nGenerator: moviepilot-alpine-stub\nRoot-Is-Purelib: true\nTag: py3-none-any\n",
    )
    write_file(f"{dist_dir}/INSTALLER", "uv\n")
    write_file(f"{dist_dir}/top_level.txt", f"{pkg_name}\n")

write_file(
    "cloakbrowser/__init__.py",
    f'''"""
Android Chroot Alpine 兼容桩。

musl libc 与老版本内核缺少现代 Chromium 支持，无头浏览器功能已禁用。
"""

__version__ = "{cloak_ver}"


def _unsupported(*args, **kwargs):
    """
    在调用无头浏览器启动接口时抛出明确提示。
    """
    raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持无头 Chromium 浏览器，请改用 CookieCloud 同步站点 Cookie。")


launch = _unsupported
launch_async = _unsupported
launch_context = _unsupported
launch_context_async = _unsupported
launch_persistent_context = _unsupported
launch_persistent_context_async = _unsupported
''',
)

write_file(
    "cloakbrowser/license.py",
    '''"""
cloakbrowser 授权解析兼容桩。
"""


def resolve_license_key(license_key=None, *args, **kwargs):
    """
    兼容带参数或不带参数的 license_key 解析调用。
    """
    return license_key or ""
''',
)

write_file(
    "cloakbrowser/browser.py",
    '''"""
cloakbrowser 浏览器模块占位，供运行时清理逻辑安全检查。
"""
''',
)

write_file(
    "playwright/__init__.py",
    f'''"""
Playwright 兼容桩模块。
"""

__version__ = "{pw_ver}"
''',
)

write_file("playwright/_impl/__init__.py", "")

write_file(
    "playwright/_impl/_connection.py",
    '''"""
Playwright 连接边界兼容桩。
"""


class Connection:
    """
    提供与宿主浏览器保护钩子兼容的静态包装方法。
    """

    @staticmethod
    def wrap_api_call(func, *args, **kwargs):
        return func

    @staticmethod
    def wrap_api_call_sync(func, *args, **kwargs):
        return func
''',
)

write_file(
    "playwright/async_api/__init__.py",
    '''"""
Playwright 异步 API 兼容桩。
"""


class BrowserType:
    """
    阻止在 musl 环境拉起异步 Playwright 浏览器。
    """

    async def launch(self, *args, **kwargs):
        raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")

    async def launch_persistent_context(self, *args, **kwargs):
        raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")


def async_playwright():
    raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")
''',
)

write_file(
    "playwright/sync_api/__init__.py",
    '''"""
Playwright 同步 API 兼容桩。
"""


class BrowserType:
    """
    阻止在 musl 环境拉起同步 Playwright 浏览器。
    """

    def launch(self, *args, **kwargs):
        raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")

    def launch_persistent_context(self, *args, **kwargs):
        raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")


def sync_playwright():
    raise RuntimeError("当前环境 (Android Chroot Alpine musl) 不支持 Playwright 无头浏览器")
''',
)

write_dist_info("cloakbrowser", cloak_ver, "MoviePilot Android Chroot Alpine stub for cloakbrowser")
write_dist_info("playwright", pw_ver, "MoviePilot Android Chroot Alpine stub for playwright")
print(f"已注入兼容桩及元数据: cloakbrowser=={cloak_ver}, playwright=={pw_ver}")
PYEOF

echo "==> [5/8] 校验运行依赖完整性与原生态库加载..."
PATH="$STAGE_DIR/python/bin:$PATH" PYTHONPATH="$WORKSPACE" "$PYTHON_BIN" \
    "$WORKSPACE/scripts/verify_runtime_profile.py" \
    --expected-profile standard \
    --expected-system Linux \
    --expected-machine aarch64

echo "==> [6/8] 编译并验证 CJK 全文检索扩展 (libfts5_cjk.so -> python/lib/moviepilot/)..."
"$PYTHON_BIN" "$WORKSPACE/native/fts5_cjk/install.py" --output "$STAGE_DIR/python/lib/moviepilot/libfts5_cjk.so"
"$PYTHON_BIN" "$WORKSPACE/native/fts5_cjk/install.py" --check
test -f "$STAGE_DIR/python/lib/moviepilot/libfts5_cjk.so"

echo "==> [7/8] 下载前端 UI、站点资源包、内置插件并同步运行文件..."
APP_VER="$(grep "APP_VERSION" "$WORKSPACE/version.py" | cut -d"'" -f2)"
FRONTEND_VER="$(grep "FRONTEND_VERSION" "$WORKSPACE/version.py" | cut -d"'" -f2)"

mkdir -p "$STAGE_DIR/public"
curl -fsSL --retry 3 --retry-delay 2 \
    "https://github.com/jxxghp/MoviePilot-Frontend/releases/download/${FRONTEND_VER}/dist.zip" \
    -o /tmp/dist.zip
rm -rf /tmp/frontend-src
unzip -q /tmp/dist.zip -d /tmp/frontend-src
cp -a /tmp/frontend-src/dist/. "$STAGE_DIR/public/"
test -f "$STAGE_DIR/public/index.html"
if [ ! -f "$STAGE_DIR/public/version.txt" ]; then
    printf '%s\n' "$FRONTEND_VER" > "$STAGE_DIR/public/version.txt"
fi

# 拷贝主程序源码、数据库迁移、默认配置与锁文件
cp -r "$WORKSPACE/app" "$STAGE_DIR/"
cp -r "$WORKSPACE/database" "$STAGE_DIR/"
cp -r "$WORKSPACE/config" "$STAGE_DIR/"
cp "$WORKSPACE/version.py" "$STAGE_DIR/"
cp "$WORKSPACE/pyproject.toml" "$STAGE_DIR/"
cp "$WORKSPACE/uv.lock" "$STAGE_DIR/"

mkdir -p "$STAGE_DIR/scripts/alpine"
cp -r "$WORKSPACE/scripts/alpine/." "$STAGE_DIR/scripts/alpine/"
cp "$STAGE_DIR/scripts/alpine/start.sh" "$STAGE_DIR/start.sh"
cp "$STAGE_DIR/scripts/alpine/stop.sh" "$STAGE_DIR/stop.sh"
cp "$STAGE_DIR/scripts/alpine/status.sh" "$STAGE_DIR/status.sh"
chmod +x "$STAGE_DIR"/*.sh "$STAGE_DIR/scripts/alpine"/*.sh

# 站点规则与认证二进制（创建 musl 扩展名兼容符号链接）
mkdir -p "$STAGE_DIR/app/application/site"
curl -fsSL --retry 3 --retry-delay 2 \
    "https://raw.githubusercontent.com/jxxghp/MoviePilot-Resources/main/resources.v3/user.sites.v3.bin" \
    -o "$STAGE_DIR/app/application/site/user.sites.v3.bin"
curl -fsSL --retry 3 --retry-delay 2 \
    "https://raw.githubusercontent.com/jxxghp/MoviePilot-Resources/main/resources.v3/sites.cpython-314-aarch64-linux-gnu.so" \
    -o "$STAGE_DIR/app/application/site/sites.cpython-314-aarch64-linux-gnu.so"
ln -sf "sites.cpython-314-aarch64-linux-gnu.so" "$STAGE_DIR/app/application/site/sites.cpython-314-aarch64-linux-musl.so"
ln -sf "sites.cpython-314-aarch64-linux-gnu.so" "$STAGE_DIR/app/application/site/sites.so"

# 官方内置插件
curl -fsSL --retry 3 --retry-delay 2 \
    "https://github.com/jxxghp/MoviePilot-Plugins/archive/main.zip" \
    -o /tmp/plugins.zip
rm -rf /tmp/plugins-src
unzip -q /tmp/plugins.zip -d /tmp/plugins-src
plugin_dir="$(find /tmp/plugins-src -mindepth 1 -maxdepth 1 -type d -print -quit)"
mkdir -p "$STAGE_DIR/app/plugins"
cp -a "$plugin_dir/plugins.v3/." "$STAGE_DIR/app/plugins/"

# 写入构建清单元信息，便于运行期与排障确认版本
SOURCE_COMMIT="$(git -C "$WORKSPACE" rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat <<EOF > "$STAGE_DIR/scripts/alpine/bundle-manifest.json"
{
  "app_version": "${APP_VER}",
  "frontend_version": "${FRONTEND_VER}",
  "python_version": "${PYTHON_VERSION}",
  "uv_version": "${UV_ACTUAL_VERSION}",
  "arch": "aarch64-linux-musl",
  "source_commit": "${SOURCE_COMMIT}",
  "built_at": "${BUILT_AT}"
}
EOF

echo "==> [8/8] 打包归档为: $OUTPUT_TAR"
mkdir -p "$(dirname "$OUTPUT_TAR")"
tar -czf "$OUTPUT_TAR" -C "$STAGE_DIR" .

cd "$(dirname "$OUTPUT_TAR")"
sha256sum "$(basename "$OUTPUT_TAR")" > "$(basename "$OUTPUT_TAR").sha256"
chmod -R a+rw "$(dirname "$OUTPUT_TAR")"

ls -lh "$OUTPUT_TAR"*
echo "==> 构建完成！"
