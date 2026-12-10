#!/usr/bin/env bash
# 一键编译服务端：出 Linux 版和 Windows 版，均为无依赖单文件
set -e

cd "$(dirname "$0")/server"
mkdir -p ../dist

echo "编译 Linux 版..."
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -ldflags "-s -w" -o ../dist/yunxin-linux-amd64 .

echo "编译 Windows 版..."
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -ldflags "-s -w" -o ../dist/yunxin-windows.exe .

echo "编译本机版..."
CGO_ENABLED=0 go build -ldflags "-s -w" -o ../dist/yunxin-server .

echo ""
echo "完成，产物在 dist/ 目录："
ls -lh ../dist/