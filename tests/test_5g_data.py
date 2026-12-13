"""The bearer-address extraction in rootfs/overlay/root/5g-data.sh.

pdp_addr() parses only its own AT response (at() returns fresh lines).
On the IPV4V6 bearer CGCONTRDP returns two lines: IPv4 first, IPv6 second.
Taking the last line (the old IPv4-only habit) yields 0.0.0.0, so the
extraction must take the first line. It also publishes carrier DNS to
/tmp/cp3-dns for the cp3cell proto handler.
"""
import re
import subprocess
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'rootfs/overlay/root/5g-data.sh'

V4_LINE = ('+CGCONTRDP: 1,6,3gnet,10.106.10.101.255.0.0.0,,'
           '58.20.127.238,58.20.127.170,,,,,0,,0,,,,0,2,1,0,0,0,0,0')
V6_LINE = ('+CGCONTRDP: 1,6,3gnet,0.0.0.0.0.0.0.0.0.0.0.0.47.233.154.241'
           '.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0,,2408:8001:2000:3::ffff,'
           '2408:8001:2000:3::eeee,,,,,0,,0,,,,0,2,1,0,0,0,0,0')


def extraction():
    """The address pipeline pdp_addr() runs, as it appears in the script."""
    text = SCRIPT.read_text()
    body = re.search(r'^pdp_addr\(\) \{.*?^\}', text, re.M | re.S)
    assert body, 'pdp_addr() disappeared from 5g-data.sh'
    assert 'head -1' in body.group(0), 'dual-stack: must take first (IPv4) line'
    lines = [line.strip() for line in body.group(0).splitlines()]
    command = [line for line in lines if 'cut -d, -f4' in line]
    assert command, 'the address extraction line disappeared from pdp_addr()'
    return command[0].replace('echo "$line"', 'cat')


def run(command, log_text):
    return subprocess.run(['sh', '-c', command], input=log_text,
                          capture_output=True, text=True, check=True).stdout


def test_extraction_reads_ipv4_line():
    assert run(extraction(), V4_LINE + '\n').strip() == '10.106.10.101'


def test_dual_stack_second_line_is_not_the_address():
    # The pipeline sees one line at a time; head -1 in pdp_addr picks V4.
    text = SCRIPT.read_text()
    assert 'tail -1' not in re.search(r'^pdp_addr\(\) \{.*?^\}', text, re.M | re.S).group(0)


def test_extraction_is_empty_without_a_context():
    assert run(extraction(), '').strip() == ''


def test_carrier_dns_published():
    text = SCRIPT.read_text()
    body = re.search(r'^pdp_addr\(\) \{.*?^\}', text, re.M | re.S).group(0)
    assert '/tmp/cp3-dns' in body
    dns_pipe = [l.strip() for l in body.splitlines() if 'cp3-dns' in l][0]
    dns_pipe = dns_pipe.replace('echo "$line"', 'cat').split('>')[0]
    out = run(dns_pipe, V4_LINE + '\n')
    assert out.split() == ['58.20.127.238', '58.20.127.170']
