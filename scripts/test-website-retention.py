"""离线验证官网发布、历史下载、验收失败和回滚。"""
import contextlib
import io
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

from release import website_origin as origin


class WebsiteRetentionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.releases = self.root / 'releases'
        self.site = self.root / 'live'
        self.previous = self.releases / '20261215-0.9.23-build109'
        self.current = self.releases / '20261215-0.9.24-build110'
        self.next = self.releases / '20261216-0.9.25-build111'
        self.stage = self.root / 'stage'
        for version, directory in enumerate([self.previous, self.current, self.stage], 23):
            files = {'index.html': str(version), 'download/index.html': 'download',
                     'updates/appcast.xml': str(version), 'downloads/old.dmg': 'old',
                     f'downloads/{version}.dmg': str(version)}
            if directory != self.stage:
                files['b97/legacy.dmg'] = 'legacy'
            for name, content in files.items():
                path = directory / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content)
            origin.write_manifest(directory, {name: origin.digest(directory / name) for name in files})
        self.site.symlink_to(self.current)

    def publish(self, fail=False):
        def respond(**request):
            if 'upload' in request:
                self.assertEqual(list(request['backups']), [self.previous.name])
                for name, digest in origin.verify(self.stage).items():
                    if request['current'].get(name) != digest:
                        dest = Path(request['upload']) / name
                        dest.parent.mkdir(exist_ok=True, parents=True)
                        shutil.copyfile(self.stage / name, dest)
                shutil.copyfile(self.stage / origin.MANIFEST, Path(request['upload']) / origin.MANIFEST)
            else:
                self.assertTrue(self.previous.exists())
                self.assertEqual(self.site.resolve(), self.next)
                if fail:
                    raise RuntimeError('模拟公网验收失败')

        with patch.object(origin, 'exchange', respond), contextlib.redirect_stdout(io.StringIO()):
            origin.publish(self.site, self.releases, 'deploy', self.next.name)

    def test_retention_and_rollback(self):
        unrelated = self.releases / 'manual-backup'
        unrelated.mkdir()
        self.publish()
        self.assertEqual(set(self.releases.iterdir()), {self.current, self.next, unrelated})
        for name in ('downloads/old.dmg', 'downloads/24.dmg', 'b97/legacy.dmg'):
            self.assertTrue((self.current / name).samefile(self.site / name))
        with patch.object(origin, 'exchange'), contextlib.redirect_stdout(io.StringIO()):
            origin.publish(self.site, self.releases, 'rollback', self.current.name)
        self.assertEqual((self.site / 'updates/appcast.xml').read_text(), '24')
        self.assertTrue((self.site / 'downloads/25.dmg').samefile(self.next / 'downloads/25.dmg'))
        origin.verify(self.current)
        origin.verify(self.next)

    def test_install_preserves_manifest_digest_for_local_backup(self):
        manifest = self.stage / origin.MANIFEST
        # 本机生成的清单可能按目录遍历顺序排列。
        lines = manifest.read_bytes().splitlines(keepends=True)
        lines.sort(key=lambda line: line.split(b'  ./', 1)[1], reverse=True)
        manifest.write_bytes(b''.join(lines))
        origin.install(self.next, self.current, {}, self.stage)
        self.assertEqual(origin.digest(self.next / origin.MANIFEST), origin.digest(manifest))

    def test_public_failure_reverts_without_pruning(self):
        with self.assertRaisesRegex(RuntimeError, '公网'):
            self.publish(fail=True)
        self.assertEqual(self.site.resolve(), self.current)
        self.assertEqual(set(self.releases.iterdir()), {self.current, self.previous})
        self.publish()

    def test_same_url_cannot_change_content(self):
        with self.assertRaises(ValueError):
            origin.include_history({'downloads/old.dmg': 'changed'}, origin.verify(self.current))

    def test_broken_rollback_stays_offline(self):
        (self.previous / 'downloads/old.dmg').write_text('corrupt')
        with self.assertRaises(ValueError):
            origin.publish(self.site, self.releases, 'rollback', self.previous.name)
        self.assertEqual(self.site.resolve(), self.current)


if __name__ == '__main__':
    unittest.main()
