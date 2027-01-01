import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import discover


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.info = dict(CFBundleIdentifier='com.example.same', CFBundleVersion='23',
                         CFBundleShortVersionString='1.0', DTPlatformName='iphoneos')
        telemetry = patch.object(discover, 'telemetry', return_value={
            'tools': {'Git': 'Available', 'iPhone SDK': '27'}, 'freeGB': 50})
        telemetry.start()
        self.addCleanup(telemetry.stop)

    def scan(self, *extra):
        return discover.discover([self.root, *extra])

    def put(self, path, data):
        out = self.root / path
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_bytes(data)
        return out

    def project(self):
        def config(**settings):
            return dict(name='Release', buildSettings=settings)
        target = dict(name='Demo', productType='com.apple.product-type.application',
                      buildConfigurationList='configs')
        spec = dict(rootObject='root', objects={
            'root': dict(targets=['main', 'other', 'tests'], buildConfigurationList='shared'),
            'shared': dict(buildConfigurations=['sharedSettings']),
            'sharedSettings': config(SDKROOT='iphoneos', DEVELOPMENT_TEAM='TEAM'),
            'main': target,
            'configs': dict(buildConfigurations=['a', 'a', 'b']),
            'a': config(PRODUCT_BUNDLE_IDENTIFIER='com.example.same', MARKETING_VERSION='1.10', CURRENT_PROJECT_VERSION=12),
            'b': config(PRODUCT_BUNDLE_IDENTIFIER='com.example.another', MARKETING_VERSION='1.0', CURRENT_PROJECT_VERSION='$(BUILD)'),
            'other': dict(target, buildConfigurationList='mac'),
            'mac': dict(buildConfigurations=['m']),
            'm': config(SDKROOT='macosx', PRODUCT_BUNDLE_IDENTIFIER='com.example.mac'),
            'tests': dict(target, productType='com.apple.product-type.bundle.unit-test')
        })
        self.put('Demo.xcodeproj/project.pbxproj', json.dumps(spec).encode())
        self.put('Demo.xcworkspace/contents.xcworkspacedata',
                 b'<Workspace><FileRef location="group:Demo.xcodeproj"/></Workspace>')

    def test_projects_are_grouped_by_bundle_with_locations_and_workspace(self):
        self.project()
        self.put('DerivedData/Build/Demo.app/Info.plist', plistlib.dumps(self.info))
        self.put('Build/Demo.app/Info.plist', plistlib.dumps(dict(self.info, DTPlatformName='iphonesimulator')))
        result = self.scan(self.root / 'Build')
        self.assertEqual(len(result['apps']), 2)
        app = next(a for a in result['apps'] if a['bundle'] == 'com.example.same')
        self.assertEqual(app['team'], 'TEAM')
        self.assertEqual(len(app['projects']), 1)
        self.assertEqual(app['projects'][0]['release'], dict(platform='IOS', version='1.10', number='12'))
        other = next(a for a in result['apps'] if a['bundle'] == 'com.example.another')
        self.assertIsNone(other['projects'][0].get('release'))
        self.assertEqual(app['projects'][0]['workspaces'], [str(self.root / 'Demo.xcworkspace')])
        self.assertEqual({b['kind'] for b in app['builds']}, {'device', 'simulator'})
        self.assertEqual(len(app['builds']), 2)
        self.assertEqual(app['id'], next(a['id'] for a in self.scan()['apps'] if a['bundle'] == app['bundle']))

    def test_archive_and_ipa_are_not_extracted_or_double_counted(self):
        props = dict(self.info, ApplicationPath='Applications/Demo.app', Team='TEAM')
        self.put('A.xcarchive/Info.plist', plistlib.dumps(dict(ApplicationProperties=props)))
        self.put('A.xcarchive/Products/Applications/Demo.app/Info.plist', plistlib.dumps(self.info))
        with zipfile.ZipFile(self.root / 'Demo.ipa', 'w') as ipa:
            ipa.writestr('Payload/Demo.app/Info.plist', plistlib.dumps(self.info))
            ipa.writestr('Payload/Demo.app/Watch/Watch.app/Info.plist', b'invalid')
        app, = self.scan()['apps']
        self.assertEqual(len(app['builds']), 2)
        self.assertEqual({b['kind'] for b in app['builds']}, {'archive', 'ipa'})
        self.assertFalse((self.root / 'Payload').exists())

    def test_worktree_dry_run_and_derived_products_keep_provenance(self):
        prefix = 'Example/.testfleet/worktree/.testfleet/'
        self.put(prefix + 'App.xcarchive/Info.plist',
                 plistlib.dumps(dict(ApplicationProperties=self.info)))
        self.put('Example/.testfleet/DerivedData/Release/Demo.app/Info.plist', plistlib.dumps(self.info))
        for folder in [prefix + 'export-dryrun/', 'Example/export-dryrun/']:
            path = self.root / folder / 'Demo.ipa'
            path.parent.mkdir(parents=True, exist_ok=True)
            with zipfile.ZipFile(path, 'w') as ipa:
                ipa.writestr('Payload/Demo.app/Info.plist', plistlib.dumps(self.info))
        app, = self.scan()['apps']
        self.assertCountEqual([(b['kind'], b.get('purpose')) for b in app['builds']], [
            ('archive', 'staging'), ('device', 'staging'), ('ipa', 'dry-run'), ('ipa', None)])

    def test_teams_and_unassigned_builds_stay_separate(self):
        for team in ['ONE', 'TWO']:
            self.put(team + '.xcarchive/Info.plist',
                     plistlib.dumps(dict(ApplicationProperties=dict(self.info, Team=team))))
        self.put('Demo.app/Info.plist', plistlib.dumps(self.info))
        result = self.scan()
        self.assertEqual({app['team'] for app in result['apps']}, {'', 'ONE', 'TWO'})
        self.assertEqual(len({app['id'] for app in result['apps']}), 3)
        self.assertTrue(result['diagnostics'])

    def test_invalid_metadata_and_missing_folder_report_without_paths(self):
        self.put('Broken.app/Info.plist', b'<?xml version="1.0"?><plist><dict>')
        self.put('Bad.ipa', b'bad')
        self.put('External.xcarchive/Info.plist', plistlib.dumps(dict(
            ApplicationProperties=dict(self.info, ApplicationPath='../Other.app'))))
        self.put('node_modules/Example.app/Info.plist', plistlib.dumps(self.info))
        (self.root / 'Loop').symlink_to(self.root)
        (self.root / 'Link.app').symlink_to(self.root / 'node_modules/Example.app')
        result = self.scan(self.root / 'missing')
        self.assertFalse(result['apps'])
        self.assertNotIn(str(self.root), json.dumps(result['diagnostics']))
        self.assertIn('Some items skipped', [d['title'] for d in result['diagnostics']])

    def test_nested_build_project_and_test_runner_are_excluded(self):
        self.project()
        output = self.root / '.build'
        output.mkdir()
        (self.root / 'Demo.xcodeproj').rename(output / 'Demo.xcodeproj')
        self.put('.build/Demo.app/Info.plist', plistlib.dumps(self.info))
        self.put('.build/Runner.app/Info.plist', plistlib.dumps(dict(
            self.info, CFBundleIdentifier='com.example.demo.uitests.xctrunner')))
        app, = self.scan()['apps']
        self.assertEqual(app['projects'], [])
        self.assertEqual(len(app['builds']), 1)
        self.assertEqual(len(discover.discover([output])['apps']), 2)

    def test_literal_xcodegen_only_includes_ios_application(self):
        self.put('project.yml', b"""targets:
  Relay:
    type: application
    platform: iOS
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: "com.example.relay"
        DEVELOPMENT_TEAM: TEAM
        MARKETING_VERSION: "2.1.0"
        CURRENT_PROJECT_VERSION: 5
  Widget:
    type: app-extension
    platform: iOS
    settings:
      PRODUCT_BUNDLE_IDENTIFIER: com.example.relay.widget
""")
        app, = self.scan()['apps']
        self.assertEqual(app['bundle'], 'com.example.relay')
        self.assertEqual(app['name'], 'Relay')
        self.assertEqual(app['projects'][0]['release'], dict(platform='IOS', version='2.1.0', number='5'))
        self.assertEqual(app['team'], 'TEAM')

    def test_partial_inventory_is_marked(self):
        self.project()
        with patch.object(discover, 'MAX_ITEMS', 1):
            self.assertTrue(self.scan()['truncated'])

    @unittest.skipUnless(shutil.which('git'), 'git required')
    def test_git_status_and_repository_filter_guard(self):
        self.project()
        def git(*args):
            subprocess.check_call(['/usr/bin/git', *args], cwd=self.root, stdout=subprocess.DEVNULL)
        git('init', '-q', '-b', 'main')
        git('add', '.')
        git('-c', 'user.name=Local', '-c', 'user.email=local@example.com', '-c', 'commit.gpgsign=false',
            'commit', '-q', '-m', 'test')
        self.put('New.swift', b'')
        repo = self.scan()['apps'][0]['projects'][0]
        self.assertEqual(repo['branch'], 'main')
        self.assertEqual(repo['dirty'], 1)
        self.assertEqual(repo['repo'], str(self.root))
        self.assertIsNone(repo['ahead'])
        git('config', 'filter.demo.clean', 'touch marker')
        self.put('.gitattributes', b'* filter=demo\n')
        self.assertIsNone(self.scan()['apps'][0]['projects'][0]['dirty'])
        self.assertFalse((self.root / 'marker').exists())


if __name__ == '__main__':
    unittest.main()
