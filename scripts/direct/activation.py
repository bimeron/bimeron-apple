"""Validate the Direct activation contract without installing or activating a provider."""
import datetime
import fnmatch
import hashlib
import plistlib
import subprocess

TEAM = '9K98XY9KHA'
HOST = 'com.noob-rp.bimeron.direct'
PACKET = HOST + '.packet'
GROUP = TEAM + '.' + HOST
SERVICE = GROUP + '.packet'
BOOTSTRAP_MAX_NAME_LEN = 128


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def verify_service(service, groups):
    require(isinstance(service, str) and service.isascii() and '\0' not in service
            and 0 < len(service.encode()) < BOOTSTRAP_MAX_NAME_LEN, 'Invalid Mach service length or encoding')
    require(isinstance(groups, list) and groups and all(isinstance(group, str) and group
            and '*' not in group and '?' not in group for group in groups), 'Invalid provider application groups')
    require(any(service.startswith(group + '.') and len(service) > len(group) + 1 for group in groups),
            'Mach service is outside provider application groups')


def verify_group_grant(profile, groups):
    allowed = profile['Entitlements'].get('com.apple.security.application-groups')
    if allowed is None:
        # macOS Team ID groups need no profile grant; runtime entitlements validation may differ.
        require(groups == [GROUP], 'Unprovisioned group must be the Direct macOS Team ID group')
        return 'implicit-macos-team-id'
    require(isinstance(allowed, list) and all(isinstance(pattern, str) for pattern in allowed)
            and all(any(fnmatch.fnmatchcase(group, pattern) for pattern in allowed) for group in groups),
            'Profile does not authorize provider application groups')
    return 'profile-authorized'


def verify_profile(profile, bundle, identity):
    rights = profile['Entitlements']
    require(profile.get('ProvisionsAllDevices') and not profile.get('ProvisionedDevices')
            and profile['ExpirationDate'] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
            and TEAM in profile['TeamIdentifier']
            and rights.get('com.apple.developer.team-identifier', TEAM) == TEAM
            and rights.get('com.apple.application-identifier') == TEAM + '.' + bundle
            and not rights.get('com.apple.security.get-task-allow')
            and 'packet-tunnel-provider-systemextension' in rights.get('com.apple.developer.networking.networkextension', [])
            and any(hashlib.sha1(cert).hexdigest().upper() == identity for cert in profile['DeveloperCertificates']),
            'Invalid Developer ID profile for ' + bundle)
    if bundle == HOST:
        require(rights.get('com.apple.developer.system-extension.install') and any(
            fnmatch.fnmatchcase(TEAM + '.' + HOST, group) for group in rights.get('keychain-access-groups', [])),
            'Missing system extension installation or Keychain permission')
    else:
        verify_group_grant(profile, [GROUP])


def check_profile(path, bundle, identity):
    profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', path]))
    verify_profile(profile, bundle, identity)
    return profile


def verify_activation(infos, rights, profiles=None, identity=None):
    for bundle in (HOST, PACKET):
        info, ent = infos[bundle], rights[bundle]
        require(info.get('CFBundleIdentifier') == bundle, 'Direct bundle identifier mismatch')
        require(isinstance(info.get('NSSystemExtensionUsageDescription'), str)
                and info['NSSystemExtensionUsageDescription'].strip(), 'Missing VPN usage description')
        require(ent.get('com.apple.application-identifier') == TEAM + '.' + bundle
                and ent.get('com.apple.developer.team-identifier') == TEAM
                and ent.get('com.apple.developer.networking.networkextension') == ['packet-tunnel-provider-systemextension']
                and ent.get('com.apple.security.app-sandbox') is True, 'Direct signed identity or capability mismatch')
        if profiles is not None:
            require(identity is not None, 'Expected approved signing certificate')
            verify_profile(profiles[bundle], bundle, identity)
    host, provider = infos[HOST], infos[PACKET]
    require(host.get('CFBundlePackageType') == 'APPL' and provider.get('CFBundlePackageType') == 'SYSX'
            and 'NSExtension' not in provider, 'Invalid system extension bundle metadata')
    for key in ('CFBundleVersion', 'CFBundleShortVersionString'):
        require(isinstance(host.get(key), str) and host[key] and host[key] == provider.get(key),
                'Host and provider version mismatch')
    require(rights[HOST].get('com.apple.developer.system-extension.install') is True
            and rights[HOST].get('keychain-access-groups') == [GROUP]
            and not rights[HOST].get('com.apple.security.application-groups'), 'Unexpected host access rights')
    require(rights[PACKET].get('com.apple.security.application-groups') == [GROUP]
            and not rights[PACKET].get('keychain-access-groups'), 'Unexpected provider application groups or Keychain rights')
    network = provider.get('NetworkExtension', {})
    require(network.get('NEProviderClasses') == {'com.apple.networkextension.packet-tunnel': 'BimeronPacketTunnel.PacketTunnelProvider'},
            'Invalid Packet Tunnel provider class')
    verify_service(network.get('NEMachServiceName'), rights[PACKET]['com.apple.security.application-groups'])
    require(network['NEMachServiceName'] == SERVICE, 'Direct Mach service changed')


def verify_activation_package(app, rights=None, profiles=None, identity=None):
    bundles = {HOST: app, PACKET: app / 'Contents/Library/SystemExtensions' / (PACKET + '.systemextension')}
    infos = {bundle: plistlib.loads((path / 'Contents/Info.plist').read_bytes()) for bundle, path in bundles.items()}
    if rights is None:
        require(identity is not None, 'Expected certificate for signed package validation')
        rights, profiles = {}, {}
        rule = f'anchor apple generic and certificate leaf = H"{identity}" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
        for bundle, path in bundles.items():
            subprocess.run(['codesign', '--verify', '--all-architectures', '--deep', '--strict', '-R=' + rule, path], check=True)
            executable = path / 'Contents/MacOS' / infos[bundle]['CFBundleExecutable']
            arches = subprocess.check_output(['lipo', '-archs', executable], text=True).split()
            require(arches, 'Missing signed executable architecture')
            for arch in arches:
                ent = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', ':-', '--arch', arch, path], stderr=subprocess.DEVNULL))
                require(bundle not in rights or rights[bundle] == ent, 'Entitlements differ between architecture slices')
                rights[bundle] = ent
            profiles[bundle] = check_profile(path / 'Contents/embedded.provisionprofile', bundle, identity)
    verify_activation(infos, rights, profiles, identity)
