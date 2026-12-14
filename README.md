# NickelWireGuard

WireGuard VPN for Kobo e-readers, toggled from [NickelMenu](https://pgaskin.net/NickelMenu/).

## Install

1. Install NickelMenu.
2. Download `KoboRoot.tgz` from the [latest release](https://github.com/Schamper/NickelWireGuard/releases/latest), optionally verify it with `gh attestation verify KoboRoot.tgz -R Schamper/NickelWireGuard`.
3. Copy it into the `.kobo` folder on your Kobo, then eject. The Kobo installs it and reboots.
4. Copy your WireGuard config to `.adds/wg/wg0.conf`.

## Usage

Tap **WireGuard** in the main menu to see the status, tap it again within 10 seconds to connect or disconnect.

Over SSH: `sh /mnt/onboard/.adds/wg/wg.sh up|down|status`.
