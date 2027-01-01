# Hysteria 2 Manager

Hysteria 2 服务器管理工具。项目采用模块化 Bash 结构，底层安装生命周期交由 Hysteria 官方安装器管理，本项目负责日常管理与上层配置。

## 当前重建进度

当前版本处于重建阶段，已建立新的模块化入口，并实现官方安装/升级/卸载封装及 systemd 服务日常操作。配置向导、TLS 证书管理、客户端链接、防火墙管理等功能将在后续阶段逐项实现。

## 设计原则

- 官方安装器负责 Hysteria 二进制、运行用户及官方 systemd 服务文件。
- 管理器不自行创建、覆盖或删除官方 systemd 服务文件。
- 升级和卸载前优先备份现有配置。
- 官方卸载默认保留配置；管理器不擅自删除用户数据。
- 防火墙操作必须精确管理 Hysteria 所需 UDP 端口，不修改默认策略、不清空现有规则。
- 所有服务操作都检查执行结果，不以命令返回提示代替真实状态。

## 目录结构

```text
h2manager
lib/
  common.sh
modules/
  installer.sh
  service.sh
docs/
  REBUILD_PLAN.md
```

## 运行

需要 Linux + systemd、Bash、curl、tar。以 root 身份执行：

```bash
bash h2manager
```

> 重建分支中的程序尚未完成全部管理功能，不建议直接用于生产服务器。
