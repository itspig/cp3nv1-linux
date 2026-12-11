#!/usr/bin/env python3
"""Rescue a wedged CP3NV1 over its USB serial console, without touching the
power button when that is enough.

The phone exposes two USB functions from the same gadget: a CDC-NCM netdev
(usb0, used for ssh and the komari agent) and a CDC-ACM serial port.  The serial
port survives states where the network does not, because forwarding through
usb0 needs the network stack to make progress while the console only needs the
gadget to be up.  That is what makes it the rescue channel:

  * a driver thread stuck in D ("sipa-set-rps" and friends) stops every packet
    from leaving the box: usb0 receives ARP requests and never answers, ssh and
    the agent time out, and the kernel is otherwise perfectly alive;
  * init can be interrupted, services restarted, and a slot checked.

Usage (on the MagicBook, phone plugged in):
  python scripts/rescue.py status
  python scripts/rescue.py run "ip -4 addr show usb0"
  python scripts/rescue.py revive          # restart the network services
  python scripts/rescue.py dstate          # list tasks stuck in D

This talks to the port directly instead of importing pyserial, which the
Windows host does not have.
"""
import argparse
import sys
import time

try:
    import serial  # type: ignore
except ImportError:  # Windows without pyserial: use .NET through PowerShell
    serial = None

DEFAULT_PORT = 'COM6'
BAUD = 115200

STATUS = r'''
echo "--- uptime ---"; uptime; cat /proc/loadavg
echo "--- usb0 ---"; ip -4 addr show usb0 2>/dev/null | head -3
echo "--- D-state tasks ---"
for p in /proc/[0-9]*; do
  s=$(cut -d' ' -f3 $p/stat 2>/dev/null)
  [ "$s" = "D" ] && echo "$(basename $p) $(cat $p/comm 2>/dev/null)"
done
echo "--- services ---"
ps 2>/dev/null | grep -E 'dropbear|komari|atd2' | grep -v grep | wc -l
echo "--- end ---"
'''

REVIVE = r'''
/etc/init.d/dropbear restart >/dev/null 2>&1
ip link set usb0 down 2>/dev/null
ip neigh flush all 2>/dev/null
ip link set usb0 up 2>/dev/null
sleep 2
[ -z "$(ip -4 addr show usb0 2>/dev/null | grep 'inet ')" ] && \
  ip addr add 192.168.77.1/24 dev usb0 2>/dev/null
/etc/init.d/komari restart >/dev/null 2>&1
sleep 2
echo "REVIVED dropbear=$(ps | grep -c '[d]ropbear') komari=$(ps | grep -c '[k]omari')"
echo "--- end ---"
'''


class PyserialConsole:
    """pyserial path (Linux, or Windows with pyserial installed)."""

    def __init__(self, port):
        self.s = serial.Serial(port, BAUD, timeout=1)

    def command(self, cmd, wait_ms=2500):
        self.s.reset_input_buffer()
        self.s.write((cmd.replace('\n', '\r\n') + '\r\n').encode())
        time.sleep(wait_ms / 1000.0)
        return self.s.read(65536).decode('utf-8', 'replace')

    def close(self):
        self.s.close()


class PowerShellConsole:
    """Windows without pyserial: drive System.IO.Ports through PowerShell."""

    def __init__(self, port):
        import subprocess
        self.port = port
        self.subprocess = subprocess
        self.script = r'''
param([string]$Port, [string]$Cmd, [int]$WaitMs)
$p = New-Object System.IO.Ports.SerialPort $Port,115200,None,8,one
try { $p.Open() } catch { Write-Output ("OPENFAIL: " + $_.Exception.Message); exit }
$p.ReadTimeout = 1000; $p.NewLine = "`n"
Start-Sleep -Milliseconds 300
try { $p.DiscardInBuffer() } catch {}
$text = $Cmd -replace "`n", "`r`n"
$p.Write($text + "`r`n")
Start-Sleep -Milliseconds $WaitMs
$out = ""
try { $deadline = (Get-Date).AddMilliseconds($WaitMs + 1500)
      while ((Get-Date) -lt $deadline) { $out += $p.ReadLine() + "`n" } } catch {}
$p.Close()
Write-Output $out
'''

    def command(self, cmd, wait_ms=2500):
        payload = self.script.replace('"', '\\"')
        tmp = 'D:\\Projects\\Coolpad\\_rescue_console.ps1'
        with open(tmp, 'w', encoding='utf-8') as fh:
            fh.write(self.script)
        r = self.subprocess.run(
            ['powershell', '-ExecutionPolicy', 'Bypass', '-File', tmp,
             '-Port', self.port, '-Cmd', cmd, '-WaitMs', str(wait_ms)],
            capture_output=True, text=True)
        return (r.stdout or '') + (r.stderr or '')

    def close(self):
        pass


def open_console(port):
    if serial is not None:
        try:
            return PyserialConsole(port)
        except Exception as exc:                                   # noqa: BLE001
            print('pyserial open failed (%s), falling back to PowerShell' % exc)
    return PowerShellConsole(port)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('action', choices=['status', 'run', 'revive', 'dstate'],
                    help='status: uptime/hw/state; run: one shell command; '
                         'revive: restart the network services; dstate: D-state tasks')
    ap.add_argument('command', nargs='?', help='shell command for "run"')
    ap.add_argument('--port', default=DEFAULT_PORT)
    ap.add_argument('--wait', type=int, default=3000, help='ms to wait for output')
    a = ap.parse_args()

    con = open_console(a.port)
    try:
        if a.action == 'run':
            if not a.command:
                sys.exit('"run" needs a command')
            print(con.command(a.command, a.wait))
        elif a.action == 'revive':
            print(con.command(REVIVE, 9000))
        elif a.action == 'dstate':
            print(con.command(
                'for p in /proc/[0-9]*; do s=$(cut -d" " -f3 $p/stat 2>/dev/null); '
                '[ "$s" = "D" ] && echo "$(basename $p) $(cat $p/comm 2>/dev/null)"; '
                'done; echo "--- end ---"', 4000))
        else:
            print(con.command(STATUS, 7000))
    finally:
        con.close()


if __name__ == '__main__':
    main()
