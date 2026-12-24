#!/usr/bin/env python3
"""Capture one bounded, authenticated native window-state receipt over USB."""
from __future__ import annotations
import argparse
import getpass
import json
import math
import os
from pathlib import Path
import sys
from typing import Any
from odebug_re_run import extract_json_payload, send_command

FORMAT = 'odebug-window-state-v1'
PINNED_UUIDS = {'f9b69109-8b2b-39f9-88cc-1a3d43c1962f', '2792c192-3023-3fe1-b18f-277eb960b1b6'}
VIEW_FIELDS = {'frame', 'bounds', 'center', 'transform', 'hidden', 'alpha', 'interaction', 'parent', 'window'}
GETTER_FIELDS = {'bundleID', 'sceneID', 'pendingFullscreenLaunchBundleID', 'scene', 'pipSceneHandle', 'sceneViewController', 'hostView', 'miniWindowModeEnabled', 'reusingExistingScene', 'shouldTerminateProcessOnClose', 'isClosingWithKeepAliveAnimation', 'skipBackgroundedUpdateOnImmediateKeepAliveClose', 'didPrelaunchFullscreenDuringHandoff', 'visualScale'}

def validate_receipt(value: Any, expected_pid: int) -> dict[str, Any]:
    if not isinstance(value, dict) or value.get('format') != FORMAT or value.get('profile') != 'tojb' or value.get('scope') != 'attached-original-hosts-v1':
        raise ValueError('wrong receipt format/profile')
    if type(value.get('PID')) is not int or value['PID'] != expected_pid:
        raise ValueError('SpringBoard PID changed')
    if value.get('mainThread') is not True or value.get('status') != 'ok':
        raise ValueError('capture is blocked, partial, timed out, or off main thread')
    if value.get('truncated') is not False or value.get('errors') != []:
        raise ValueError('capture is truncated or has errors')
    image = value.get('originalImage')
    if not isinstance(image, dict) or image.get('basename') != 'TrollOpenJB.dylib' or image.get('uuid') not in PINNED_UUIDS:
        raise ValueError('original image identity mismatch')
    limits = value.get('budgets'); counts = value.get('counts')
    if not isinstance(limits, dict) or not isinstance(counts, dict):
        raise ValueError('missing budgets/counts')
    for key, maximum in [('depth', 16), ('nodes', 4096), ('windows', 64)]:
        if type(limits.get(key)) is not int or not 0 < limits[key] <= maximum:
            raise ValueError('invalid capture budget')
    if type(counts.get('enumeratedWindows')) is not int or not 0 <= counts['enumeratedWindows'] <= limits['windows']:
        raise ValueError('invalid enumerated window count')
    samples = value.get('samples'); windows = value.get('windows')
    if not isinstance(samples, list) or not isinstance(windows, list) or not windows:
        raise ValueError('invalid sample arrays')
    for key, actual in [('windows', len(windows)), ('samples', len(samples))]:
        if type(counts.get(key)) is not int or counts[key] != actual:
            raise ValueError('capture count mismatch')
    if type(counts.get('nodes')) is not int or not max(len(windows), len(samples)) <= counts['nodes'] <= limits['nodes'] or len(windows) > limits['windows']:
        raise ValueError('capture exceeded budget')
    for sample in samples:
        if not isinstance(sample, dict) or sample.get('status') != 'sampled' or sample.get('mainThread') is not True:
            raise ValueError('invalid sample status')
        fields = sample.get('fields'); getters = sample.get('getters')
        if not isinstance(fields, dict) or not isinstance(getters, dict) or set(fields) != VIEW_FIELDS or set(getters) != GETTER_FIELDS:
            raise ValueError('sample fields missing')
        for key, length in [('frame', 4), ('bounds', 4), ('center', 2), ('transform', 6), ('alpha', 1)]:
            numbers = fields[key]
            if not isinstance(numbers, list) or len(numbers) != length or any(type(x) not in (int, float) or not math.isfinite(x) for x in numbers):
                raise ValueError('invalid geometry values')
        if type(fields['hidden']) is not bool or type(fields['interaction']) is not bool:
            raise ValueError('invalid UIKit flags')
        if any(isinstance(v, dict) and v.get('status') not in (None, 'ok') for v in fields.values()):
            raise ValueError('geometry field failed')
        for name, getter in getters.items():
            if not isinstance(getter, dict) or getter.get('status') != 'ok' or getter.get('owner') != 'TrollOpenJB.dylib' or type(getter.get('argumentCount')) is not int or getter['argumentCount'] != 2 or 'value' not in getter:
                raise ValueError('getter refused or incomplete')
            result = getter['value']
            if name == 'visualScale' and (type(result) not in (int, float) or not math.isfinite(result)):
                raise ValueError('invalid visual scale')
            if name in {'miniWindowModeEnabled','reusingExistingScene','shouldTerminateProcessOnClose','isClosingWithKeepAliveAnimation','skipBackgroundedUpdateOnImmediateKeepAliveClose','didPrelaunchFullscreenDuringHandoff'} and type(result) is not bool:
                raise ValueError('invalid getter flag')
            if name == 'bundleID' and result is not None and not isinstance(result, str):
                raise ValueError('invalid bundle identifier')
            if name in {'sceneID','pendingFullscreenLaunchBundleID'}:
                expected_keys = {'present', 'translation'} if name == 'pendingFullscreenLaunchBundleID' else {'present'}
                if not isinstance(result, dict) or set(result) != expected_keys or type(result.get('present')) is not bool:
                    raise ValueError('invalid private identifier presence')
                if name == 'pendingFullscreenLaunchBundleID' and type(result.get('translation')) is not bool:
                    raise ValueError('invalid pending classification')
    return value

def capture(port: int, token: str, expected_pid: int) -> dict[str, Any]:
    if not 1 <= port <= 65535 or expected_pid <= 0:
        raise ValueError('invalid port/PID')
    reply = send_command('127.0.0.1', port, token, '!re windowstate tojb', timeout=5, idle_timeout=.5, retry_seconds=0)
    return validate_receipt(extract_json_payload(reply), expected_pid)

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=14324)
    parser.add_argument('--expected-pid', type=int, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--token-env', default='ODEBUG_TOKEN')
    parser.add_argument('--prompt-token', action='store_true')
    args = parser.parse_args(argv)
    token = ''
    try:
        if args.out.exists():
            raise ValueError('output already exists')
        token = getpass.getpass('OpenDebug current credential: ') if args.prompt_token else os.environ.get(args.token_env, '')
        if not token or any(c.isspace() for c in token):
            raise ValueError('missing/invalid credential')
        receipt = capture(args.port, token, args.expected_pid)
        fd = os.open(args.out, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as file:
            json.dump(receipt, file, ensure_ascii=False, indent=2)
            file.write('\n')
        print(json.dumps({'saved': str(args.out), 'PID': receipt['PID'], 'samples': len(receipt['samples']), 'status': 'ok'}, ensure_ascii=False))
        return 0
    except (OSError, ValueError):
        # 不输出原始响应或异常字符串，避免服务端认证响应进入通用日志。
        print('Window-state capture failed: check identity, status, budgets, and authenticated deployment.', file=sys.stderr)
        return 1
    finally:
        token = ''

if __name__ == '__main__':
    raise SystemExit(main())
