"""验证跨端版本同步、安卓升级编号与只读发布检查。"""

import json
from pathlib import Path
import tempfile
import unittest

import version


class VersionTests(unittest.TestCase):
    def setUp(self) -> None:
        # 每个测试使用独立的临时仓库，避免触碰真实工程和签名配置。
        self.temp = tempfile.TemporaryDirectory(prefix="codex-remote-version-")
        self.root = Path(self.temp.name).resolve()
        self.addCleanup(self.cleanup_fixture)
        files = {
            "VERSION": "0.3.0\n",
            "Cargo.toml": '[package]\nname = "codex-remote"\n# 中文注释应保留。\nversion = "0.2.5"\n\n[dependencies]\nother = "1"\n',
            "Cargo.lock": 'version = 4\n\n[[package]]\nname = "codex-remote"\nversion = "0.2.5"\n\n[[package]]\nname = "other"\nversion = "1.2.3"\n',
            "APP/pubspec.yaml": "name: codex_remote\nversion: 0.1.8+9\n",
            "web/package.json": json.dumps({"name": "codex-remote-web", "version": "0.2.0"}, indent=2) + "\n",
            "web/package-lock.json": json.dumps({
                "name": "codex-remote-web", "version": "0.2.0", "lockfileVersion": 3,
                "packages": {"": {"version": "0.2.0"}, "node_modules/other": {"version": "1.2.3"}},
            }, indent=2) + "\n",
        }
        for name, content in files.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(content.encode("utf-8"))

    def cleanup_fixture(self) -> None:
        # 清理前核对绝对路径，确保递归删除只作用于本测试创建的临时目录。
        assert self.root.parent == Path(tempfile.gettempdir()).resolve()
        assert self.root.name.startswith("codex-remote-version-")
        self.temp.cleanup()

    def snapshot(self) -> dict[str, bytes]:
        return {name: (self.root / name).read_bytes() for name in version.FILES}

    def test_unifies_versions_without_changing_dependency_versions(self) -> None:
        target, build, changed = version.synchronize(self.root)
        self.assertEqual((target, build), ("0.3.0", 10))
        self.assertEqual(version.check_versions(self.root, "v0.3.0"), "0.3.0")
        self.assertIn("APP/pubspec.yaml", changed)
        self.assertIn('version = "1.2.3"', (self.root / "Cargo.lock").read_text(encoding="utf-8"))
        web_lock = json.loads((self.root / "web/package-lock.json").read_text(encoding="utf-8"))
        self.assertEqual(web_lock["packages"]["node_modules/other"]["version"], "1.2.3")
        self.assertIn("中文注释应保留", (self.root / "Cargo.toml").read_text(encoding="utf-8"))

    def test_repeated_sync_is_noop_and_next_release_increments_build_once(self) -> None:
        version.synchronize(self.root)
        previous = self.snapshot()
        self.assertEqual(version.synchronize(self.root), ("0.3.0", 10, []))
        self.assertEqual(previous, self.snapshot())
        self.assertEqual(version.synchronize(self.root, "0.3.1")[:2], ("0.3.1", 11))
        self.assertEqual(version.check_versions(self.root, "v0.3.1"), "0.3.1")

    def test_same_version_rebuild_requires_increasing_android_number(self) -> None:
        version.synchronize(self.root)
        for invalid in (0, 9, 10, version.MAX_ANDROID_BUILD + 1):
            with self.subTest(build=invalid), self.assertRaises(ValueError):
                version.synchronize(self.root, build_number=invalid)
        self.assertEqual(version.synchronize(self.root, build_number=20)[:2], ("0.3.0", 20))

    def test_rejects_four_part_versions_and_downgrades_without_writes(self) -> None:
        version.synchronize(self.root)
        previous = self.snapshot()
        for target in ("0.3.0.10", "v0.3.0", "00.3.0", "0.2.9", "0.3.0+10"):
            with self.subTest(target=target), self.assertRaises(ValueError):
                version.synchronize(self.root, target)
            self.assertEqual(previous, self.snapshot())

    def test_mismatched_tag_is_rejected_without_writes(self) -> None:
        version.synchronize(self.root)
        previous = self.snapshot()
        for tag in ("v0.2.5", "0.3.0", "v0.3.0.10"):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                version.check_versions(self.root, tag)
        self.assertEqual(previous, self.snapshot())

    def test_detects_both_web_lock_version_fields(self) -> None:
        version.synchronize(self.root)
        path = self.root / "web/package-lock.json"
        correct = path.read_bytes()
        for field in ("root", "package"):
            web_lock = json.loads(correct)
            if field == "root":
                web_lock["version"] = "0.2.0"
            else:
                web_lock["packages"][""]["version"] = "0.2.0"
            path.write_text(json.dumps(web_lock), encoding="utf-8")
            with self.subTest(field=field), self.assertRaises(ValueError):
                version.check_versions(self.root)
        path.write_bytes(correct)

    def test_invalid_manifest_does_not_partially_update_other_files(self) -> None:
        (self.root / "web/package-lock.json").write_text("{broken", encoding="utf-8")
        previous = self.snapshot()
        with self.assertRaises(ValueError):
            version.synchronize(self.root)
        self.assertEqual(previous, self.snapshot())

    def test_preserves_crlf_and_utf8_in_existing_manifests(self) -> None:
        for name in version.FILES[1:]:
            path = self.root / name
            path.write_bytes(path.read_bytes().replace(b"\n", b"\r\n"))
        version.synchronize(self.root)
        for name in version.FILES[1:]:
            content = (self.root / name).read_bytes()
            self.assertIn(b"\r\n", content)
            self.assertNotIn(b"\n", content.replace(b"\r\n", b""))
        self.assertEqual(version.check_versions(self.root), "0.3.0")


if __name__ == "__main__":
    unittest.main()
