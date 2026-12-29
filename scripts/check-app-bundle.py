#!/usr/bin/env python3
"""Check the assembled development app without launching it (stdlib only)."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
from xml.parsers.expat import ExpatError

from core_revision import REVISION, development_revision, uses_development_stop_ack, version_for
from go_toolchain import GO_VERSION


PRODUCT_VERSION = (Path(__file__).resolve().parents[1] /
                   'Sources/BimeronApp/Resources/ProductVersion.txt').read_text().strip()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def check_macho(data, maximum_macos=14):
    """Recognize an executable Mach-O header, including universal binaries."""
    magics = {b'\xce\xfa\xed\xfe': ('<', 28), b'\xcf\xfa\xed\xfe': ('<', 32),
              b'\xfe\xed\xfa\xce': ('>', 28), b'\xfe\xed\xfa\xcf': ('>', 32)}
    if data[:4] in magics:
        endian, size = magics[data[:4]]
        require(len(data) >= size, 'Truncated Mach-O header')
        require(struct.unpack_from(endian + 'I', data, 12)[0] == 2,
                'Mach-O file is not an executable')
        count, commands_size = struct.unpack_from(endian + 'II', data, 16)
        end = size + commands_size
        require(end <= len(data), 'Truncated Mach-O load commands')
        minimum = None
        for _ in range(count):
            require(size + 8 <= end, 'Truncated Mach-O load command')
            command, length = struct.unpack_from(endian + 'II', data, size)
            require(length >= 8 and size + length <= end, 'Invalid Mach-O load command size')
            if command in (0x24, 0x32):
                require(length >= (24 if command == 0x32 else 16), 'Invalid macOS version command')
                if command == 0x32:
                    require(struct.unpack_from(endian + 'I', data, size + 8)[0] == 1,
                            'Mach-O platform is not macOS')
                require(minimum is None, 'Duplicate Mach-O minimum macOS command')
                minimum = struct.unpack_from(endian + 'I', data, size + (12 if command == 0x32 else 8))[0]
            size += length
        require(size == end, 'Invalid Mach-O load command table')
        require(minimum is not None and 0 < minimum <= maximum_macos << 16,
                f'Mach-O minimum macOS exceeds {maximum_macos}.0 or is missing')
        return
    fat = {b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
           b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True)}
    require(data[:4] in fat, 'Executable is not Mach-O')
    endian, wide = fat[data[:4]]
    require(len(data) >= 8, 'Truncated universal header')
    count = struct.unpack_from(endian + 'I', data, 4)[0]
    entry_size = 32 if wide else 20
    require(count > 0 and 8 + count * entry_size <= len(data),
            'Invalid universal architecture table')
    for index in range(count):
        offset, size = struct.unpack_from(endian + ('QQ' if wide else 'II'),
                                          data, 8 + index * entry_size + 8)
        require(offset >= 8 + count * entry_size and size > 0
                and offset + size <= len(data), 'Invalid universal slice bounds')
        slice_data = data[offset:offset + size]
        require(slice_data[:4] in magics, 'Universal slice is not Mach-O')
        check_macho(slice_data, maximum_macos)


# SwiftPM may leave .strings as OpenStep text or convert them to a plist.
TOKEN = re.compile(r'\s+|/\*.*?\*/|//[^\r\n]*|"(?:[^"\\]|\\.)*"|[=;]', re.S)


def unquote(token):
    def escape(match):
        value = match.group(1)
        if value.startswith('U'):
            return chr(int(value[1:], 16))
        if value[0] in '01234567':
            return chr(int(value, 8))
        return {'n': '\n', 'r': '\r', 't': '\t', '"': '"', '\\': '\\'}.get(value, value)
    return re.sub(r'\\(U[0-9a-fA-F]{4}|[0-7]{1,3}|.)', escape, token[1:-1])


def read_strings(path):
    data = path.read_bytes()
    try:
        values = plistlib.loads(data)
    except plistlib.InvalidFileException:
        text = data.decode('utf-16' if data.startswith((b'\xff\xfe', b'\xfe\xff')) else 'utf-8-sig')
        tokens = []
        position = 0
        for match in TOKEN.finditer(text):
            require(match.start() == position, f'Invalid strings syntax: {path}')
            position = match.end()
            token = match.group()
            if not token.isspace() and not token.startswith(('/*', '//')):
                tokens.append(token)
        require(position == len(text) and len(tokens) % 4 == 0,
                f'Invalid strings syntax: {path}')
        values = {}
        for index in range(0, len(tokens), 4):
            key, equals, value, semicolon = tokens[index:index + 4]
            require(key.startswith('"') and value.startswith('"')
                    and equals == '=' and semicolon == ';', f'Invalid strings entry: {path}')
            key, value = unquote(key), unquote(value)
            require(key not in values, f'Duplicate strings key {key!r}: {path}')
            values[key] = value
    require(isinstance(values, dict) and values, f'Empty or invalid strings table: {path}')
    require(all(isinstance(key, str) and key.strip() and isinstance(value, str)
                and value.strip() for key, value in values.items()),
            f'Empty or invalid strings entry: {path}')
    return values


def nonempty(path):
    require(path.is_file() and path.stat().st_size > 0, f'Missing or empty file: {path}')


def check_entitlements(info, signed, group):
    require(isinstance(signed, dict), 'Signed entitlements must be a dictionary')
    team = signed.get('com.apple.developer.team-identifier')
    require(isinstance(team, str) and team and signed.get('com.apple.application-identifier') ==
            team + '.' + info['CFBundleIdentifier'], 'Signed application identifier mismatch')
    groups = signed.get('keychain-access-groups')
    require(isinstance(groups, list) and group in groups and group == team + '.com.noob-rp.bimeron',
            'Signed Keychain group mismatch')
    capabilities = signed.get('com.apple.developer.networking.networkextension')
    require(isinstance(capabilities, list) and 'packet-tunnel-provider' in capabilities,
            'Missing Packet Tunnel entitlement')


def check_provider_go(binary, expected, version):
    env = dict(os.environ, GOTOOLCHAIN='local', GOPROXY='off', GOSUMDB='off')
    output = subprocess.check_output(
        [env.get('BIMERON_GO', 'go'), 'version', '-m', str(binary)], env=env, text=True)
    first_line = output.splitlines()[0] if output else ''
    require(first_line == f'{binary}: {expected}', 'Packet Tunnel binary Go version mismatch')
    require(any(line.strip() == f'build\t-ldflags="-X bimeron/core.Version={version}"' for line in output.splitlines()),
            'Packet Tunnel binary Core version mismatch')


def check_bundle(app, *, local_revision=None, signed=False, unsigned_staging=False):
    _check_bundle(app, local_revision, signed, intermediate=False, unsigned_staging=unsigned_staging)


def _check_bundle(app, local_revision, signed, *, intermediate, unsigned_staging=False):
    require(re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', PRODUCT_VERSION), 'Invalid product version format')
    contents = app / 'Contents'
    with (contents / 'Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    require(isinstance(info, dict), 'Info.plist must be a dictionary')
    revision = development_revision(local_revision)
    packet_tunnel = info.get('RLExtensionKind') == 'app-extension'
    stop_ack = uses_development_stop_ack(os.environ)
    version = version_for(revision, development=packet_tunnel or stop_ack)
    if unsigned_staging:
        require(packet_tunnel and not signed and not intermediate, 'Expected unsigned Packet Tunnel staging')
    if intermediate:
        require(not packet_tunnel and not signed, 'Expected unsigned CLI intermediate')
    elif local_revision is not None or signed:
        require(packet_tunnel, 'Expected Packet Tunnel package')
    for key, expected in {'CFBundleIdentifier': 'com.noob-rp.bimeron' if packet_tunnel else 'org.bimeron.apple.dev',
                          'CFBundleShortVersionString': PRODUCT_VERSION,
                          'CFBundleVersion': '1', 'LSMinimumSystemVersion': '14.0',
                          'CFBundleName': 'Bimeron', 'CFBundleDisplayName': 'Bimeron',
                          'CFBundleExecutable': 'Bimeron', 'CFBundleIconFile': 'bimeron',
                          'CFBundlePackageType': 'APPL'}.items():
        require(info.get(key) == expected, f'Info.plist {key} must be {expected!r}')
    require((contents / 'PkgInfo').read_bytes() == b'APPL????', 'Invalid PkgInfo')
    executable = contents / 'MacOS' / info['CFBundleExecutable']
    nonempty(executable)
    require(os.access(executable, os.X_OK), f'Executable permission missing: {executable}')
    check_macho(executable.read_bytes())
    core = contents / 'MacOS' / 'bimeron-core'
    nonempty(core)
    require(os.access(core, os.X_OK), 'Bundled Core is not executable')
    check_macho(core.read_bytes())
    resources = contents / 'Resources'
    install = resources / 'CoreInstall'
    manifest = json.loads((install / 'manifest.json').read_text())
    require(isinstance(manifest, dict), 'Core CLI manifest must be a JSON object')
    require(manifest.get('product_version') == PRODUCT_VERSION
            and manifest.get('version') == version
            and manifest.get('revision') == revision
            and manifest.get('modified') is False and manifest.get('platform') == 'darwin'
            and manifest.get('go_version') == GO_VERSION
            and manifest.get('production_shipping') is False
            and manifest.get('metadata_authenticated') is False
            and manifest.get('provenance') == 'local-development-untrusted', 'Invalid development Core manifest')
    require(hashlib.sha256(core.read_bytes()).hexdigest() == manifest.get('sha256'), 'Bundled Core digest mismatch')
    helper = contents / 'MacOS' / 'bimeron-detach'
    nonempty(helper)
    require(os.access(helper, os.X_OK), 'Detach helper is not executable')
    check_macho(helper.read_bytes())
    require(hashlib.sha256(helper.read_bytes()).hexdigest() == manifest.get('detach_sha256'), 'Detach helper digest mismatch')
    for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
        nonempty(install / name)
    bundle = resources / 'Bimeron_BimeronApp.bundle'
    require((bundle / 'ProductVersion.txt').read_text().strip() == PRODUCT_VERSION,
            'Product version resource mismatch')
    for path in (resources / 'bimeron.icns', bundle / 'bimeron.icns',
                 bundle / 'blue-64.png', bundle / 'menu-disconnected-44.png',
                 bundle / 'menu-connected-44.png'):
        nonempty(path)
    tables = [read_strings(bundle / language / 'Localizable.strings')
              for language in ('en.lproj', 'ru.lproj')]
    require(tables[0].keys() == tables[1].keys(),
            'English and Russian localization keys differ: '
            f'English only: {sorted(tables[0].keys() - tables[1].keys())}; '
            f'Russian only: {sorted(tables[1].keys() - tables[0].keys())}')
    if packet_tunnel:
        extension = contents / 'PlugIns/BimeronPacketTunnel.appex/Contents'
        provider = plistlib.loads((extension / 'Info.plist').read_bytes())
        require(isinstance(provider, dict), 'Provider Info.plist must be a dictionary')
        for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
            require(provider.get(key) == info[key], f'Packet Tunnel {key} mismatch')
        require(provider.get('CFBundleIdentifier') == info['CFBundleIdentifier'] + '.packet',
                'Packet Tunnel identifier mismatch')
        extension_info = provider.get('NSExtension')
        require(isinstance(extension_info, dict), 'NSExtension must be a dictionary')
        require(extension_info.get('NSExtensionPointIdentifier') ==
                'com.apple.networkextension.packet-tunnel', 'Invalid Packet Tunnel extension point')
        require(provider.get('CFBundleIconFile') == 'bimeron', 'Packet Tunnel icon missing')
        if unsigned_staging:
            require(provider.get('RLKeychainGroup') == info.get('RLKeychainGroup') == '',
                    'Unsigned staging must not declare a Keychain group')
            for directory in (contents, extension):
                require(not any(os.path.lexists(directory / name) for name in
                                ('embedded.provisionprofile', '_CodeSignature')),
                        'Unsigned staging must not contain provisioning or signature resources')
        else:
            require(provider.get('RLKeychainGroup') == info.get('RLKeychainGroup') and
                    bool(info.get('RLKeychainGroup')), 'Shared Keychain group mismatch')
        binary = extension / 'MacOS/BimeronPacketTunnel'
        require(os.access(binary, os.X_OK), 'Packet Tunnel executable missing')
        check_macho(binary.read_bytes(), maximum_macos=13)
        nonempty(extension / 'Resources/bimeron.icns')
        if not unsigned_staging:
            nonempty(extension / 'embedded.provisionprofile')
            nonempty(contents / 'embedded.provisionprofile')
        if signed:
            for path, metadata in ((app, info), (extension.parent, provider)):
                data = subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(path)])
                check_entitlements(metadata, plistlib.loads(data), info['RLKeychainGroup'])
        packet_core = resources / 'PacketTunnelCore'
        packet_manifest = json.loads((packet_core / 'manifest.json').read_text())
        require(isinstance(packet_manifest, dict), 'Packet Tunnel Core manifest must be a JSON object')
        require(packet_manifest.get('product_version') == PRODUCT_VERSION
                and packet_manifest.get('version') == version
                and packet_manifest.get('go_version') == manifest.get('go_version')
                and packet_manifest.get('provenance') == 'local-development-untrusted'
                and packet_manifest.get('revision') == revision
                and packet_manifest.get('production_shipping') is False,
                'Invalid Packet Tunnel Core manifest')
        check_provider_go(binary, packet_manifest['go_version'], version)
        for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
            nonempty(packet_core / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--signed-entitlements', action='store_true')
    modes.add_argument('--unsigned-staging', action='store_true')
    modes.add_argument('--provider-binary', action='store_true',
                       help='Check a standalone Packet Tunnel executable rather than a bundle')
    revisions = parser.add_mutually_exclusive_group()
    revisions.add_argument('--local-core-revision')
    revisions.add_argument('--intermediate-cli-revision')
    args = parser.parse_args()
    try:
        if args.provider_binary:
            require(args.local_core_revision is None and args.intermediate_cli_revision is None,
                    'Standalone provider checks do not validate Core revisions')
            require(os.access(args.app, os.X_OK), 'Packet Tunnel executable missing')
            check_macho(args.app.read_bytes(), maximum_macos=13)
            check_provider_go(args.app, GO_VERSION, version_for(REVISION))
            print(f'Packet Tunnel executable valid: {args.app}')
            return 0
        if args.intermediate_cli_revision is not None:
            _check_bundle(args.app, args.intermediate_cli_revision, args.signed_entitlements, intermediate=True,
                          unsigned_staging=args.unsigned_staging)
        else:
            check_bundle(args.app, local_revision=args.local_core_revision, signed=args.signed_entitlements,
                         unsigned_staging=args.unsigned_staging)
    except (OSError, ExpatError, subprocess.CalledProcessError, ValueError, UnicodeError, plistlib.InvalidFileException) as error:
        print(f'App bundle check failed: {error}', file=sys.stderr)
        return 1
    print(f'App bundle valid: {args.app}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
