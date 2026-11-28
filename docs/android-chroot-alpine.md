# MoviePilot v3 — Android Chroot Alpine (aarch64-musl) 适配说明与使用教程

本分支（`android-chroot-alpine`）基于上游 `jxxghp/MoviePilot` 的 `v3` 分支构建，专为 **Android Chroot / Alpine Linux (`aarch64` / `musl libc`)** 轻量运行环境定制便携运行包与容器镜像。

> **分支设计原则**：`v3` 分支与上游完全一致、不做任何修改；所有适配脚本、构建工作流与文档均收敛在 `scripts/alpine/`、`.github/workflows/build-musl-alpine.yml` 与 `docs/android-chroot-alpine.md`，**零侵入上游核心源码（`app/`、`pyproject.toml`、`uv.lock`、`version.py`）**，确保后续同步上游时几乎零冲突。

---

## 一、相比上游修改与新增了什么

本分支未修改任何上游 `app/` 业务代码，仅新增以下构建、运行与发布文件：

| 文件路径 | 作用与修改要点 |
|---|---|
| `.github/workflows/build-musl-alpine.yml` | 新增 GitHub Actions 工作流：通过 QEMU + `alpine:3.21` (`linux/arm64`) 构建便携运行包，生成 `.sha256` 校验并上传 Artifact；手动触发时支持自动发布 **GitHub Releases** 与推送 **GitHub Packages (GHCR)** ARM64 镜像。 |
| `scripts/alpine/build-bundle.sh` | 便携包构建脚本：下载独立版 Python 3.14 (`aarch64-unknown-linux-musl`) 与 `uv`（同时打入 `python/bin/uv`），校验 `uv.lock` 后仅导出安装 `runtime-standard` 依赖，过滤无 musl 支持的 `playwright` / `cloakbrowser` 并注入与 `uv.lock` 版本一致的兼容桩及 `.dist-info` 元数据，编译 `libfts5_cjk.so` 到 `python/lib/moviepilot/`，拉取对应版本前端、站点规则（创建 `musl` 符号链接）与官方内置插件并生成 `bundle-manifest.json`。 |
| `scripts/alpine/Dockerfile` | 基于 `alpine:3.21` (`linux/arm64`) 封装便携运行包，供推送至 GitHub Packages (GHCR) 使用。 |
| `scripts/alpine/start.sh` | Alpine 启停入口：自动检查/挂载 `/dev/shm`、把 `python/bin` 加入 `PATH`（使 `python3` 与内置 `uv` 直接可用）、正确导出 `FRONTEND_PATH`、首次运行自动生成合法随机 `API_TOKEN` 并默认关闭 `MOVIEPILOT_AUTO_UPDATE`、优先使用系统 `nginx` 或回退到内置轻量代理；支持 `--foreground` 前台容器模式。 |
| `scripts/alpine/stop.sh` | 优雅停止后端、内置前端代理及本地 Nginx 进程并清理 PID 文件。 |
| `scripts/alpine/status.sh` | 查看前后端版本、Python / `uv` 版本以及各服务进程运行状态。 |
| `scripts/alpine/frontend_server.py` | 零额外依赖的 Python 多线程静态资源与反向代理服务（托管 `/public`、SPA 路由回退、代理 `/api` 与 `/cookiecloud`，支持 `read1` 实时流式推送 SSE 日志）。 |
| `scripts/alpine/nginx.conf.template` | 可选的本地 Nginx 反向代理配置模板（系统已安装 `nginx` 时由 `start.sh` 自动渲染使用）。 |
| `docs/android-chroot-alpine.md` | 本文档：改动说明、使用教程、能力边界与上游同步指南。 |

### 关键适配细节（`uv`、版本与原生库）

1. **`uv` 内置与环境一致性**：
   - 将 `aarch64-unknown-linux-musl` 独立二进制 `uv` 同时放入运行时 `python/bin/uv` 并将 `$ROOT_DIR/python/bin` 加入 `PATH`，匹配宿主 `app/adapters/system/package.py` 的 `find_uv(python_bin)` 查找策略，插件安装依赖时可直接调用同一版 `uv`。
   - 构建时执行 `uv lock --check` 并使用与上游 `Dockerfile` 一致的 `--locked --no-default-groups --group runtime-standard --no-emit-project`，避免安装无 `musl` 二进制轮子的包及开发依赖；同时将 `uv.lock` 与 `pyproject.toml` 一并打入运行目录，确保运行期依赖健康检查路径完整。
2. **无头浏览器兼容桩与 `.dist-info` 元数据**：
   - 从 `uv.lock` 动态读取 `cloakbrowser` 与 `playwright` 的锁定版本号，注入兼容桩模块（修复 `resolve_license_key(license_key)` 传参与 `BrowserType` 方法签名），并生成对应 `.dist-info` 元数据，使 `importlib.metadata` 与 `scripts/verify_runtime_profile.py`（含 `app/doctor/dependencies.py --full` 及排除 `pyproject.toml` 声明的 `exclude-dependencies` 如 `oss2 -> crcmod` 后的 `uv pip check`）全部通过。
3. **版本读取与自更新保护**：
   - `start.sh` 显式导出 `FRONTEND_PATH="$ROOT_DIR/public"`，保证 `app/runtime/version.py` 正确读取前端 `version.txt`（而非默认回退到 `/public`）。
   - 首次初始化生成的 `config/app.env` 默认写入 `MOVIEPILOT_AUTO_UPDATE=false` 并生成 ≥16 位的随机 `API_TOKEN`，避免应用内自更新下载标准发行包覆盖 Alpine 适配脚本，并消除短令牌告警。
4. **CJK 全文检索扩展路径对齐**：
   - `libfts5_cjk.so` 在 Alpine 容器内原生编译并放置于 `python/lib/moviepilot/libfts5_cjk.so`（即 `Path(sys.prefix) / "lib/moviepilot/libfts5_cjk.so"`），确保智能体历史消息中文分词检索可直接加载。
5. **站点认证库兼容（`gcompat`）**：
   - 上游 `sites.cpython-314-aarch64-linux-gnu.so` 为 glibc 编译，构建脚本额外建立 `sites.cpython-314-aarch64-linux-musl.so` 与 `sites.so` 软链接，运行环境安装 `gcompat` 即可直接加载。

---

## 二、具体使用教程

### 1. 环境准备

- **设备架构**：ARM64 / `aarch64`（绝大多数现代 Android 手机/平板/电视盒子）。
- **运行环境**：Android Root 后的 Alpine Linux Chroot（如 Linux Deploy、Termux + chroot、Magisk chroot 等），内核建议 3.18+，推荐 Alpine 3.19 ~ 3.21。
- **在 Alpine Chroot 内安装基础系统依赖**：

```sh
apk update
apk add --no-cache bash curl gcompat ca-certificates tzdata
```

> **提示**：`gcompat` 为必需包，用于加载官方站点规则认证二进制 `sites.cpython-314-aarch64-linux-gnu.so`。如需使用系统 Nginx 替代内置 Python 反代，可额外执行 `apk add --no-cache nginx`（可选）。

---

### 2. 部署方式一：从 GitHub Releases 下载便携运行包（推荐用于 Android Chroot）

1. 前往仓库的 **Releases** 页面，下载最新 `*-alpine-aarch64` 标签下的：
   - `moviepilot-v3-alpine-aarch64.tar.gz`
   - `moviepilot-v3-alpine-aarch64.tar.gz.sha256`（可选校验）
2. 在 Alpine Chroot 中解压并启动：

```sh
mkdir -p /opt/moviepilot
cd /opt/moviepilot

# 可选：校验安装包完整性
sha256sum -c moviepilot-v3-alpine-aarch64.tar.gz.sha256

# 解压运行包
tar -xzf moviepilot-v3-alpine-aarch64.tar.gz

# 启动服务（后台运行）
./start.sh
```

3. 常用运维命令：

```sh
# 查看版本、Python/uv 信息及前后端进程状态
./status.sh

# 停止全部服务
./stop.sh

# 查看运行日志
tail -f config/logs/backend.stdout.log
tail -f config/logs/moviepilot.log
```

4. **访问 Web UI**：
   - 浏览器打开：`http://<手机或设备局域网IP>:3000`
   - 默认用户名：`admin`
   - 默认密码：`adminadmin`（首次登录后请立即在设置中修改）

---

### 3. 部署方式二：从 GitHub Packages (GHCR) 使用 ARM64 Alpine 容器

如果你在 ARM64 设备（如 Alpine 服务器、树莓派、支持 Docker 的设备）运行容器，可直接拉取 GitHub Packages 镜像：

```sh
docker run -d \
  --name moviepilot-alpine \
  --platform linux/arm64 \
  -p 3000:3000 \
  -v /path/to/config:/config \
  ghcr.io/<你的GitHub用户名或组织>/moviepilot-alpine:alpine-aarch64-latest
```

---

### 4. 修改端口、配置目录与环境变量

首次运行 `./start.sh` 会自动在 `config/app.env` 生成配置：

```dotenv
PORT=3001
NGINX_PORT=3000
SUPERUSER=admin
SUPERUSER_PASSWORD=adminadmin
API_TOKEN=<自动生成的随机安全令牌>
COOKIECLOUD_ENABLE_LOCAL=true
MOVIEPILOT_AUTO_UPDATE=false
```

- **修改 Web 访问端口**：编辑 `config/app.env` 中的 `NGINX_PORT`（或启动前 `export NGINX_PORT=3080`），然后 `./stop.sh && ./start.sh` 重启生效。
- **自定义配置目录**：启动/停止/状态脚本均支持 `CONFIG_DIR` 环境变量，例如：
  ```sh
  CONFIG_DIR=/data/mp-config ./start.sh
  ```
- **前台运行模式**（用于 Supervisor、OpenRC 或容器守护）：
  ```sh
  ./start.sh --foreground
  ```

---

### 5. 站点 Cookie 同步配置（替代无头浏览器）

由于 Android Chroot + musl 环境无法运行官方 Chromium / Playwright：
1. 默认已开启内置本地 CookieCloud 服务（`COOKIECLOUD_ENABLE_LOCAL=true`）。
2. 在电脑或手机浏览器安装 **CookieCloud** 插件，将服务器地址填为 `http://<设备IP>:3000/cookiecloud`，设置你的 UUID 与端到端加密密码并上传 Cookie。
3. 在 MoviePilot **设定 -> 站点 -> CookieCloud** 中填写相同的本地地址、UUID 与密码即可自动同步站点 Cookie（也可手动填写各站点 Cookie 或使用站点 API Token / Passkey）。

---

### 6. 手动触发 GitHub Actions 或本地构建

- **GitHub Actions 构建发布**：
  1. 进入仓库 **Actions -> Build Android Chroot Alpine (aarch64 musl)**。
  2. 点击 **Run workflow**，选择分支 `android-chroot-alpine`，按需勾选 `create_release`（发布 GitHub Release）与 `publish_ghcr`（推送 GitHub Packages），运行完成后即可自动生成发布产物。
- **本地 Alpine ARM64 容器构建**（需本机支持 `linux/arm64` Docker 或 QEMU）：
  ```sh
  docker run --rm --platform linux/arm64 -v "$PWD:/workspace" alpine:3.21 sh -c "
    apk add --no-cache bash curl tar zstd gcc musl-dev linux-headers git jq unzip &&
    /workspace/scripts/alpine/build-bundle.sh /workspace/dist/moviepilot-v3-alpine-aarch64.tar.gz
  "
  ```

---

### 7. 常见排障

- **后端启动报 `ModuleNotFoundError` 或缺少 `libstdc++` / `glibc` 符号**：确认已在宿主 Alpine 中执行 `apk add --no-cache bash curl gcompat ca-certificates tzdata`。
- **多进程/共享内存异常**：`start.sh` 会尝试自动创建并挂载 `/dev/shm`；若宿主 Chroot 权限受限无法 `mount`，请在进入 Chroot 前由 Android 宿主机脚本预先挂载好 `/dev/shm`（`tmpfs`）。
- **页面静态资源异常或版本显示异常**：确认运行 `./start.sh` 而非直接裸跑 `python3 -m app.main`，确保 `FRONTEND_PATH`、`PYTHONPATH` 与 `PATH` 均已正确导出。

---

## 三、能力边界：能做什么 vs 不能做什么

| 类别 | 功能说明 | 支持情况 | 备注 / 替代方案 |
|---|---|---|---|
| **核心自动化** | 订阅管理、TMDB/豆瓣媒体识别、目录整理/硬链接/软链接、重命名刮削 | ✅ 完全支持 | 与标准版一致 |
| **下载器对接** | qBittorrent、Transmission 等下载器联动与做种管理 | ✅ 完全支持 | 需注意 Android 存储挂载路径权限 |
| **媒体服务器联动** | Emby、Jellyfin、Plex 媒体库刷新与同步 | ✅ 完全支持 | 与标准版一致 |
| **站点索引与签到** | 常规 HTTP/API 站点、需要 Cookie 的站点、本地内置 CookieCloud | ✅ 完全支持 | `sites.*.so` 通过 `gcompat` 兼容加载 |
| **消息通知与 AI Agent** | Telegram、微信、Slack、Webhook、AI 对话与 CJK 历史全文检索 | ✅ 完全支持 | 内置预编译 `libfts5_cjk.so` |
| **插件系统** | 预置官方插件市场与大部分纯 Python 插件、通过内置 `uv` 安装纯 Python 依赖 | ✅ 大部分支持 | 含 glibc 专用二进制或依赖 Chromium 的插件除外 |
| **Web 管理界面** | 完整 Vue3 前端、API 反代与日志实时流 | ✅ 完全支持 | 优先 Nginx，无 Nginx 时自动启用 `frontend_server.py` |
| **无头浏览器仿真** | Playwright / CloakBrowser 自动过盾、浏览器截图与网页自动化登录 | ❌ **不支持** | 已注入兼容桩避免崩溃；请改用 **CookieCloud** 或外置独立的 **FlareSolverr** 容器/服务 |
| **应用内自动更新** | Web UI 内点击一键更新主程序代码 | ❌ **不建议/默认关闭** | 上游发行包不含 musl 依赖与 Alpine 适配脚本；请通过下载新 Release 或重跑 CI 覆盖升级（保留 `config/` 目录即可） |
| **系统级桌面/托盘与外部工具** | `pystray` 桌面托盘、`ffmpeg` / `rclone` 内置二进制、PostgreSQL 客户端工具 | ⚠️ **按需手动安装** | 便携包未打包 `ffmpeg`/`rclone`，需要时请直接在 Alpine 中执行 `apk add ffmpeg rclone` |

---

## 四、后续上游更新了，如何同步与升级

### 1. 保持 `v3` 分支与上游完全一致

```sh
# 首次配置上游仓库（如已添加可跳过）
git remote add upstream https://github.com/jxxghp/MoviePilot.git

# 拉取上游最新 v3 并快进本地与 origin 的 v3 分支
git fetch upstream v3
git checkout v3
git merge --ff-only upstream/v3
git push origin v3
```

### 2. 将上游更新同步到 `android-chroot-alpine` 分支

推荐采用 **rebase**（保持分支提交历史始终干净，仅在 `v3` 之上保留少数几个 Alpine 适配提交）或 **merge**：

```sh
git checkout android-chroot-alpine

# 方式 A：Rebase（推荐，历史最干净）
git rebase v3
# 如推送到个人 fork：
git push --force-with-lease origin android-chroot-alpine

# 方式 B：Merge（不改写历史）
# git merge v3
# git push origin android-chroot-alpine
```

> **说明**：由于本分支所有改动均位于独立文件（`scripts/alpine/`、`.github/workflows/build-musl-alpine.yml`、`docs/android-chroot-alpine.md`），只要上游 `pyproject.toml` / `uv.lock` 更新了依赖，`build-bundle.sh` 会在下次构建时自动按新 `uv.lock` 重新锁定依赖并同步 `cloakbrowser`/`playwright` 桩版本号，无需人工修改版本号。

### 3. 上游升级后的检查清单

1. 推送 `android-chroot-alpine` 后，确认 GitHub Actions 构建通过，或手动 **Run workflow** 发布新版 Release 与 GHCR 镜像。
2. 如上游升级了 `version.py` 中的 `APP_VERSION` / `FRONTEND_VERSION`，Release 标签会自动同步为 `<APP_VERSION>-alpine-aarch64`。
3. 如上游更改了 `pyproject.toml` 中的 Python 主版本要求（例如从 `3.14` 升级），需同步检查 `scripts/alpine/build-bundle.sh` 中的 `PYTHON_RELEASE_TAG` / `PYTHON_VERSION` 与 `sites.cpython-*` 资源文件名。
4. 在手机/设备端升级时：**保留原有 `config/` 目录（数据库、配置、日志、插件数据）**，覆盖解压新版运行包后重新执行 `./stop.sh && ./start.sh` 即可完成平滑升级。
