# Hysteria 2 Manager

Hysteria 2 服务器管理工具，采用单一 Shell 脚本交付，首要支持 Ubuntu 22.04 LTS 和 Ubuntu 24.04 LTS。

## 项目架构

管理器正式交付文件为 `h2manager.sh`。安装、升级、卸载、主菜单及全部管理功能均集成在该文件中，不依赖外部 Shell 模块文件。

Hysteria 二进制和官方 systemd 服务生命周期由 Hysteria 官方安装器管理；本管理器负责上层配置、证书、防火墙及日常运维管理。

## 主要功能

- 管理器自身安装、从 GitHub 更新和卸载。
- Hysteria 2 安装、升级、卸载及 systemd 服务管理。
- 配置创建、验证、摘要查看、指定项目编辑、备份、恢复和导出。
- 自签 TLS 证书生成、信息查看及重新生成。
- 生成带证书 SHA-256 指纹信息的客户端连接链接。
- 检测防火墙状态，并管理由本工具创建的 UFW/firewalld UDP 放行规则。
- 综合诊断系统环境、服务、配置、TLS、本机监听和防火墙状态。

## 系统要求

- Ubuntu 22.04 LTS 或 Ubuntu 24.04 LTS。
- 使用 root 权限运行。
- 首次下载需要 curl 或其他可用下载工具；管理器更新功能使用 curl。
- 部分配置管理功能需要 Python 3 和 PyYAML，缺少时会按功能提示安装依赖。

## 获取与首次安装

先下载脚本到当前目录，再以 root 权限执行。**不要直接使用管道把脚本传给 Bash**，因为管理器首次安装需要读取本地脚本文件。

```bash
curl -fL https://raw.githubusercontent.com/kimycai/h2manager/main/h2manager.sh -o h2manager.sh
sudo bash h2manager.sh
```

启动主菜单后，选择：

1. **安装 / 更新管理器**：将当前已下载的脚本安装到 `/usr/local/bin/h2manager`。
2. 安装完成后，可直接运行：

```bash
sudo h2manager
```

## 后续更新

管理器安装后，启动 `h2manager`，在主菜单选择 **从 GitHub 更新管理器**。管理器会从本仓库的 `main` 分支下载新版脚本，检查下载结果和 Bash 语法，备份旧版本后再替换。

也可以重新执行“获取与首次安装”中的下载命令，再运行 `sudo bash h2manager.sh`，并选择“安装 / 更新管理器”。

## 使用说明与安全提示

- 管理器卸载不等于卸载 Hysteria；默认不删除 Hysteria 配置、证书和其他数据。
- Hysteria 卸载前会备份配置，默认保留配置目录。
- 配置修改前会备份，并在验证通过后替换配置。
- 防火墙自动修改目前仅支持正在运行的 UFW 或 firewalld；nftables/iptables 提供只读检测。
- 防火墙规则管理仅处理本工具记录为自身创建的规则，不清空现有规则，也不修改默认策略。
- 综合诊断不会修改系统配置，也无法代替人工核对 Oracle Cloud Security Lists、NSG 和路由规则。
- 当前 TLS 功能仅支持自签证书，不提供 ACME/Let's Encrypt 申请或自动续期。
- 使用前请先备份重要配置，并在实际服务器环境中验证相关功能。
