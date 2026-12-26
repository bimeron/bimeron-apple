#!/usr/bin/env python3
"""Offline direct distribution signing preflight tests."""
import datetime
import hashlib
import runpy
import unittest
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


if __name__ == '__main__':
    unittest.main()
