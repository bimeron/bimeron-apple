#!/usr/bin/env python3
"""Build one pinned, unsigned development daemon without touching the source checkout."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import tempfile

from core_revision import development_revision
from go_toolchain import GO_VERSION

REVISION = 'baf3d0e1b061b6f1210b0d9aa040c9512fe646a1'
VERSION = '0.1.0-ba26-dev'


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--go', default='go')
    parser.add_argument('--git', default='git')
    parser.add_argument('--local-core-revision')
    args = parser.parse_args()
    try:
        revision = development_revision(REVISION, args.local_core_revision)
    except ValueError as error:
        parser.error(str(error))
    if platform.system() != 'Darwin' or platform.machine() not in ('arm64', 'x86_64'):
        parser.error('native macOS arm64 or x86_64 host required')
    env = dict(os.environ, GOTOOLCHAIN='local', GOPROXY='off', GOSUMDB='off',
               GOOS='darwin', GOARCH='arm64' if platform.machine() == 'arm64' else 'amd64',
               CGO_ENABLED='0', GOFLAGS='')
    go_version = run(args.go, 'version', env=env).split()[2]
    if go_version != GO_VERSION:
        parser.error(f'{GO_VERSION} is required; supply an installed toolchain with --go')
    source, output = args.source.resolve(), args.output.resolve()
    if run(args.git, '-C', str(source), 'rev-parse', revision + '^{commit}') != revision:
        parser.error('requested source object unavailable')
    output.mkdir(parents=True, exist_ok=True)
    binary = output / 'bimeron-core'
    with tempfile.TemporaryDirectory(prefix='bimeron-core-source-') as temporary:
        checkout = Path(temporary) / 'source'
        subprocess.run([args.git, 'clone', '--shared', '--no-checkout', '--no-hardlinks', str(source), str(checkout)], check=True)
        subprocess.run([args.git, '-C', str(checkout), 'checkout', '--detach', revision], check=True)
        subprocess.run([args.go, 'build', '-mod=readonly', '-trimpath', '-buildvcs=true',
                        '-ldflags=-buildid= -X bimeron/core.Version=' + VERSION,
                        '-o', str(binary), './cmd/bimeron'], cwd=checkout, env=env, check=True)
        for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
            (output / name).write_bytes((checkout / name).read_bytes())
    metadata = json.loads(run(str(binary), 'version'))
    if (metadata.get('revision') != revision or metadata.get('modified') is not False
            or metadata.get('platform') != 'darwin' or metadata.get('go_version') != go_version
            or metadata.get('version') != VERSION or metadata.get('architecture') != env['GOARCH']):
        raise SystemExit('built Core metadata does not match requested recipe')
    run(str(binary), 'capabilities')
    metadata.update(sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                    provenance='local-development-untrusted', production_shipping=False,
                    metadata_authenticated=False)
    (output / 'manifest.json').write_text(json.dumps(metadata, indent=2) + '\n')


if __name__ == '__main__':
    main()
