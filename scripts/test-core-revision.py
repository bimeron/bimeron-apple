#!/usr/bin/env python3
"""Exercise release identity, local overrides and provider compatibility offline."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import core_revision as core


class CoreSourceTests(unittest.TestCase):
    def test_reviewed_pin_is_the_canonical_061_release(self):
        self.assertEqual(core.TAG, 'v0.6.1')
        self.assertEqual(core.TAG_REVISION, '45ec5fbe262c9e1edef7f260e1a48398196cbe2b')
        self.assertEqual(core.REVISION, core.TAG_REVISION)
        self.assertEqual(core.version_for(core.REVISION), '0.6.1')

    def test_development_build_version_is_explicit_and_never_doubled(self):
        self.assertEqual(core.version_for(core.REVISION), '0.6.1')
        self.assertEqual(core.version_for(core.REVISION, development=True), '0.6.1-dev')
        with patch.multiple(core, TAG='v2.3.4', TAG_REVISION='1' * 40, REVISION='2' * 40):
            self.assertEqual(core.version_for('2' * 40, development=True), '2.3.4-dev')
        self.assertEqual(core.version_for('f' * 40, development=True), '0.0.0-local-dev')

    def test_stop_ack_mode_cannot_escape_the_development_app_extension(self):
        self.assertFalse(core.uses_development_stop_ack({}))
        self.assertFalse(core.uses_development_stop_ack(dict(APPLE_EXTENSION_KIND='system-extension')))
        self.assertTrue(core.uses_development_stop_ack(dict(APPLE_DEV_STOP_ACK='1', APPLE_EXTENSION_KIND='app-extension')))
        for env in ({'APPLE_DEV_STOP_ACK': '1'},
                    dict(APPLE_DEV_STOP_ACK='1', APPLE_EXTENSION_KIND='system-extension'),
                    dict(APPLE_DEV_STOP_ACK='arbitrary', APPLE_EXTENSION_KIND='app-extension')):
            with self.subTest(env=env), self.assertRaises(ValueError):
                core.uses_development_stop_ack(env)

    def test_release_and_descendant_have_distinct_versions(self):
        tag, child = '1' * 40, '2' * 40
        with patch.multiple(core, TAG='v2.3.4', TAG_REVISION=tag, REVISION=child), \
                patch.object(core.subprocess, 'check_output', side_effect=[tag, tag, child, tag, child, tag]), \
                patch.object(core.subprocess, 'run') as git:
            git.return_value.returncode = 0
            self.assertEqual(core.verify_source('.', tag), '2.3.4')
            self.assertEqual(core.verify_source('.', child), '2.3.4-dev')
            self.assertEqual(git.call_args.args[0][-4:], ['merge-base', '--is-ancestor', tag, child])
            git.return_value.returncode = 1
            with self.assertRaisesRegex(ValueError, 'descend'):
                core.verify_source('.', child)

    def test_moved_tag_and_unreviewed_commit(self):
        other = 'f' * 40
        with patch.object(core.subprocess, 'check_output', side_effect=[core.REVISION, other, other]) as git:
            with self.assertRaisesRegex(ValueError, 'reviewed release'):
                core.verify_source('.', core.REVISION)
            self.assertEqual(git.call_args.args[0][-1], 'refs/tags/' + core.TAG + '^{commit}')
            self.assertEqual(core.verify_source('.', other), '0.0.0-local-dev')

    def test_missing_abi_and_wrong_runtime_version(self):
        with tempfile.TemporaryDirectory() as temporary:
            build = Path(temporary)
            (build / 'bridge').mkdir()
            (build / 'bridge/libBimeronCore.h').write_text('RLCheckXrayRecord(')
            response = json.dumps(dict(version='1.0.0-dev', go_version='go1.26.12', platform='darwin'))
            with patch.object(core.subprocess, 'check_output', return_value=response):
                with self.assertRaisesRegex(ValueError, 'RLStopKnown'):
                    core.verify_provider(build, '1.0.0-dev', 'go1.26.12')
                with self.assertRaisesRegex(ValueError, 'mismatch'):
                    core.verify_provider(build, '1.0.0', 'go1.26.12')


if __name__ == '__main__':
    unittest.main()
