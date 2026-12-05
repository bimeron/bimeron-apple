#!/usr/bin/env python3
"""Assemble a development GUI with the pinned, signed Packet Tunnel extension."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile

REVISION = '76ebf78c8c6296f5a92fa407c741a2dbadfb5a25'
ROOT = Path(__file__).resolve().parent.parent


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def main():
    required = ['BIMERON_CORE_SOURCE', 'TEAM_ID', 'SIGN_IDENTITY', 'HOST_PROFILE', 'EXTENSION_PROFILE']
    for name in required:
        if not os.environ.get(name):
            raise SystemExit('Missing environment variable: ' + name)
    env = dict(os.environ, APPLE_EXTENSION_KIND='app-extension',
               BUNDLE_ID=os.environ.get('BUNDLE_ID', 'com.noob-rp.bimeron'))
    source = Path(env['BIMERON_CORE_SOURCE']).resolve()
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
    run('sh', 'scripts/build-app.sh', cwd=ROOT, env=env)
    app = ROOT / 'dist/Bimeron.app'
    contents = app / 'Contents'
    with tempfile.TemporaryDirectory(prefix='bimeron-packet-source-') as temporary:
        checkout = Path(temporary) / 'source'
        checkout.mkdir()
        archive = Path(temporary) / 'source.tar'
        with archive.open('wb') as output:
            run('git', '-C', str(source), 'archive', REVISION, stdout=output)
        run('tar', '-xf', str(archive), '-C', str(checkout))
        build = Path(temporary) / 'build'
        # git archive intentionally excludes local modifications and repository credentials.
        run('sh', 'scripts/build-apple.sh', cwd=checkout,
            env=dict(env, APPLE_BUILD_DIR=str(build), BIMERON_VERSION='0.2.0-ne-dev'))
        extension = contents / 'PlugIns/BimeronPacketTunnel.appex'
        extension.parent.mkdir(exist_ok=True)
        shutil.copytree(build / 'BimeronCore.app/Contents/PlugIns/BimeronPacketTunnel.appex', extension)
        extension_contents = extension / 'Contents'
        resources = extension_contents / 'Resources'
        resources.mkdir(exist_ok=True)
        shutil.copy2(contents / 'Resources/bimeron.icns', resources / 'bimeron.icns')
        info_path = extension_contents / 'Info.plist'
        info = plistlib.loads(info_path.read_bytes())
        info['CFBundleIconFile'] = 'bimeron'
        info_path.write_bytes(plistlib.dumps(info))
        info_path = contents / 'Info.plist'
        info = plistlib.loads(info_path.read_bytes())
        info.update(CFBundleIdentifier=env['BUNDLE_ID'], RLExtensionKind='app-extension',
                    RLKeychainGroup=env['TEAM_ID'] + '.' + env['BUNDLE_ID'])
        info_path.write_bytes(plistlib.dumps(info))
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
        # Preserve licenses for the independently pinned Packet Tunnel Core.
        notices = contents / 'Resources/PacketTunnelCore'
        notices.mkdir()
        for name in ['LICENSE', 'THIRD_PARTY_NOTICES.txt']:
            shutil.copy2(build / name, notices / name)
        (notices / 'manifest.json').write_text(json.dumps({
            'revision': REVISION, 'provenance': 'local-development-untrusted',
            'production_shipping': False,
        }, indent=2) + '\n')
        # Resources must be sealed after adding the manifest and notices.
        run('codesign', '--force', '--sign', env['SIGN_IDENTITY'], '--entitlements',
            str(build / 'host.entitlements'), str(app))
    run('codesign', '--verify', '--deep', '--strict', str(app))
    run('python3', 'scripts/check-app-bundle.py', str(app), cwd=ROOT)
    print(app)


if __name__ == '__main__':
    main()
