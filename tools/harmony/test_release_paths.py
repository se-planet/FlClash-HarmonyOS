import io
import unittest
import zipfile
from unittest.mock import patch
from release_paths import check_release_paths


class ReleasePaths(unittest.TestCase):
    def check(self, data, filename='libs/arm/libtest.so'):
        with zipfile.ZipFile(io.BytesIO(), 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr(filename, data)
            check_release_paths(archive)

    def test_system_and_remapped_paths(self):
        self.check(b'/src/cargo/lib.rs /src/concord/out/file.cc /system/lib64/')

    def test_home_feature_module_is_not_an_absolute_path(self):
        self.check(b'entry/ets/features/home/FirstUse; crates/platform/src/home/env.rs')

    def test_cached_artifact_from_other_home(self):
        for mark in [b'/' + b'Users/', b'/' + b'home/', b'/' + b'var/folders/']:
            with self.subTest(mark=mark), self.assertRaisesRegex(ValueError, 'Local build path'):
                self.check(b'ELF\x00' + mark + b'machine/private/src/lib.rs\0')

    @patch.dict('os.environ', {'FLOW_BUILD_DIR': '/builder/cache path'})
    def test_custom_cache_is_not_logged(self):
        with self.assertRaises(ValueError) as error:
            self.check(b'/builder/cache path/build.cpp', 'ets/modules.abc')
        self.assertNotIn('cache path', str(error.exception))
