# jaguartun

A lightweight, single-user VLESS + WebSocket + TLS installer and CLI manager powered by Xray-core. Built for minimal server overhead and seamless compatibility with both modern Xray-core v26+ clients and Sing-box TUN clients.

![Platform](https://img.shields.io/badge/Platform-Ubuntu%20%7C%20Debian-orange)
![Core](https://img.shields.io/badge/Core-Xray--core-blue)
![License](https://img.shields.io/badge/License-MIT-green)

---

## Why This Exists

Multi-user proxy panels like 3X-UI are useful when managing dozens of accounts, but they run a web dashboard, database, and background monitoring stack that a personal VPS does not need.

`jaguartun` strips the server down to a single official Xray-core binary, one optimized JSON config file, a 10-year pinned self-signed leaf certificate, TCP BBR congestion control, and a tiny terminal menu for maintenance.

---

## Key Features

- **Interactive Setup:** Auto-detects your public IPv4 address and generates a secure UUID with zero hardcoded values.
- **10-Year Leaf Certificate:** Creates an ECDSA self-signed leaf certificate (`CA:FALSE`, `serverAuth`) compatible with Xray-core v26+ pinning.
- **Dual Client Output:** Generates both a pinned Xray-core `pcs=` URI (no `allowInsecure`) and a fallback `allowInsecure=1` URI.
- **Strict Sing-box TUN JSON:** Exports a ready-to-paste Sing-box 1.13/1.14 outbound block using `certificate_public_key_sha256`.
- **Built-In Performance Tuning:** Automatically enables Linux TCP BBR with `fq` pacing and disables Xray access logging (`"access": "none"`).
- **Optional Server-Side AdBlock:** Toggle AdGuard Public DNS (DoH) ad and tracker blocking on or off from the menu (disabled by default on initial install).
- **Minimal Footprint:** Installs Xray-core without unnecessary GeoIP or GeoSite data files.
- **Self-Updating CLI Menu:** Manage status checks, Xray-core updates, script updates, logs, and clean removal from `sudo jaguartun`.

---

## Client Compatibility

| Client / Core | What to Import | Notes |
| --- | --- | --- |
| **Xray-core v26+** (`v2rayN`, `v2rayNG`) | Link `[1]` (`pcs=`) | Uses SHA-256 certificate pinning and avoids the removed `allowInsecure` flag |
| **Sing-box 1.13 / 1.14 TUN** (Strict) | Menu option `2` (JSON) | Pins SPKI public key via `certificate_public_key_sha256` with no insecure flag |
| **Sing-box / URI-only clients** | Link `[2]` (`allowInsecure=1`) | Fallback for clients that do not map `pcs=` to Sing-box pinning automatically |

---

## Requirements

- Ubuntu or Debian Linux VPS with `systemd`
- Root or `sudo` access
- Inbound TCP port open in your cloud firewall (default: `443`)

---

## Quick Installation

### 1. Open Port 443 in Your Firewall

Allow inbound **TCP** traffic on port `443` in your cloud provider's firewall (for example, Azure Network Security Group). If `ufw` is active on Ubuntu, allow it locally as well:

```bash
sudo ufw allow 443/tcp
```

### 2. Download and Run `jaguartun`

```bash
sudo curl -fsSL [https://raw.githubusercontent.com/imjanindu/jaguartun/main/jaguartun.sh](https://raw.githubusercontent.com/imjanindu/jaguartun/main/jaguartun.sh) -o /usr/local/bin/jaguartun
sudo chmod +x /usr/local/bin/jaguartun
sudo jaguartun
```

Follow the interactive prompts (press `Enter` to accept defaults). The script automatically configures Xray-core, generates your leaf certificate, enables TCP BBR, and prints your connection links. Server-side AdBlock stays disabled by default until you enable it from the menu.

---

## TUN Mode Setup (Windows / System-Wide)

TUN mode is handled on the client side. Your `jaguartun` server forwards both TCP and UDP traffic over VLESS + WebSocket + TLS out of the box.

1. Launch your client app (`v2rayN`, `Hiddify`, or `NekoBox`) as **Administrator**.
2. Import **Link [1]** (Xray core), **Link [2]** (quick Sing-box URI import), or the pinned JSON from **Menu Option 2** (strict Sing-box verification).
3. Enable **TUN Mode** so system apps like the Microsoft Store, Windows Update, and desktop applications route through the tunnel.
4. Keep **FakeIP** or **Remote DNS** enabled in your TUN settings so DNS lookups resolve through the tunnel.

---

## Management Menu

Launch the interactive manager anytime from your server terminal:

```bash
sudo jaguartun
```

### Menu Options

| Option | Section | Description |
| --- | --- | --- |
| `1` | Credentials & Status | Show both VLESS share links, UUID, and SHA-256 certificate hashes |
| `2` | Credentials & Status | Print the Sing-box pinned outbound JSON block |
| `3` | Credentials & Status | Check Xray version, `systemd` state, TCP BBR, access log, AdBlock state, cert expiry, and port binding |
| `4` | Updates | Update Xray-core safely (validates `config.json` before restarting) |
| `5` | Updates | Pull the latest `jaguartun.sh` from GitHub, validate syntax, and reload the menu |
| `6` | Maintenance | Enable TCP BBR and disable access logs without changing your UUID, cert, or AdBlock state |
| `7` | Maintenance | Toggle server-side AdBlock (AdGuard Public DNS DoH) on or off |
| `8` | Maintenance | Restart the Xray service |
| `9` | Maintenance | View the last 25 Xray log lines |
| `10` | Maintenance | Reconfigure IP, SNI, port, path, UUID, and regenerate the certificate |
| `11` | Maintenance | Completely remove Xray-core, configs, certificates, BBR config, and `jaguartun` |

### Common Workflows

**Verify Server Health**

Open `sudo jaguartun` and select **`3`**. Confirm that `Systemd state` is `active`, `TCP BBR` shows `bbr (qdisc: fq)`, `Access log` is `disabled (optimized)`, and `Cert profile` reports `CA:FALSE leaf`.

**Toggle Server-Side AdBlock**

Select **`7`** to switch AdGuard Public DNS (DoH) filtering on or off. This adds no extra daemons or blocklist files and keeps your existing UUID, certificate, and client profiles unchanged. It blocks most website banners, trackers, and in-app ad domains, though it does not block in-video ads inside the official YouTube app.

**Apply Optimizations to an Existing Setup**

If you upgraded from an older version, select **`6`**. This enables TCP BBR and updates `config.json` with `"access": "none"` while keeping your current UUID, certificate, and AdBlock setting intact.

**Keep Everything Updated**

Select **`4`** to update the Xray-core binary, or select **`5`** to pull the latest version of `jaguartun.sh` directly from GitHub.

---

## Developer

**Janindu Malshan**

- GitHub: [github.com/imjanindu](https://github.com/imjanindu)
- LinkedIn: [linkedin.com/in/imjanindu](https://linkedin.com/in/imjanindu)

---

## License

MIT License. Use responsibly and in accordance with local laws and your ISP terms of service.