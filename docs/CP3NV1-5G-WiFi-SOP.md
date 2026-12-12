# CP3NV1 运维 SOP：5G 数据面与 Wi-Fi

本文覆盖 CP3NV1（酷派大观3，UMS9620/qogirn6pro）在 OpenWrt 下把 5G 和 SC2355 Wi-Fi 带起来的
**操作流程、开机自启服务、故障判定与回滚**。所有结论都在实机上验证过，日期标注在对应条目里。

## 0. 先认环境

| 项 | 值 |
| :--- | :--- |
| 内核 | `6.18.54-cp3nv1-bringup0+`（aarch64，arm64 armsr） |
| 根分区 | `/dev/sda72`（ext4） |
| boot 槽 | `boot_a`=`sda36`，`boot_b`=`sda37`（64 MiB，`ANDROID!` magic） |
| 当前槽记录 | `/root/bootslot.ok`；试启动标记 `/root/bootslot.try` |
| USB 网络 | 手机 `usb0` = `192.168.77.1/24`；主机 NCM = `192.168.77.2/24` |
| 串口 | `/dev/ttyACM0`（**COM6**）115200 8N1，root shell |
| 固件目录 | `/lib/firmware/`（**不是** `/usr/lib/firmware`，本 rootfs 没有那个路径） |

**红线**

- 不写 `misc`（sda2，私有 Unisoc 布局，全 `0xFF`，没有 AOSP `bootloader_control`）
- 不碰 `/sys/kernel/config/usb_gadget/g1/UDC`
- **绝不 `rmmod` WCN 模块**（`rmmod sprd_wlan_combo` → `Segmentation fault`，`wcn_bsp` refcount 变 `-1`，
  reload 报 `Unknown symbol start_marlin`，只能重启恢复）
- 手机没有 `objcopy` / `depmod` / `base64` / `diff` / `pkill` / `timeout`

## 1. 5G 数据面

### 1.1 结构（谁负责什么）

```
/etc/init.d/modem5g  (S95)  → /root/gomodem.sh  → modem_control（bionic chroot /opt/mu300/android）
                                                  ↳ bind /proc/cmdline + " crystal=1"（DCXO 注入）
/root/5g-data.sh            → /root/atd2（独占 /dev/wwan0at0）
                            → PDP（CGDCONT/CGACT/CGDATA "M-ETHER"）
                            → sipa_eth0 配址 + 策略路由
```

三条不能破的规则：

1. **`atd2` 独占 `/dev/wwan0at0`**。CP 存活时关闭该 fd，CP 的 AT server 会静默到下次 CP 重启。
   所有 AT 命令统一写 `/root/atd.cmd`，绝不另起第二个 daemon。
2. **radio-on 序列只存在于一处**：`atd2` 的 `sfun` 模式
   （`CFUN=0 → SFUN=2 → SPLBAND=1,… → SPLBAND=2,… → SFUN=4` → 等注册）。
   在别处再跑一份会打架，历史上有过 CP 复位死循环。
3. **不要发 `AT+CFUN=1`**。那是 AOSP 路径，vendor-RIL 走 `SFUN=2/4`。

### 1.2 拉起

```sh
sh /root/5g-data.sh          # 日志 /root/data.log
```

成功的判定（**三层都要过**）：

```sh
grep -a 'sfun sequence complete' /root/atd.log   # 1. 序列跑完
grep -a CGCONTRDP: /root/atd.log | tail -1        # 2. 拿到 PDP 地址
ip -4 addr show sipa_eth0                         # 3. 地址落到接口上
/root/tcpcli2 <addr> 223.5.5.5 443                # 4. 真数据（见下）
```

第 4 步的期望输出：

```
connected to 223.5.5.5:443 from 10.106.10.101
--- reply (76 bytes) ---
HTTP/1.0 400 Bad Request
```

`400` 是**正确**的——明文 HTTP 打到 HTTPS 端口，服务器就该这么回。**能收到它，就证明双向 IP 通路成立**。

### 1.3 `pdp_addr` 那个坑（2026-12-11 实机踩过）

`atd2` 写日志的格式是：

```
[2035] >> AT+SPACTCARD=0;+CGCONTRDP=1
+CGCONTRDP: 1,6,3gnet.mnc001.mcc460.gprs,10.106.10.101.255.0.0.0,,58.20.127.238,…
```

URC **接在命令回显后面**，不在行首。所以任何 `/^+CGCONTRDP:/` 形式的匹配都**永远匹配不到**，
`pdp_addr()` 恒为空 → 脚本一直重跑 `pdp_up()` → **PDP 明明起来了，`sipa_eth0` 却一直 DOWN**。

正确写法（已入仓库 `rootfs/overlay/root/5g-data.sh`，有单测 `tests/test_5g_data.py` 守着）：

```sh
grep -a CGCONTRDP: $ATD_LOG | tail -1 | cut -d: -f2 | cut -d, -f4 | cut -d. -f1-4
```

### 1.4 CP 通道静默时的恢复

症状：`/root/atd.log` 反复出现
`reopen (channel was silent; CP reset may have re-registered port)`，`atd2` 起不来。

处理：重启 CP，**不要**去杀 `atd2` 试图绕开。

```sh
/etc/init.d/modem5g restart
sleep 90            # 等 CP 起来
sh /root/5g-data.sh
```

### 1.5 固件 ini 的正确选择（Wi-Fi 相关，但在这里记）

板型配置是 **`wifi_board_config.xpe.ini`**，不是 `wifi_board_config.ini`。
本机芯片是 Marlin3Lite **AB**（chip id 2），donor 树 `hw_param.c` 对 `WCN_CHIP_ID_AB` 走
`SYSTEM_WIFI_XPE_CONFIG_FILE`，stock Android dmesg 里同一句日志也印证：

```
sc2355_get_nvm_table, chip id of marlin3 lite is 2, open wifi_board_config.xpe.ini
```

**别把它改成 `.ini`** —— 那看起来像修好了（文件存在、能解析），实际会给出错误的频率补偿 /
rate-to-power / backoff 表。

## 2. Wi-Fi（SC2355 / Marlin3Lite）

### 2.1 模块加载序

```sh
insmod /lib/modules/$(uname -r)/wcn_bsp.ko
insmod /lib/modules/$(uname -r)/sprd_wlan_combo.ko
```

`wcn_bsp` 必须先。加载后 `/sys/class/net/wlan0` 应出现。

### 2.2 BTF 必须剥（否则模块拒绝加载）

```bash
aarch64-linux-gnu-objcopy --remove-section=.BTF --remove-section=.BTF.ext \
                          --remove-section=.BTF_ids <module>.ko
```

不剥的表现：`failed to validate module [wcn_bsp] BTF: -22`，**模块被拒**。
手机上没有 `objcopy`，所以剥的动作必须在构建侧或 KR 上做——现在 CI 已自动完成。

### 2.3 取模块：gh-proxy 直连（不耗 MagicBook 代理流量）

CI 已把 5 个模块发布为 release 资产（`modules-<sha7>`，prerelease）：

```bash
curl -L -O https://gh-proxy.com/https://github.com/itspig/cp3nv1-linux/releases/download/modules-3d37642/sprd_wlan_combo.ko
```

实测 2026-12-11：`http=200 size=21673384 time=2.0s`。资产清单：
`sipa-dele.ko sipa-sys.ko sipa_usb.ko sprd_wlan_combo.ko wcn_bsp.ko`。

### 2.4 叠加的 bring-up 修复（顺序即发现顺序，`wcn.py` 按此顺序套用）

| 补丁 | 症状 | 修法 |
| :--- | :--- | :--- |
| `wcn-pmu-apb` | `marlin_parse_dt()` 打 `(ignore)` 返回 `-EINVAL`，`wcn_bsp` 卡 `Loading`，`sprd_wlan_combo` 报 `Unknown symbol start_marlin` | 让 `syscon-pmu-apb` / `reg-m2-apb-xtl-wait-addr` 真正可选 |
| `wcn-btwf-path` | dtbo 的 `sprd,btwf-file-name` 为空 | 回退到 `/lib/firmware/wcnmodem.bin` |
| `wcn-reset-fallback` | assert 事件没人消费，`hif->exit` 一直置位，之后每次 scan/tx 都失败 | 芯片整体 power-cycle 再重开命令通道 |
| `wcn-scan-random-mac` | `CMD_RND_MAC`（id 64）只在随机化开启时才该发，固件从不回它 → 每次扫描超时 → assert → CP2 复位 | 关闭时直接跳过 |
| `wcn-probereq-ie` | 上一条修好后前进了一步，改死在 `CMD_SET_IE`（id 25, reason 3, 响应超时） | **整条不发**：`sc2355_assert_cmd()` 在错误返回前就触发，"视为警告继续"救不了 |
| `wcn-reset-fallback`（v2） | v1 在 `power_on` 前清 `hif->exit`/`cp_asserted`，导致 `hif->ops->reset()` 从不执行 → 每次扫描 `-ENOMEM` | **保持标志置位**，让 `power_on` 走完整 reset（刷 tx/rx 列表、`fw_awake=1`），结束后 `msleep(1500)` |
| `wcn-sync-gap`（已被下一条取代） | reset 后 `sprd_sync_version()` 立刻发命令，固件未监听 → 命令失败置 `cp_asserted=1` → `send_cmd_recv_rsp()` 在顶部就返回 `-EIO`，**所有恢复路径本身也是命令**，鸡生蛋死锁 | 原来用 `msleep(500)` 硬等；现由 `wcn-assert-recover` 的 `sprd_hif_sync_ready()` 统一等待（见下） |
| `wcn-assert-recover` | ① `wcn-reset-fallback` 的芯片 power-cycle **永远完不成**：被 assert 的固件仍在回 `at+loopcheck`（`rx:loopcheck_ack ... cp2_send` 持续增长），`btwifi_download_firmware()` 把这一应答当成新镜像的握手 → 等不到真正握手 → 超时；随后 flags 被清、下一条命令（`CMD_SYNC_VERSION`）发出去 → 每 1 s 一条 `sc2355_send_cmd_recv_rsp CP2 assert`，永不退出。② 就算 restart 成功，"该等多久"也不该是常数 | `sprd_hif_restart_fw()`：**stop/start marlin 重启固件而不是芯片**，`power_cnt` 不动（调用方看不到接口消失），开头置位 `exit`/`cp_asserted` 让 `post_init`/`ops->reset()` 照常走；`sprd_hif_power_on()` 入口遇 flags 直接走这条路；首发命令前用 `sprd_hif_sync_ready()` 轮询 `marlin_get_download_status()`（wcn_bsp 在 `check_cp_ready()` 看到 `SYNC_ALL_FINISHED` 后才置位），上限 5 s |

`wcn-reset-fallback` 的事件上报那一半保留，power-cycle 那一半由 `wcn-assert-recover` 取代。

### 2.4b 社区对照：同类板子怎么解这个问题（2026-12-11 检索）

| 来源 | 与我们的关系 |
| :--- | :--- |
| [armbian/uwe5622 PR #37](https://github.com/armbian/uwe5622/pull/37)（已合并） | 同一个 CP2 固件家族。结论与我们实测一致：assert 后**不能**靠"重新 probe 芯片"恢复，要做的是让固件重新起来；他们补的是复位后丢失的 ready 通知，并要求清 `carddump`/`dt_rw_fail` 才会重启成功 |
| [armbian.build #11062](https://github.com/armbian/build/issues/11062) | 同芯片 5 GHz AP：hostapd 2.11 把 beacon 发了但不发 DS 元素 → 固件停发 beacon。我们 AP 这条路要盯 hostapd 版本 |
| [Reinerost/UWE5622-OpenWrt-Driver](https://github.com/Reinerost/UWE5622-OpenWrt-Driver) | 同芯片在 OpenWrt + Linux 6.18.54 上 STA 关联、5 GHz AP 都能跑，说明**固件本身支持 STA 关联**，我们卡的是驱动时序不是固件能力。它对 `START_AP` 缺 DS 元素的处置与我们 vendor 树的 `sprd_add_ds_params()` 等价 |
| [sudtanj/uwe5622-mainline ARCHITECTURE](https://github.com/sudtanj/uwe5622-mainline/blob/main/docs/ARCHITECTURE.md) | 把固件启动握手写清楚了：`SYNC_ADDR` 轮询 `0xF0F0F0F1`（等 cali）→ 写回 → `0xF0F0F0F2` → `check_cp_ready()` 等 `0xF0F0F0FF`；`check_cp_ready()` 超时会置 card-dump。这正是"不要硬等、要问固件"的依据 |
| [mu300-linux](https://github.com/dikeckaan/mu300-linux)（我们抄的就是它） | 它的 20 多个 `wlan_combo-*.patch` 里**没有** assert 恢复，说明这条路它是靠 vendor 守护进程消费 assert 事件走的，我们无守护进程时得自己兜底 |

**结论：不需要反编译原厂固件。** 社区一致的做法是把 `wcnmodem.bin` 当黑盒，绕开固件不回的
命令（`CMD_RND_MAC`、`CMD_SET_IE`）、在复位后重启固件并等固件自报就绪。`系统备份26.2.1` 里
也没有独立的 `odm.bin`（odm 在 `super.bin` 内），我们已从中取过的 `wcnmodem.bin` 与手机上运行的是同一份。
反编译（IDA/Ghidra 解 CP2 镜像）只在一个场景才值得做：确认某条命令固件**为何**不回包，
而那与打通路由无关。另外 `/proc/mdbg/` 里的 `rebootmarlin` 只是断电拉 CHIP_EN，属"复位芯片"，
**不能**当本问题的恢复手段。

### 2.5 噪音，别追

```
sc2355_rx_rsp_process cid 0 recv rsp[CMD_DOWNLOAD_INI] status[SPRD_CMD_STATUS_UNKNOWN_ERROR]
```

看着像致命错，其实不是：`cmdevt_recv_rsp_timeout()` 只报告"有没有收到响应"，不检查 status，
所以后续段照常下发，日志里也不会出现 `download the third section of ini fail`。
**这条追了半轮时间，结论是噪音**，真正的断点在扫描路径（`CMD_SET_IE`）。

同理，SIPA 的 D 状态线程（`sipa-set-rps` / `sipa-free-1` / `sipa-fill-recv-1`）和 loadavg≈3
在 known-good 内核上一样存在，**不是故障**。

### 2.6 STA 关联

**当前状态（2026-12-11）**：`printk=4` 后扫描完全正常（38 BSS 单次扫全，零 assert），
但关联死在 `cp_asserted=1` → 所有命令 `-EIO`（根因与修法见 §2.4 `wcn-sync-gap` 行）。
修复模块在 `modules-0017c48`，**已构建、尚未装上手机**（机上仍是 `db2683c1` = `modules-dedca33`）。

配置只放凭据在 `/etc/wpa_supplicant/wpa_supplicant.conf`（**不入仓库**）：

```
network={
    ssid="<SSID>"
    psk="<PSK>"
    key_mgmt=WPA-PSK
    country=CN
}
```

拉起：`sh /root/wifi-connect.sh`（日志 `/root/wifi.log`）。

**约束（来自 mu300 同驱动同芯片的实测）**：

- 只支持 **WPA2-PSK**。WPA3/SAE 会被拒（`status_code=1`），`iw phy` 列 `connect` 但**没有** `authenticate`
  —— SME 在固件里。所以 WPA3-only 的 AP 连不上。**实测**：`get_capability key_mgmt` 报
  `NONE IEEE8021X WPA-EAP WPA-PSK FT-PSK FT-EAP WPA-PSK-SHA256`，确认无 SAE。
  家用 AP 若开 WPA3 或 WPA2/WPA3 混合且强制 SAE，需改成纯 WPA2-PSK。
- **STA ↔ AP 是开机时一次性选择**，运行期只能一个方向：hostapd 能把 station 变成 AP，
  但 `iw dev wlan0 set type managed` 会被拒（`Invalid argument`）。
- 删掉再重建接口会**把射频弄死到下个重启**（`failed to power on WCN!`）。

### 2.7 `console_loglevel` 会改驱动超时（2026-12-11 实测定位）

`common/cmd.h`：

```c
#define CMD_SCAN_WAIT_TIMEOUT   9000
#define CMD_TIMEOUT_DEBUG_LEVEL 5000   // console_loglevel > 4 时用它
```

`loglevel=7`（调试时的常见值）→ **所有命令超时从 9s 砍到 5s** → `CMD_SCAN` 必超时 → 0 BSS → assert。
这条伪装成"驱动坏了"浪费了数轮排查，实际一行修掉：

```sh
echo 4 > /proc/sys/kernel/printk
```

已持久化两处：`/etc/sysctl.conf`（`kernel.printk = 4 4 1 7`）+ `wifi-up` 加载模块前主动设。
**判据**：设完立刻重扫，`scan_results` 应一次出 30+ BSS 且 dmesg 无新 assert。

## 2G. 电池 / 充电可观测（CPE 前置，2026-12-12 实机跑通）

无头 CPE 必须能查电池/功耗，否则充电器松动就是静默宕机。本机**设备树与驱动全现成**，
只差把 3 个模块从 CI 产物取出来加载：

- DT：`pmic@0`(UMP9620) 下 `fgu@800`(compatible `sprd,ump9620-fgu`)、`fchg@400`、`typec@380` 齐全
- 模块（在 `cp3nv1-kernel` artifact 里，**release 没发布，需从 artifact 取**）：
  `sprd_battery_info.ko` → `sprd-charger-manager.ko` → `ump96xx_fuel_gauge.ko`
- **坑：`sprd-charger-manager.ko` / `ump96xx_fuel_gauge.ko` 直接 insmod 报
  `failed to validate module BTF: -22`，必须先 `objcopy --remove-section .BTF --remove-section .BTF.ext` 剥 BTF**
- 加载后 `/sys/class/power_supply/sc27xx-fgu/` 出真实值：
  `CAPACITY`(电量%)、`VOLTAGE_NOW`(µV)、`CURRENT_NOW`(µA)、`TEMP`(0.1℃)、
  `HEALTH`、`CYCLE_COUNT`、`TECHNOLOGY`。**功耗 = VOLTAGE_NOW × CURRENT_NOW**。
- 缺 `sgm41513` 充电 IC 驱动 → 无 `status`(Charging/Full/Discharging)，可用 CURRENT_NOW 正负判断

## 3. 开机自启

| 服务 | START | 状态 | 说明 |
| :--- | :--- | :--- | :--- |
| `/etc/init.d/modem5g` | 95 | **已 enable** | 调 `gomodem.sh` 起 `modem_control` |
| `/etc/init.d/bootwatchdog` | 15 | 已 enable | **仅当 `/root/bootslot.try` 存在**才后台起看门狗 |
| `/etc/init.d/5gdata` | 99 | **已 enable，已验证** | procd `respawn 3600 5 0`，跑 `/root/5g-data.sh`；实机验证：开机→respawn→atd2 up→radio up→PDP 全自动 |
| `/etc/init.d/wifi-up` | 99 | **已 enable，已验证** | 开机自动关联+DHCP+默认路由，并 `ip link set wlan0 address` 钉死 MAC；supplicant 启动重试×3 |

`wifi-up` 的行为：`echo 4 > /proc/sys/kernel/printk`（**必须，见 §2.7**）→ `insmod` 两个模块（**绝不 rmmod**），
等 `wlan0`，起 `wpa_supplicant -B -D nl80211 -s`（**没有 `-f`**，会打印帮助退出；日志走 logread），
轮询 `wpa_state=COMPLETED`，最后 `udhcpc -i wlan0 -b`。

## 3b. AP 模式（`ap-up.sh`）

**方向是单向的**：hostapd 一旦接管 `wlan0`，`iw dev wlan0 set type managed` 就会被拒（`Invalid argument`），
删接口重建还会把射频弄死到下个重启。所以 `wifi-connect.sh`（STA）和 `ap-up.sh`（AP）**一次开机只能选一个**。

```sh
AP_PSK='<口令>' AP_SSID='CP3NV1' sh /root/ap-up.sh   # 日志 /root/ap.log
```

它做四件事：建 `br-ap`（`192.168.43.1/24`，把 `usb0` 也拉进去）→ 按序试 5 GHz 信道 → 起 `dnsmasq`
→ 配 `MASQUERADE`（WAN 默认 `sipa_eth0`）。

### 固件给的硬约束

| 约束 | 后果 | 出处 |
| :--- | :--- | :--- |
| `{managed, AP} <= 1`，**只能一个 AP 接口** | 2.4G 和 5G 不能同时服务 | mu300 §23，`iw list` 实测 |
| 5 GHz AP **仅限 36-48 / 149-165** | 其他信道 `CMD_START_AP` 返回 `NOT_SUPPORT` | 固件自己的 ACS 表 |
| 信道取自 beacon 的 **DS Parameter Set** 元素 | 缺了则 HT/VHT 报 `NOT_SUPPORT`，非 HT 则不发 beacon | mu300 §23 |
| **只支持 WPA2-PSK**，SAE 被拒 | WPA3-only 客户端连不上 | §2.6 |

**DS 元素这条我们不用打补丁**：vendor 树自己就有 `sprd_add_ds_params()`（注释里带 bug 号
`2722816 / 2652217`），上游 hostapd 在 5 GHz 省略该元素时它会补上。mu300 的
`wlan_combo-5ghz-ap-ds-params.patch` 对我们是多余的——**别照抄**。

### 已验证 / 未验证

- ✅ 脚本逻辑：`tests/test_ap_up.py`（4 个用例，含"工具缺失时不能先动网桥"和"口令未设要先报"）
- ❌ **实机未验证**：`CMD_START_AP` 在本机固件上是否回包、是否发 beacon，目前**没有任何证据**。
  这是 AP 路线上唯一真正的未知项，也是前面 `CMD_RND_MAC`/`CMD_SET_IE` 连续栽两次的同类风险。

## 4. 看门狗与回滚

`boot_b` 是 64 MiB `ANDROID!`，当前 `bootslot.ok` = `boot_b`。
`misc` 没有 A/B 重试计数，所以**回滚必须在用户态做**：

1. 刷任何新 boot 前，先存 `bootslot.good.img` 并写 `bootslot.try` 把看门狗 arm 起来
2. 新内核起不来 → 看门狗超时 → 回刷 `bootslot.good.img`
3. 确认启动成功 → 删 `bootslot.try`，写 `bootslot.ok`

**当前状态：`bootslot.try` 不存在，看门狗未 arm。** 所以现在死机不会自动回滚，需要人工断电。

## 5. 主机侧：Windows NCM 每次重启后必做

症状：Kali/Windows 侧 ping `192.168.77.1` 100% 丢包，但手机 `usb0` 地址正常、`rx` 在涨。

```powershell
Disable-NetAdapter -Name "..."
Enable-NetAdapter  -Name "..."
netsh interface ip delete arpcache
```

**别用中文适配器名**：`Get-NetIPAddress -InterfaceAlias` 在中文适配器名上直接失败，
用管道按描述匹配：`Get-NetAdapter | Where-Object InterfaceDescription -like '*UsbNcm*'`。
封装好的修复脚本：`C:\Windows\Temp\ncmfix.ps1`（覆盖已存在文件要加 `--force`）。

已封装为 `D:\Projects\Coolpad\ncmtol.ps1`。**这个坑伪装成"手机死了"出现过三次**（每次重启后复发）——
其实是 Windows 的重复/永久 ARP 条目，不是内核问题。串口能回显就说明手机没死。

## 6. 常见误判清单

| 现象 | 不是 | 实际 |
| :--- | :--- | :--- |
| `CMD_DOWNLOAD_INI UNKNOWN_ERROR` | 致命错误 | 噪音，响应已到，流程继续 |
| `marlin3 lite is 2, open …xpe.ini` | 配错文件 | **正确**的文件 |
| loadavg ≈ 3、SIPA 线程 D 状态 | 系统卡死 | known-good 内核同样如此 |
| ping 手机 100% 丢包 | 手机死机 | Windows NCM TX wedge |
| `Expand-Archive` 后模块"缺失" | 产物不全 | PowerShell 静默截断了 107k/1.4GB 的 zip |
| `iw scan` 返回空 | 没扫到 | 驱动在 assert 循环，先杀掉 `wpa_supplicant` 看 delta |
| 扫描全超时、0 BSS | 驱动坏 | `console_loglevel > 4` 把命令超时从 9s 砍到 5s（§2.7），`echo 4 > /proc/sys/kernel/printk` |
| assert 后每次扫描 `-ENOMEM` (-12) | 内存不足 | `hif->exit`/`cp_asserted` 被提前清掉，`reset()` 没跑；保持标志置位让 `power_on` 全程走 |
| assert 复位后永久 `-EIO` (-5) | 又坏了 | `cp_asserted` 在 sync 时被重置（固件未监听），命令路径顶部即拦截（§2.4 sync-gap） |
| 串口只回显不执行 | 手机死机 | console 会话卡死（长命令折行后常见），长按电源重启；手机系统其实活着 |
| 手机 `wget` 外网失败 `Operation not permitted` | 5G 坏了 | 默认路由在 usb0（无外网），走 §9 的主机 HTTP 服务 |

## 6a. Wi-Fi 三个已定案根因（2026-12-12，全部实机复现+修复）

| # | 根因 | 现象 | 修复 |
|---|---|---|---|
| 1 | EAPOL 被 `sprd_tx_special_data()` 塞进 `CMD_TX_DATA` 快速命令通道，固件处理该帧时 `cmd_tx.c:2352` 断言 | 关联后 4 次握手永远完不成（M2 发出即断言），反复重连 | `wcn-eapol-nodcmd.patch`：EAPOL/WAPI 走普通数据队列，普通队列会等 peer LUT |
| 2 | 芯片空闲即发 `EVT_FW_PWR_DOWN`/`req_slp` 请求，主机批准后 `BTWF_IN_DEEPSLEEP` **射频全聋（无 DTIM 唤醒）** → hostapd 永久缓冲单播 | 自己 ping 外网通（TX 后短窗口醒着），路由器 ping 手机 0% 收；tcpdump 在 AP 侧抓不到任何 ICMP | `wcn-keep-radio-awake.patch`（拒绝 AON 睡眠 grant，`wcn_allow_cp_sleep=0`）+ `wcn-disable-fw-pwrdown.patch`（忽略 FW_PWR_DOWN，`disable_powersave=1`）；同 armbian/uwe5622#18 |
| 3 | `tx_filter_ip_pkt()` 把 **DNS/DHCP/vowifi/RTSP 上行帧**强制 `is_data2cmd` 走 `CMD_TX_DATA`，固件处理偶发断言 | ping 纯 IP 全绿，一解析域名就掉线；每 1-3 分钟断言重启固件、断连 | `wcn-data2cmd-queue.patch`：该分支 `return 1` 落回普通数据队列 |

三者的共同教训：**这块 W23.30.1 固件的 CMD_TX_DATA 快速命令路径本身是雷区**——EAPOL/DNS/DHCP 全部移到普通数据队列后，雷区不再被踩。命令路径只留给管理命令（SCAN/CONNECT/SET_IE 等）。

## 6b. Wi-Fi 下行不回包排查实录（2026-12-12 上午，供以后复用）

现象：手机关联成功、自己 ping 外网全通，但路由器 ping 手机 100% 丢。三层证据定位根因：

1. **手机 netdev rx**：静默 12 s 只 +1（路由器发了 25 个 ping）——帧根本没到驱动
2. **/proc/net/snmp Icmp InMsgs**：完全不动——到 IP 层的 ICMP 为 0（rx 的少量增长是 RA/组播）
3. **路由器 `tcpdump -i wl1-ap0 icmp`**：空口上没有任何 ICMP——hostapd 把单播全缓冲在 per-STA PS buffer

结论：芯片空闲即发 `req_slp` 中断请求深睡，主机 `slp_allow_sleep()` 批准后进入
`BTWF_IN_DEEPSLEEP`——**本板上这个深睡没有 DTIM 唤醒，wifi 射频彻底聋**；空口 PM 位
保持置位，hostapd 永远等不到 PS-Poll。自己 ping 得通只是因为 TX 后短窗口内芯片醒着、
AP 释放了缓冲。

修法（b8e2998，`wcn-keep-radio-awake.patch`）：拒绝睡眠 grant（模块参数
`wcn_allow_cp_sleep=0`，默认拒绝），wake 路径不动。手机省电模式可用
`wcn_allow_cp_sleep=1` 恢复。

排查时三个坑：
- 手机 fw4 防火墙 input 默认 drop 非 usb0 入站——测下行前先
  `nft insert rule inet fw4 input iifname "wlan0" accept`，否则会把"防火墙丢"误判为"空口丢"
- supplicant 刚启动那几秒 `iw set power_save` 会 EPERM（cfg80211 ps lock），等几秒再设
- tcpdump 在 busybox 上没有 `-w`；用文本输出后台重定向，`-c N` 抓不满会一直挂着

## 7b. CPE 最终验收状态（2026-12-13 02:45）

**A 端 CPE 收尾：C1–C4 核心全部闭环，全部实机验证。**

| 阶段 | 状态 | 关键证据 |
|---|---|---|
| C1 AP 模式 | ✅ | hostapd 稳定、beacon 被 Router 扫到、客户端可关联、断言 0（模块 bb5d89a） |
| C2 数据面 | ✅ | `192.168.4.50 → NAT → sipa_eth0 → 223.5.5.5` 3/3 通 46ms；DHCP REQUEST→ACK 全流程 |
| C3 80% 停充 | ✅ | SGM41513 VREG 限压 0x30（4.048V），电量 93%→88% 实地下降，重启自恢复 |
| C4 可靠性 | ✅ | 5G v2 自愈、agent 看门狗、温度守护、AP 守护、**断电重启 AP 全自动恢复** |
| C5 文档 | ✅ | 本 SOP §8b、CPE Plan 实际结果、STATE 全程记录、部署门禁脚本 |

**最终模块**：`modules-bb5d89a`（sprd_wlan_combo.ko md5 `8d742b98c9113698d3d2113fe908b3b3`），
共 21 个 WCN 补丁，符号门禁确认 `xmit_data2cmd_wq` 调用者 = 0。

**断言攻坚完整时间线**（cmd_tx.c:2352，全部按"打地鼠"补丁收敛）：
1. STA 时代：EAPOL / DNS / ARP → 普通数据队列（eapol-nodcmd / data2cmd-queue / arp-normal-queue）
2. C1 AP 起步：`CMD_MULTICAST_FILTER`（skip-mcfilter）
3. 客户端关联：`CMD_POWER_SAVE` ×2 路径（skip-powersave / skip-hostwakeup）
4. **真凶：AP 组播 `tx_mc_pkt` 走 CMD_TX_DATA**（ap-mcast-normal-queue）——DHCP OFFER/ACK 是广播
5. 长稳残留：`CMD_GET_STATION`（skip-getstation）+ `CMD_ADDBA_REQ`（skip-addba）
→ 最终断言 0，AP 可 24h 稳定运行

**开机服务链**：S95modem5g → S96batt → S96chg-limit → S97cpe-lan → S97thermalguard
→ S98ap-auto（等 5G 后起 AP）→ S98agent-watch → S98ap-guard → S995gdata → S99komari

**待增强（非核心）**：IPv6 双栈（运营商已探测支持，方案见 CPE Plan；需 PDP 重拨，
会短断 5G，留作用户在场时做）；WPA2 加密 + 5G 频段（C1.4/C1.5）；真实客户端
端到端上网的直接观测（可用 cpe-verify.sh 抓）。

## 7. 状态更新（2026-12-12 14:10：①②③ 全部实机达成）

### Wi-Fi STA —— 稳定可用（已完成）

最终模块 `modules-419cc6c`（`sprd_wlan_combo.ko` md5 `92c9efdddaff5a26256c5fb245598e63`，
`wcn_bsp.ko` md5 `de20b1ca40e13ffba9f2b87636b2c9b7`）。实机验证（09:xx 一次干净开机）：

| 项 | 结果 |
|---|---|
| 开机自启 | wifi-up 自动跑：关联 COMPLETED + DHCP + 默认路由，**零人工** |
| 上行 | `ping -I wlan0 223.5.5.5` 4/4 0% 丢包（55ms） |
| **下行** | **路由器→手机 `ping` 8/8，0% 丢包**（此前 0%） |
| 稳定性 | 3 分钟每 20s 采样 9/9 全 COMPLETED，**断言零增长**（DNS 轰炸下仍 =10） |
| MAC | 固定 `40:45:da:1a:2b:3c`（wifi-up 里 `ip link set wlan0 address`，跨重启不变） |
| 5G 共存 | `sipa_eth0` 10.97.165.99/8 同时在线，策略路由 table 100 共存 |

### 5G 数据面 —— 已验证（①）

`ping -I sipa_eth0 223.5.5.5` 4/4 0% 丢包（72ms）；`nslookup www.qq.com 223.5.5.5`
经 5G 解析成功。两个接口同时有 IP、各自独立出数据。

### cmd_tx.c:2352 断言的最终画像（供以后）

W23.30.1 固件**命令通道不接受数据帧**。逐个把数据帧移出 `CMD_TX_DATA` 后根治：

- EAPOL（`wcn-eapol-nodcmd`）
- DNS/DHCP/VoWiFi/RTSP（`wcn-data2cmd-queue`，`is_data2cmd` 分支）
- **ARP 回复（`wcn-arp-normal-queue`）——这是"路由器一 ping 手机就挂"的真凶**
- QOS_MAP（`wcn-skip-qosmap`）、POWER_BACKOFF（`wcn-skip-power-backoff`）
- 至此 `sc2355_xmit_data2cmd_wq()` 全树无调用者

开机头 ~80s 内仍有约 5 次断言（初始全信道扫描/关联期），之后稳态零增长、不影响链路。
若要彻底清零，下一步可查那 5 次开机断言的命令（大概率 CMD_SCAN 的 5s 超时）。

### 仍未做（均为"最后做 CPE"的下一阶段，不属本目标）

- **AP 模式**（§3b）：已实机验证可达 AP-ENABLED（hostapd 2.12, `type AP`, beacon 可被 Router 扫到）。
  客户端关联链路经历三轮补丁收敛（skip-mcfilter / skip-powersave / skip-hostwakeup /
  ap-mcast-normal-queue）：关联瞬间的帧全部赶出 CMD_TX_DATA——组播路径是最后一处
  （DHCP OFFER 是关联后 AP 的第一个帧，走 tx_mc_pkt → CMD_TX_DATA → 断言）。
- **CPE 形态**：5G WAN + wlan AP + NAT + DHCP。
- **电池/充电可观测**：`sc27xx-fgu` 已能读电量/电压/电流/温度/健康/循环（见 §2G 与 STATE）；
  缺 `sgm41513` 充电 IC 驱动（充电 status），需移植。
- 5G 转 `/etc/config/network` WAN 区、默认路由切 sipa_eth0（断 usb0 风险，需串口在手）。

## 8. CI 构建：缓存与 action 版本

这两条是纯粹的时间浪费，各踩过一次，记在这里。

### 8.1 必须开 ccache（否则每轮白等 25 分钟）

一次驱动修复通常只改一两个 `.c` 文件，但**全量构建要重编约 4 万个对象**，
这就是"每轮迭代 25-40 分钟"的全部来源。KR 本地构建并不更快（同为 ARM64），
**瓶颈不在哪里编译，而在每次都从零编译**。

正确的做法（已在 `.github/workflows/build-kernel.yml` 里）：

```yaml
- name: Restore ccache
  uses: actions/cache/restore@v5
  with:
    path: ~/.ccache
    key: ccache-kernel-${{ hashFiles('devices/cp3nv1/base.config',
                                      'devices/cp3nv1/kernel.fragment',
                                      '.github/workflows/build-kernel.yml') }}
    restore-keys: |
      ccache-kernel-
```

构建步骤里挂上 ccache——**注意 KBUILD 不接受 `LLVM=1` 配 `CC=`**，只能走 PATH：

```sh
export PATH="/usr/lib/ccache:$PATH"
export CCACHE_CPP2=true        # ccache 文档给的 clang 模式 workaround
make ARCH=arm64 LLVM=1 LLVM_IAS=1 -k -j"$(nproc)" Image modules
```

**缓存键只能有一个滚动键**，别按 commit 分：

| 做法 | 后果 |
| :--- | :--- |
| `key: ccache-kernel-${{ github.sha }}` | 每个 commit 都是空缓存起步，只能靠 `restore-keys` 捞到旧的一份；**最新产物永远恢复不到** |
| 同上 + `save` 同键 | `cache/save` **拒绝覆盖已存在的键**，于是有缓存时静默不保存；且每个 commit 留一份数 GB 缓存，很快撞到仓库上限 |
| **一个配置派生键 + 运行时后缀** | 正确：只改驱动时键不变 → 直接命中；`save` 用 `-${run_id}` 后缀确保每次都写 |

### 8.2 action 必须用 node24 版本（否则每轮刷弃用警告）

之前全用 `@v4`，每次运行都刷 `Node.js 20 is deprecated`。各 action 换到 node24 的**首个**版本：

| action | 弃用（node20） | 用这个（node24） |
| :--- | :--- | :--- |
| `actions/checkout` | v4 | **v5** |
| `actions/cache/restore`、`actions/cache/save` | v4 | **v5** |
| `actions/upload-artifact` | v4（v5 仍是 node20！） | **v6** |

坑：**`upload-artifact@v5` 还是 node20**，要到 v6 才换 node24——只升"一个大版本"会继续报警。

查某个版本跑在什么运行时上：

```bash
gh api "repos/actions/checkout/contents/action.yml?ref=v5" --jq '.content' \
  | base64 -d | grep -m1 'using:'
```

三者输入参数都没变，升级是安全的。需要 runner >= 2.327.1（公共 runner 满足）。

### 8.3 别让构建互相抢 runner

提交到 `devices/common/**` 会触发构建，`rootfs/**`、`tests/**`、`docs/**` 不会。
所以：

- **纯脚本/文档改动和内核改动分开提交**，否则白跑一次 25 分钟
- 已经在跑一个构建时，**别再推第二个内核改动**——两个 job 并行只会互相拖慢
- 发现推错了/不需要了就取消：`gh run cancel <run-id>`（或用 `gh run list` 找到）
  实例：两个内核构建并行时，旧的那个（代码已过时）就该 cancel，只留最新。

### 8.4 砍固定开销（2026-12-11 实测三项，commit `75aaf63`）

| 开销 | 实测 | 修法 |
| :--- | :--- | :--- |
| donor 全量 clone（pinned SHA，历史无用） | 78 s | `fetch-depth: 1` |
| ccache zstd 压缩 | 4 核 arm runner 两头都费 CPU | `compression=false`（8G 装得下全部对象） |
| 1.4 GB Image artifact 打包上传 | ~3 min，且模块已走 Release | 移到 `workflow_dispatch` 输入 `upload_kernel` 之后，push 构建不再传 |

预期效果：ccache 首次填充那轮不提速（必然 miss）；后续只改驱动文件时命中率 80–90%，
全量 ~17.5 min → **5–8 min**（arm runner 仅 4 核，链接/kallsyms 等非编译阶段不省）。
**命中率数字待 `75aaf63` 这轮构建的 `ccache --show-stats` 实证**。


## 8b. CPE 模式配方（2026-12-12 实机验证）

### 8b.1 AP 起来（`/root/ap-test2.sh`）
前置：`wifi-up` 已禁用、`sprd_wlan_combo` 未加载（干净启动态），`hap.conf` 为
`hw_mode=g / channel=6 / ssid=CP3NV1 / auth_algs=1`（开放网络，测试用）。

```
iw dev wlan0 set type __ap      # rc=0，断言 0
ip link set wlan0 address 40:45:da:1a:2b:3c
ip link set wlan0 up            # rc=0，断言 0
hostapd -B -P /var/run/hostapd-wlan0.pid -f /root/ap.out /root/hap.conf
```
`ap.out` 常常是 0 字节（`-B` 模式下日志没落地），**判断 AP 是否起来要看
`iw dev wlan0 info`（type/ssid）+ Router 侧扫描**，不要只看 ap.out。

### 8b.2 CPE 局域网（`/root/cpe-lan.sh`，开机自启 S97cpe-lan）
**netifd 不收编驱动创建的 wlan\* 设备**（`ifstatus cpe` → `NO_DEVICE`），
所以不要走 uci network/dhcp 那条路。可用做法：
- 地址：`ip addr add 192.168.4.1/24 dev wlan0`
- DHCP：独立 dnsmasq 实例 **必须带 `--port=0`**（关 DNS，否则 :53 与系统
  dnsmasq 冲突 → "Address in use" 起不来）；DHCP :67 是按接口的，wlan0 空闲
- 防火墙：`uci add_list firewall.@zone[0].device='wlan0'` +
  `firewall.@zone[1].device='sipa_eth0'` → `fw4 reload` 直接按设备生成
  `iifname/oifname` 规则（含 lan→wan forward 与 masquerade），绕开 netifd
- DNS：系统 dnsmasq 是 `bind-dynamic`，wlan0 有地址后会自动监听
  `192.168.4.1:53`，客户端拿它当 DNS 即可

### 8b.3 80% 充电上限（`/root/chg-limit.sh`，开机自启 S96chg-limit）
SGM41513 在 **I2C 2-0x1a**，且**没有内核驱动绑定**（`/sys/bus/i2c/devices/2-001a/driver`
不存在），用户空间用 i2c-tools 直接控制。已装 `apk add i2c-tools`。

- `REG04 bits[7:3] = VREG = 3.856 V + code*32 mV`：`0x90`=4.432 V（满充，默认）、
  `0x30`=4.048 V（≈80% SoC，本包 4350 mAh / 15715 循环）
- **实测 `CHG_CONFIG`（REG01 bit4）写了不生效**（`i2cset 0x8b` 读回仍是 `0x9b`），
  **VREG 写入立即生效**——限压是硬件级，重启/USB 插拔/看门狗都不会把它放开
- i2cset 不带 `-m` 掩码时**直接写整字节**：`i2cset -y 2 0x1a 0x04 0x30`
  （带掩码的位置参数写法会让芯片拒收，当时踩过这个坑）
- 阈值：`capacity >= 800` 降压，`<= 750` 恢复（同 mu300-linux 的 5 点滞回）
- 实机效果：93.7% → 88.6%，`current_now=-365000`（放电），电池 21 °C

### 8b.4 客户端关联：CMD_TX_DATA 的最后一条活路（关键坑）
AP 能起来、能被扫到，但**客户端一关联就消失**（手机显示"正在获取 IP 地址"）。
根因链（2026-12-12 三次复现后闭合）：

```
客户端关联 (EVT_NEW_STATION) → AP 发 DHCP OFFER（UDP 广播）
  → tx_mc_pkt()：AP 模式组播帧强制走 CMD_TX_DATA
  → 固件断言 cmd_tx.c:2352 → 固件重启 → beacon 消失
  → 60 s 后 cfg80211 reg_check_chans_work 遍历被撕裂的 wdev_list → 内核 oops
```

**为什么之前一直没修到**：eapol/dns/arp 三个补丁是照着另一个 donor revision 写的，
而 CI 构建用的 pinned `Enceka/linux-lts-e5@020b970e` 里组播走的是**独立的
`tx_mc_pkt()`**，没有任何补丁碰过它。源码 grep 在错误的基线上永远显示"已清零"。

**部署门禁（`scripts/deploy-module.sh`）**：反汇编 release 产物，确认
`sc2355_xmit_data2cmd_wq` 的**调用者数 = 0** 才允许上机。这是唯一可靠的检查方式。

### 8b.4b CPE 数据面验收（不依赖客户端的协议栈验证）
2026-12-13：给 wlan0 临时绑一个 CPE LAN 地址并从它 ping 外网：
```
ip addr add 192.168.4.50/24 dev wlan0
ping -c 3 -I 192.168.4.50 223.5.5.5   # 3/3 通，46 ms
ip addr del 192.168.4.50/24 dev wlan0
```
这证明 `192.168.4.0/24 → fw4 masquerade → sipa_eth0(5G) → internet` 全链路通。
真正客户端关联的端到端证据用 `/root/cpe-verify.sh` 抓（sta/wlan0_rx/sipa_tx/asserts）。

### 开机 AP 自启（`/etc/init.d/ap-auto`，S98，procd）
CPE 必须断电重启后自动起 AP。ap-auto 由 procd 托管（带 respawn），后台 worker
先等 5G 起来（最多 3 min）再加载 WCN 起 AP + cpe-lan——避免开机时与 5G 抢资源，
也避免重演 S98 卡死事故（任何阻塞调用都有超时，绝不 kill 驱动调用里的进程）。

## 8b.5 已知次生雷
任何固件断言之后约 60 秒，`reg_check_chans_work` 会因为驱动 fw-restart 路径
留下的 wdev_list 撕裂而 NULL deref（`pc reg_check_chans_work+0x1f0`，
地址 0xcc），整个内核 oops → 系统假死（SSH 能建连但命令不返回）。
**断言源头消灭后此雷休眠**；若以后仍偶发断言，需要在驱动 fw-restart 路径修
wdev 清理（C4 范畴）。

## 9. 主机 ↔ 手机文件传输（唯一正路，别绕）

**反例（踩过）**：直接在手机上 `wget` GitHub/gh-proxy。手机默认路由走 usb0（无外网），
`wget` 报 `Operation not permitted`；绑 5G 源地址又踩 BusyBox wget 不支持 `--bind-address`、
无 curl；临时改默认路由则把管理通道置于风险中。**整条路都是坑，不要走**。

**正路**：MagicBook 上有常驻 HTTP 服务（NCM 主机侧 `192.168.77.2`）：

```powershell
python -m http.server 8899 --bind 192.168.77.2 --directory D:\Projects\Coolpad
```

手机串口里（usb0 本就是默认路由）：

```sh
wget -q -O /root/x.ko http://192.168.77.2:8899/x.ko
```

秒级完成，不耗 MagicBook 代理流量。模块先在主机侧下载好放进 `D:\Projects\Coolpad\`。

## 10. 串口通道（唯一免认证入口，且有坑）

- 端口 `COM6`，115200 8N1。主机侧助手：`C:\Windows\Temp\ser3.ps1`（`-Cmd` / `-Wait` / `-CtrlC`）。
- **单行 ~200 字符被折行**：长 URL/长命令必须先写成 `/root/x.sh` 再 `. /root/x.sh` 执行，
  否则折行后命令静默错乱。
- **管道 `|` 靠不住**：串口输入里容易被拆坏，复杂查询拆成多条命令。
- **会话会卡死**（只回显不执行，Ctrl-C 救不回）：恢复方式 = 长按电源键重启手机。
  发生长命令折行后大概率触发。已发生两次。
- MagicBook 上**没有**手机的 SSH 私钥，`ssh root@192.168.77.1` 是 `Permission denied`——
  别在 SSH 上浪费时间；传文件走 §9，执行走串口。
- 手机侧缺工具：无 `base64`/`od`/`diff`/`pkill`/`depmod`/`objcopy`/`curl`；有 `hexdump`。
