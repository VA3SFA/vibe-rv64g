#!/usr/bin/env python3
"""Read a UART port for a window and check for a greeting substring.

Usage:
    python3 prog/uart_check.py [port] [timeout_seconds] [pattern]

Defaults: port=/dev/ttyUSB1  timeout=30s  pattern="Phase"

Exit 0 if the pattern appears within the window; exit 1 if it does not;
exit 2 if the port cannot be opened.
"""
import sys
import time

try:
    import serial
except ImportError:
    print("uart_check: pyserial not available — run with python3 (not .venv)",
          file=sys.stderr)
    sys.exit(2)


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB1"
    timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 30.0
    pattern = sys.argv[3] if len(sys.argv) > 3 else "Phase"

    try:
        s = serial.Serial(port, 115200, timeout=1)
    except Exception as e:
        print(f"uart_check: cannot open {port}: {e}", file=sys.stderr)
        sys.exit(2)

    t0 = time.time()
    data = b""
    while time.time() - t0 < timeout:
        try:
            b = s.read(256)
        except Exception:
            break
        if not b:
            continue
        data += b
        if pattern.encode() in data:
            break

    try:
        s.close()
    except Exception:
        pass

    sys.stdout.write(repr(data) + "\n")
    sys.stdout.flush()

    if pattern.encode() in data:
        print(f"uart_check: OK — greeting '{pattern}' seen on {port}")
        sys.exit(0)
    print(f"uart_check: FAIL — '{pattern}' NOT seen on {port} within {timeout:.0f}s")
    sys.exit(1)


if __name__ == "__main__":
    main()
