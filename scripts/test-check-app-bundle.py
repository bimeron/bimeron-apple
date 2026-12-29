#!/usr/bin/env python3
"""Packaging checks with synthetic bundles and an isolated localization executable."""
import importlib.util
import hashlib
import json
import os
import shutil
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location('check_app_bundle', Path(__file__).with_name('check-app-bundle.py'))
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


def macho_fixture(minimum):
    return struct.pack('<14I', 0xfeedfacf, 0x100000c, 0, 2, 1, 24, 0, 0,
                       0x32, 24, 1, minimum << 16, 26 << 16, 0)


@unittest.skipUnless(sys.platform == 'darwin', 'macOS application bundle layout')
class PackagedLocalizationTests(unittest.TestCase):
    def test_launch_without_swiftpm_build_directory(self):
        source = Path(__file__).resolve().parents[1] / 'Sources/BimeronApp'
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            contents = root / 'Bimeron Direct.app/Contents'
            executable = contents / 'MacOS/Bimeron'
            executable.parent.mkdir(parents=True)
            (contents / 'Info.plist').write_bytes(plistlib.dumps(dict(
                CFBundleExecutable='Bimeron', CFBundlePackageType='APPL',
                CFBundleIdentifier='org.bimeron.resource-test')))
            (contents / 'Resources').mkdir()

            # Generate the real SwiftPM accessor, then remove its absolute fallback.
            with tempfile.TemporaryDirectory() as package:
                project = Path(package)
                (project / 'Package.swift').write_text("""// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Bimeron", defaultLocalization: "en", targets: [
    .executableTarget(name: "BimeronApp", resources: [.process("Resources")])
])
""")
                target = project / 'Sources/BimeronApp'
                target.mkdir(parents=True)
                shutil.copytree(source / 'Resources', target / 'Resources')
                shutil.copy2(source / 'Localization.swift', target)
                (target / 'main.swift').write_text('print(Localization.text("Settings", language: "ru"))')
                subprocess.run(['swift', 'build', '--quiet'], cwd=project, check=True)
                products = project / '.build/debug'
                shutil.copy2(products / 'BimeronApp', executable)
                bundle = 'Bimeron_BimeronApp.bundle'
                shutil.copytree(products / bundle, contents / 'Resources' / bundle)
            expected = checker.read_strings(source / 'Resources/ru.lproj/Localizable.strings')['Settings']
            self.assertNotEqual(expected, 'Settings')
            self.assertEqual(subprocess.check_output([executable], cwd=root, text=True).strip(), expected)


class BundleTests(unittest.TestCase):
    def setUp(self):
        # The bundle fixtures contain Mach-O headers rather than compiled Go code.
        probe = patch.object(checker, 'check_provider_go', wraps=checker.check_provider_go)
        self.provider_probe = probe.start()
        self.addCleanup(probe.stop)
        self.provider_probe.side_effect = lambda binary, expected, version: None

        self.temp = tempfile.TemporaryDirectory(prefix='bundle checks ')
        self.addCleanup(self.temp.cleanup)
        self.app = Path(self.temp.name) / 'Spaced Path.app'
        self.contents = self.app / 'Contents'
        self.resources = self.contents / 'Resources' / 'Bimeron_BimeronApp.bundle'
        self.executable = self.contents / 'MacOS' / 'Bimeron'
        self.executable.parent.mkdir(parents=True)
        self.executable.write_bytes(macho_fixture(14))
        self.executable.chmod(0o755)
        self.info = dict(CFBundleShortVersionString='0.5.0', CFBundleVersion='1', LSMinimumSystemVersion='14.0',
                         CFBundleIdentifier='org.bimeron.apple.dev', CFBundleName='Bimeron',
                         CFBundleDisplayName='Bimeron', CFBundleExecutable='Bimeron',
                         CFBundleIconFile='bimeron', CFBundlePackageType='APPL')
        self.write_info()
        (self.contents / 'PkgInfo').write_bytes(b'APPL????')
        for relative in ('bimeron.icns', 'Bimeron_BimeronApp.bundle/bimeron.icns',
                         'Bimeron_BimeronApp.bundle/blue-64.png',
                         'Bimeron_BimeronApp.bundle/menu-disconnected-44.png',
                         'Bimeron_BimeronApp.bundle/menu-connected-44.png'):
            path = self.contents / 'Resources' / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'synthetic resource')
        (self.resources / 'ProductVersion.txt').write_text('0.5.0\n')
        core = self.contents / 'MacOS' / 'bimeron-core'
        core.write_bytes(self.executable.read_bytes())
        core.chmod(0o755)
        self.install = self.contents / 'Resources' / 'CoreInstall'
        self.install.mkdir()
        (self.contents / 'MacOS/bimeron-detach').write_bytes(core.read_bytes())
        (self.contents / 'MacOS/bimeron-detach').chmod(0o755)
        for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
            (self.install / name).write_text('synthetic notice')
        self.manifest = dict(product_version='0.5.0', version=checker.version_for(checker.REVISION),
                             revision=checker.REVISION, modified=False,
                             platform='darwin', go_version='go1.26.12', production_shipping=False,
                             metadata_authenticated=False, provenance='local-development-untrusted',
                             sha256=hashlib.sha256(core.read_bytes()).hexdigest(),
                             detach_sha256=hashlib.sha256(core.read_bytes()).hexdigest())
        (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
        for language in ('en', 'ru'):
            path = self.strings(language)
            path.parent.mkdir()
            path.write_text('/* Fixture */ "Profiles" = "Profiles";\n"Quote" = "A \\"quote\\"";\n', encoding='utf-8')

    def strings(self, language):
        return self.resources / (language + '.lproj') / 'Localizable.strings'

    def write_info(self):
        (self.contents / 'Info.plist').write_bytes(plistlib.dumps(self.info))

    def check(self):
        checker.check_bundle(self.app)

    def test_core_and_package_tampering_rejected(self):
        for path in (self.contents / 'MacOS' / 'bimeron-core', self.contents / 'MacOS/bimeron-detach'):
            original = path.read_bytes()
            path.write_bytes(original + b'tampered')
            with self.assertRaisesRegex(ValueError, 'digest mismatch'):
                self.check()
            path.write_bytes(original)

    def test_production_claim_rejected(self):
        self.manifest['production_shipping'] = True
        (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, 'manifest'):
            self.check()

    def test_product_version_cannot_replace_cli_version(self):
        self.manifest['version'] = '0.5.0'
        (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, 'manifest'):
            self.check()

    def test_local_pair_rejects_unsigned_intermediate(self):
        revision = self.manifest['revision']
        with self.assertRaisesRegex(ValueError, 'Expected Packet Tunnel'):
            checker.check_bundle(self.app, local_revision=revision)
        with patch.object(sys, 'argv', ['checker', str(self.app), '--intermediate-cli-revision', revision]), \
                patch('builtins.print'):
            self.assertEqual(checker.main(), 0)
            sys.argv.append('--signed-entitlements')
            self.assertEqual(checker.main(), 1)
            sys.argv.pop()
            self.make_packet_tunnel()
            self.assertEqual(checker.main(), 1)

    def test_invalid_product_version_format(self):
        for version in ('0.5', '0.5.0-dev', '0.5.0.1', '0.5.x', '０.５.０'):
            with self.subTest(version=version), patch.object(checker, 'PRODUCT_VERSION', version), \
                    self.assertRaisesRegex(ValueError, 'version format'):
                self.check()

    def test_signed_bundle_reads_both_entitlements_and_fails_closed(self):
        self.make_packet_tunnel()
        group = self.info['RLKeychainGroup']
        def entitlements(suffix):
            return plistlib.dumps({'com.apple.developer.team-identifier': 'TEAM',
                'com.apple.application-identifier': group + suffix,
                'keychain-access-groups': [group],
                'com.apple.developer.networking.networkextension': ['packet-tunnel-provider']})

        valid = [entitlements(''), entitlements('.packet')]
        with patch.object(checker.subprocess, 'check_output', side_effect=valid) as read:
            checker.check_bundle(self.app, signed=True)
            self.assertEqual([call.args[0][-1] for call in read.call_args_list],
                             [str(self.app), str(self.contents / 'PlugIns/BimeronPacketTunnel.appex')])
        for index in (0, 1):
            for bad in (entitlements('.other'), b'bad plist', plistlib.dumps([]),
                        b'<?xml version="1.0"?><plist>', subprocess.CalledProcessError(1, 'codesign')):
                responses = valid.copy()
                responses[index] = bad
                with self.subTest(index=index, bad=bad), \
                        patch.object(checker.subprocess, 'check_output', side_effect=responses), \
                        patch.object(sys, 'argv', ['checker', '--signed-entitlements', str(self.app)]), \
                        patch('builtins.print'):
                    self.assertEqual(checker.main(), 1)

    def test_signed_provider_entitlements(self):
        group = 'TEAM.com.noob-rp.bimeron'
        provider = {'CFBundleIdentifier': 'com.noob-rp.bimeron.packet'}
        signed = {'com.apple.developer.team-identifier': 'TEAM',
                  'com.apple.application-identifier': group + '.packet',
                  'keychain-access-groups': [group],
                  'com.apple.developer.networking.networkextension': ['packet-tunnel-provider']}
        checker.check_entitlements(provider, signed, group)
        for key in signed:
            with self.subTest(key=key), self.assertRaises(ValueError):
                checker.check_entitlements(provider, {**signed, key: 'wrong'}, group)

    def test_go_toolchain_pin_for_both_manifests(self):
        self.make_packet_tunnel()
        provider = self.contents / 'Resources/PacketTunnelCore/manifest.json'
        for path in (self.install / 'manifest.json', provider):
            original = path.read_text()
            metadata = json.loads(original)
            for version in ('go1.26.9', 'go1.27.4', None):
                with self.subTest(path=path, version=version):
                    metadata['go_version'] = version
                    path.write_text(json.dumps(metadata))
                    with self.assertRaisesRegex(ValueError, 'Core manifest'):
                        self.check()
            path.write_text(original)
        self.check()

    def test_provider_go_version_mismatch_from_binary_metadata(self):
        self.make_packet_tunnel()
        self.provider_probe.side_effect = None
        binary = self.contents / 'PlugIns/BimeronPacketTunnel.appex/Contents/MacOS/BimeronPacketTunnel'
        with patch.object(checker.subprocess, 'check_output', return_value=f'{binary}: go1.26.9\n'):
            with self.assertRaisesRegex(ValueError, 'binary Go version mismatch'):
                self.check()
        metadata = f'{binary}: go1.26.12\n'
        with patch.object(checker.subprocess, 'check_output', return_value=metadata):
            with self.assertRaisesRegex(ValueError, 'binary Core version mismatch'):
                self.check()
        metadata += f'\tbuild\t-ldflags="-X bimeron/core.Version={self.manifest["version"]}"\n'
        with patch.object(checker.subprocess, 'check_output', return_value=metadata) as probe:
            self.check()
        self.assertEqual(probe.call_args.args[0][-2:], ['-m', str(binary)])
        self.assertEqual(probe.call_args.kwargs['env']['GOTOOLCHAIN'], 'local')

    def test_unsigned_staging_requires_explicit_mode_and_no_profiles(self):
        self.make_packet_tunnel()
        extension = self.contents / 'PlugIns/BimeronPacketTunnel.appex/Contents'
        for contents in (self.contents, extension):
            info = contents / 'Info.plist'
            metadata = plistlib.loads(info.read_bytes())
            metadata['RLKeychainGroup'] = ''
            info.write_bytes(plistlib.dumps(metadata))
            (contents / 'embedded.provisionprofile').unlink()
        checker.check_bundle(self.app, unsigned_staging=True)
        with self.assertRaisesRegex(ValueError, 'Keychain group'):
            self.check()
        with self.assertRaisesRegex(ValueError, 'unsigned Packet Tunnel staging'):
            checker.check_bundle(self.app, unsigned_staging=True, signed=True)
        (extension / 'embedded.provisionprofile').write_bytes(b'fixture')
        with self.assertRaisesRegex(ValueError, 'provisioning or signature'):
            checker.check_bundle(self.app, unsigned_staging=True)

    def test_provider_swiftc_wrapper_preserves_explicit_target(self):
        compiler = Path(self.temp.name) / 'fake swiftc'
        compiler.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\n')
        compiler.chmod(0o755)
        env = dict(os.environ, BIMERON_PROVIDER_SWIFTC=str(compiler), APPLE_ARCH='arm64',
                   MACOSX_DEPLOYMENT_TARGET='13.0')
        wrapper = Path(__file__).with_name('provider-tools') / 'swiftc'
        default = ['-target', 'arm64-apple-macosx13.0']
        for original in ([], ['-target', 'arm64-apple-macosx14.0'],
                         ['-target=arm64-apple-macosx14.0']):
            with self.subTest(original=original):
                args = [*original, 'source with spaces.swift']
                forwarded = subprocess.check_output([wrapper, *args], env=env, text=True)
                self.assertEqual(forwarded.splitlines(), args if original else default + args)

    def test_valid_spaced_path(self):
        self.check()

    def make_packet_tunnel(self):
        self.manifest['version'] = checker.version_for(checker.REVISION, development=True)
        (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
        self.info.update(CFBundleIdentifier='com.noob-rp.bimeron',
                         RLExtensionKind='app-extension', RLKeychainGroup='TEAM.com.noob-rp.bimeron')
        self.write_info()
        extension = self.contents / 'PlugIns/BimeronPacketTunnel.appex/Contents'
        (extension / 'MacOS').mkdir(parents=True)
        binary = extension / 'MacOS/BimeronPacketTunnel'
        binary.write_bytes(macho_fixture(13))
        binary.chmod(0o755)
        (extension / 'Resources').mkdir()
        (extension / 'Resources/bimeron.icns').write_bytes(b'icon')
        for contents in (self.contents, extension):
            (contents / 'embedded.provisionprofile').write_bytes(b'synthetic profile')
        provider = dict(CFBundleShortVersionString='0.5.0', CFBundleVersion='1',
                        CFBundleIdentifier='com.noob-rp.bimeron.packet', CFBundleIconFile='bimeron',
                        RLKeychainGroup=self.info['RLKeychainGroup'],
                        NSExtension={'NSExtensionPointIdentifier': 'com.apple.networkextension.packet-tunnel'})
        info_path = extension / 'Info.plist'
        info_path.write_bytes(plistlib.dumps(provider))
        notices = self.contents / 'Resources/PacketTunnelCore'
        notices.mkdir()
        (notices / 'manifest.json').write_text(json.dumps(dict(
            product_version='0.5.0', version=checker.version_for(checker.REVISION, development=True), go_version='go1.26.12', provenance='local-development-untrusted',
            revision=checker.REVISION, production_shipping=False)))
        for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
            (notices / name).write_text('notice')
        return provider, info_path, binary

    def test_local_packet_recipe_with_synthetic_build_and_signing(self):
        self.check_packet_recipe(unsigned=False)

    def test_unsigned_recipe_does_not_invoke_signing_or_provisioning(self):
        self.check_packet_recipe(unsigned=True)

    def test_pinned_release_uses_development_ack_in_unsigned_recipe(self):
        self.check_packet_recipe(unsigned=True, pinned=True)

    def test_pinned_release_uses_development_ack_in_signed_recipe(self):
        self.check_packet_recipe(unsigned=False, pinned=True)

    def check_packet_recipe(self, unsigned, pinned=False):
        spec = importlib.util.spec_from_file_location('builder', Path(__file__).with_name('build-packet-tunnel-app.py'))
        builder = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(builder)
        root = Path(self.temp.name)
        builder.ROOT = root
        revision = checker.REVISION if pinned else 'ab' * 20
        source_options = [] if pinned else ['--local-core-revision', revision]
        options = list(source_options)
        base_version = checker.version_for(revision)
        expected_version = '0.6.1-dev' if pinned else '0.0.0-local-dev'
        self.make_packet_tunnel()
        extension = self.contents / 'PlugIns/BimeronPacketTunnel.appex'
        extension.rename(root / 'fixture.appex')
        shutil.rmtree(self.contents / 'Resources/PacketTunnelCore')
        if unsigned:
            info = root / 'fixture.appex/Contents/Info.plist'
            metadata = plistlib.loads(info.read_bytes())
            metadata['RLKeychainGroup'] = ''
            info.write_bytes(plistlib.dumps(metadata))
            (info.parent / 'embedded.provisionprofile').unlink()
            (self.contents / 'embedded.provisionprofile').unlink()
        profile = root / 'fixture.profile'
        profile.write_bytes(b'fixture')
        env = dict(BIMERON_CORE_SOURCE=str(root), TEAM_ID='TEAM', HOST_PROFILE=str(profile),
                   EXTENSION_PROFILE='extension', SIGN_IDENTITY=hashlib.sha1(b'fixture').hexdigest())
        outputs = ['go version go1.26.12 darwin/arm64', json.dumps({'SPHardwareDataType': [{'provisioning_UDID': 'fixture'}]})]
        for suffix in ('', '.packet'):
            outputs.append(plistlib.dumps({'DeveloperCertificates': [b'fixture'], 'ProvisionedDevices': ['fixture'],
                'Entitlements': {'com.apple.application-identifier': 'TEAM.com.noob-rp.bimeron' + suffix}}))

        if unsigned:
            options.append('--unsigned-staging')
            outputs = outputs[:1]
        app = root / 'dist/Bimeron.app'

        def simulate(*args, **kwargs):
            nonlocal app
            if unsigned:
                self.assertNotEqual(args[0], 'codesign')
            if args[:2] == ('sh', 'scripts/build-app.sh'):
                self.assertEqual(list(args[2:]), source_options)
                self.assertEqual(kwargs['env']['APPLE_DEV_STOP_ACK'], '1')
                self.assertEqual(kwargs['env']['APPLE_EXTENSION_KIND'], 'app-extension')
                self.manifest['revision'] = revision
                self.manifest['version'] = expected_version
                (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
                if unsigned:
                    app = Path(kwargs['env']['BIMERON_STAGING_APP'])
                else:
                    app.parent.mkdir()
                self.app.rename(app)
            elif args[0] == 'git':
                self.assertEqual(args[-2:], ('archive', revision))
            elif args[0] == 'tar':
                checkout = Path(args[-1])
                provider = checkout / 'apple/PacketTunnel'
                provider.mkdir(parents=True)
                for name in ('ProviderNetworkEvidence', 'PromptChannel'):
                    (provider / (name + '.swift')).touch()
                scripts = checkout / 'scripts'
                scripts.mkdir()
                (scripts / 'build-apple.sh').write_text(
                    'if true; then\n'
                    '    swiftc -D SYSTEM apple/PacketTunnel/PacketTunnelProvider.swift\n'
                    'else\n'
                    '    swiftc -application-extension apple/PacketTunnel/PacketTunnelProvider.swift\n'
                    'fi\n'
                    'swiftc apple/Control/main.swift\n')
            elif args[:2] == ('sh', 'scripts/build-apple.sh'):
                script = (kwargs['cwd'] / 'scripts/build-apple.sh').read_text()
                sources = ('apple/PacketTunnel/ProviderNetworkEvidence.swift '
                           'apple/PacketTunnel/PromptChannel.swift '
                           'apple/PacketTunnel/PacketTunnelProvider.swift')
                self.assertIn(f'swiftc -D SYSTEM {sources}\n', script)
                self.assertIn(f'swiftc -application-extension {sources}\n', script)
                self.assertTrue(script.endswith('swiftc apple/Control/main.swift\n'))
                settings = kwargs['env']
                self.assertEqual(settings['APPLE_DEV_STOP_ACK'], '1')
                self.assertEqual(settings['GOTOOLCHAIN'], 'local')
                self.assertEqual(settings['PATH'].split(os.pathsep)[0], str(root / 'scripts/provider-tools'))
                self.assertEqual(Path(settings['PATH'].split(os.pathsep)[1]).resolve(), Path('../fixture/bin').resolve())
                self.assertTrue(settings['BIMERON_VERSION'].endswith('-dev'))
                self.assertEqual(settings['MACOSX_DEPLOYMENT_TARGET'], '13.0')
                for key in ('CGO_CFLAGS', 'CGO_CXXFLAGS', 'CGO_LDFLAGS'):
                    self.assertTrue(settings[key].endswith('-mmacosx-version-min=13.0'))
                if unsigned:
                    self.assertTrue({'SIGN_IDENTITY', 'HOST_PROFILE', 'EXTENSION_PROFILE'}.isdisjoint(settings))
                build = Path(settings['APPLE_BUILD_DIR'])
                shutil.copytree(root / 'fixture.appex', build / 'BimeronCore.app/Contents/PlugIns/BimeronPacketTunnel.appex')
                for name in ('LICENSE', 'THIRD_PARTY_NOTICES.txt'):
                    (build / name).write_text('fixture')

        with patch.object(builder, 'verify_source', return_value=base_version) as source_check, \
                patch.object(builder, 'verify_provider') as bridge, \
                patch.dict(os.environ, env, clear=True), patch.object(sys, 'argv', ['builder'] + options), \
                patch.object(builder.shutil, 'which', return_value='../fixture/bin/go'), \
                patch.object(builder.subprocess, 'check_output', side_effect=outputs), \
                patch.object(builder, 'run', side_effect=simulate) as run, patch('builtins.print'):
            builder.main()
            bridge.assert_called_once()
            self.assertEqual(bridge.call_args.args[1], expected_version)
            source_check.assert_called_once_with(root.resolve(), revision)
        if unsigned:
            self.addCleanup(shutil.rmtree, app.parent)
        mode = '--unsigned-staging' if unsigned else '--signed-entitlements'
        self.assertEqual(run.call_args.args, ('python3', 'scripts/check-app-bundle.py',
                                              mode, str(app), *source_options))
        self.assertTrue(Path(run.call_args.kwargs['env']['BIMERON_GO']).is_absolute())
        self.assertEqual(run.call_args.kwargs['env']['GOTOOLCHAIN'], 'local')
        checker.check_bundle(app, local_revision=revision if source_options else None, unsigned_staging=unsigned)

    def test_pinned_development_packet_rejects_release_version_in_either_manifest(self):
        self.make_packet_tunnel()
        for path in (self.install / 'manifest.json', self.contents / 'Resources/PacketTunnelCore/manifest.json'):
            original = path.read_bytes()
            manifest = json.loads(original)
            manifest['version'] = checker.version_for(checker.REVISION)
            path.write_text(json.dumps(manifest))
            with self.subTest(path=path.name), self.assertRaisesRegex(ValueError, 'manifest'):
                self.check()
            path.write_bytes(original)
        self.check()

    def test_plain_cli_rejects_development_label_without_build_mode(self):
        self.manifest['version'] = checker.version_for(checker.REVISION, development=True)
        (self.install / 'manifest.json').write_text(json.dumps(self.manifest))
        with self.assertRaisesRegex(ValueError, 'manifest'):
            self.check()

    def test_local_revision_requires_both_components_at_the_requested_commit(self):
        self.make_packet_tunnel()
        revision = 'a' * 40
        cli = self.install / 'manifest.json'
        packet = self.contents / 'Resources/PacketTunnelCore/manifest.json'
        for path in (cli, packet):
            with self.assertRaisesRegex(ValueError, 'manifest'):
                checker.check_bundle(self.app, local_revision=revision)
            manifest = json.loads(path.read_text())
            manifest['revision'] = revision
            manifest['version'] = checker.version_for(revision)
            path.write_text(json.dumps(manifest))
        checker.check_bundle(self.app, local_revision=revision)
        with self.assertRaisesRegex(ValueError, 'manifest'):
            self.check()
        for invalid in ('', 'HEAD', 'a' * 8, 'g' * 40, 'a' * 41):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, 'commit SHA'):
                checker.check_bundle(self.app, local_revision=invalid)

    def test_component_manifests_require_json_objects(self):
        self.make_packet_tunnel()
        for path in (self.install / 'manifest.json',
                     self.contents / 'Resources/PacketTunnelCore/manifest.json'):
            original = path.read_bytes()
            for value in ([], 'unexpected'):
                with self.subTest(path=path, value=value):
                    path.write_text(json.dumps(value))
                    with self.assertRaisesRegex(ValueError, 'manifest must be a JSON object'):
                        self.check()
            path.write_bytes(original)

    def test_provider_extension_metadata_requires_dictionary(self):
        provider, info_path, _ = self.make_packet_tunnel()
        for value in ([], 'unexpected'):
            with self.subTest(value=value):
                info_path.write_bytes(plistlib.dumps({**provider, 'NSExtension': value}))
                with self.assertRaisesRegex(ValueError, 'NSExtension must be a dictionary'):
                    self.check()

    def test_packet_tunnel_requires_matching_group_and_extension(self):
        provider, info_path, binary = self.make_packet_tunnel()
        self.check()
        provider['CFBundleShortVersionString'] = '0.2.0-ne-dev'
        info_path.write_bytes(plistlib.dumps(provider))
        with self.assertRaisesRegex(ValueError, 'CFBundleShortVersionString'):
            self.check()
        provider['CFBundleShortVersionString'] = '0.5.0'
        provider['RLKeychainGroup'] = 'WRONG'
        info_path.write_bytes(plistlib.dumps(provider))
        with self.assertRaisesRegex(ValueError, 'Keychain group'):
            self.check()
        provider['RLKeychainGroup'] = self.info['RLKeychainGroup']
        info_path.write_bytes(plistlib.dumps(provider))
        binary.unlink()
        with self.assertRaisesRegex(ValueError, 'executable missing'):
            self.check()

    def test_plist_strings_formats(self):
        for format in (plistlib.FMT_XML, plistlib.FMT_BINARY):
            with self.subTest(format=format):
                self.strings('ru').write_bytes(plistlib.dumps({'Profiles': 'Профили', 'Quote': 'Цитата'}, fmt=format))
                self.check()

    def test_utf16_strings(self):
        self.strings('ru').write_text('"Profiles" = "Профили"; "Quote" = "Цитата";', encoding='utf-16')
        self.check()

    def test_identity_fields(self):
        for key in self.info:
            with self.subTest(key=key):
                original = self.info[key]
                self.info[key] = '../wrong'
                self.write_info()
                with self.assertRaisesRegex(ValueError, key):
                    self.check()
                self.info[key] = original
        self.write_info()

    def test_missing_packaged_files(self):
        for path in (self.executable, self.contents / 'Resources' / 'bimeron.icns',
                     self.resources / 'bimeron.icns', self.resources / 'blue-64.png',
                     self.resources / 'menu-disconnected-44.png', self.resources / 'menu-connected-44.png',
                     self.strings('en'), self.strings('ru')):
            with self.subTest(path=path):
                data = path.read_bytes()
                path.unlink()
                with self.assertRaises((ValueError, OSError)):
                    self.check()
                path.write_bytes(data)
                if path == self.executable:
                    path.chmod(0o755)

    def test_executable_bit_is_required(self):
        self.executable.chmod(0o644)
        with self.assertRaisesRegex(ValueError, 'permission'):
            self.check()

    def test_executable_text_truncation_and_dylib_rejected(self):
        for data in (b'#!/bin/sh\nexit 0\n', b'\xcf\xfa\xed\xfe',
                     struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 6, 0, 0, 0, 0)):
            with self.subTest(data=data):
                self.executable.write_bytes(data)
                with self.assertRaises(ValueError):
                    self.check()

    def test_provider_and_cli_reject_newer_macos_minimum(self):
        self.make_packet_tunnel()
        for relative in ('MacOS/bimeron-core',
                         'PlugIns/BimeronPacketTunnel.appex/Contents/MacOS/BimeronPacketTunnel'):
            binary = self.contents / relative
            original = binary.read_bytes()
            binary.write_bytes(macho_fixture(26))
            with self.assertRaisesRegex(ValueError, 'minimum macOS'):
                self.check()
            binary.write_bytes(original)

    def test_universal_header_and_bad_slice(self):
        thin = self.executable.read_bytes()
        header = struct.pack('>7I', 0xcafebabe, 1, 0x100000c, 0, 28, len(thin), 0)
        self.executable.write_bytes(header + thin)
        self.check()
        self.executable.write_bytes(header + b'not Mach-O')
        with self.assertRaises(ValueError):
            self.check()

    def test_corrupt_plist_and_package_type(self):
        (self.contents / 'Info.plist').write_bytes(b'broken')
        with self.assertRaises(plistlib.InvalidFileException):
            self.check()
        self.write_info()
        (self.contents / 'PkgInfo').write_bytes(b'BNDL????')
        with self.assertRaisesRegex(ValueError, 'PkgInfo'):
            self.check()

    def test_empty_resource(self):
        (self.resources / 'blue-64.png').write_bytes(b'')
        with self.assertRaisesRegex(ValueError, 'empty'):
            self.check()

    def test_invalid_strings_and_parity(self):
        for text in ('', '"Profiles" = "";', '"Profiles" = "Профили"',
                     '"Profiles" = "Профили"; garbage',
                     '"Profiles" = "Профили"; "Profiles" = "Повтор";',
                     '"Different" = "Другой";'):
            with self.subTest(text=text):
                self.strings('ru').write_text(text, encoding='utf-8')
                with self.assertRaises(ValueError):
                    self.check()


if __name__ == '__main__':
    unittest.main()
