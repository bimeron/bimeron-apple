#!/usr/bin/env python3
"""Offline activation-contract checks and optional real Direct package regressions."""
import copy
import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

from direct.activation import (TEAM, HOST, PACKET, GROUP, SERVICE, verify_service,
                               verify_group_grant, verify_activation, verify_activation_package)

IDENTITY = hashlib.sha1(b'fixture').hexdigest().upper()


def fixture():
    infos, rights, profiles = {}, {}, {}
    for bundle in (HOST, PACKET):
        provider = bundle == PACKET
        infos[bundle] = dict(CFBundleIdentifier=bundle, CFBundleVersion='5', CFBundleShortVersionString='0.5.0',
                             CFBundlePackageType='SYSX' if provider else 'APPL',
                             CFBundleExecutable='BimeronPacketTunnel' if provider else 'Bimeron',
                             NSSystemExtensionUsageDescription='Routes the selected VPN connection.')
        rights[bundle] = {'com.apple.application-identifier': TEAM + '.' + bundle,
                         'com.apple.developer.team-identifier': TEAM,
                         'com.apple.developer.networking.networkextension': ['packet-tunnel-provider-systemextension'],
                         'com.apple.security.app-sandbox': True}
        allowed = dict(rights[bundle])
        if provider:
            rights[bundle]['com.apple.security.application-groups'] = [GROUP]
            infos[bundle]['NetworkExtension'] = dict(NEMachServiceName=SERVICE, NEProviderClasses={
                'com.apple.networkextension.packet-tunnel': 'BimeronPacketTunnel.PacketTunnelProvider'})
        else:
            rights[bundle].update({'com.apple.developer.system-extension.install': True, 'keychain-access-groups': [GROUP]})
            allowed.update({'com.apple.developer.system-extension.install': True, 'keychain-access-groups': [TEAM + '.*']})
        profiles[bundle] = dict(Entitlements=allowed, ProvisionsAllDevices=True, TeamIdentifier=[TEAM],
                                ExpirationDate=datetime.datetime(2099, 1, 1), DeveloperCertificates=[b'fixture'])
    return infos, rights, profiles


def read_profiles(app):
    return {bundle: plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i',
            path / 'Contents/embedded.provisionprofile'])) for bundle, path in (
                (HOST, app), (PACKET, app / 'Contents/Library/SystemExtensions' / (PACKET + '.systemextension')))}


class ActivationContract(unittest.TestCase):
    def test_existing_service_and_host_rights_are_preserved(self):
        infos, rights, profiles = fixture()
        original = copy.deepcopy((infos, rights, profiles))
        verify_activation(infos, rights, profiles, IDENTITY)
        self.assertEqual((infos, rights, profiles), original)
        self.assertNotIn('com.apple.security.application-groups', rights[HOST])
        self.assertEqual(verify_group_grant(profiles[PACKET], [GROUP]), 'implicit-macos-team-id')

    def test_build4_missing_group_and_host_access_expansion_fail(self):
        for role in (HOST, PACKET):
            infos, rights, profiles = fixture()
            if role == PACKET:
                rights[role].pop('com.apple.security.application-groups')
            else:
                rights[role]['com.apple.security.application-groups'] = [GROUP]
            with self.subTest(role=role), self.assertRaises(SystemExit):
                verify_activation(infos, rights, profiles, IDENTITY)

    def test_mach_name_boundary_encoding_and_group_prefix(self):
        verify_service('T.x.' + 'a' * 123, ['T.x'])
        for name in ('T.x.' + 'a' * 124, '', None, 'T.x.bad\0name', 'T.x.é', 'T.xyz.service', 'T.x'):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                verify_service(name, ['T.x'])
        for groups in (None, [], 'T.x', ['T.*'], [None]):
            with self.subTest(groups=groups), self.assertRaises(SystemExit):
                verify_service('T.x.service', groups)

    def test_explicit_profile_group_grants_and_macos_only_exception(self):
        _, _, profiles = fixture()
        profile = profiles[PACKET]
        for allowed in ([GROUP], [TEAM + '.*']):
            profile['Entitlements']['com.apple.security.application-groups'] = allowed
            self.assertEqual(verify_group_grant(profile, [GROUP]), 'profile-authorized')
        for allowed in ([], ['OTHERTEAM.group'], 'not-an-array'):
            profile['Entitlements']['com.apple.security.application-groups'] = allowed
            with self.subTest(allowed=allowed), self.assertRaises(SystemExit):
                verify_group_grant(profile, [GROUP])
        profile['Entitlements'].pop('com.apple.security.application-groups')
        for groups in (['group.registered'], ['OTHERTEAM.group'], [GROUP, GROUP + '.extra']):
            with self.subTest(groups=groups), self.assertRaises(SystemExit):
                verify_group_grant(profile, groups)

    def test_profile_certificate_team_identifier_and_capabilities_are_coupled(self):
        for role in (HOST, PACKET):
            for field, value in [('DeveloperCertificates', [b'other']), ('TeamIdentifier', ['OTHERTEAM']),
                                 ('ExpirationDate', datetime.datetime(2000, 1, 1))]:
                infos, rights, profiles = fixture()
                profiles[role][field] = value
                with self.subTest(role=role, field=field), self.assertRaises(SystemExit):
                    verify_activation(infos, rights, profiles, IDENTITY)
            for field, value in [('com.apple.application-identifier', TEAM + '.other'),
                                 ('com.apple.developer.team-identifier', 'OTHERTEAM'),
                                 ('com.apple.developer.networking.networkextension', [])]:
                infos, rights, profiles = fixture()
                profiles[role]['Entitlements'][field] = value
                with self.subTest(role=role, field=field), self.assertRaises(SystemExit):
                    verify_activation(infos, rights, profiles, IDENTITY)

    def test_bundle_metadata_mismatches_fail(self):
        for field, value in [('CFBundleIdentifier', HOST), ('CFBundleVersion', '4'),
                             ('CFBundlePackageType', 'XPC!'), ('NSSystemExtensionUsageDescription', ''),
                             ('NetworkExtension', {})]:
            infos, rights, profiles = fixture()
            infos[PACKET][field] = value
            with self.subTest(field=field), self.assertRaises(SystemExit):
                verify_activation(infos, rights, profiles, IDENTITY)
        infos, rights, profiles = fixture()
        infos[PACKET]['NetworkExtension']['NEMachServiceName'] = GROUP + '.renamed'
        with self.assertRaisesRegex(SystemExit, 'service changed'):
            verify_activation(infos, rights, profiles, IDENTITY)

    def test_prepared_package_uses_actual_plists_and_entitlements(self):
        infos, rights, profiles = fixture()
        with tempfile.TemporaryDirectory() as work:
            app = Path(work) / 'Bimeron Direct.app'
            for role, path in [(HOST, app), (PACKET, app / 'Contents/Library/SystemExtensions' / (PACKET + '.systemextension'))]:
                (path / 'Contents').mkdir(parents=True)
                (path / 'Contents/Info.plist').write_bytes(plistlib.dumps(infos[role]))
            verify_activation_package(app, rights, profiles, IDENTITY)
            path = app / 'Contents/Library/SystemExtensions' / (PACKET + '.systemextension/Contents/Info.plist')
            infos[PACKET]['NetworkExtension']['NEMachServiceName'] = 'OTHERTEAM.service'
            path.write_bytes(plistlib.dumps(infos[PACKET]))
            with self.assertRaises(SystemExit):
                verify_activation_package(app, rights, profiles, IDENTITY)

    @unittest.skipUnless(os.environ.get('BIMERON_DIRECT_PREVIOUS_SIGNED_APP'), 'Requires signed build 4 fixture')
    def test_actual_signed_build4_is_rejected(self):
        with self.assertRaisesRegex(SystemExit, 'provider application groups'):
            verify_activation_package(Path(os.environ['BIMERON_DIRECT_PREVIOUS_SIGNED_APP']),
                                      identity=os.environ['BIMERON_DIRECT_TEST_IDENTITY'])

    @unittest.skipUnless(os.environ.get('BIMERON_DIRECT_TEST_APP'), 'Requires assembled package')
    def test_actual_assembled_package_and_available_profiles(self):
        app = Path(os.environ['BIMERON_DIRECT_TEST_APP'])
        prepared = os.environ.get('BIMERON_DIRECT_TEST_RIGHTS')
        rights = {role: plistlib.loads((Path(prepared) / (name + '.entitlements')).read_bytes())
                  for role, name in [(HOST, 'host'), (PACKET, 'provider')]} if prepared else None
        profile_app = os.environ.get('BIMERON_DIRECT_TEST_PROFILES_FROM')
        profiles = read_profiles(Path(profile_app)) if profile_app else None
        verify_activation_package(app, rights, profiles, os.environ.get('BIMERON_DIRECT_TEST_IDENTITY'))


if __name__ == '__main__':
    unittest.main()
