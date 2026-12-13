# CP3NV1 注册 OpenWrt 管理层（2026-12-13 实机验证）

目标：5G 数据面与 WLAN 都注册进 OpenWrt/netifd，LuCI 可管理 AP 名称/密码与 WAN 参数。
参考 mu300-linux（同 UMS9620/SC2355）三阶段推进，2026-12-13 一天内完成并整机重启验证。

## 现状拓扑（LuCI 可见）

| 接口 | proto | 设备 | 说明 |
|---|---|---|---|
| wan | cp3cell（自定义） | sipa_eth0 | APN/PDP 类型 LuCI 可改 |
| wan_6 | dhcpv6（动态） | sipa_eth0 | 运营商 /64，extendprefix |
| cpe | static + ip6assign 64 | wlan0 | 192.168.4.1/24，自动分到全球前缀 ::1 |
| lan | static | usb0 | 192.168.77.1/24 管理面 |

防火墙 wan zone 按接口名 `wan` 绑定（保留 device 绑定兜底），masq=1、masq6=0、mtu_fix=1。
DHCPv4 交系统 dnsmasq（dhcp.cpe），RA/DHCPv6 交 odhcpd（ra_mtu 1400，RDNSS 运营商 DNS + 2400:3200::1）。
专用 cpe dnsmasq 与手工搬前缀已退役。

## WLAN 注册

- 包：wifi-scripts 1.0-r1 + wpad-basic-mbedtls（替换 hostapd-basic/wpa-supplicant），wpad 服务须 enable。
- UCI wireless：radio0 mac80211，path `platform/sprd-marlin3/sprd-marlin3:wlan`，2g ch6，
  htmode HT40 + noscan=1，radio/iface macaddr 固定 `40:45:da:1a:2b:3c`，dtim_period=1，开放认证。
- **wifi-scripts 必须打补丁**（overlay/usr/share/ucode/wifi/{ap,hostapd}.uc 为补丁后全文件）：
  - ap.uc iface_setup 参数剥到极简集（ctrl_interface/ap_isolate/ignore_broadcast_ssid/dtim_period/wmm_enabled）；
  - hostapd.uc 去掉 supported/basic rates 生成。
  - 不打补丁时生成配置 bssid 全零 + 大量附加参数，hostapd 反复 `Failed to set beacon parameters`，AP 不发射。
  - beacon 失败与 HT 无关：补丁后 NOHT/HT20/HT40 均可开机自起。NOHT 客户端 86 Mbps，HT40 待客户端实测。
- 开机链 S96 wcn-wifi（procd one-shot 后 sleep 防 respawn 循环）：insmod wcn_bsp/sprd_wlan_combo
  → 等 phy0 → `wifi up` → cpe-lan。ap-auto 已 disable（手工 hostapd 链路退役，脚本保留回滚）。
  初版 init 用 setsid 后台启动在 rcS 里不执行，必须 procd 托管。
- **红线：不要直接 `wifi reload`**。2026-12-13 改 MAC 后 reload 使整机楔死（MIFI/串口/usb0 全断，
  疑删/建 vif 路径 D 状态），靠物理重启恢复。LuCI 改 SSID/密码的 apply 路径尚未实测，
  测时须人在场并准备物理重启；改 htmode 等参数用重启生效。
- hostapd `multicast_to_unicast` 驱动不支持，不要加。
- 只用 WPA2-PSK，WPA3/SAE 固件卸载不安全（mu300 明确禁用）。

## 5G proto 注册（cp3cell）

- `lib/netifd/proto/cp3cell.sh` 是注册垫片：拨号/watch/重拨仍归 `/root/5g-data.sh` supervise，
  setup 等承载地址出现（窗口 10 分钟，覆盖慢拨号：radio 注册 + 100s 无数据面重拨）后
  向 netifd 报告 IPv4/默认路由（metric 5）/DNS，并 add_dynamic wan_6
  （dhcpv6、reqaddress try、reqprefix 0、extendprefix、norelease）。
  等待窗口太短会 NO_DEVICE + available=false 卡死，失败时 proto_set_available 保持 1。
- LuCI `www/luci-static/resources/protocol/cp3cell.js`：APN、PDP 类型（IPV4V6/IP）、peerdns。
  supervise 拨号时读 UCI network.wan.apn/pdptype，LuCI 改动下次拨号生效；承载 DNS 经 /tmp/cp3-dns 上报 netifd。不要 renew/ifup wan 刷新状态：teardown 会冲掉承载地址与路由触发重拨。
- IPv6 单上下文：cid1 `IPV4V6/3gnet`（cid2 第二上下文 v4 通但始终不发 RA，已弃）。
  v6_up 用 CGPADDR 的 IID 建 fe80 链路本地触发 RA；UCI wan proto=cp3cell 时不搬前缀，
  运营商 /64 由 odhcp6c extendprefix 接管、netifd 分给 cpe，客户端 SLAAC 全球地址。
- 整机重启验证（2026-12-13 20:02）：AP 约 1 分钟先起，5G 慢拨号重拨后 wan/wan_6 自动 up，
  新前缀自动分到 wlan0。

## IPv6 部署要点（前置）

- 系统 dnsmasq 换 dnsmasq-dhcpv6 变体（apk 安装，重启保留）；仓库无 radvd。
- LAN 全球 IPv6 无 NAT66：运营商 /64 直接路由到承载，客户端拿全球地址；ULA fd00:4::/64 作兜底。
- 给 sipa_eth0 注册 proto none 做 LuCI 展示会冲掉全球地址并触发重拨，不要试。

## 事故记录

- 2026-12-13 17:08 `ip addr show sipa_eth0` 类调用卡 D 状态积累，负载冲到约 5.8 而 CPU 空闲，
  MIFI 掉线；按经验立即 usb0 SSH 重启恢复。D 状态积累会卡死整机，见此症状直接重启、不要 kill。
- ap-auto 曾因 procd respawn 每 5 秒重跑刷日志并 reload 防火墙，已改成功后常驻 sleep。

## 待办

- 客户端实测：DHCP/RA/全球 IPv6、HT40 实际速率（对照 NOHT 86、手工 HT 144 Mbps）。
- LuCI 改 SSID/WPA2 密码（reload 楔死风险，人在场测）。
- 5GHz ch36、多客户端长稳、严格 80% 充电上限。
- 拨号拆进 proto（one-shot + watch 守护），退役 supervise 垫片。
