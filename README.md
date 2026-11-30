# Netcore N60 Pro 硬改固件构建

基于 P3TERX/Actions-OpenWrt 模板，为 Netcore N60 Pro 的 2GB RAM + 512MB SPI NAND 硬改机维护固件配置、DIY 脚本和 GitHub Actions。

## 当前维护范围

**目前仅 chasey `25.12` 管线完成本轮上游静态适配审查。** 其余五组工作流仅保留为历史模板，仍可能包含失效配置、失败后发布、可变 Action 和全仓库历史清理逻辑，勿直接运行。

六组源码与文件对应关系：

| 管线 | 源码与分支 | 配置 / 第二 DIY |
|---|---|---|
| LEDE | `coolsnowwolf/lede`，`master` | `LEDE.config` / `diy-part2.sh` |
| dailook | `dailook/immortalwrt-mt798x`，`openwrt-21.02` | `dailook-hanwckf.config` / `diy-part3.sh` |
| ImmortalWrt | `immortalwrt/immortalwrt`，`master` | `immortalwrt.config` / `diy-part4.sh` |
| padavanonly 5.4 | `padavanonly/immortalwrt-mt798x-6.6`，`2410` | 2410 config / `diy-part5-2410.sh` |
| padavanonly 6.6 | `ArchiveSilkage/immortalwrt-mt798x-6.6`，`openwrt-24.10-6.6` | 6.6 config / `diy-part5-6.6.sh`；checker 源仍待修正 |
| chasey | `chasey-dev/immortalwrt-mt798x-rebase`，`25.12` | chasey config / `diy-part6-25.12.sh` |

`diy-part1.sh` 是共享脚本，用于按需添加 helloworld feed 和 AdGuardHome LuCI 源码。只有 chasey 使用 `feeds.conf.default.chasey`；其他管线使用各自源码自带的 feeds 文件。

## chasey 25.12

主要适配：

- 将普通 `netcore_n60-pro` 的 512MiB RAM 改为 2GB，将 122.5MiB UBI 改为 506.5MiB。
- 仅构建普通 FIT/sysupgrade 目标。`netcore_n60-pro-mtkuboot` 使用原厂 114.5MiB UBI，不是当前硬改目标。
- 默认 LAN 为 `192.168.6.1`，包含 MTK WiFi/HNAT、USB 存储、iStore、Nikki、AGH LuCI、IPTV 等显式选择；最终以构建后的 `config.buildinfo` 和 manifest 为准。
- 跟随上游 `25.12` HEAD，不固定审查时的提交。构建日志和 Release 正文记录实际 wrapper、上游和 feeds 提交。
- 编译、预期 N60 Pro 镜像和 artifact 上传全部成功后才发布 Release；无文件或不匹配会失败。
- 保留 Artifacts 和 Release，不自动删除旧 runs、Release 或 tag。

在 GitHub Actions 中手动运行 `chasey-immortalwrt-mt798x-25.12-builder`。远程 tmate 调试默认关闭，仅限手动触发者；不要将其视为常规构建步骤。

下载后核对 `profiles.json`、`version.buildinfo`、`feeds.buildinfo`、manifest 和 `sha256sums`。区分 sysupgrade、recovery、preloader 和 FIP，不要把其他启动文件当作系统固件。静态审查和绿色构建均不能替代硬改机的备份、TTL 恢复准备与实机验证。

### dailook 512ROM 模板说明

dailook 的标准 `netcore_n60pro` 与 `netcore_n60pro-512rom` 是两个独立设备。若要使用 512ROM 目标，必须在 `dailook-hanwckf.config` 中用下面两行**替换**标准设备选择，而不是直接追加：

```bash
CONFIG_TARGET_DEVICE_mediatek_mt7986_DEVICE_netcore_n60pro-512rom=y
CONFIG_TARGET_DEVICE_PACKAGES_mediatek_mt7986_DEVICE_netcore_n60pro-512rom=""
```

追加后仍保留标准设备会同时构建两个布局。该模板未通过本轮适配审查，且 512ROM 布局不能用于标准闪存机。

## 首启与升级定制

`99-n60pro-ipv6` 和 `92-n60pro-iptv` 由固件构建时生成，在新刷机及保留配置的 sysupgrade 后都可能执行；成功后才由系统删除。

- IPv6 配置针对当前 `/64 无 PD` 场景，会重新设置 WAN6 source filter、两端 NDP relay 和 LAN `ra_default`。用户自行修改的同名选项在升级后可能被再次覆盖。
- IPTV 按组件是否存在注入组播转发/输入规则，并按规则名避免重复。它不会修正已有同名但内容错误的规则，也不会替代运营商特定的 igmpproxy/udpxy 配置。
- 默认 IPTV 源 zone 为 `wan`；独立 VLAN 场景需先调整脚本并重新构建。

## AdGuardHome

AGH LuCI 不包含核心。可从 [AdGuardHome Releases](https://github.com/AdguardTeam/AdGuardHome/releases/) 获取 Linux arm64 核心，默认安装到 `/usr/bin/AdGuardHome/AdGuardHome` 并设置为 0755，然后在 LuCI 中启用服务。

`tools/fix-aghyaml.sh` 是仅供人工在目标路由器上执行的维护工具，不被工作流调用，也不会随本轮静态测试在实机运行。它使用 yq 和 flock 规范化明确支持的 `upstream_dns` 表示，并保持顺序和值，不排序、不去重、不追加公共 DNS。

工具从 UCI 读取实际配置与核心路径，缺少依赖、空配置或不支持的 YAML 结构会拒绝执行。只有 AGH 预检通过后才原子替换；重启或健康检查失败会尝试恢复本次备份。备份保留在原配置目录，需由用户定期检查、脱敏保护和清理。真实使用前仍应确认配置备份和 DNS 恢复路径。

## 已知后续工作

- 6.6 checker 与实际 builder 的源码所有者不一致，6.6 subtarget 配置仍待修复。
- LEDE 和官方 ImmortalWrt 模板中的部分厂商 SDK 符号已不适用于当前默认分支。
- 旧管线的发布门禁、历史清理、GoFile 残留和组播规则范围未在本轮整改。
- checker 只记录已 dispatch 的 SHA，不等待构建成功；失败后的自动重试仍需单独设计。
- 移动的直接 clone 源和 runner/apt 依赖仍限制完全可复现性。

## Credits / License

模板来源：[P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt)。本仓库脚本使用 [MIT License](LICENSE)；动态拉取的源码、feeds、AGH 核心和固件组件遵循各自许可证。
