#!/bin/zsh
cd "$(dirname "$0")" || exit 1
if ! command -v python3 >/dev/null 2>&1; then
  echo "找不到 Python 3。请先安装 Python 3，然后重新启动。"
  read "REPLY?按回车键关闭窗口。"
  exit 1
fi
exec python3 server.py
