#!/usr/bin/env python3
"""Assemble a development GUI with the pinned, signed Packet Tunnel extension."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from core_revision import development_revision, verify_provider, verify_source, version_for
from go_toolchain import GO_VERSION

ROOT = Path(__file__).resolve().parent.parent


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def include_provider_sources(checkout):
    sources = [
        f'apple/PacketTunnel/{name}.swift'
        for name in ('ProviderNetworkEvidence', 'PromptChannel')
        if (checkout / f'apple/PacketTunnel/{name}.swift').is_file()
    ]
    if not sources:
        return
    script = checkout / 'scripts/build-apple.sh'
    lines = script.read_text().splitlines(keepends=True)
    provider = 'apple/PacketTunnel/PacketTunnelProvider.swift'
    commands = [
        index for index, line in enumerate(lines)
        if line.lstrip().startswith('swiftc ') and provider in line.split()
    ]
    if len(commands) != 2:
        raise ValueError('Expected two Packet Tunnel compiler commands in archived Core build script')
    for index in commands:
        existing = lines[index].split()
        missing = [source for source in sources if source not in existing]
        if missing:
            lines[index] = lines[index].replace(provider, ' '.join([*missing, provider]), 1)
    script.write_text(''.join(lines))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--local-core-revision')
    parser.add_argument('--unsigned-staging', action='store_true',
                        help='Verify an unsigned development package in a fresh temporary directory')
    args = parser.parse_args()
    try:
        revision = development_revision(args.local_core_revision)
    except ValueError as error:
        parser.error(str(error))
    options = ['--local-core-revision', revision] if args.local_core_revision else []
    required = ['BIMERON_CORE_SOURCE']
    if not args.unsigned_staging:
        required += ['TEAM_ID', 'SIGN_IDENTITY', 'HOST_PROFILE', 'EXTENSION_PROFILE']
    for name in required:
        if not os.environ.get(name):
            raise SystemExit('Missing environment variable: ' + name)
    env = dict(os.environ, APPLE_EXTENSION_KIND='app-extension', APPLE_DEV_STOP_ACK='1',
               BUNDLE_ID=os.environ.get('BUNDLE_ID', 'com.noob-rp.bimeron'))
    go = shutil.which(env.get('BIMERON_GO', 'go'))
    if not go or Path(go).name != 'go':
        parser.error('Set BIMERON_GO to the installed toolchain bin/go')
    go = Path(go).absolute()
    env.update(BIMERON_GO=str(go), PATH=str(go.parent) + os.pathsep + env.get('PATH', os.defpath),
               GOTOOLCHAIN='local')
    go_version = subprocess.check_output([str(go), 'version'], env=env, text=True).split()[2]
    if go_version != GO_VERSION:
        parser.error(f'{GO_VERSION} is required')
    source = Path(env['BIMERON_CORE_SOURCE']).resolve()
    verify_source(source, revision)
    version = version_for(revision, development=True)
    env.pop('BIMERON_STAGING_APP', None)
    if args.unsigned_staging:
        for key in ('TEAM_ID', 'SIGN_IDENTITY', 'HOST_PROFILE', 'EXTENSION_PROFILE'):
            env.pop(key, None)
        env.update(GOPROXY='off', GOSUMDB='off')
        app = Path(tempfile.mkdtemp(prefix='bimeron-unsigned-staging-')) / 'Bimeron.app'
        env['BIMERON_STAGING_APP'] = str(app)
    else:
        # Reject profiles for another machine or signing certificate before building.
        hardware = json.loads(subprocess.check_output(['system_profiler', 'SPHardwareDataType', '-json']))
        udid = hardware['SPHardwareDataType'][0]['provisioning_UDID']
        for key, suffix in [('HOST_PROFILE', ''), ('EXTENSION_PROFILE', '.packet')]:
            profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', env[key]]))
            certificates = [hashlib.sha1(cert).hexdigest().upper() for cert in profile['DeveloperCertificates']]
            if (udid not in profile.get('ProvisionedDevices', [])
                    or env['SIGN_IDENTITY'].upper() not in certificates
                    or profile['Entitlements'].get('com.apple.application-identifier') != env['TEAM_ID'] + '.' + env['BUNDLE_ID'] + suffix):
                raise SystemExit('Profile does not authorize this device, certificate and application: ' + key)
        app = ROOT / 'dist/Bimeron.app'
    run('sh', 'scripts/build-app.sh', *options, cwd=ROOT, env=env)
    contents = app / 'Contents'
    with tempfile.TemporaryDirectory(prefix='bimeron-packet-source-') as temporary:
        checkout = Path(temporary) / 'source'
        checkout.mkdir()
        archive = Path(temporary) / 'source.tar'
        with archive.open('wb') as output:
            run('git', '-C', str(source), 'archive', revision, stdout=output)
        run('tar', '-xf', str(archive), '-C', str(checkout))
        include_provider_sources(checkout)
        build = Path(temporary) / 'build'
        # git archive intentionally excludes local modifications and repository credentials.
        provider_env = dict(env, APPLE_DEV_STOP_ACK='1', APPLE_BUILD_DIR=str(build),
                            BIMERON_VERSION=version, MACOSX_DEPLOYMENT_TARGET='13.0')
        # The older Core recipe does not pass its deployment target to cgo's compiler.
        for key in ('CGO_CFLAGS', 'CGO_CXXFLAGS', 'CGO_LDFLAGS'):
            provider_env[key] = (env.get(key, '') + ' -mmacosx-version-min=13.0').strip()
        provider_env['PATH'] = str(ROOT / 'scripts/provider-tools') + os.pathsep + env['PATH']
        run('sh', 'scripts/build-apple.sh', cwd=checkout, env=provider_env)
        verify_provider(build, version, go_version)
        extension = contents / 'PlugIns/BimeronPacketTunnel.appex'
        extension.parent.mkdir(exist_ok=True)
        shutil.copytree(build / 'BimeronCore.app/Contents/PlugIns/BimeronPacketTunnel.appex', extension)
        extension_contents = extension / 'Contents'
        resources = extension_contents / 'Resources'
        resources.mkdir(exist_ok=True)
        shutil.copy2(contents / 'Resources/bimeron.icns', resources / 'bimeron.icns')
        info_path = extension_contents / 'Info.plist'
        info = plistlib.loads(info_path.read_bytes())
        host = plistlib.loads((contents / 'Info.plist').read_bytes())
        for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
            info[key] = host[key]
        info['CFBundleIconFile'] = 'bimeron'
        info_path.write_bytes(plistlib.dumps(info))
        info_path = contents / 'Info.plist'
        info = plistlib.loads(info_path.read_bytes())
        info.update(CFBundleIdentifier=env['BUNDLE_ID'], RLExtensionKind='app-extension',
                    RLKeychainGroup='' if args.unsigned_staging else env['TEAM_ID'] + '.' + env['BUNDLE_ID'])
        info_path.write_bytes(plistlib.dumps(info))
        if not args.unsigned_staging:
            shutil.copy2(env['HOST_PROFILE'], contents / 'embedded.provisionprofile')
            for binary in ['bimeron-core', 'bimeron-detach']:
                run('codesign', '--force', '--sign', env['SIGN_IDENTITY'], str(contents / 'MacOS' / binary))
            manifest_path = contents / 'Resources/CoreInstall/manifest.json'
            manifest = json.loads(manifest_path.read_text())
            for binary, key in [('bimeron-core', 'sha256'), ('bimeron-detach', 'detach_sha256')]:
                manifest[key] = hashlib.sha256((contents / 'MacOS' / binary).read_bytes()).hexdigest()
            manifest_path.write_text(json.dumps(manifest, indent=2) + '\n')
            for bundle, entitlement in [(extension, 'provider'), (app, 'host')]:
                run('codesign', '--force', '--sign', env['SIGN_IDENTITY'], '--entitlements',
                    str(build / (entitlement + '.entitlements')), str(bundle))
        # Preserve licenses for the Packet Tunnel Core.
        notices = contents / 'Resources/PacketTunnelCore'
        notices.mkdir()
        for name in ['LICENSE', 'THIRD_PARTY_NOTICES.txt']:
            shutil.copy2(build / name, notices / name)
        (notices / 'manifest.json').write_text(json.dumps({
            'product_version': host['CFBundleShortVersionString'], 'version': version,
            'go_version': go_version,
            'revision': revision, 'provenance': 'local-development-untrusted',
            'production_shipping': False,
        }, indent=2) + '\n')
        if not args.unsigned_staging:
            # Resources must be sealed after adding the manifest and notices.
            run('codesign', '--force', '--sign', env['SIGN_IDENTITY'], '--entitlements',
                str(build / 'host.entitlements'), str(app))
    if args.unsigned_staging:
        mode = '--unsigned-staging'
    else:
        run('codesign', '--verify', '--deep', '--strict', str(app))
        mode = '--signed-entitlements'
    run('python3', 'scripts/check-app-bundle.py', mode, str(app), *options, cwd=ROOT, env=env)
    print(app)


if __name__ == '__main__':
    main()
