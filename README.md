# NetworkManager Hotspot + UFW

Dynamic UFW rules for NetworkManager Wi-Fi hotspots.

English | [简体中文](#简体中文)

---

## English

### The problem

When UFW is enabled, a NetworkManager hotspot in `ipv4.method=shared` mode can start and accept Wi-Fi associations while clients still fail with "Couldn't get IP address". UFW's default-deny input policy blocks the DHCP broadcast and DNS requests, and UFW does not add forwarding or masquerading rules for the hotspot by itself.

Adding permanent rules works, but those rules are tied to one interface, subnet, and upstream device, and they stay open after the hotspot is turned off.

### What this does

This is a small NetworkManager dispatcher script. It does **not** run a daemon and does **not** write to UFW's persistent configuration files.

When NetworkManager reports an event, the script:

1. Finds the active Wi-Fi connection whose mode is `ap` and whose IPv4 method is `shared`.
2. Reads that interface's current gateway address and subnet.
3. Picks an upstream interface from the current default routes, preferring a connected physical Ethernet/Wi-Fi device reported by NetworkManager and skipping hotspot, TUN, VPN, and container interfaces.
4. Removes any previously installed tagged rules and inserts the current set into the live UFW iptables chains:
   - input: DHCP UDP 67 on the hotspot interface
   - input: DNS UDP/TCP 53 addressed to the hotspot gateway
   - forward: hotspot subnet to upstream interface (only when an upstream exists)
   - NAT: MASQUERADE on the upstream interface (only when an upstream exists)
5. On hotspot shutdown, removes all tagged rules and the state file.

Because the rules exist only in the running iptables ruleset, they disappear on reboot and are never left behind in `/etc/ufw`.

### Requirements

- Linux with **NetworkManager** and **UFW**
- UFW using its iptables chains (`ufw-user-input`, `ufw-user-forward`), which is the default for UFW packages using either `iptables-nft` or `iptables-legacy`
- Commands: `bash`, `nmcli`, `ip`, `iptables`, `logger`
- A Wi-Fi hotspot created by NetworkManager with AP mode and `ipv4.method=shared`
- IPv4 client networking

Not supported:

- firewalld or nftables-only firewall setups
- IPv6-only hotspots and IPv6 forwarding

Tested on CachyOS (Arch-based) with NetworkManager 1.58.1 and UFW 0.36.2. Other distributions with the same NetworkManager + UFW + iptables stack should work, but have not been tested here.

### Install

Clone or download this repository, then run from the repository root:

```bash
sudo ./install.sh
```

The installer only installs or upgrades the dispatcher script and its shared library. It does **not** delete or rewrite existing UFW rules. If UFW is disabled or its iptables chains are missing, it installs the script with a warning; the script does nothing until UFW is active.

If you previously added manual rules for the hotspot, remove them yourself before using this tool. Otherwise those permanent rules will keep applying when the hotspot is off.

Installed paths:

```text
/etc/NetworkManager/dispatcher.d/90-hotspot-firewall
/etc/NetworkManager/dispatcher.d/hotspot-firewall-common.sh
```

### Verify

Copy this helper into your shell:

```bash
show_hotspot_rules() {
  echo "--- input ---"
  sudo iptables -w -S ufw-user-input | grep nm-hotspot-fw || echo "(none)"
  echo "--- forward ---"
  sudo iptables -w -S ufw-user-forward | grep nm-hotspot-fw || echo "(none)"
  echo "--- nat ---"
  sudo iptables -w -t nat -S POSTROUTING | grep nm-hotspot-fw || echo "(none)"
  echo "--- state ---"
  sudo cat /run/nm-hotspot-firewall/state 2>/dev/null || echo "(no state file)"
}
```

With the hotspot off, `show_hotspot_rules` should show `(none)` in all three sections and no state file.

Turn on the hotspot, for example:

```bash
nmcli connection up "<hotspot-connection-name>"
sleep 2
show_hotspot_rules
journalctl -t nm-hotspot-fw -n 5 --no-pager
```

With an upstream available, expect five tagged rules (three input, one forward, one NAT), a state file containing the hotspot and upstream interfaces, and a `rules installed` log line.

Turn the hotspot off:

```bash
nmcli connection down "<hotspot-connection-name>"
sleep 2
show_hotspot_rules
```

All three sections should return to `(none)`, the state file should be gone, and the log should contain `removed dynamic hotspot rules`.

To verify that nothing was written to persistent UFW files:

```bash
grep -n nm-hotspot-fw /etc/ufw/user.rules /etc/ufw/before.rules || echo "persistent UFW files clean"
```

### Uninstall

```bash
sudo ./uninstall.sh
```

This removes the dispatcher script and its shared library, cleans tagged runtime rules and `/run/nm-hotspot-firewall`, and reloads UFW when its iptables chains are present.

### Files

| File | Purpose |
| --- | --- |
| `90-hotspot-firewall` | Dispatcher script installed into `/etc/NetworkManager/dispatcher.d/` |
| `hotspot-firewall-common.sh` | Shared deployment facts and tagged-rule query installed beside the dispatcher |
| `install.sh` | Installs/upgrades the dispatcher and shared library and applies the current state |
| `uninstall.sh` | Removes the dispatcher, shared library and runtime rules |
| `tests/test.sh` | Mock-based regression tests; no root or real NetworkManager required |
| `check.sh` | Runs the CI checks locally (ShellCheck, syntax checks, tests) |
| `.github/workflows/ci.yml` | ShellCheck, syntax checks, and unit tests |

### Known limitations

- Running `sudo ufw reload` while a hotspot is active rebuilds UFW's chains and removes the dynamic rules. The next NetworkManager event re-adds them, or you can toggle the hotspot off and on. The same applies if UFW is enabled after the hotspot is already running.
- Upstream selection prefers a connected physical NetworkManager default route and only falls back to a non-virtual default route. Policy routing, VPN split tunnels, and unusual multi-uplink setups may need manual adjustment.
- The script manages only the rules it tags with `nm-hotspot-fw`; existing user rules are left alone.
- This is a firewall helper, not a fix for Wi-Fi driver or AP-mode problems.

### Tests

```bash
./tests/test.sh
```

The suite mocks `nmcli`, `ip`, `iptables`, and `logger`. It covers hotspot start, shutdown, upstream changes, TUN preference, no-upstream mode, UFW-disabled mode, and explicit cleanup.

It also executes `install.sh` and `uninstall.sh` against temporary directories using two test-only environment overrides:

- `NM_HOTSPOT_DISPATCHER_DIR` relocates the installed dispatcher directory; when set, the scripts skip the root check and do not set `root:root` ownership.
- `NM_HOTSPOT_STATE_DIR` relocates the state directory.

Normal installs and uninstalls do not need either variable.

Created by deepseek v4.1 flash 1214

### License

MIT. See [LICENSE](LICENSE).

---

## 简体中文

### 解决什么问题

启用 UFW 后，NetworkManager 的共享模式热点（`ipv4.method=shared`）可以正常启动，设备也能连上 Wi-Fi，但客户端常常卡在“正在获取 IP 地址”或提示“IP 配置失败”。

原因是 UFW 默认拒绝入站，会拦截热点客户端发出的 DHCP 广播和 DNS 请求；同时 UFW 不会自动为热点添加转发和 NAT 规则。

手动写固定规则虽然能用，但规则会绑定到某块网卡、某个网段和某个上游设备，而且热点关闭后仍然保持开放。

### 工作方式

这是一个 NetworkManager dispatcher 脚本，不运行后台守护进程，也不会写入 UFW 的永久配置文件。

每次 NetworkManager 触发事件时，脚本会：

1. 找到当前活动的、模式为 `ap` 且 IPv4 方法为 `shared` 的 Wi-Fi 连接。
2. 从热点接口实时读取网关地址和网段。
3. 从默认路由中选择上游接口，优先选择 NetworkManager 报告为已连接的物理以太网/Wi-Fi 设备，跳过热点自身、TUN、VPN 和容器接口。
4. 先删除之前带标记的规则，再插入当前规则到运行中的 UFW iptables 链：
   - 入站：热点接口上的 DHCP UDP 67
   - 入站：发往热点网关的 DNS UDP/TCP 53
   - 转发：热点网段到上游接口（仅当存在上游时）
   - NAT：上游接口上的 MASQUERADE（仅当存在上游时）
5. 热点关闭时删除全部带标记的规则和状态文件。

规则只存在于运行时 iptables 中，重启后自动消失，不会残留在 `/etc/ufw` 里。

### 环境要求

- 使用 **NetworkManager** 和 **UFW** 的 Linux 系统
- UFW 使用 iptables 链（`ufw-user-input`、`ufw-user-forward`）；UFW 使用 `iptables-nft` 或 `iptables-legacy` 时都满足
- 命令：`bash`、`nmcli`、`ip`、`iptables`、`logger`
- 热点由 NetworkManager 创建，模式为 AP 且 `ipv4.method=shared`
- 客户端使用 IPv4

不支持：

- firewalld 或纯 nftables 防火墙
- 仅 IPv6 的热点和 IPv6 转发

已在 CachyOS（Arch 系）上使用 NetworkManager 1.58.1 和 UFW 0.36.2 验证。其他发行版只要使用相同的 NetworkManager + UFW + iptables 组合，理论上可用，但尚未实测。

### 安装

克隆或下载本仓库后，在仓库根目录执行：

```bash
sudo ./install.sh
```

安装脚本只安装或升级 dispatcher 脚本及其共享库，**不会删除或改写已有的 UFW 规则**。如果 UFW 未启用或找不到 `ufw-user-*` 链，安装会给出警告并继续；UFW 启用之前脚本不会执行任何操作。

如果你之前为热点手工添加过永久规则，请先自行删除，否则热点关闭后那些规则仍然生效。

安装位置：

```text
/etc/NetworkManager/dispatcher.d/90-hotspot-firewall
/etc/NetworkManager/dispatcher.d/hotspot-firewall-common.sh
```

### 验证

先在 shell 中定义：

```bash
show_hotspot_rules() {
  echo "--- input ---"
  sudo iptables -w -S ufw-user-input | grep nm-hotspot-fw || echo "(none)"
  echo "--- forward ---"
  sudo iptables -w -S ufw-user-forward | grep nm-hotspot-fw || echo "(none)"
  echo "--- nat ---"
  sudo iptables -w -t nat -S POSTROUTING | grep nm-hotspot-fw || echo "(none)"
  echo "--- state ---"
  sudo cat /run/nm-hotspot-firewall/state 2>/dev/null || echo "(no state file)"
}
```

热点关闭时，`show_hotspot_rules` 的三段都应该显示 `(none)`，状态文件也不存在。

开启热点，例如：

```bash
nmcli connection up "<热点连接名>"
sleep 2
show_hotspot_rules
journalctl -t nm-hotspot-fw -n 5 --no-pager
```

有可用上游时，应该看到 5 条带标记的规则（入站 3 条、转发 1 条、NAT 1 条），状态文件包含热点和上游接口，日志出现 `rules installed`。

关闭热点：

```bash
nmcli connection down "<热点连接名>"
sleep 2
show_hotspot_rules
```

三段应该全部回到 `(none)`，状态文件消失，日志出现 `removed dynamic hotspot rules`。

确认没有写入永久配置：

```bash
grep -n nm-hotspot-fw /etc/ufw/user.rules /etc/ufw/before.rules || echo "persistent UFW files clean"
```

### 卸载

```bash
sudo ./uninstall.sh
```

卸载会移除 dispatcher 脚本及其共享库、清理带标记的运行时规则和 `/run/nm-hotspot-firewall`，并在 UFW 链存在时重新加载 UFW。

### 文件说明

| 文件 | 作用 |
| --- | --- |
| `90-hotspot-firewall` | 安装到 `/etc/NetworkManager/dispatcher.d/` 的 dispatcher 脚本 |
| `hotspot-firewall-common.sh` | 与 dispatcher 一起安装的共享部署事实和带标记规则查询 |
| `install.sh` | 安装/升级 dispatcher 和共享库并立即按当前状态应用 |
| `uninstall.sh` | 移除 dispatcher、共享库及其运行时规则 |
| `tests/test.sh` | 基于 mock 的回归测试，不需要 root 或真实 NetworkManager |
| `check.sh` | 本地运行与 CI 相同的检查（ShellCheck、语法检查、测试） |
| `.github/workflows/ci.yml` | ShellCheck、语法检查和单元测试 |

### 已知限制

- 热点开启期间执行 `sudo ufw reload` 会重建 UFW 链并清掉动态规则，下一次 NetworkManager 事件会重新添加，或者重新开关一次热点。热点已经开启后才启用 UFW 时同理。
- 上游选择优先使用已连接物理设备的默认路由，其次才考虑非虚拟默认路由。策略路由、VPN 分流和复杂的多上游环境可能需要手动调整。
- 脚本只管理带 `nm-hotspot-fw` 标记的规则，不会修改已有用户规则。
- 这是防火墙辅助工具，不解决 Wi-Fi 驱动或 AP 模式本身的问题。

### 测试

```bash
./tests/test.sh
```

测试通过 mock `nmcli`、`ip`、`iptables` 和 `logger` 运行，覆盖热点开启、关闭、上游变化、优先物理网卡而非 TUN、无上游、UFW 未启用以及显式清理等场景。

测试还会使用两个仅用于测试的环境变量，在临时目录中直接执行 `install.sh` 和 `uninstall.sh`：

- `NM_HOTSPOT_DISPATCHER_DIR`：重定位安装目录；设置后会跳过 root 检查，安装文件也不设为 `root:root` 属主。
- `NM_HOTSPOT_STATE_DIR`：重定位状态目录。

正常安装和卸载不需要设置这两个变量。

项目由deepseek v4.1 flash 1214完成

### 许可证

MIT，见 [LICENSE](LICENSE)。
