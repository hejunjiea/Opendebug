#!/usr/bin/env python3
"""Read-only iDownload USB rescue diagnostics; requires an explicit device and jbroot."""
import argparse
import re
import socket
import subprocess
import time

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--udid', required=True)
parser.add_argument('--jbroot', required=True, help='Device jbroot path, discovered independently')
parser.add_argument('--port', type=int, default=31337)
parser.add_argument('--start', action='store_true', help='Bootstrap the installed odebugd service without restarting the device')
args = parser.parse_args()
if not re.fullmatch(r'/private/var/containers/Bundle/Application/\.jbroot-[A-Fa-f0-9]+', args.jbroot):
    parser.error('invalid jbroot path')
if not re.fullmatch(r'[A-Fa-f0-9-]+', args.udid) or not 1024 <= args.port <= 65535:
    parser.error('invalid UDID or local port')
proxy = subprocess.Popen(['iproxy', '-s', '127.0.0.1', '-u', args.udid, f'{args.port}:1337'], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
try:
    time.sleep(.3)
    if proxy.poll() is not None:
        raise RuntimeError('iproxy failed: ' + proxy.stderr.read().decode(errors='replace'))
    with socket.create_connection(('127.0.0.1', args.port), timeout=5) as sock:
        sock.settimeout(10)
        def read_prompt():
            data = b''
            while b'iDownload> ' not in data:
                chunk = sock.recv(65536)
                if not chunk:
                    raise ConnectionError('iDownload closed connection')
                data += chunk
                if len(data) > 1024 * 1024:
                    raise RuntimeError('response exceeded 1 MiB')
            return data.decode(errors='replace')
        print(read_prompt(), end='')
        root = args.jbroot
        commands = ['/usr/bin/id',
                    f'{root}/usr/bin/launchctl print user/501/com.tanyou.odebugd',
                    f'{root}/usr/bin/launchctl print system/com.tanyou.odebugd',
                    f'{root}/usr/bin/launchctl print user/501/com.tanyou.odebug-rescue',
                    f'{root}/usr/bin/launchctl print system/com.tanyou.odebug-rescue',
                    f'{root}/usr/bin/launchctl print user/501/com.tanyou.odebug-rescue-repair',
                    f'{root}/usr/bin/launchctl print system/com.tanyou.odebug-rescue-repair',
                    f'{root}/usr/bin/ls -l {root}/var/mobile/.eksafemode',
                    f'{root}/usr/bin/ls -l {root}/basebin/.safe_mode',
                    f'{root}/usr/bin/tail -n 40 {root}/var/log/odebugd.log',
                    f'{root}/usr/bin/tail -n 40 {root}/var/log/odebug-rescue.log']
        if args.start:
            commands.extend([f'{root}/usr/bin/launchctl bootstrap system {root}/Library/LaunchDaemons/com.tanyou.odebugd.plist',
                             f'{root}/usr/bin/launchctl print system/com.tanyou.odebugd'])
        for command in commands:
            print(f'\n$ {command}')
            sock.sendall((command + '\n').encode())
            output = read_prompt()
            print(output, end='')
            if command == '/usr/bin/id' and not re.search(r'\buid=0\b', output):
                raise RuntimeError('iDownload did not confirm root; refusing further commands')
            if args.start and command.endswith(' print system/com.tanyou.odebugd'):
                print('检查以上 launchd 输出中的 state 和 pid；bootstrap 返回成功本身不代表端口可用。')
finally:
    proxy.terminate()
    try:
        proxy.wait(timeout=3)
    except subprocess.TimeoutExpired:
        proxy.kill()
        proxy.wait()
