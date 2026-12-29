"""Decode real Devices screenshots with ZBar. No network or real library required."""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


def check(scale, name, origin, pin, expected):
    with TemporaryDirectory() as temp:
        home = Path(temp)
        access = home / 'blood-access'
        access.mkdir(mode=0o700)
        # Resume an outstanding request. Neither private value may enter the QR.
        request = dict(auth=dict(origin=origin, pin=pin, token='sgd_fixture_private'),
                       from_link=bool(pin), device_code='private-polling-code',
                       user_code='wdjb-mjht', expires=int(time.time()) + 300)
        pending = access / 'pairing.json'
        pending.write_text(json.dumps(request))
        pending.chmod(0o600)
        script = home / 'script'
        devices = 287 if sys.platform == 'darwin' else 297
        image = args.out / f'{scale}-{name}.png'
        script.write_text(f'click 56 {devices}\nscreen Devices\nwait sync\ncapture {image}\n')
        env = dict(os.environ, SANGUINE_HOME=temp, SANGUINE_SCRIPT=str(script), SANGUINE_SCALE=str(scale))
        env.pop('SANGUINE_SERVER_CONFIG', None)
        subprocess.run([args.app], env=env, check=True, timeout=15)
        if args.capture_only:
            return
        result = subprocess.run(['zbarimg', '--quiet', '--raw', str(image)], capture_output=True, timeout=10)
        if expected is None:
            assert result.returncode == 4 and not result.stdout, image
        else:
            assert result.returncode == 0 and result.stdout == expected.encode() + b'\n', image


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    parser.add_argument('out', type=Path)
    parser.add_argument('--capture-only', action='store_true', help='Save PNGs to decode on another machine.')
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    pin = 'sha256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
    for scale in (1, 2):
        check(scale, 'pinned', 'https://192.168.1.20:8443', pin,
              f'sanguine://pair?v=1&o=https://192.168.1.20:8443&pin={pin}&code=WDJBMJHT')
        check(scale, 'trusted', 'https://books.example.org', '',
              'sanguine://pair?v=1&o=https://books.example.org&code=WDJBMJHT')
        long = 'https://' + 'shelf.' * 14 + 'example.org'
        check(scale, 'long', long, pin, f'sanguine://pair?v=1&o={long}&pin={pin}&code=WDJBMJHT')
        check(scale, 'manual', 'https://' + 'shelf.' * 35 + 'example.org', pin, None)
