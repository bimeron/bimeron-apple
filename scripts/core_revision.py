"""One reviewed Core source for macOS. Never infer approval from a built bundle."""
import json
from pathlib import Path
import re
import subprocess


def literal(name, pattern):
    path = Path(__file__).resolve().parents[1] / 'Sources/BimeronApp/CoreSource.swift'
    matches = re.findall(r'^    static let ' + name + ' = "(' + pattern + ')"$', path.read_text(), re.M)
    if len(matches) != 1:
        raise ValueError('Invalid Core source pin: ' + name)
    return matches[0]


TAG = literal('tag', r'v(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}')
TAG_REVISION = literal('tagRevision', '[0-9a-f]{40}')
REVISION = literal('revision', '[0-9a-f]{40}')


def development_revision(requested):
    if requested is None:
        return REVISION
    if not re.fullmatch('[0-9a-f]{40}', requested):
        raise ValueError('Expected a full lowercase Core commit SHA')
    return requested


def uses_development_stop_ack(env):
    mode = env.get('APPLE_DEV_STOP_ACK', '0')
    if mode not in ('0', '1'):
        raise ValueError('APPLE_DEV_STOP_ACK must be 0 or 1')
    if mode == '1' and env.get('APPLE_EXTENSION_KIND') != 'app-extension':
        raise ValueError('Development Stop ACK requires app-extension build mode')
    return mode == '1'


def version_for(revision, *, development=False):
    if revision == TAG_REVISION:
        version = TAG[1:]
    elif revision == REVISION:
        version = TAG[1:] + '-dev'
    else:
        version = '0.0.0-local-dev'
    return version + '-dev' if development and not version.endswith('-dev') else version


def verify_source(source, revision, git='git'):
    command = [git, '--no-replace-objects', '-C', str(source)]

    def resolve(ref):
        return subprocess.check_output(command + ['rev-parse', '--verify', ref + '^{commit}'], text=True).strip()

    if resolve(revision) != revision:
        raise ValueError('Requested Core commit unavailable')
    if revision in (REVISION, TAG_REVISION):
        if resolve('refs/tags/' + TAG) != TAG_REVISION:
            raise ValueError('Core tag does not match the reviewed release commit')
        if subprocess.run(command + ['merge-base', '--is-ancestor', TAG_REVISION, revision]).returncode:
            raise ValueError('Core revision must descend from the reviewed tag. Fetch complete history.')
    return version_for(revision)


def verify_provider(build, version, go_version):
    """Probe the same native bridge archive that was linked into the extension."""
    control = build / 'BimeronCore.app/Contents/MacOS/BimeronControl'
    info = json.loads(subprocess.check_output([control, 'version']))
    if info.get('version') != version or info.get('go_version') != go_version or info.get('platform') != 'darwin':
        raise ValueError('Embedded Core bridge version mismatch')
    header = (build / 'bridge/libBimeronCore.h').read_text()
    for symbol in ('RLCheckXrayRecord', 'RLStopKnown', 'RLDiagnostics', 'RLCreateWithGeoData'):
        if symbol + '(' not in header:
            raise ValueError('Missing required Core bridge symbol: ' + symbol)


if __name__ == '__main__':
    print(REVISION)
