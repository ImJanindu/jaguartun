# jaguartun

A lightweight, single-user VLESS + WebSocket + TLS installer and CLI manager powered by Xray-core. Built for minimal overhead and seamless compatibility with both modern Xray-core v26+ clients and Sing-box TUN clients.

## Why This Exists

Multi-user panels like X-UI are helpful when managing dozens of accounts, but they run a web dashboard, database, and monitoring stack that a personal server does not need.

`jaguartun` strips the server down to a single official Xray-core binary, one JSON configuration file, a 10-year pinned self-signed leaf certificate, and a tiny terminal menu for maintenance.

## Features

- Interactive setup with no hardcoded IPs, UUIDs, ports, or SNI values
- Automatic public IPv4 detection and UUID generation
- 10-year ECDSA self-signed leaf certificate (`CA:FALSE`, `serverAuth`) compatible with Xray-core v26+ pinning
- Outputs both a pinned Xray-core `pcs=` link (no `allowInsecure`) and a fallback `allowInsecure=1` link
- Generates a ready-to-paste Sing-box 1.13/1.14 pinned outbound JSON snippet (`certificate_public_key_sha256`) for strict TUN mode verification
- Minimal Xray-core install without extra GeoIP or GeoSite data files
- Built-in CLI menu (`sudo jaguartun`) for updates, logs, certificate checks, reconfiguration, and clean uninstall

## Client Compatibility

| Client / Core | What to Import | Notes |
| --- | --- | --- |
| Xray-core v26+ (`v2rayN`, `v2rayNG`, etc.) | Link `[1]` (`pcs=`) | Uses SHA-256 certificate pinning; avoids removed `allowInsecure` flag |
| Sing-box 1.13 / 1.14 TUN (Strict Pinned) | Menu option `2` (JSON) | Pins SPKI public key via `certificate_public_key_sha256` with no `insecure` flag |
| Sing-box / older URI-only clients | Link `[2]` (`allowInsecure=1`) | Fallback when a client does not map `pcs=` to Sing-box pinning automatically |

## Requirements

- Ubuntu or Debian Linux VPS with `systemd`
- Root or `sudo` access
- Inbound TCP port open in your cloud firewall (default: `443`)

## Quick Installation

1. If you are replacing X-UI on the same server, stop it first so port `443` is free:

```bash
sudo systemctl disable --now x-ui
```

2. On Azure or another cloud provider, allow inbound **TCP** traffic on port `443` in your VM network firewall. If `ufw` is enabled on Ubuntu, allow it locally as well:

```bash
sudo ufw allow 443/tcp
```

3. Download `jaguartun`, make it executable, and run it:

```bash
sudo curl -fsSL https://raw.githubusercontent.com/imjanindu/jaguartun/main/jaguartun.sh -o /usr/local/bin/jaguartun
sudo chmod +x /usr/local/bin/jaguartun
sudo jaguartun
```

Follow the interactive prompts (press Enter to accept defaults) to generate your configuration, certificate, and client credentials.

## TUN Mode Setup (Windows / System-Wide)

TUN mode is handled on the client side. Your `jaguartun` server already forwards both TCP and UDP traffic over VLESS + WebSocket + TLS.

1. Open your client app (such as `v2rayN`, `Hiddify`, or `NekoBox`) as **Administrator**.
2. Import Link `[1]` (for Xray core), Link `[2]` (for quick Sing-box URI import), or the pinned JSON from menu option `2` (for strict Sing-box verification).
3. Enable **TUN Mode** so system apps like the Microsoft Store, Windows Update, and desktop tools route through the tunnel.
4. Keep remote DNS or FakeIP enabled inside TUN settings so domain lookups go through the tunnel.

## Management Menu

Run the manager anytime after installation:

```bash
sudo jaguartun
```

From the menu you can:

1. Show both VLESS share links and certificate hashes
2. Export the Sing-box pinned outbound JSON
3. Check Xray-core version, `systemd` status, certificate expiry, `CA:FALSE` profile, and port binding
4. Update Xray-core safely (runs config validation before restart)
5. Restart the Xray service
6. View the last 25 log lines
7. Reconfigure your account or regenerate the certificate
8. Uninstall Xray-core and remove all `jaguartun` files

## Developer
Janindu Malshan - [GitHub](https://github.com/imjanindu), [LinkedIn](https://linkedin.com/in/imjanindu)

## License

MIT License. Use responsibly and in accordance with local laws and your ISP terms of service.