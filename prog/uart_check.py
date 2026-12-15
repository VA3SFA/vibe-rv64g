#!/usr/bin/env python3
"""Read a UART port for a window and check for a greeting substring.

Usage:
    python3 prog/uart_check.py [port] [timeout_seconds] [pattern]

Defaults: port=/dev/ttyUSB1  timeout=30s  pattern="Phase"

Exit 0 if the pattern appears within the window; exit 1 if it does not;
exit 2 if the port cannot be opened.
"""
import os
import sys
import termios
import time

try:
    import serial
    HAVE_SERIAL = True
except ImportError:
    HAVE_SERIAL = False


class RawReader:
    """Minimal termios-based port reader (115200 8N1, blocking-lite).

    Used when pyserial is unavailable (host toolchains often ship without it).
    """

    def __init__(self, port):
        self.port = port
        self.fd = None

    def open(self):
        self.fd = os.open(self.port, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
        attrs = termios.tcgetattr(self.fd)
        attrs[0] = 0                       # iflag
        attrs[1] = 0                       # oflag
        attrs[2] = 0x03 | 0x04 | 0x08     # CS8 | CREAD | CLOCAL
        attrs[3] = 0                       # local mode
        termios.tcsetattr(self.fd, termios.TCSANOW, attrs)

    def read(self, n):
        try:
            chunk = os.read(self.fd, n)
            return chunk
        except (BlockingIOError, OSError):
            return b""

    def close(self):
        try:
            os.close(self.fd)
        except Exception:
            pass


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB1"
    timeout = float(sys.argv[2]) if len(sys.argv) > 2 else 30.0
    pattern = sys.argv[3] if len(sys.argv) > 3 else "Phase"

    if HAVE_SERIAL:
        try:
            s = serial.Serial(port, 115200, timeout=1)
        except Exception as e:
            print(f"uart_check: cannot open {port}: {e}", file=sys.stderr)
            sys.exit(2)
    else:
        try:
            s = RawReader(port)
            s.open()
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
            time.sleep(0.02)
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
