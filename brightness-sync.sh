#!/bin/bash

LAPTOP_BL="/sys/class/backlight/intel_backlight"
KNOWN_EDID_IDS=("4c2d130e" "4c2d1e0f")  # SAM C32HG7x, SAM C34J79x — EDID bytes 8-11
FIFO="/run/brightness-sync.fifo"

# --- FIFO setup ---

if [ -e "$FIFO" ]; then
    echo "FIFO already exists, removing stale pipe: $FIFO"
    rm -f "$FIFO"
fi
mkfifo "$FIFO"
exec 3<>"$FIFO"

write_fifo() {
    if [ ! -p "$FIFO" ]; then
        echo "FATAL: FIFO disappeared: $FIFO" >&2
        exit 1
    fi
    echo "$1" > "$FIFO"
}

# --- Display discovery ---

find_display() {
    for conn in /sys/class/drm/card*-DP-*/; do
        [ -d "$conn" ] || continue
        [ "$(cat "$conn/status" 2>/dev/null)" = "connected" ] || continue
        local edid_id
        edid_id=$(xxd -p -l 4 -s 8 "$conn/edid" 2>/dev/null)
        if [[ " ${KNOWN_EDID_IDS[*]} " == *" $edid_id "* ]]; then
            basename "$conn"
            return 0
        fi
    done
    return 1
}

# --- Sync logic ---

sync_brightness() {
    local max_attempts="$1"

    local connector
    connector=$(find_display)
    if [ $? -ne 0 ]; then
        echo "Skipping: Samsung display not found on any DP connector"
        return
    fi
    echo "Found Samsung display on $connector"

    CURRENT=$(cat "$LAPTOP_BL/brightness")
    MAX=$(cat "$LAPTOP_BL/max_brightness")
    PERCENT=$(( 100 * CURRENT / MAX ))
    local attempt
    for attempt in $(seq 1 $max_attempts); do
        local start_ms=$(($(date +%s%N) / 1000000))
        ddcutil --syslog never -d 1 setvcp 10 $PERCENT > /dev/null 2>&1
        local rc=$?
        local elapsed_ms=$(( $(date +%s%N) / 1000000 - start_ms ))
        if [ $rc -ne 0 ]; then
            echo "Syncing Samsung monitor to ${PERCENT}% [rc=$rc, ${elapsed_ms}ms, attempt $attempt/$max_attempts]"
            sleep 1
            continue
        fi
        local verify_output
        verify_output=$(ddcutil --syslog never -d 1 getvcp 10 --terse 2>/dev/null | tail -1)
        local verify_ms=$(( $(date +%s%N) / 1000000 - start_ms - elapsed_ms ))
        local actual
        if [[ "$verify_output" =~ ^VCP\ 10\ C\ ([0-9]+)\ [0-9]+$ ]]; then
            actual="${BASH_REMATCH[1]}"
        else
            echo "Syncing Samsung monitor to ${PERCENT}%: verify returned unexpected output: '$verify_output' [set=${elapsed_ms}ms, verify=${verify_ms}ms, attempt $attempt/$max_attempts]"
            sleep 1
            continue
        fi
        if [ "$actual" = "$PERCENT" ]; then
            echo "Synced Samsung monitor to ${PERCENT}% [verify=$verify_output, set=${elapsed_ms}ms, verify=${verify_ms}ms]"
            return
        fi
        echo "Syncing Samsung monitor to ${PERCENT}%: set ok but read back ${actual}% [set=${elapsed_ms}ms, verify=${verify_ms}ms, attempt $attempt/$max_attempts]"
        sleep 1
    done
}

# --- Worker: reads triggers from FIFO, coalesces, syncs ---

worker() {
    while true; do
        if [ ! -p "$FIFO" ]; then
            echo "FATAL: FIFO disappeared: $FIFO" >&2
            exit 1
        fi
        # Block until at least one trigger arrives
        read -r trigger <&3
        # Drain any additional queued triggers
        while read -r -t 0.1 extra <&3; do
            trigger="$trigger+$extra"
        done
        local max_attempts=3
        # Use 10 retries if any trigger was a reconnect event
        if [[ "$trigger" == *reconnect* ]]; then
            max_attempts=10
        fi
        echo "Sync requested by: $trigger"
        sync_brightness "$max_attempts"
    done
}

worker &
WORKER_PID=$!

# --- Event listeners: write to FIFO ---

# Backlight changes (keyboard keys, ambient sensor)
udevadm monitor --subsystem-match=backlight --udev \
  | grep --line-buffered "change" \
  | while read -r line; do
      echo "Backlight event: $line"
      write_fifo "backlight"
    done &

# Display connect/reconnect (sleep resume, physical plug-in)
udevadm monitor --subsystem-match=drm --udev \
  | grep --line-buffered "^UDEV  \[" \
  | while read -r line; do
      echo "DRM event: $line"
      write_fifo "reconnect"
    done &

# Resume from sleep (D-Bus PrepareForSleep signal from systemd-logind)
gdbus monitor --system \
  --dest org.freedesktop.login1 \
  --object-path /org/freedesktop/login1 2>/dev/null \
  | grep --line-buffered "PrepareForSleep" \
  | while read -r line; do
      if echo "$line" | grep -q "false"; then
          echo "Sleep event: resume"
          write_fifo "reconnect"
      else
          echo "Sleep event: suspending"
      fi
    done &

# Startup sync
write_fifo "startup/reconnect"

wait $WORKER_PID
