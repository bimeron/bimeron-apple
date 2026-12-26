#!/usr/bin/env python3
"""Check the macOS command surfaces without launching the app."""
from pathlib import Path
import re
import unittest

SOURCES = Path(__file__).resolve().parents[1] / 'Sources'


class CommandExclusions(unittest.TestCase):
    def test_development_and_windows_commands_absent_from_gui(self):
        for name in ('BimeronApp', 'MainWindow', 'MenuBarContent', 'SettingsView',
                     'ProfilesView', 'AddProfileView', 'EditorView', 'AboutView'):
            with self.subTest(surface=name):
                source = (SOURCES / 'BimeronApp' / (name + '.swift')).read_text()
                self.assertNotRegex(
                    source.lower(),
                    r'ikev2|wintun|\.msi\b|\buac\b|system.?service|'
                    r'(?:create|reset).{0,16}(?:tun|adapter)|'
                    r'(?:choose|select|browse|pick|override).{0,12}core|coreselection',
                )

    def test_ikev2_absent_from_add_and_editor_protocol_sources(self):
        for name in ('AccessProtocol', 'EditorProtocol'):
            with self.subTest(protocols=name):
                source = (SOURCES / 'BimeronModel' / (name + '.swift')).read_text()
                self.assertIsNone(re.search('ikev2', source, re.IGNORECASE))


if __name__ == '__main__':
    unittest.main()
