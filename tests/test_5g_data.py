"""The bearer-address extraction in rootfs/overlay/root/5g-data.sh.

atd2 writes each line as "[NNNN] >> AT+...\\r+URC...", so the URC is not at the
start of a line.  The extraction used to be a /^+CGCONTRDP:/ sed, which never
matched, left pdp_addr() empty and made the bring-up loop re-run pdp_up()
forever while sipa_eth0 stayed DOWN.  Keep the field cut honest.
"""
import re
import subprocess
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / 'rootfs/overlay/root/5g-data.sh'

# Copied verbatim from the device's /root/atd.log (2026-12-11, 3gnet bearer on
# a China Mobile 5G NSA network).
SAMPLE = (
    '[2035] >> AT+SPACTCARD=0;+CGCONTRDP=1\n'
    '+CGCONTRDP: 1,6,3gnet.mnc001.mcc460.gprs,10.106.10.101.255.0.0.0,,'
    '58.20.127.238,58.20.127.170,,,,,0,,0,,,,0,2,1,0,0,0,0,0\n'
    '\n'
    'OK\n'
)


def extraction():
    """The pipeline that pdp_addr() runs, as it appears in the script."""
    text = SCRIPT.read_text()
    body = re.search(r'^pdp_addr\(\) \{\n(.*?)\n\}', text, re.M | re.S)
    assert body, 'pdp_addr() disappeared from 5g-data.sh'
    lines = [line.strip() for line in body.group(1).splitlines()]
    command = [line for line in lines if 'CGCONTRDP' in line and 'cut -d' in line]
    assert command, 'the log extraction line disappeared from pdp_addr()'
    return command[0].lstrip('| ')


def run(command, log_text):
    return subprocess.run(['sh', '-c', command.replace('$ATD_LOG', '/dev/stdin')],
                          input=log_text, capture_output=True, text=True, check=True).stdout


def test_extraction_is_not_line_anchored():
    """A URC behind atd2's "[NNNN] >> AT+..." prefix must still be found."""
    pipe = extraction()
    assert not pipe.startswith('sed -n \'s/^'), 'the extraction is line-anchored again: ' + pipe
    assert run(pipe, SAMPLE).strip() == '10.106.10.101'


def test_extraction_reads_the_last_context():
    """A renewal that renumbers the bearer must hand back the newer address."""
    second = SAMPLE.replace('10.106.10.101', '10.106.10.77')
    assert run(extraction(), SAMPLE + second).strip() == '10.106.10.77'


def test_extraction_is_empty_without_a_context():
    """No PDP context yet: the caller must see an empty string, not a stray field."""
    empty = '[2035] >> AT+SPACTCARD=0;+CGCONTRDP=1\n\nOK\n'
    assert run(extraction(), empty).strip() == ''
