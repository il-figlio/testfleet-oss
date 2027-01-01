"""Offline checks. python3 -B -m unittest discover -s Remote -p test_lab.py"""
import argparse
import json
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import uuid
from pathlib import Path

import lab


class LabTests(unittest.TestCase):
    bundle = 'com.example.demo'

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        for key in ['ROOT', 'APPS']:
            (root / key).mkdir()
            option = patch.object(lab, key, root / key)
            option.start()
            self.addCleanup(option.stop)
        self.args = argparse.Namespace(bundle=self.bundle, build='4', previous=None,
                                       report=None, device='Phone')
        self.app('4')

    def app(self, number, name='Demo.app', platform='iphonesimulator'):
        app = lab.APPS / number / name
        app.mkdir(parents=True)
        info = dict(CFBundleIdentifier=self.bundle, CFBundleVersion=number,
                    DTPlatformName=platform, CFBundleExecutable='Demo')
        (app / 'Info.plist').write_bytes(plistlib.dumps(info))
        (app / 'Demo').write_bytes(b'no hook')

    def test_ambiguous_apps_devices_and_traversal(self):
        self.app('5', platform='iphoneos')
        self.app('4', 'duplicate.app')
        self.assertEqual(lab.catalog(), {})
        self.args.build = '../4'
        with self.assertRaises(lab.LabError), patch.object(lab, 'sim') as sim:
            lab.simulate(self.args)
        sim.assert_not_called()

    def test_two_runtimes_at_the_same_version_keep_both_phones(self):
        def runtime(name, phone, version='27.2'):
            return dict(name='iOS ' + version, identifier=name, version=version,
                        isAvailable=True, supportedDeviceTypes=[dict(name=phone, identifier=phone)])
        result = dict(runtimes=[runtime('regular', 'iPhone 17 Pro'), runtime('fold', 'iPhone Duo'),
                                runtime('old', 'iPhone 13', '26.1')])
        with patch.object(lab, 'sim', return_value=json.dumps(result)):
            self.assertEqual(set(lab.ios()[1]), {'iPhone Duo', 'iPhone 17 Pro'})
            self.assertEqual(lab.ios('iPhone 17 Pro')[0]['identifier'], 'regular')
            self.assertEqual(lab.ios('iPhone Duo')[0]['identifier'], 'fold')

    def test_inventory_disables_replay(self):
        with patch.object(lab, 'ios', return_value=(None, {})), patch.object(lab, 'sim', return_value='{"devices":{}}'):
            self.assertFalse(lab.inventory()['apps'][0]['replay'])

    def test_changed_version_rejected_before_device_creation(self):
        self.args.version = '2.0'
        with patch.object(lab, 'sim') as sim:
            with self.assertRaisesRegex(lab.LabError, 'version changed'):
                lab.simulate(self.args)
            sim.assert_not_called()

    def test_downgrade_rejected_before_device_creation(self):
        self.app('5')
        self.args.previous = '5'
        with self.assertRaises(lab.LabError):
            lab.simulate(self.args)

    def test_reports_rejected_before_device_creation(self):
        self.args.report = str(uuid.uuid4())
        with patch.object(lab, 'sim') as sim:
            with self.assertRaisesRegex(lab.LabError, 'unavailable'):
                lab.simulate(self.args)
            sim.assert_not_called()

    def test_expiry_only_removes_old_report_captures(self):
        for report in [None, 'seed']:
            folder = lab.ROOT / str(report)
            folder.mkdir()
            lab.record(folder, dict(report=report, at=1))
            (folder / 'after.png').touch()
            (folder / 'preview.png').touch()
        self.assertEqual(lab.history(), [dict(report=None, at=1)])
        self.assertEqual(list((lab.ROOT / 'seed').glob('*.png')), [])
        self.assertTrue((lab.ROOT / 'None' / 'after.png').exists())

    def test_simulator_cleanup_on_failure(self):
        ident = str(uuid.uuid4()).upper()
        with patch.object(lab, 'ios', return_value=({'name':'iOS', 'identifier':'runtime'}, {'Phone':'type'})), \
             patch.object(lab, 'sim', side_effect=[ident, lab.LabError('boot failed'), '']) as sim:
            record = lab.simulate(self.args)
        sim.assert_called_with('delete', ident)
        self.assertEqual(record['status'], 'Failed')
        self.assertEqual(record['error'], 'boot failed')

    def test_preview_requires_lab_owned_booted_device(self):
        ident = str(uuid.uuid4())
        folder = lab.ROOT / ident
        folder.mkdir()
        lab.record(folder, dict(id=ident, status='Running', at=lab.time.time()*1000))
        (folder / 'device').write_text('existing-device')
        listing = json.dumps(dict(devices={'iOS':[dict(name='Personal', state='Booted',
                                                       udid='existing-device')]}))
        with patch.object(lab, 'sim', return_value=listing), patch.object(lab.subprocess, 'run') as run:
            with self.assertRaises(lab.LabError):
                lab.preview(ident)
            run.assert_not_called()

    def test_recent_report_is_hidden(self):
        folder = lab.ROOT / 'report'
        folder.mkdir()
        lab.record(folder, dict(report='private', at=lab.time.time()*1000))
        self.assertEqual(lab.history(), [])
