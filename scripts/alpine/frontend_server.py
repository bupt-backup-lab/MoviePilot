#!/usr/bin/env python3
"""
轻量级前端静态托管与 API 反向代理服务。

用于在未安装 Nginx / Node.js 的 Alpine 极简环境中独立托管 MoviePilot 前端，
支持流式响应（如 SSE 日志推送）、SPA 单页路由回退与基础路径安全校验。
"""

from __future__ import annotations

import argparse
import http.server
import socketserver
import sys
import urllib.error
import urllib.request
from pathlib import Path


class ProxyAndSPAHandler(http.server.SimpleHTTPRequestHandler):
    """
    支持反向代理 `/api`、`/cookiecloud` 与 Vue SPA 单页回退的 HTTP 处理器。

    :cvar backend_host: 后端 FastAPI 服务监听地址
    :cvar backend_port: 后端 FastAPI 服务监听端口
    :cvar static_dir: 前端静态资源根目录
    """

    backend_host: str = "127.0.0.1"
    backend_port: int = 3001
    static_dir: str = "./public"

    def __init__(self, *args, **kwargs):
        """
        初始化静态文件处理目录并委托父类处理连接。
        """
        super().__init__(*args, directory=self.static_dir, **kwargs)

    def _proxy_request(self) -> None:
        """
        将 HTTP 请求转发给后端 FastAPI 服务，并按块实时流式写回客户端。
        """
        target_url = f"http://{self.backend_host}:{self.backend_port}{self.path}"
        content_length = int(self.headers.get("Content-Length", 0))
        body = self.rfile.read(content_length) if content_length > 0 else None

        forward_headers: dict[str, str] = {}
        for key, value in self.headers.items():
            if key.lower() not in ("host", "content-length", "connection"):
                forward_headers[key] = value

        forward_headers["Host"] = f"{self.backend_host}:{self.backend_port}"
        client_ip = self.client_address[0]
        existing_forwarded = self.headers.get("X-Forwarded-For")
        forward_headers["X-Forwarded-For"] = (
            f"{existing_forwarded}, {client_ip}" if existing_forwarded else client_ip
        )
        forward_headers["X-Forwarded-Proto"] = "http"

        req = urllib.request.Request(
            target_url,
            data=body,
            headers=forward_headers,
            method=self.command,
        )

        try:
            with urllib.request.urlopen(req, timeout=180) as response:
                self.send_response(response.status)
                for header_key, header_val in response.headers.items():
                    if header_key.lower() not in (
                        "transfer-encoding",
                        "connection",
                        "content-encoding",
                    ):
                        self.send_header(header_key, header_val)
                self.end_headers()
                while True:
                    # 使用 read1 避免等待缓冲区满导致 SSE 实时事件阻塞
                    chunk = response.read1(8192)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
        except urllib.error.HTTPError as exc:
            self.send_response(exc.code)
            for header_key, header_val in exc.headers.items():
                if header_key.lower() not in (
                    "transfer-encoding",
                    "connection",
                    "content-encoding",
                ):
                    self.send_header(header_key, header_val)
            self.end_headers()
            self.wfile.write(exc.read())
        except Exception as exc:  # noqa: BLE001
            self.send_error(502, f"Bad Gateway (MoviePilot backend unavailable): {exc}")

    def _resolve_static_or_spa(self) -> None:
        """
        安全校验静态资源路径，未命中文件时回退到 SPA 入口 `/index.html`。
        """
        clean_path = self.path.split("?", 1)[0].lstrip("/")
        static_root = Path(self.static_dir).resolve()
        candidate = (static_root / clean_path).resolve()
        if not candidate.is_relative_to(static_root) or not candidate.is_file():
            self.path = "/index.html"

    def do_GET(self) -> None:
        """
        处理 GET 请求，匹配反代路由或提供静态文件与 SPA 回退。
        """
        if self.path.startswith(("/api", "/cookiecloud")):
            self._proxy_request()
            return
        self._resolve_static_or_spa()
        super().do_GET()

    def do_HEAD(self) -> None:
        """
        处理 HEAD 请求，匹配反代路由或静态资源探测。
        """
        if self.path.startswith(("/api", "/cookiecloud")):
            self._proxy_request()
            return
        self._resolve_static_or_spa()
        super().do_HEAD()

    def do_POST(self) -> None:
        """
        处理 POST 请求并转发给后端。
        """
        self._proxy_request()

    def do_PUT(self) -> None:
        """
        处理 PUT 请求并转发给后端。
        """
        self._proxy_request()

    def do_DELETE(self) -> None:
        """
        处理 DELETE 请求并转发给后端。
        """
        self._proxy_request()

    def do_PATCH(self) -> None:
        """
        处理 PATCH 请求并转发给后端。
        """
        self._proxy_request()

    def do_OPTIONS(self) -> None:
        """
        处理 OPTIONS 请求并转发给后端。
        """
        if self.path.startswith(("/api", "/cookiecloud")):
            self._proxy_request()
            return
        super().do_OPTIONS()

    def log_message(self, format: str, *args) -> None:
        """
        记录服务日志，非 TTY 终端时静默常规访问日志以减少磁盘写入。
        """
        if sys.stderr.isatty():
            super().log_message(format, *args)


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    """
    多线程 HTTP 服务器，支持并发请求处理与地址复用。

    :cvar daemon_threads: 请求线程随主进程退出自动结束
    :cvar allow_reuse_address: 允许重启时快速复用监听端口
    """

    daemon_threads = True
    allow_reuse_address = True


def main() -> None:
    """
    解析命令行参数并启动轻量级前端代理服务。
    """
    parser = argparse.ArgumentParser(description="MoviePilot 轻量级前端服务与代理")
    parser.add_argument("--host", default="0.0.0.0", help="监听地址")
    parser.add_argument("--port", type=int, default=3000, help="监听端口")
    parser.add_argument("--backend-host", default="127.0.0.1", help="后端地址")
    parser.add_argument("--backend-port", type=int, default=3001, help="后端端口")
    parser.add_argument("--static-dir", default="./public", help="静态文件目录")
    args = parser.parse_args()

    ProxyAndSPAHandler.backend_host = args.backend_host
    ProxyAndSPAHandler.backend_port = args.backend_port
    ProxyAndSPAHandler.static_dir = str(Path(args.static_dir).resolve())

    server = ThreadingHTTPServer((args.host, args.port), ProxyAndSPAHandler)
    print(
        f"[Frontend Server] 启动于 http://{args.host}:{args.port} -> 后端 http://{args.backend_host}:{args.backend_port}",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\n[Frontend Server] 已停止", flush=True)


if __name__ == "__main__":
    main()
