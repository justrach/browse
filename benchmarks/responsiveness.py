#!/usr/bin/env python3
"""Short offline checks in foreground browsers. Leave the desktop idle.

    python3 -B benchmarks/responsiveness.py --run
    python3 -B benchmarks/responsiveness.py --run --baseline /path/to/before.app --rounds 3

Progress and medians go to stderr. Redirect stdout to keep the raw JSON.
"""
import argparse
import contextlib
import datetime
import hashlib
import http.server
import json
import math
import os
from pathlib import Path
import platform
import queue
import runpy
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import uuid

import browser_memory as memory

HERE = Path(__file__).resolve().parent
BENCH = runpy.run_path(str(HERE.parent / 'bench'))
PAGE = (HERE / 'responsiveness.html').read_bytes()


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path == self.server.token + '/prepare':
            body = b'<!doctype html><title>Browse performance lab</title><p style="font:16px system-ui;margin:32px">Preparing the test profile&#8230;</p>'
        elif self.path == self.server.token:
            body = PAGE
        else:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        size = int(self.headers.get('Content-Length', '0'))
        if self.path != self.server.token or not 0 < size <= 65536:
            return self.send_error(400)
        result = json.loads(self.rfile.read(size))
        self.send_response(204)
        self.end_headers()
        self.server.results.put(result)


@contextlib.contextmanager
def fixture(background):
    with http.server.ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
        server.results = queue.Queue()
        server.token = '/' + uuid.uuid4().hex + ('/background' if background else '')
        thread = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
        thread.start()
        try:
            yield f'http://127.0.0.1:{server.server_port}{server.token}', server.results
        finally:
            server.shutdown()
            thread.join()


def wait_for(test, description, timeout=25):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if test():
            return
        time.sleep(0.1)
    raise RuntimeError(f'Timed out waiting for {description}')


@contextlib.contextmanager
def browser(name, app, url, scratch, trial, *, launch_env=None, chrome_args=None):
    if name == 'webkit':
        with subprocess.Popen([app, url]) as child:
            try:
                yield
            finally:
                child.terminate()
                child.wait(timeout=5)
        return

    # Launch Services assigns a fresh process group. Only the copy or unique
    # Chrome profile of this trial may be stopped, never an existing instance.
    before = {pid for pid, _ in memory.processes()}
    background = url.endswith('/background')
    flags = ['-g', '-j'] if background else []
    if name == 'chrome':
        profile = scratch / 'chrome'
        marker = f'--user-data-dir={profile}'
        executable_dir = str(app.resolve() / 'Contents/MacOS') + '/'
        options = chrome_args or ['--window-size=1080,800']
        memory.open_app(app, [], env_args=flags, app_args=[marker, '--no-first-run',
                        '--no-default-browser-check', *options, url])
        try:
            yield profile
        finally:
            # Helpers can exit between enumerating Chrome and checking their
            # coalition. Let the new browser process shut down its own helpers.
            targets = [pid for pid, cmd in memory.processes() if pid not in before
                       and cmd.startswith(executable_dir) and marker in cmd.split()]
            if len(targets) == 1:
                with contextlib.suppress(ProcessLookupError):
                    os.kill(targets[0], signal.SIGTERM)
            wait_for(lambda: all(marker not in cmd for _, cmd in memory.processes()),
                     'the isolated Chrome profile to exit', timeout=6)
        return

    # Store.ownContainer gives this copy its own WebKit storage, including
    # content blocker caches. SEARCH_MEASURE uses production scheduling.
    world = 'lab-' + uuid.uuid4().hex[:12]
    suite = 'com.codegraff.search.test.' + world
    identifier = 'com.codegraff.search.' + world
    support = Path(BENCH['folder'](world))
    paths = [support] + [Path.home() / 'Library' / folder / identifier for folder in ('WebKit', 'Caches')]
    if any(path.exists() for path in paths):
        raise RuntimeError('Test profile already exists')
    bundle = scratch / 'browse.app'
    subprocess.run(['ditto', app, bundle], check=True)
    subprocess.run(['plutil', '-replace', 'CFBundleIdentifier', '-string', identifier,
                    bundle / 'Contents/Info.plist'], check=True)
    subprocess.run(['codesign', '--force', '--deep', '--sign', '-', bundle], check=True, capture_output=True)
    socket = support / 'bench.sock'

    def ask(verb, **options):
        reply = BENCH['ask'](str(socket), {'do': verb, **options})
        if 'error' in reply:
            raise RuntimeError(reply['error'])
        return reply

    for key in ('bench', 'welcomed'):
        subprocess.run(['defaults', 'write', suite, key, '-bool', 'true'], check=True)
    # Open an ordinary page so Browse puts the focus on the web view.
    prepare = url.partition('?')[0].rstrip('/') + '/prepare'
    env = [*flags, '--env', f'SEARCH_PROBE={world}', '--env', 'SEARCH_MEASURE=1']
    for key, value in (launch_env or {}).items():
        env.extend(['--env', f'{key}={value}'])
    try:
        memory.open_app(bundle, [] if background else [prepare], env_args=env)
        wait_for(socket.exists, 'Browse test socket')
        wait_for(lambda: 'lights' in ask('probe'), 'Browse window')
        ask('resize', width=1200, height=800, steps=1)
        wait_for(lambda: ask('shield')['lists'] == 3, 'three bundled blocker lists')
        if not background:
            wait_for(lambda: any(t['view'] == prepare for t in ask('tabs')['tabs']), 'the setup page')
            if not ask('probe')['key']:
                raise RuntimeError('Browse lost focus during setup')
        trial['shield'] = ask('shield')
        tabs = ask('tabs')['tabs']
        if len(tabs) != 1 or not tabs[0]['active'] or tabs[0]['bench'] or not trial['shield']['on']:
            raise RuntimeError('Expected one ordinary active tab with blocking enabled')
        ask('go', id=tabs[0]['id'], url=url)
        yield ask
    finally:
        if not memory.stop_group(str(bundle), before):
            raise RuntimeError('Cannot confirm the test Browse exited')
        for domain in (suite, identifier):
            subprocess.run(['defaults', 'delete', domain], capture_output=True)
        for path in paths:
            if path.is_dir():
                shutil.rmtree(path)


def validate(result, background):
    if 'error' in result:
        raise RuntimeError(result['error'])
    counts = dict(sort=9, list=9, grid=9, reorder=9, document=9)
    if not background:
        counts.update(idle=48, motion=48, focus=9)
        if result['hidden']:
            raise ValueError('Foreground trial was hidden')
    if result['gpu'] == 'verified':
        counts.update(webgpu=9, queued=9)
    elif result['gpu'] not in ('no API', 'no adapter'):
        raise ValueError('Unknown WebGPU status')
    samples = result['samples']
    if samples.keys() != counts.keys():
        raise ValueError('Incomplete workloads')
    for name, count in counts.items():
        values = samples[name]
        if len(values) != count or not all(math.isfinite(x) and x > 0 for x in values):
            raise ValueError(f'Invalid {name} measurements')
    return {key: round(statistics.median(values), 3) for key, values in samples.items()}


def run(name, app, trial, background):
    temp = Path(tempfile.mkdtemp(prefix='browse-lab-')).resolve()
    with fixture(background) as (url, results):
        try:
            with browser(name, app, url, temp, trial):
                try:
                    result = results.get(timeout=25)
                    trial.update(result)
                    trial['median_ms'] = validate(result, background)
                except queue.Empty:
                    raise RuntimeError(f'{name} did not finish within 25 seconds') from None
        finally:
            # Only remove the unique scratch directory after the app has exited.
            if not any(str(temp) in cmd for _, cmd in memory.processes()):
                shutil.rmtree(temp)
            else:
                print(f'Keeping active trial directory {temp}', file=sys.stderr)
    if not background:
        trial['p95_frame_ms'] = {}
        for name in ('idle', 'motion'):
            values = sorted(result['samples'][name])
            trial['p95_frame_ms'][name] = round(values[math.ceil(.95 * len(values)) - 1], 3)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--run', action='store_true', help='open the test windows')
    parser.add_argument('--background', action='store_true', help='skip frame and focus measurements')
    parser.add_argument('--browse-app', type=Path, default=HERE.parent / 'build/browse.app')
    parser.add_argument('--chrome-app', type=Path, default=Path('/Applications/Google Chrome.app'))
    parser.add_argument('--baseline', type=Path, help='also test a previous Browse build')
    parser.add_argument('--engines', nargs='+', choices=['browse', 'webkit', 'chrome'],
                        default=['browse', 'webkit', 'chrome'])
    parser.add_argument('--rounds', type=int, default=1)
    args = parser.parse_args()
    if not args.run or args.rounds < 1 or len(args.engines) != len(set(args.engines)):
        parser.error('pass --run with a positive round count and distinct engines')
    with tempfile.TemporaryDirectory(prefix='plain-webkit-') as temp:
        reference = Path(temp) / 'PlainWebView'
        subprocess.run(['xcrun', 'swiftc', HERE / 'PlainWebView.swift', '-o', reference], check=True)
        hardware = json.loads(subprocess.check_output([reference, '--hardware']))
        if hardware['displayAsleep'] and not args.background:
            parser.error('display asleep. Use --background for work without frame measurements')
        apps = {'browse': args.browse_app, 'chrome': args.chrome_app, 'webkit': reference}
        builds = {'baseline': args.baseline} if args.baseline else {}
        builds.update({k: apps[k] for k in args.engines})
        versions = {k: memory.version(v) for k, v in builds.items() if k != 'webkit'}
        hashes = {k: hashlib.sha256((v / 'Contents/MacOS/Browse').read_bytes()).hexdigest()
                  for k, v in builds.items() if k in ('browse', 'baseline')}
        trials = []
        report = dict(mode='background' if args.background else 'foreground',
                      macOS=platform.mac_ver()[0], hardware=hardware, versions=versions, binaries=hashes,
                      page_sha256=hashlib.sha256(PAGE).hexdigest(), trials=trials)
        viewports = {}
        try:
            for i in range(args.rounds):
                for name in list(builds)[::(-1 if i % 2 else 1)]:
                    print(f'Round {i+1} · {name}', file=sys.stderr, flush=True)
                    trial = dict(engine=name, round=i+1, start=datetime.datetime.now(datetime.timezone.utc).isoformat())
                    trials.append(trial)
                    run(name, builds[name], trial, args.background)
                    if trial['viewport'][2] != trials[0]['viewport'][2]:
                        raise RuntimeError('Device scale changed between trials')
                    if trial['hidden'] != trials[0]['hidden']:
                        raise RuntimeError('Page visibility differed between trials')
                    group = 'browse' if name == 'baseline' else name
                    if viewports.setdefault(group, trial['viewport']) != trial['viewport']:
                        raise RuntimeError(f'{group} viewport changed across trials')
                    print(trial['median_ms'], trial['gpu'], file=sys.stderr, flush=True)
            report['median_ms'] = {}
            for name in builds:
                rows = [t['median_ms'] for t in trials if t['engine'] == name]
                if any(row.keys() != rows[0].keys() for row in rows):
                    raise ValueError('WebGPU support changed between trials')
                report['median_ms'][name] = {k: statistics.median(r[k] for r in rows) for k in rows[0]}
        except Exception as error:
            report['failure'] = str(error)
            raise
        finally:
            print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
