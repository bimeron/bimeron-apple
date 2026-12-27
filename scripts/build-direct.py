#!/usr/bin/env python3
"""Stage a fresh direct distribution image or produce a notarized Developer ID DMG."""
import argparse
import datetime
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import tempfile
import uuid

from core_revision import REVISION, verify_provider, verify_source
from direct.provider import adapt
from direct.release import (finish, notary, require, run, settings, smoke, verify_certificate,
                            verify_signed, verify_token, verify_universal)
from go_toolchain import GO_VERSION

ROOT = Path(__file__).resolve().parents[1]
TEAM = '9K98XY9KHA'
HOST = 'com.noob-rp.bimeron.direct'
PACKET = HOST + '.packet'


def verify_profile(profile, bundle, identity):
    rights = profile['Entitlements']
    require(profile.get('ProvisionsAllDevices') and not profile.get('ProvisionedDevices')
            and profile['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
            and TEAM in profile['TeamIdentifier']
            and rights.get('com.apple.application-identifier') == TEAM + '.' + bundle
            and not rights.get('com.apple.security.get-task-allow')
            and 'packet-tunnel-provider-systemextension' in rights.get('com.apple.developer.networking.networkextension', [])
            and any(hashlib.sha1(cert).hexdigest().upper() == identity for cert in profile['DeveloperCertificates']),
            'Invalid Developer ID profile for ' + bundle)
    if bundle == HOST:
        require(rights.get('com.apple.developer.system-extension.install') and any(
            fnmatch.fnmatchcase(TEAM + '.' + HOST, group) for group in rights.get('keychain-access-groups', [])),
            'Missing system extension installation or Keychain permission')


def check_profile(path, bundle, identity):
    data = subprocess.check_output(['security', 'cms', '-D', '-i', path])
    verify_profile(plistlib.loads(data), bundle, identity)


def verify_image(dmg, identity, final):
    run('hdiutil', 'verify', dmg)
    verify_signed(dmg, identity)
    with tempfile.TemporaryDirectory() as mount:
        run('hdiutil', 'attach', '-readonly', '-nobrowse', '-noautoopen', '-mountpoint', mount, dmg)
        try:
            app = Path(mount) / 'Bimeron Direct.app'
            provider = app / 'Contents/Library/SystemExtensions' / (PACKET + '.systemextension')
            for path, bundle in ((app, HOST), (provider, PACKET)):
                verify_signed(path, identity)
                check_profile(path / 'Contents/embedded.provisionprofile', bundle, identity)
            verify_universal(app, identity)
            if final:
                run('spctl', '--assess', '--type', 'execute', app)
            else:
                smoke(app, True)
        finally:
            run('hdiutil', 'detach', mount)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', nargs='?', type=Path, help='New staging directory')
    parser.add_argument('--build', type=int)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--unsigned-staging', action='store_true')
    mode.add_argument('--release', action='store_true')
    mode.add_argument('--preflight', action='store_true')
    mode.add_argument('--resume', type=Path, metavar='RELEASE_DIRECTORY')
    parser.add_argument('--universal2', action='store_true', help='Build arm64 and x86_64 slices')
    args = parser.parse_args()
    release = not args.unsigned_staging
    if release:
        require(args.output is None and args.build is None and not args.universal2,
                'Release uses local settings and always builds Universal 2')
        config = settings()
        version = (ROOT / 'Sources/BimeronApp/Resources/ProductVersion.txt').read_text().strip()
        require(config['version'] == version, 'Release version mismatch')
        args.build = config['build']
        args.universal2 = True
        output = config['output'] / f'Bimeron-Direct-{version}-{args.build}'
        identity = config['SIGN_IDENTITY']
        verify_certificate(config, config['certificate'].read_bytes())

        def check_image(path, final):
            verify_image(path, identity, final)

        if args.resume:
            require(args.resume.resolve() == output, 'Unexpected release directory')
            images = list(output.glob('submission-*.dmg'))
            require(len(images) == 1, 'Expected exactly one submitted image')
            finish(images[0], config, True, check_image)
            return
        run('security', 'verify-cert', '-q', '-L', '-c', config['certificate'], '-p', 'codeSign')
        profiles = {HOST: config['HOST_PROFILE'], PACKET: config['EXTENSION_PROFILE']}
        for bundle, path in profiles.items():
            check_profile(path, bundle, identity)
        for key in ('BIMERON_GO', 'BIMERON_CORE_SOURCE'):
            os.environ[key] = str(config[key])
        for arch in ('arm64', 'x86_64'):
            run('/usr/bin/arch', '-' + arch, '/usr/bin/true')
    else:
        require(args.output and args.build, 'Staging requires output and --build')
        output = args.output.resolve()
    require(0 < args.build <= 9999, 'Invalid build number')
    core_version = verify_source(os.environ['BIMERON_CORE_SOURCE'], REVISION)
    stage = output / 'image'
    app = stage / 'Bimeron Direct.app'
    host = app / 'Contents'
    env = dict(os.environ, BUNDLE_ID=HOST, TEAM_ID=TEAM, APPLE_EXTENSION_KIND='system-extension',
               BIMERON_STAGING_APP=str(app), BIMERON_VERSION=core_version, GOTOOLCHAIN='local',
               GOPROXY='off', GOSUMDB='off', CGO_CFLAGS='-mmacosx-version-min=13.0',
               CGO_LDFLAGS='-mmacosx-version-min=13.0')
    for key in ('SIGN_IDENTITY', 'HOST_PROFILE', 'EXTENSION_PROFILE', 'APPLE_DEV_STOP_ACK',
                'BIMERON_LOCAL_PROMPT_TRANSPORT', 'APPLE_ARCH'):
        env.pop(key, None)
    go = Path(shutil.which(env.get('BIMERON_GO', 'go'))).absolute()
    env.update(BIMERON_GO=str(go), PATH=str(go.parent) + os.pathsep + env['PATH'])
    require(subprocess.check_output([go, 'version'], env=env, text=True).split()[2] == GO_VERSION, 'Wrong Go version')
    if args.preflight:
        print('Local release inputs verified (no token or notary access)', output)
        return
    if release:
        require(not output.exists(), 'Release directory exists. Use --resume after submission.')
        verify_token(config)
        notary(config['NOTARY_PROFILE'], 'history')
    output.mkdir(mode=0o700)
    print('Output', output, flush=True)
    stage.mkdir()
    (stage / 'Applications').symlink_to('/Applications')
    options = ['--universal2'] if args.universal2 else []
    run('sh', 'scripts/build-app.sh', *options, cwd=ROOT, env=env)
    build = output / 'provider'
    env['APPLE_BUILD_DIR'] = str(build)
    with tempfile.TemporaryDirectory() as work:
        source = Path(work)
        archive = output / 'core.tar'
        with archive.open('wb') as stream:
            run('git', '-C', env['BIMERON_CORE_SOURCE'], 'archive', REVISION, stdout=stream)
        run('tar', '-xf', archive, '-C', source)
        archive.unlink()
        adapt(source)
        run('sh', 'scripts/build-apple.sh', cwd=source, env=env)
        verify_provider(build, core_version, GO_VERSION)
        bridge = build / 'bridge'
        run('swiftc', '-swift-version', '5', '-parse-as-library', '-I', bridge,
            source / 'apple/PacketTunnel/StopAck.swift', ROOT / 'scripts/direct/SystemAckStore.swift',
            ROOT / 'scripts/direct/StopSmoke.swift', bridge / 'libBimeronCore.a', '-lresolv',
            '-framework', 'Security', '-framework', 'Foundation', '-o', build / 'stop-smoke')
        run(build / 'stop-smoke')
        if args.universal2:
            other = 'amd64' if platform.machine() == 'arm64' else 'arm64'
            extra = output / ('provider-' + other)
            run('sh', 'scripts/build-apple.sh', cwd=source,
                env=dict(env, APPLE_ARCH=other, APPLE_BUILD_DIR=str(extra)))
    extension = Path('Library/SystemExtensions') / (PACKET + '.systemextension')
    provider = host / extension
    shutil.copytree(build / 'BimeronCore.app/Contents' / extension, provider)
    binary = provider / 'Contents/MacOS/BimeronPacketTunnel'
    run('python3', 'scripts/check-app-bundle.py', '--provider-binary', binary, cwd=ROOT, env=env)
    if args.universal2:
        other_binary = extra / 'BimeronCore.app/Contents' / extension / 'Contents/MacOS/BimeronPacketTunnel'
        run('python3', 'scripts/check-app-bundle.py', '--provider-binary', other_binary, cwd=ROOT, env=env)
        run('lipo', '-create', binary, other_binary, '-output', binary)
        verify_universal(app)
    info = plistlib.loads((host / 'Info.plist').read_bytes())
    version = info['CFBundleShortVersionString']
    notices = host / 'Resources/PacketTunnelCore'
    notices.mkdir()
    for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
        shutil.copy2(build / name, notices / name)
    provider_meta = dict(product_version=version, version=core_version, revision=REVISION,
                         go_version=GO_VERSION, provenance='local-git-archive', production_shipping=False)
    if args.universal2:
        provider_meta['architectures'] = ['arm64', 'x86_64']
    (notices / 'manifest.json').write_text(json.dumps(provider_meta, indent=2) + '\n')
    signing = ['codesign', '--force', '--options', 'runtime', '--timestamp', '--sign', identity] if release else []
    if release:
        helper = output / 'helper.entitlements'
        helper.write_bytes(plistlib.dumps({'com.apple.security.app-sandbox': True, 'com.apple.security.inherit': True}))
        manifest = host / 'Resources/CoreInstall/manifest.json'
        meta = json.loads(manifest.read_text())
        for name, field in [('bimeron-core', 'sha256'), ('bimeron-detach', 'detach_sha256')]:
            path = host / 'MacOS' / name
            run(*signing, '--entitlements', helper, path)
            meta[field] = hashlib.sha256(path.read_bytes()).hexdigest()
        manifest.write_text(json.dumps(meta, indent=2) + '\n')
    for path, bundle, role in [(provider, PACKET, 'provider'), (app, HOST, 'host')]:
        contents = path / 'Contents'
        plist = contents / 'Info.plist'
        fields = plistlib.loads(plist.read_bytes())
        fields.update(CFBundleVersion=str(args.build), CFBundleShortVersionString=version)
        rights = build / (role + '.entitlements')
        if role == 'host':
            fields.update(CFBundleIdentifier=HOST, CFBundleDisplayName="Bimeron Direct", RLKeychainGroup=TEAM + '.' + HOST,
                          RLUseSignedCore=True, RLExtensionKind='system-extension',
                          NSSystemExtensionUsageDescription='Bimeron uses a network extension to connect your VPN.')
            ent = plistlib.loads(rights.read_bytes())
            ent.update({'com.apple.security.app-sandbox': True, 'com.apple.security.network.client': True,
                        'com.apple.security.files.user-selected.read-write': True})
            rights.write_bytes(plistlib.dumps(ent))
        else:
            fields.pop('RLKeychainGroup', None)
            require(fields['CFBundleIdentifier'] == PACKET and fields['CFBundlePackageType'] == 'SYSX'
                    and 'NSExtension' not in fields and fields['NetworkExtension']['NEProviderClasses']
                    == {'com.apple.networkextension.packet-tunnel': 'BimeronPacketTunnel.PacketTunnelProvider'},
                    'Invalid system provider metadata')
        plist.write_bytes(plistlib.dumps(fields))
        if release:
            shutil.copyfile(profiles[bundle], contents / 'embedded.provisionprofile')
            run(*signing, '--entitlements', rights, path)
    if release:
        verify_signed(app, identity)
        name = 'submission-' + str(uuid.uuid4())
    else:
        if args.universal2:
            smoke(app, False)
        name = f'Bimeron-{version}-{args.build}-UNSIGNED-STAGING'
    dmg = output / (name + '.dmg')
    run('hdiutil', 'create', '-fs', 'HFS+', '-volname', 'Bimeron', '-srcfolder', stage, '-format', 'UDZO', dmg)
    if release:
        run('codesign', '--timestamp', '--sign', identity, dmg)
        check_image(dmg, False)
        finish(dmg, config, False, check_image)
    else:
        run('hdiutil', 'verify', dmg)
        print(dmg)


if __name__ == '__main__':
    main()
