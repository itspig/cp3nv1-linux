# CP3NV1 A 端 CPE 收尾工作计划

> 2026-12-12 14:35 起草。前置状态：①5G 数据面、②Wi-Fi STA、③自启+SOP 全部实机达成（419cc6c）。
> 本计划覆盖"最后做 CPE"路线：把手机变成真正的无头 5G CPE 路由器。

## 0. 目标形态（验收标准）

一台插电即用的 5G CPE：
- **WAN**：5G modem（sipa_eth0），开机自动 radio-on→注册→PDP
- **LAN**：wlan0 AP 模式广播 SSID（2.4G/5G 待定），DHCP + NAT
- **管理面**：usb0（NCM）保留串口+网络双通道；LuCI(可选)
- **可观测**：电池%/电压/电流/温度/健康；充电上限保护；温度看门狗
- **可靠性**：开机零人工、断网自愈、断电自恢复

## 1. 阶段划分

### 阶段 C1：AP 模式打通（风险最高，先做）

**未知项**：`CMD_START_AP` 会不会像 RND_MAC/SET_IE/QOS_MAP 一样触发 `cmd_tx.c:2352` 断言——
STA 路线连续栽在命令通道 5 次，这是 CPE 唯一可能推不动的硬墙。

| # | 任务 | 验证 |
|---|---|---|
| C1.1 | 单独发 `CMD_START_AP`（最小验证脚本，不 hostapd）看回包/断言 | dmesg 无断言、有 EVT 回包 |
| C1.2 | 若断言：按既定套路补 `wcn-startap-*` 补丁（跳过/改路径） | 同上 |
| C1.3 | hostapd 最小配置起 AP（open 网络）2.4G ch6 | 手机/PC 可见 SSID、可关联拿 IP |
| C1.4 | WPA2-PSK 加密 AP + 5G ch36（**避开 DFS 52-144**，SC2355 无雷达检测，hostapd 起不来）| 4-way 握手成功、吞吐正常 |
| C1.5 | beacon/多客户端稳定性（≥2 STA、10 分钟、断言零增长） | 同 STA 标准 |

**C1 实际结果（2026-12-12）**：C1.1–C1.3 达成（AP-ENABLED、Router 可扫到、客户端可关联且
DHCP 走通）；但关联路径上连栽三个断言点，全部按"打地鼠"套路补掉：
`CMD_MULTICAST_FILTER`（skip-mcfilter）→ `CMD_POWER_SAVE`（skip-powersave + skip-hostwakeup）
→ **AP 组播走 CMD_TX_DATA**（ap-mcast-normal-queue，真凶：DHCP OFFER/ACK 都是广播）。
C1.4（WPA2 + 5G ch36）与 C1.5（多客户端）未做。
**教训**：补丁要对着 CI 的 pinned donor 写；部署前用 objdump 验证符号调用数为 0。

参考：mu300-linux 的 5GHz hotspot 在同驱动上工作（80MHz），且明确"Never a DFS channel: the Wi-Fi driver cannot detect radar"——与我们经验一致。
产物：`ap-up` init 脚本 + SOP §3b 实机化。

### 阶段 C2：CPE 数据面（5G WAN + wlan AP + NAT）

| # | 任务 | 验证 |
|---|---|---|
| C2.1 | `/etc/config/network`：sipa_eth0 为 wan，wlan0(br-lan) 为 lan，**保留 usb0 管理区** | 改配置不断 usb0（串口在手时做，红线） |
| C2.2 | 防火墙：wan 区 masquerade（NAT），lan→wan forward | LAN 客户端 ping 通外网 |
| C2.3 | dnsmasq：lan DHCP 池 | 客户端自动拿 IP/DNS |
| C2.4 | 双 WAN 故障切换（可选）：5G 主 + Wi-Fi STA 备（mwan3 或 metric）——注意固件限制：**STA 和 AP 一次开机只能选一**，所以备份 WAN 只能是 5G 内部或 USB | — |
| C2.5 | 端到端验收：客户端经 AP → NAT → 5G → internet，测速/长稳 | 1 小时不断流、断言零增长 |

### 阶段 C3：电池与充电（回答"80% 上限"）

**结论：可以做，三条实现路径（从简到繁），推荐 C3.1 + C3.3 组合。**

| # | 任务 | 说明 |
|---|---|---|
| C3.1 | **软件 80% 停充（DT 属性，零守护进程）**：sprd charger-manager 支持 `cm-fullbatt-soc`（charger-manager.c:6733 读、:1510 用）——容量 ≥ 阈值即判 FULL 停充。我们 DT `/battery` 节点全属性都在、**独缺这个**（dmesg"threshold not supplied"正是它）。加一个 DT 属性 = 80% 停充，重启滞回后自动恢复 | 最小改动；需一次内核构建（DTB） |
| C3.2 | **硬件 VREG 调压（物理上限）**：sgm41513 REG04 VREG 可编程（3.856V 基值，32mV 步进，最大 4.624V）。设 ~4.0V ≈ 80% 物理停充，无需任何软件 | 需先移植 sgm415xx 驱动（C3.3）才可编程 |
| C3.3 | **移植 sgm415xx 充电 IC 驱动**（vendor `sgm415xx-charger.c` 就在手：/tmp/tca tree）：拿到 charge_type/charge_behaviour sysfs + VREG/ICHG 编程 + 充电 status | 补齐 `status`(Charging/Full)，charger-manager 的"Cannot find sgm41513_charger"消失，整个充电栈闭环 |
| C3.4 | **用户态充电守护（mu300 同款）**：`charge-limit 80` + `RESUME_AT 75` 滞回 5%；读 sc27xx-fgu CAPACITY，经 charge sysfs 停/启充电 | 交互最好（可调），依赖 C3.3 |
| C3.5 | 电池 3 模块持久化：batt-up init 脚本（剥 BTF 版 .ko），加进 CI release 资产 | 开机即可读电池 |

**C3 实际结果（2026-12-12）：80% 上限已实机达成，走的是计划外的第四条路。**
- C3.5 完成：CI 原来只发布 5 个模块，电池栈（sprd_battery_info / sprd-charger-manager /
  ump96xx_fuel_gauge）从未发布过，补进 release 清单后 `/sys/class/power_supply/sc27xx-fgu`
  可用（capacity/voltage/current/temp/health/cycle）；`/etc/init.d/batt`（S96）开机按序加载。
- **C3.1 用不上**：charger-manager 依赖 `sgm41513_charger` 这个 power_supply，而 SGM41513
  **没有内核驱动绑定**（`/sys/bus/i2c/devices/2-001a/driver` 不存在），charger-manager probe
  失败，`cm-fullbatt-soc` 无从生效。
- **C3.2 直接可做**：SGM41513 在 I2C 2-0x1a，用户空间 i2c-tools 就能写 REG04（VREG =
  3.856 V + code×32 mV）。`0x30` = 4.048 V ≈ 80% SoC。实测立即生效，重启/插拔都保持。
  `CHG_CONFIG`（REG01 bit4）写了读回不变，不生效——限压是这里唯一可靠的旋钮。
- C3.4 变体已落地：`/etc/init.d/chg-limit`（S96）按 capacity ≥800 / ≤750 滞回切换 VREG。
- C3.3（移植内核驱动）未做，非必需：用户态已闭环，驱动化留作以后接标准 power_supply 接口。

依据（公开+本地）：
- mu300-linux（同 SoC 家族 UMS9620、mainline 6.18 + OpenWrt + 电池）已实现 `mu300-power charge-limit N`："charging stops at the limit and resumes 5 points below"，还有 pause/full/RESUME_AT——**本机照抄交互**。
- sprd charger-manager `cm-fullbatt-soc`：vendor 源码实测存在此属性读取与 FULL 判定。
- sgm41513 VREG 编程：vendor 驱动 `sgm415xx-charger.c` REG04 基值 3.856V/32mV/最大 4.624V + [SGM41513 数据手册](https://www.sg-micro.com/rect/assets/58a4fe4d-da1d-49a3-b312-5664211d9016/SGM41513_SGM41513A_SGM41513D.pdf)。
- 我们 DT `/battery` 节点属性齐全（fullbatt-voltage、OCV/JEITA 表都在），就差 soc 阈值——最顺的接缝。

### 阶段 C4：可靠性与运维

| # | 任务 | 验证 |
|---|---|---|
| C4.1 | 5G 断网自愈：procd watchdog 检测注册/PDP，失败自动 radio-cycle（atd2 路径已稳） | 拔 SIM/飞行模式模拟 |
| C4.2 | 温度看门狗：CPU ≥ 85℃ 或电池 ≥ 50℃ 降载（thermal-guard 思路，mu300 同款阈值） | 压测 |
| C4.3 | 充电指示：LED 或 sysfs 状态上报（管理面脚本 `cpe-status`） | — |
| C4.4 | 开机 30 分钟长稳（复用 STA 验证方法）+ 断电重启 3 次 | 全自动零人工 |
| C4.5 | komari agent 上手机节点（可选） | — |

### 阶段 C5：文档与收口

- SOP 新增 §CPE：AP 配方、充电上限配方、验收清单
- STATE.md 持续记录；关键坑进 SOP"坑"节
- 本计划勾项归档

## IPv6 待办（探测已确认可行，2026-12-12）
探测（`+CGDCONT=2,"IPV4V6","3gnet"` + `+CGACT=1,2`）确认**运营商支持双栈**：
返回 IPv6 地址（Unisoc 点分格式 `24.240.139.249.118.177.12.180` → `18f0:8bf9:76b1:0cb4`）
与 IPv6 DNS `2408:8001:2000:3::...`。当前没拿到 v6 只因拨号请求的是 `"IP"`（纯 v4）。

实现三步（需在用户在场时做，每次 PDP 重拨会断 5G 30-60 s）：
1. `5g-data.sh` 改 `+CGDCONT=1,"IPV4V6",$APN`，失败自动降级回 `"IP"`
2. IPv6 承载需 `+CGDATA="M-ETHER",<v6 cid>` 建通道；找到对应 `sipa_ethN` 配
   `ip -6 addr add` + 默认路由（Unisoc 点分地址需转成冒号格式）
3. wlan0 配 ULA `fd00:4::1/64`，odhcpd 在 wlan0 发 RA，IPv6 转发用 NPTv6
   （IPv6 无 NAT masquerade）；fw4 zone device 已含 wlan0/sipa_eth0

源码证据：`sipa_eth.c` 已处理 IPv6 转发包（"IPv6 forwarding packet is without
ethernet header"），驱动层支持 v6 转发。

## 2. 排序依据与风险

```
C1(AP打通) ──► C2(CPE数据面) ──► C3(电池充电) ──► C4(可靠性) ──► C5(文档)
   │风险最高，最先探路              可与C2并行(独立子系统)
```

- **C1 是唯一 binary 风险**：若 CMD_START_AP 断言且无解（固件硬拒绝 AP 命令），CPE 退化为"USB/以太网 LAN"或"Wi-Fi STA 中继模式"，需提前想好退路：STA+USB 双上联（牺牲无线 LAN）。
- C3 与 C2 无依赖可并行；C3.1（DT 属性）成本最低先做。
- 红线不变：不写 misc/persist、不碰 UDC、不 rmmod WCN、改 /etc/config/network 必须串口在手。

## 3. 公开参照

| 项目 | 关系 | 借鉴点 |
|---|---|---|
| [dikeckaan/mu300-linux](https://github.com/dikeckaan/mu300-linux) | 同 SoC(UMS9620) 5G 随身路由，mainline 6.18 + OpenWrt + 电池，1.1k stars | charge-limit 交互、DFS 避坑、thermal-guard、power profiles、LuCI 面板 |
| [sprd-linux-devs/e5-linux](https://github.com/sprd-linux-devs/e5-linux) | UMS9621 手机 OpenWrt 25.12.5 | 手机→OpenWrt 的安装器/保护机制 |
| [SGM41513 数据手册](https://www.sg-micro.com/rect/assets/58a4fe4d-da1d-49a3-b312-5664211d9016/SGM41513_SGM41513A_SGM41513D.pdf) | 本机充电 IC | VREG/ICHG 寄存器编程范围 |
| 本地 vendor 树 /tmp/tca | UMS9620 Android13 5.4 | `sgm415xx-charger.c`、sprd charger-manager、BASP |


## C1 进展（2026-12-12 深夜）
- AP-ENABLED 达成（新模块 34cfb25: 断言 0、Router 可扫到 beacon）
- 客户端关联三轮断言收敛：mcfilter→powersave→hostwakeup→**ap-mcast**（真根因：
  pinned donor 的 tx_mc_pkt AP 组播强制 CMD_TX_DATA，DHCP OFFER 必炸）
- 部署门：CI 产物 objdump 复核 xmit_data2cmd_wq 调用数=0 后才上机
- 已知次生雷：任何断言后 60s，reg_check_chans_work 会因 wdev_list 撕裂而 oops
  （关联断言消灭后休眠；若复现需修驱动 fw-restart 的 wdev 清理）

## C1 安全规程（2026-12-12 事故后修订，必须遵守）

事故：把 AP bring-up 放进 boot 路径(S98)，`iw set type __ap` 卡 D 态 → 阻塞 rcS →
S99(5g-data/komari/dropbear) 全没起 → 手机失联，被迫两次断电。

铁律：
1. 实验性 bring-up 永不进 boot 路径；boot 服务只放已验证稳定的东西
   （wifi-up STA / 5g-data / komari 均已验证）。
2. 危险操作前确保 ≥1 条交互通道存活且实验不动其依赖：
   komari(走5G) / usb0 SSH / 串口。WCN 实验不碰 sipa(5G)。
3. 一切可能 D 态的命令用 timeout 包裹：`timeout 15 iw ...`。
4. AP 探测改为运行态手动跑（komari 在线时）：
   setsid sh -c 'timeout 15 iw dev wlan0 set type __ap; timeout 15 ip link set wlan0 up; timeout 10 hostapd -B -f /root/ap.out /root/hap.conf' &
   卡死也不影响 5G/komari/usb0，可远程 reboot 恢复。
5. AP 稳定之前不谈做成开机服务；稳定后也要 timeout + 失败回退 STA + watchdog。
