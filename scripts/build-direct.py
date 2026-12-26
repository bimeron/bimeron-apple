#!/usr/bin/env python3
"""Stage a fresh direct distribution image or produce a notarized Developer ID DMG."""
import argparse
import datetime
import fnmatch
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

from core_revision import REVISION, verify_provider, verify_source
from direct.provider import adapt
from go_toolchain import GO_VERSION

ROOT = Path(__file__).resolve().parents[1]
TEAM = '9K98XY9KHA'
HOST = 'com.noob-rp.bimeron.direct'
PACKET = HOST + '.packet'


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def require(ok, message):
    if not ok:
        raise SystemExit(message)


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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='New directory outside the running application')
    parser.add_argument('--build', type=int, required=True)
    parser.add_argument('--unsigned-staging', action='store_true')
    args = parser.parse_args()
    require(0 < args.build <= 9999, 'Invalid build number')
    output = args.output.resolve()
    output.mkdir()
    release = not args.unsigned_staging
    profiles = {}
    if release:
        identity = os.environ['SIGN_IDENTITY'].upper()
        identities = subprocess.check_output(['security', 'find-identity', '-v', '-p', 'codesigning'], text=True)
        require(len(identity) == 40 and any(identity + ' "Developer ID Application:' in line and '(' + TEAM + ')' in line
                                          for line in identities.splitlines()), 'Missing Developer ID Application identity')
        notary = os.environ['NOTARY_PROFILE']
        for name, bundle in [('HOST_PROFILE', HOST), ('EXTENSION_PROFILE', PACKET)]:
            path = Path(os.environ[name]).resolve()
            verify_profile(plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', path])), bundle, identity)
            profiles[bundle] = path

    core_version = verify_source(os.environ['BIMERON_CORE_SOURCE'], REVISION)
    stage = output / 'image'
    stage.mkdir()
    (stage / 'Applications').symlink_to('/Applications')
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
    run('sh', 'scripts/build-app.sh', cwd=ROOT, env=env)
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
    extension = Path('Library/SystemExtensions') / (PACKET + '.systemextension')
    provider = host / extension
    shutil.copytree(build / 'BimeronCore.app/Contents' / extension, provider)
    binary = provider / 'Contents/MacOS/BimeronPacketTunnel'
    run('python3', 'scripts/check-app-bundle.py', '--provider-binary', binary, cwd=ROOT, env=env)
    info = plistlib.loads((host / 'Info.plist').read_bytes())
    version = info['CFBundleShortVersionString']
    notices = host / 'Resources/PacketTunnelCore'
    notices.mkdir()
    for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
        shutil.copy2(build / name, notices / name)
    (notices / 'manifest.json').write_text(json.dumps(dict(product_version=version, version=core_version,
        revision=REVISION, go_version=GO_VERSION, provenance='local-git-archive', production_shipping=False), indent=2) + '\n')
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
        run('codesign', '--verify', '--deep', '--strict', app)
    name = f'Bimeron-{version}-{args.build}' + ('' if release else '-UNSIGNED-STAGING')
    dmg = output / (name + '.dmg')
    run('hdiutil', 'create', '-volname', 'Bimeron', '-srcfolder', stage, '-format', 'UDZO', dmg)
    run('hdiutil', 'verify', dmg)
    if release:
        run('codesign', '--timestamp', '--sign', identity, dmg)
        run('codesign', '--verify', '--strict', dmg)
        result = json.loads(subprocess.check_output(['xcrun', 'notarytool', 'submit', dmg,
                            '--keychain-profile', notary, '--wait', '--output-format', 'json']))
        print('Notary submission', result['id'], result['status'])
        require(result['status'] == 'Accepted', 'Notarization was not accepted')
        run('xcrun', 'stapler', 'staple', dmg)
        run('xcrun', 'stapler', 'validate', dmg)
        run('spctl', '--assess', '--type', 'open', '--context', 'context:primary-signature', dmg)
        run('spctl', '--assess', '--type', 'execute', app)
    print(dmg)


if __name__ == '__main__':
    main()
