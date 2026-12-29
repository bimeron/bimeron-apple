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

from core_revision import development_revision, uses_development_stop_ack, verify_source, version_for
from go_toolchain import GO_VERSION


def run(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--go', default='go')
    parser.add_argument('--git', default='git')
    parser.add_argument('--local-core-revision')
    parser.add_argument('--universal2', action='store_true')
    args = parser.parse_args()
    try:
        revision = development_revision(args.local_core_revision)
        stop_ack = uses_development_stop_ack(os.environ)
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
    verify_source(source, revision, args.git)
    version = version_for(revision, development=stop_ack)
    output.mkdir(parents=True, exist_ok=True)
    binary = output / 'bimeron-core'
    with tempfile.TemporaryDirectory(prefix='bimeron-core-source-') as temporary:
        checkout = Path(temporary) / 'source'
        subprocess.run([args.git, 'clone', '--shared', '--no-checkout', '--no-hardlinks', str(source), str(checkout)], check=True)
        subprocess.run([args.git, '-C', str(checkout), 'checkout', '--detach', revision], check=True)
        command = [args.go, 'build', '-mod=readonly', '-trimpath', '-buildvcs=true',
                   '-ldflags=-buildid= -X bimeron/core.Version=' + version, '-o']
        subprocess.run([*command, binary, './cmd/bimeron'], cwd=checkout, env=env, check=True)
        if args.universal2:
            other = 'amd64' if env['GOARCH'] == 'arm64' else 'arm64'
            extra = Path(temporary) / 'other-core'
            subprocess.run([*command, extra, './cmd/bimeron'], cwd=checkout, env=dict(env, GOARCH=other), check=True)
            run('lipo', '-create', binary, extra, '-output', binary)
        for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
            (output / name).write_bytes((checkout / name).read_bytes())
    metadata = json.loads(run(str(binary), 'version'))
    if (metadata.get('revision') != revision or metadata.get('modified') is not False
            or metadata.get('platform') != 'darwin' or metadata.get('go_version') != go_version
            or metadata.get('version') != version or metadata.get('architecture') != env['GOARCH']):
        raise SystemExit('built Core metadata does not match requested recipe')
    run(str(binary), 'capabilities')
    if args.universal2:
        metadata.update(architecture='universal2', architectures=['arm64', 'x86_64'])
    metadata.update(sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                    provenance='local-development-untrusted', production_shipping=False,
                    metadata_authenticated=False)
    (output / 'manifest.json').write_text(json.dumps(metadata, indent=2) + '\n')


if __name__ == '__main__':
    main()
