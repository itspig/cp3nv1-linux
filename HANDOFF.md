# 交接文档：酷派大观3（CP3NV1 / UMS9620）A 端 CPE 项目

> 面向接手本项目的 AI / 工程师。目标是把手机上 OpenWrt 主线内核的 WCN（Wi-Fi）与 SIPA（5G modem）跑通，做成 5G CPE。
> 本文件刻意写得自包含：**关键上下文不在任何提交里，只在这份文档中**。请先完整读完再动手。
> 更新于 2026-12-13。所有"实测"结论均来自真机（node = MIFI）。

---

## 0. 当前状态（接手第一件事）

- **手机当前开机运行**（2026-12-13 晚完成 IPv6 + OpenWrt 注册，整机重启验证全通，见 docs/CP3NV1-OpenWrt-Registration.md）。
- **⚠️ 插着 USB 线会自动开机**：这是该机固有行为。用户刚要求关机后，因为 USB 线仍插着，手机 11 分钟后自己又开机了，于是再次关机。**如果要保持关机，必须拔掉 USB 线**。接手时先确认手机是否开机（见 §2）。
- 仓库 `https://github.com/itspig/cp3nv1-linux`，分支 `main`，与 origin 同步，工作区干净。
- **核心目标 C1–C5 已完成并实机验证**（见 §4）。IPv6 双栈（客户端全球地址）与 WLAN/5G 注册 OpenWrt/LuCI 已于 2026-12-13 完成并重启验证。尚未做：WPA2 加密实测、LuCI 改 SSID/密码、HT40 客户端速率、5GHz 频段、多客户端长稳。

---

## 1. 设备与系统

| 项 | 值 |
|---|---|
| 机型 | 酷派大观3，型号 CP3NV1 |
| SoC | UMS9620（紫光展锐），Cortex-A55×8，6GB RAM |
| 系统 | OpenWrt 25.12.5 r33051-f5dae5ece4，aarch64 musl，内核 6.18.54-cp3nv1-bringup0+ |
| 5G modem | SIPA / CP 侧，AT 通道 `/dev/wwan0at0`，数据接口 `sipa_eth0` |
| Wi-Fi | WCN SC2355（marlin3lite），SDIO，固件 MARLIN3_20A_RLS2_W23.30.1 |
| 充电 IC | SGM41513 @ I2C bus 2 地址 0x1a（**无内核驱动绑定**，用户空间用 i2c-tools 控制）|
| 电量计 | FGU @ `/sys/class/power_supply/sc27xx-fgu` |
| 电池 | 4350 mAh，循环 15715 次（高龄，所以做了 80% 限充保护）|

### 两个独立子系统（排障时先分清）
- **5G（SIPA/modem CP）**：AT 通道由 `atd2 /dev/wwan0at0 /root/atd.log sfun` 独占；命令写 `/root/atd.cmd`
- **Wi-Fi（WCN）**：独立芯片。历史上 WCN 固件断言会拖垮整机，5G 本身不受影响
- 二者**独立**，不要混为一谈。曾误判"hostapd 卡死影响 5G"，实际是 agent WebSocket 卡死

---

## 2. 管理通道（最重要——没有通道就什么都做不了）

按优先级，三条通道：

1. **komari agent**（主）：节点名 **`MIFI`**
   ```bash
   cd /root/Local/Chats
   ./scripts/komari.sh exec MIFI "<命令>"
   ./scripts/komari.sh file-upload MIFI <本地文件> <远端路径> --force
   ./scripts/komari.sh file-download MIFI <远端路径> <本地文件> --force
   ```
   - 5G 起来后 agent 自动上线；拨号/重启期间会离线，属正常
   - **agent 常见故障**：进程活着但 WebSocket 卡死，节点离线但 5G 正常。已部署 `agent-watch` 服务自动重启它（探测失败 2 次触发）
   - file-upload 有时报 "agent does not support file operations"（MIFI agent 版本相关）；大文件（>20MB）直接分块或让手机自己 `uclient-fetch` 下载

2. **串口 COM7**（保底，认证免密码）：MagicBook 上的脚本
   ```
   powershell -ExecutionPolicy Bypass -File C:\Windows\Temp\ct7.ps1 -Cmd '<命令>'
   ```
   - 串口号会变（COM6 → COM7），用 `[System.IO.Ports.SerialPort]::GetPortNames()` 确认
   - 读控制台：`C:\Windows\Temp\readconsole.ps1`
   - **SysRq 不可用**：Windows USB CDC 不支持转发 BREAK（`A device attached... is not functioning`）

3. **usb0 SSH**（备）：`192.168.77.1`，root 密码存在 MagicBook `C:\Windows\Temp\psh.py`
   ```bash
   python C:\Windows\Temp\psh.py '<命令>'      # 简单命令
   python C:\Windows\Temp\prun.py <脚本文件>   # heredoc 脚本（stdin 方式，最可靠）
   ```
   - **Windows 侧 NCM 适配器每次重启后要修复**：`C:\Windows\Temp\ncmfix.ps1`
   - MagicBook 自己的 agent 也会卡，命令超时不一定是手机的问题
   - **不要用 MagicBook 的 WiFi 做 AP 客户端测试**（见 §3 红线）

### 传文件到手机的可靠方式
- 小文件：`prun.py` + heredoc（`cat > /root/xxx <<'EOF' ... EOF`）
- 大文件：① komari file-upload 分块（每块 ~5.5MB）；② **更推荐**：手机自己从 gh-proxy 下载：
  ```bash
  uclient-fetch -T 600 -O /tmp/x.ko 'http://gh-proxy.com/https://github.com/itspig/cp3nv1-linux/releases/download/modules-<sha>/sprd_wlan_combo.ko'
  ```
- 手机**没有 `base64` 命令**，`busybox` 没有 `timeout` applet，也没有 `opkg`（有 `apk`）

---

## 3. 红线规则（全是血的教训，务必遵守）

1. **绝不 `rmmod` WCN 模块**（sprd_wlan_combo / wcn_bsp）——会卡死。换模块靠重启。
2. **绝不 kill 卡在驱动调用里的进程**（D 状态）。两次整机假死都是这么造成的：
   - 我 kill 了卡在 `iw` 里的 `cpe-steady` → 驱动锁链断裂 → load 飙到 10 → 只能手动断电
   - 正确做法：**只检查不 kill，必要时直接 `reboot`**
3. **任何会阻塞的调用都要有超时包装**（`tmo()` job-control 实现，见 `ap-auto.sh`）。
4. **开机路径不做实验**：历史上 S98 的 apmode 脚本同步执行 `iw set type __ap` 卡住 rcS，导致 5G/agent/dropbear 全没起来，用户被迫手动断电两次。现在所有开机脚本都是**后台 setsid + 超时 + 等 5G**。
5. **AP 客户端测试绝不用 MagicBook 的 WiFi**——它是 MagicBook 自己的管理通道。用用户提供的手机。
6. **保持至少一个交互通道**：komari(5G) / 串口 / usb0 SSH，至少留一个。
7. **补丁要对着 CI 实际使用的 pinned donor 验证**（`Enceka/linux-lts-e5@020b970e...`），不是本地树。本地树 `b93bbc3a3` 与 pinned 树是不同基线，源码 grep 结果不可迁移。已把验证固化为 `scripts/deploy-module.sh`（反汇编验证符号，见 §7）。
8. **不要写 misc/persist 分区**。

---

## 4. 已完成工作与验证证据

### C1 — AP 模式打通 ✅
- hostapd（apk 装的 `hostapd-basic-mbedtls`，2.12-devel）稳定，`iw dev wlan0 info` = `type AP`、`ssid CP3NV1`
- Router 侧扫描能看到 beacon/probe response
- 客户端成功关联（dmesg `EVT_NEW_STATION`），DHCP 全流程 `REQUEST → ACK`
- **断言数 0**（最终模块 bb5d89a）
- **cmd_tx.c:2352 断言攻坚完整时间线**（这是本项目的核心技术资产）：
  1. STA 时代：EAPOL / DNS / ARP 走 `CMD_TX_DATA` → 改走普通数据队列（eapol-nodcmd / data2cmd-queue / arp-normal-queue）
  2. AP 起步：`CMD_MULTICAST_FILTER` 与数据帧竞态 → skip-mcfilter
  3. 客户端关联：`CMD_POWER_SAVE` 两条路径（cfg80211 入口 + 驱动内部 `EVT_NEW_STATION` 处理）→ skip-powersave + skip-hostwakeup
  4. **真凶**：pinned donor 里 `tx_mc_pkt()` 把 AP 模式所有组播/广播帧强制走 `CMD_TX_DATA`；**DHCP OFFER/ACK 是广播**，所以客户端一关联就崩 → ap-mcast-normal-queue（commit `e61f757`）
  5. 长稳残留：`CMD_GET_STATION`（hostapd 查站点统计）+ `CMD_ADDBA_REQ`（Block Ack 连发）→ skip-getstation + skip-addba（commit `bb5d89a`）
- **教训**：补丁要改在 CI 真正用的 donor 上；部署前用 `objdump` 确认 `sc2355_xmit_data2cmd_wq` 调用者数 = 0。源码 grep 在错误基线上永远显示"已清零"，是假象。

### C2 — CPE 数据面 ✅
- 5G WAN：`sipa_eth0`，MTU 1400，策略路由 table 100 + metric 5 默认路由
- AP LAN：`wlan0 = 192.168.4.1/24`
- DHCP：独立 dnsmasq 实例，**必须带 `--port=0`**（否则 :53 与系统 dnsmasq 冲突）
- 防火墙：**netifd 拒绝认领驱动创建的 wlan* 设备**（`NO_DEVICE`），所以不用 uci network/dhcp；改为 fw4 zone 直接按设备挂：
  ```bash
  uci add_list firewall.@zone[0].device='wlan0'
  uci add_list firewall.@zone[1].device='sipa_eth0'
  ```
- 验证证据：从 `192.168.4.50` ping `223.5.5.5` 3/3 通、46ms（证明 `LAN → masquerade → sipa_eth0 → internet` 全链通）；dmesg 有 `DHCP REQUEST → ACK`
- usb0 管理面（192.168.77.1/24）始终保留

### C3 — 80% 停充 ✅
- 走了计划外的第四条路：SGM41513 无内核驱动绑定，用户空间 i2c-tools 直接写 REG04（VREG）
  - `REG04 bits[7:3]`：VREG = 3.856V + code×32mV；`0x90`=4.432V（满），**`0x30`=4.048V ≈ 80%**
  - `CHG_CONFIG`（REG01 bit4）写了**不生效**（写 0x8b 读回 0x9b）——限压是这里唯一可靠的旋钮
  - i2cset 不带 `-m` 时**直接写整字节**：`i2cset -y 2 0x1a 0x04 0x30`
- `/etc/init.d/chg-limit`（S96）：capacity ≥800 降压，≤750 恢复（mu300 同款 5 点滞回）
- 实测电量 93% → 88% 持续下降；重启后自动恢复限压
- **已知小瑕疵**：开机瞬间芯片 VREG 回默认 0x90，chg-limit 服务稍后才限压，所以每次重启会先充满一次。若要"任何时刻不超 80%"，需在更早启动阶段限压。
- 电池栈（sprd_battery_info / sprd-charger-manager / ump96xx_fuel_gauge）已加入 CI release，之前只有 5 个模块，`/sys/class/power_supply` 是空的

### C4 — 可靠性 ✅
- **5G v2 脚本**（`/root/5g-data.sh`，commit `9c75ba6`）：自己 AT 响应解析（不看累积日志的陈旧行）、`tcp_probe` 带 shell 超时、响应驱动拨号（26s 盲睡 → ~8s）、升级阶梯（watch 3 次失败→重拨；3 次 bring-up 失败→radio reset）、硬重启一次 15s
- **agent-watch**（S98）：每 60s 探测 `t.220331.xyz:443`，连续 2 次失败重启 komari agent——实战触发过
- **thermalguard**（S97）：每 60s 采样 thermal zone，≥85°C 停 hostapd，≥75°C 记警告
- **ap-guard**（S98）：只检查不 kill，发现 AP 挂了就重跑 ap-test2 + cpe-lan
- **ap-auto**（S98，procd）：开机后台等 5G（最多 3 分钟）再起 AP + cpe-lan，不阻塞 rcS。**重启实测 AP 全自动恢复**（`ap-auto.log`: `5G up, bringing AP` → hostapd=1 dhcp=1 wlan0=192.168.4.1）
- **cpe-steady**（procd）：每分钟记录断言/关联/流量/电量/温度/VREG/负载到 `/root/cpe-steady.log`
- 开机链：S95modem5g → S96batt → S96chg-limit → S97cpe-lan → S97thermalguard → S98ap-auto → S98agent-watch → S98ap-guard → S995gdata → S99komari

### C5 — 文档 ✅
- `docs/CP3NV1-5G-WiFi-SOP.md`：§7b 最终验收、§8b CPE 配方（AP 启动、netifd 绕法、80% VREG、CMD_TX_DATA 坑、次生雷）
- `docs/CP3NV1-CPE-Plan.md`：C1/C3 实际结果、IPv6 方案
- `scripts/deploy-module.sh`：符号级部署门禁（见 §7）
- `rootfs/overlay/`：所有现场脚本入库

最终模块：`modules-bb5d89a`，`sprd_wlan_combo.ko` md5 `8d742b98c9113698d3d2113fe908b3b3`，21 个 WCN 补丁。

---

## 5. 待办（按优先级）

1. **IPv6 双栈**（用户明确问过）：探测已确认运营商支持——`+CGDCONT=2,"IPV4V6","3gnet"` → OK，`+CGACT=1,2` 成功，`+CGCONTRDP=2` 返回 IPv6 地址 `18f0:8bf9:76b1:0cb4`（Unisoc 点分格式 `24.240.139.249.118.177.12.180` 解码）和 IPv6 DNS `2408:8001:2000:3::...`。三步实现见 CPE Plan：
   - `5g-data.sh` 改 `IPV4V6`，失败自动降级回 `IP`
   - IPv6 承载需 `+CGDATA="M-ETHER",<v6 cid>` 建通道；找对应 `sipa_ethN` 配 `ip -6 addr add` + 默认路由
   - wlan0 配 ULA + odhcpd RA + NPTv6（IPv6 无 NAT masquerade）
   - **风险**：每次 PDP 重拨断 5G 30–60s，MIFI 会掉线。建议用户在场时做。
2. **真实客户端端到端"打开网页"的直接观测**：目前有 DHCP ACK + NAT ping 证据，但没有抓到 `sta=1` 同时 `sipa_tx` 增长的快照。用 `/root/cpe-verify.sh` 抓。
3. **WPA2 加密 + 5GHz ch36**（C1.4）、**多客户端长稳**（C1.5）：当前 AP 是开放的 2.4G ch6。**避开 DFS 52-144**（SC2355 无雷达检测）。
4. **严格 80% 上限**：见 §4 C3 已知小瑕疵。

---

## 6. 关键文件速查

**仓库内**：
- `rootfs/overlay/root/5g-data.sh` — 5G 数据面（v2）
- `rootfs/overlay/root/ap-test2.sh` — 一键起 AP + CPE LAN（判定基于 `iw` 状态，不看 ap.out）
- `rootfs/overlay/root/cpe-lan.sh` — fw4 device 方案 + 独立 dnsmasq
- `rootfs/overlay/root/chg-limit.sh` — 80% 限压
- `rootfs/overlay/root/batt-up.sh` — 电池模块按序加载
- `rootfs/overlay/root/ap-auto.sh` / `ap-guard.sh` / `cpe-steady.sh` / `agent-watch.sh` / `thermal-guard.sh`
- `rootfs/overlay/etc/init.d/` — 对应的开机服务（全部已在 `/etc/rc.d/` 启用）
- `devices/common/wcn/` — 21 个 WCN 补丁 + `wcn.py`（应用顺序）
- `scripts/deploy-module.sh` — 部署门禁
- `docs/` — SOP、CPE Plan、ROADMAP

**手机上**：上述脚本都在 `/root/` 和 `/etc/init.d/`；数据/日志：
- `/root/data.log`（5G）、`/root/atd.log`（AT 交互）、`/root/ap-test.log`、`/root/ap-watch.log`
- `/root/cpe-steady.log`、`/root/cpe.log`、`/root/chg.log`、`/root/agent-watch.log`
- `/root/ap-auto.log`、`/root/ap-guard.log`

---

## 7. CI 构建与部署流程

- workflow：`.github/workflows/build-kernel.yml`，checkout 内核 donor 用 **pinned SHA `020b970e351eee3887e6caaf2d653926e7086e44`**（Enceka/linux-lts-e5）
- 构建约 15–25 分钟，成功后 release `modules-<sha7>`，含 8 个 BTF-stripped .ko
- **发布步骤曾静默失败过**：`gh release create --target` 并发时 422，被 `|| true` 吞掉导致工件全丢。现已加固（显式建 tag + 3 次重试 + 明确报错）
- **部署流程**（务必按此，不要手工替换）：
  ```bash
  scripts/deploy-module.sh <sha7> --dry-run   # 本地下载 + objdump 符号门禁
  scripts/deploy-module.sh <sha7>             # 门禁 + 手机下载 + md5 + 安装
  ```
  门禁核心：`sc2355_xmit_data2cmd_wq` 调用者必须为 0。换模块靠重启（不 rmmod）。

---

## 8. 环境备注（KR 侧）

- KR 是 ARM64 无 GPU，**禁跑 >0.5B LLM / 高并发压测**
- 本地没有 clang，无法复现 CI 的 LLVM 编译；本地 GCC 树缺 `arch/arm64/include/uapi/asm/types.h`，所以**本地编译验证不可靠**，以 CI 编译为准
- 有 `aarch64-linux-gnu-gcc` 可做 objdump/简单语法检查
- 知识库工作区在 `/root/Local/Chats`，STATE 记录在 `outputs/2026-12/site-2026-12-11/STATE.md`（含每轮详细时间线）
- 凭据（komari token、SSH 密码）不要写进任何文档/提交；它们存在 MagicBook 本地脚本里，已泄漏即需轮换

---

## 9. 给接手者的第一条建议

先确认手机是否开机（`komari.sh exec MIFI "uptime"`），再决定是否插 USB 线。
如果要继续开发，**插 USB 线会自启动**；如果要保持关机，**必须拔线**。
然后按 §5 优先级选一项；动 5G PDP 或换模块前，先回头读 §3 红线。
