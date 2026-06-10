# screen-brightness-auto-sync

Automatically syncs an external monitor's brightness to the laptop backlight using DDC/CI.

Whenever you adjust the laptop brightness — via keyboard keys, ambient light sensor, or any other means — the external monitor follows instantly. It also re-syncs on display reconnect and resume from sleep. Only monitors on an EDID-based allowlist are targeted, so incompatible displays are safely ignored.

## Requirements

- Linux with `systemd`
- [`ddcutil`](https://www.ddcutil.com/) (`sudo apt install ddcutil`)
- A monitor with DDC/CI support (run `ddcutil detect` and look for a `VCP version` line)

## Installation

```bash
# Allow DDC/CI access without sudo
echo "i2c-dev" | sudo tee /etc/modules-load.d/i2c-dev.conf
sudo usermod -aG i2c $USER
# Log out and back in for the group change to take effect

# Install the script and service
sudo cp brightness-sync.sh /usr/local/bin/brightness-sync.sh
sudo chmod +x /usr/local/bin/brightness-sync.sh
sudo cp brightness-sync.service /etc/systemd/system/brightness-sync.service

# Enable and start
sudo systemctl daemon-reload
sudo systemctl enable --now brightness-sync.service
```

## Managing the service

```bash
systemctl status brightness-sync.service
journalctl -u brightness-sync.service -f
sudo systemctl restart brightness-sync.service
```

## Adding a monitor

1. Confirm DDC/CI support: `ddcutil detect` (look for a `VCP version` line)
2. Get the monitor's EDID identifier: `xxd -p -l 4 -s 8 /sys/class/drm/<connector>/edid`
3. Add the value to the `KNOWN_EDID_IDS` array in `brightness-sync.sh`
