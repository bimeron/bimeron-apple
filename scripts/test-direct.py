#!/usr/bin/env python3
"""Offline direct distribution signing preflight tests."""
import datetime
import hashlib
import os
import plistlib
import runpy
import shutil
import tempfile
import unittest
from unittest.mock import patch
from direct import release
from pathlib import Path

recipe = runpy.run_path(str(Path(__file__).with_name('build-direct.py')))
host = recipe['HOST']
packet = recipe['PACKET']
team = recipe['TEAM']
verify = recipe['verify_profile']
fingerprint = hashlib.sha1(b'fixture').hexdigest().upper()


def profile(bundle):
    return dict(ProvisionsAllDevices=True, DeveloperCertificates=[b'fixture'], TeamIdentifier=[team],
                ExpirationDate=datetime.datetime(2099, 1, 1), Entitlements={
                    'com.apple.application-identifier': team + '.' + bundle,
                    'com.apple.developer.networking.networkextension': ['packet-tunnel-provider-systemextension'],
                    'com.apple.developer.system-extension.install': bundle == host,
                    'keychain-access-groups': [team + '.*'] if bundle == host else []})


class DirectSigning(unittest.TestCase):
    def test_matching_profiles(self):
        for bundle in (host, packet):
            verify(profile(bundle), bundle, fingerprint)

    def test_rejects_wrong_channel_team_identity_and_expiry(self):
        for change in (dict(ProvisionsAllDevices=False), dict(TeamIdentifier=['other']),
                       dict(DeveloperCertificates=[b'other']), dict(ExpirationDate=datetime.datetime(2000, 1, 1))):
            with self.assertRaises(SystemExit):
                verify(dict(profile(host), **change), host, fingerprint)
        with self.assertRaises(SystemExit):
            verify(profile(packet), host, fingerprint)

    def test_required_permissions(self):
        for key in ('keychain-access-groups', 'com.apple.developer.system-extension.install',
                    'com.apple.developer.networking.networkextension'):
            item = profile(host)
            del item['Entitlements'][key]
            with self.assertRaises(SystemExit):
                verify(item, host, fingerprint)


class ReleaseChecks(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.image = Path(temp.name) / 'submission-example.dmg'
        self.image.write_bytes(b'fixture')
        self.item = dict(name=self.image.name, id='43211234-1234-1234-1234-123456789abc', status='Accepted')

    def test_exact_slot_certificate_without_keychain_enumeration(self):
        config = dict(ykman='ykman', SIGN_IDENTITY=fingerprint, sha256=hashlib.sha256(b'fixture').hexdigest().upper())
        with patch.object(release.subprocess, 'check_output', return_value=b'fixture') as export:
            release.verify_token(config)
            self.assertEqual(export.call_args.args[0][-2:], ['9c', '-'])
            for field in ('SIGN_IDENTITY', 'sha256'):
                with self.assertRaises(SystemExit):
                    release.verify_token(dict(config, **{field: '0' * len(config[field])}))

    @patch.object(release, 'notary')
    def test_interrupted_wait_reuses_id_and_checks_image(self, apple):
        apple.side_effect = [self.item, TimeoutError(), self.item]
        with self.assertRaises(TimeoutError):
            release.notarize(self.image, 'profile', False)
        release.notarize(self.image, 'profile', True)
        self.image.write_bytes(b'changed')
        with self.assertRaises(SystemExit):
            release.notarize(self.image, 'profile', True)
        self.assertEqual([call.args[1] for call in apple.call_args_list], ['submit', 'wait', 'wait'])

    @patch.object(release, 'notary')
    def test_lost_submit_response_requires_unique_history_and_acceptance(self, apple):
        apple.side_effect = [TimeoutError(), dict(history=[]), dict(history=[self.item, self.item]),
                             dict(history=[dict(self.item, name='another.dmg'), self.item]),
                             dict(self.item, status='Invalid')]
        with self.assertRaises(TimeoutError):
            release.notarize(self.image, 'profile', False)
        with self.assertRaises(FileExistsError):
            release.notarize(self.image, 'profile', False)
        for _ in range(3):
            with self.assertRaises(SystemExit):
                release.notarize(self.image, 'profile', True)
        self.assertEqual([call.args[1] for call in apple.call_args_list],
                         ['submit', 'history', 'history', 'history', 'wait'])

    @patch.object(release, 'run')
    @patch.object(release, 'notary')
    def test_gatekeeper_failure_leaves_only_the_submitted_image(self, apple, command):
        config = dict(version='0.5.0', NOTARY_PROFILE='profile')
        apple.return_value = self.item
        command.side_effect = [None, None, SystemExit('Gatekeeper rejected')]
        final = self.image.parent / 'Bimeron-0.5.0.dmg'
        with self.assertRaises(SystemExit):
            release.finish(self.image, config, False, self.fail)
        self.assertFalse(final.exists())
        self.assertEqual(self.image.read_bytes(), b'fixture')
        command.side_effect = None
        release.finish(self.image, config, True, lambda path, final: self.assertTrue(final and path.is_file()))
        self.assertEqual(final.with_suffix('.dmg.sha256').read_text(),
                         f'{hashlib.sha256(b"fixture").hexdigest()}  {final.name}\n')
        self.assertEqual([call.args[1] for call in apple.call_args_list], ['submit', 'wait', 'wait'])

    def test_unexpected_thin_binary_in_resources_blocks_release(self):
        app = self.image.parent
        for name in ('MacOS/Bimeron', 'MacOS/bimeron-core', 'MacOS/bimeron-detach',
                     'Library/SystemExtensions/BimeronPacketTunnel', 'Resources/extra'):
            path = app / 'Contents' / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(bytes.fromhex('cffaedfe'))

        def arches(command, **kwargs):
            return 'arm64' if command[-1].name == 'extra' else 'arm64 x86_64'

        with patch.object(release.subprocess, 'check_output', side_effect=arches):
            with self.assertRaisesRegex(SystemExit, 'Resources/extra'):
                release.verify_universal(app)
            (app / 'Contents/Resources/extra').unlink()
            release.verify_universal(app)

    def test_packaged_probe_requires_arch_specific_success(self):
        with patch.object(release.subprocess, 'run') as command:
            command.return_value.returncode = 0
            command.return_value.stdout = 'resources arm64'
            with self.assertRaises(SystemExit):
                release.smoke(self.image.parent, False)
            self.assertEqual(command.call_count, 2)


class UsageDescriptionTests(unittest.TestCase):
    def assert_required(self, bundle):
        release.verify_usage_description(bundle)
        files = [bundle / 'Contents/Info.plist'] + [
            bundle / 'Contents/Resources' / (language + '.lproj') / 'InfoPlist.strings'
            for language in ('en', 'ru')]
        for path in files:
            original = path.read_bytes()
            for value in (None, '', '   '):
                fields = plistlib.loads(original)
                if value is None:
                    fields.pop('NSSystemExtensionUsageDescription')
                else:
                    fields['NSSystemExtensionUsageDescription'] = value
                path.write_bytes(plistlib.dumps(fields))
                with self.subTest(bundle=bundle.name, file=path.name, value=value), self.assertRaises(SystemExit):
                    release.verify_usage_description(bundle)
            path.write_bytes(original)

    def test_usage_description_is_required_in_both_bundles_and_languages(self):
        with tempfile.TemporaryDirectory() as work:
            for name in ('Bimeron Direct.app', packet + '.systemextension'):
                bundle = Path(work) / name
                for relative, value in [('Info.plist', 'Routes your selected VPN traffic.'),
                                        ('Resources/en.lproj/InfoPlist.strings', 'Routes your selected VPN traffic.'),
                                        ('Resources/ru.lproj/InfoPlist.strings', 'Передача трафика выбранного VPN.')]:
                    path = bundle / 'Contents' / relative
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(plistlib.dumps({'NSSystemExtensionUsageDescription': value}))
                self.assert_required(bundle)

    @unittest.skipUnless(os.environ.get('BIMERON_DIRECT_TEST_APP'), 'Requires assembled Direct package')
    def test_assembled_package_usage_descriptions(self):
        app = Path(os.environ['BIMERON_DIRECT_TEST_APP'])
        provider = app / 'Contents/Library/SystemExtensions' / (packet + '.systemextension')
        with tempfile.TemporaryDirectory() as work:
            for bundle in (app, provider):
                release.verify_usage_description(bundle)
                copy = Path(work) / bundle.name
                (copy / 'Contents').mkdir(parents=True)
                shutil.copyfile(bundle / 'Contents/Info.plist', copy / 'Contents/Info.plist')
                for language in ('en', 'ru'):
                    relative = Path('Contents/Resources', language + '.lproj', 'InfoPlist.strings')
                    (copy / relative).parent.mkdir(parents=True)
                    shutil.copyfile(bundle / relative, copy / relative)
                self.assert_required(copy)


if __name__ == '__main__':
    unittest.main()
