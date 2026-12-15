#!/usr/bin/env python3
"""Run the pinned, unmodified Speedometer 3.1 in disposable foreground profiles.

Use --run on an idle desktop. See responsiveness.md for prerequisites.
"""
import argparse
import contextlib
import datetime
import hashlib
import http.server
import json
import math
from pathlib import Path
import platform
import plistlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import zipfile

import responsiveness as lab

REVISION = '1386415be8fef2f6b6bbdbe1828872471c5d802a'
ARCHIVE = 'e66df431922fd35d027d4efff047843eb4fe0bfa05d37fe4487b483f7149f076'
ROUTE = '/Speedometer3.1/'
RESULT = """JSON.stringify({
    score: Number(document.getElementById('result-number').textContent),
    confidence: document.getElementById('confidence-number').textContent,
    suites: benchmarkClient.suitesCount,
    valid: !!document.querySelector('#summary.valid') && !document.hidden,
    documentFocused: document.hasFocus(),
    viewport: [innerWidth, innerHeight, devicePixelRatio],
    metrics: benchmarkClient.metrics
})"""


class Server(http.server.ThreadingHTTPServer):
    # Parallel subresource loads can overflow the default listen backlog of
    # five on macOS. A lost script would leave a suite waiting indefinitely.
    request_queue_size = 128


class Handler(http.server.SimpleHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.mjs': 'text/javascript'}

    def log_message(self, *_):
        pass

    def do_GET(self):
        if self.path != ROUTE + 'prepare':
            return super().do_GET()
        page = b'<!doctype html><title>Preparing Speedometer</title>Preparing the test profile...'
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(page)))
        self.end_headers()
        self.wfile.write(page)


@contextlib.contextmanager
def serve(root, archive):
    if not archive:
        archive = root / 'official.zip'
        urllib.request.urlretrieve('https://codeload.github.com/WebKit/Speedometer/zip/' + REVISION, archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != ARCHIVE:
        raise ValueError('Unexpected Speedometer archive. Check the release revision and SHA-256.')
    public = root / 'public'
    with zipfile.ZipFile(archive) as source:
        source.extractall(public)
    (public / ('Speedometer-' + REVISION)).rename(public / ROUTE.strip('/'))

    def handler(*args):
        return Handler(*args, directory=str(public))

    with Server(('127.0.0.1', 0), handler) as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
        thread.start()
        try:
            yield f'http://127.0.0.1:{server.server_port}{ROUTE}?startAutomatically'
        finally:
            server.shutdown()
            thread.join()


def development_env(directory):
    # Follow WebKit's development launcher. Apply only to the disposable app
    # and its own XPC services. Never touch defaults or the parent environment.
    env = {f'{prefix}DYLD_{kind}_PATH': str(directory) for prefix in ('', '__XPC_')
           for kind in ('FRAMEWORK', 'LIBRARY')}
    env['WEBKIT_UNSET_DYLD_FRAMEWORK_PATH'] = 'YES'
    return env


def verify_engine(pid, directory):
    # A UI process can load a custom WebKit and still get a system renderer.
    if pid <= 0:
        raise RuntimeError('Missing WebContent process')
    files = subprocess.check_output(['lsof', '-p', str(pid), '-Fn'], text=True).splitlines()
    for name in ('WebKit', 'WebCore', 'JavaScriptCore'):
        path = (directory / (name + '.framework') / name).resolve()
        if 'n' + str(path) not in files:
            raise RuntimeError(f'WebContent did not load the requested {name}')


def browse_result(ask, url, directory):
    end = time.monotonic() + 300
    while time.monotonic() < end:
        tab, = ask('tabs')['tabs']
        if not ask('probe')['key'] or not tab['active']:
            raise RuntimeError('Browse lost focus')
        if tab['view'] == url + '#summary':
            if directory:
                verify_engine(tab['process'], directory)
            return json.loads(ask('eval', id=tab['id'], js=RESULT)['value'])
        time.sleep(.5)
    raise RuntimeError('Browse timed out')


# Talk only to the Chrome process with this trial's new, empty profile.
# Connect once for navigation and once after Speedometer displays its score.
CDP = """
const socket = new WebSocket(process.argv[1]);
socket.onopen = () => socket.send(process.argv[2]);
socket.onerror = () => process.exit(1);
socket.onmessage = event => {
    const msg = JSON.parse(event.data);
    if (msg.id !== 1) return;
    if (msg.error || msg.result.exceptionDetails || msg.result.errorText)
        throw Error(event.data);
    console.log(JSON.stringify(msg.result));
    socket.close();
};
"""


def chrome_result(profile, url, reference):
    marker = '--user-data-dir=' + str(profile)
    port_file = profile / 'DevToolsActivePort'
    lab.wait_for(port_file.exists, 'Chrome debugging port')
    port = int(port_file.read_text().splitlines()[0])

    def target():
        with urllib.request.urlopen(f'http://127.0.0.1:{port}/json/list', timeout=5) as response:
            pages = [p for p in json.load(response) if p['type'] == 'page']
        if len(pages) != 1:
            raise RuntimeError('Expected a single Chrome page')
        return pages[0]

    lab.wait_for(lambda: target()['url'] == url.partition('?')[0] + 'prepare', 'Chrome window')
    page = target()
    socket = page['webSocketDebuggerUrl']
    if not socket.startswith(f'ws://127.0.0.1:{port}/devtools/page/'):
        raise RuntimeError('Unexpected Chrome debugging socket')

    def call(method, **params):
        message = json.dumps(dict(id=1, method=method, params=params))
        return json.loads(subprocess.check_output(['node', '-e', CDP, socket, message], timeout=8))

    pid, = [pid for pid, cmd in lab.memory.processes()
            if marker in cmd.split() and ' --type=' not in cmd]
    with subprocess.Popen([reference, '--watch', str(pid)], stdout=subprocess.PIPE) as monitor:
        try:
            if monitor.stdout.readline() != b'ready\n':
                raise RuntimeError('Chrome did not take focus')
            call('Page.navigate', url=url)
            end = time.monotonic() + 300
            while time.monotonic() < end:
                current = target()
                if monitor.poll() is not None or current['id'] != page['id']:
                    raise RuntimeError('Chrome lost focus or changed tabs')
                if current['url'] == url + '#summary':
                    result = call('Runtime.evaluate', expression=RESULT, returnByValue=True)
                    return json.loads(result['result']['value'])
                time.sleep(.5)
            raise RuntimeError('Chrome timed out')
        finally:
            monitor.terminate()


def validate(result):
    if not result.get('valid') or result['suites'] != 20 or not result['score'] > 0:
        raise ValueError(result.get('error', 'Invalid or incomplete Speedometer result'))
    width, height, scale = result['viewport']
    if width < 850 or height < 650 or scale <= 0:
        raise ValueError('Viewport too small')
    metrics = result['metrics']
    suites = [k for k in metrics if '/' not in k and not k.startswith('Iteration-')
              and k not in ('Geomean', 'Score')]
    if len(suites) != 20:
        raise ValueError('Expected all 20 default suites')
    for key in ['Score', *suites]:
        samples = metrics[key]['values']
        if (len(samples) != 10 or not all(math.isfinite(s) and s > 0 for s in samples)
                or not math.isclose(statistics.mean(samples), metrics[key]['mean'])):
            raise ValueError(f'Invalid measurements for {key}')
    return set(suites)


def run(trial, app, reference, url, directory):
    name = trial['engine']
    if name == 'webkit':
        output = subprocess.run([reference, url], capture_output=True, timeout=310)
        if output.returncode:
            raise RuntimeError(output.stdout.decode() or output.stderr.decode())
        return json.loads(output.stdout)

    scratch = Path(tempfile.mkdtemp(prefix='engine-lab-')).resolve()
    try:
        if name == 'chrome':
            prepare = url.partition('?')[0] + 'prepare'
            args = ['--window-size=1200,835', '--remote-debugging-port=0']
            with lab.browser(name, app, prepare, scratch, trial, chrome_args=args) as profile:
                return chrome_result(profile, url, reference)
        env = development_env(directory) if directory else {}
        with lab.browser(name, app, url, scratch, trial, launch_env=env) as ask:
            return browse_result(ask, url, directory)
    finally:
        if not any(str(scratch) in cmd for _, cmd in lab.memory.processes()):
            shutil.rmtree(scratch)
        else:
            print(f'Keeping active trial directory {scratch}', file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', action='store_true', required=True)
    parser.add_argument('--archive', type=Path, help='use the pinned Speedometer zip offline')
    parser.add_argument('--browse-app', type=Path, default=lab.HERE.parent / 'build/browse.app')
    parser.add_argument('--chrome-app', type=Path, default=Path('/Applications/Google Chrome.app'))
    parser.add_argument('--baseline', type=Path, help='also run an earlier Browse build')
    parser.add_argument('--webkit-build', type=Path, help='also test Browse against a trusted WebKit Release directory')
    parser.add_argument('--engines', nargs='+', choices=['chrome', 'browse', 'webkit'],
                        default=['chrome', 'browse', 'webkit'])
    parser.add_argument('--rounds', type=int, default=1)
    args = parser.parse_args()
    if args.rounds < 1 or len(set(args.engines)) != len(args.engines):
        parser.error('Expected positive rounds and distinct engines')
    if 'chrome' in args.engines and not shutil.which('node'):
        parser.error('Install Node.js 22+ for Chrome')
    with tempfile.TemporaryDirectory(prefix='speedometer-') as temp:
        root = Path(temp)
        reference = root / 'PlainWebView'
        subprocess.run(['xcrun', 'swiftc', lab.HERE / 'PlainWebView.swift', '-o', reference], check=True)
        hardware = json.loads(subprocess.check_output([reference, '--hardware']))
        if hardware['displayAsleep']:
            parser.error('Foreground tests need an awake display')
        apps = dict(browse=args.browse_app, chrome=args.chrome_app, webkit=reference)
        builds = {name: apps[name] for name in args.engines}
        if args.baseline:
            builds['baseline'] = args.baseline
        preview = None
        if args.webkit_build:
            directory = args.webkit_build.resolve()
            with (directory / 'WebKit.framework/Resources/Info.plist').open('rb') as source:
                preview = plistlib.load(source)['CFBundleVersion']
            builds['preview'] = args.browse_app
        versions = {k: lab.memory.version(v) for k, v in builds.items() if k != 'webkit'}
        binaries = {k: hashlib.sha256((v / 'Contents/MacOS/Browse').read_bytes()).hexdigest()
                    for k, v in builds.items() if k not in ('chrome', 'webkit')}
        trials = []
        report = dict(revision=REVISION, archive_sha256=ARCHIVE, macOS=platform.mac_ver()[0],
                      hardware=hardware, versions=versions, preview_webkit=preview, binaries=binaries,
                      trials=trials)
        with serve(root, args.archive) as url:
            try:
                for i in range(args.rounds):
                    for name in list(builds)[::(-1 if i % 2 else 1)]:
                        print(f'Round {i+1} · {name}', file=sys.stderr, flush=True)
                        start = datetime.datetime.now(datetime.timezone.utc).isoformat()
                        trial = dict(engine=name, round=i+1, start=start)
                        result = run(trial, builds[name], reference, url, directory if name == 'preview' else None)
                        suites = validate(result)
                        if trials and (suites != validate(trials[0]) or result['viewport'][2] != trials[0]['viewport'][2]):
                            raise RuntimeError('Suites or display scale changed during comparison')
                        trial.update(result)
                        trials.append(trial)
                        print(result['score'], result['confidence'], result['viewport'], file=sys.stderr, flush=True)
            finally:
                json.dump(report, sys.stdout, allow_nan=False)
                print()


if __name__ == '__main__':
    main()
