"""验证跨端版本同步、安卓和鸿蒙各自的升级编号与只读发布检查。"""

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
            "HarmonyOS/AppScope/app.json5": (
                '{\n  "app": { "versionCode": 10002, "versionName": "0.2.5", "vendor": "测试" }\n}\n'
            ),
            "HarmonyOS/oh-package.json5": (
                '{ "modelVersion": "6.0.0", "version": "0.2.5", "dependencies": {"other":"1.2.3"} }\n'
            ),
            "HarmonyOS/entry/oh-package.json5": '{ "name": "entry", "version": "0.2.5" }\n',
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

    def harmony_build(self) -> int:
        return json.loads((self.root / "HarmonyOS/AppScope/app.json5").read_bytes())["app"]["versionCode"]

    def test_unifies_versions_without_changing_dependency_versions(self) -> None:
        original = self.snapshot()
        target, build, changed = version.synchronize(self.root)
        self.assertEqual((target, build), ("0.3.0", 10))
        self.assertEqual(version.check_versions(self.root, "v0.3.0"), "0.3.0")
        self.assertIn("APP/pubspec.yaml", changed)
        self.assertIn('version = "1.2.3"', (self.root / "Cargo.lock").read_text(encoding="utf-8"))
        self.assertIn("中文注释应保留", (self.root / "Cargo.toml").read_text(encoding="utf-8"))
        # 三份鸿蒙清单都要更新，原来的 modelVersion、依赖、厂商和单行排版应原样保留。
        for name in ("HarmonyOS/AppScope/app.json5", "HarmonyOS/oh-package.json5", "HarmonyOS/entry/oh-package.json5"):
            self.assertIn(name, changed)
            expected = original[name].replace(b"0.2.5", b"0.3.0").replace(b"10002", b"10003")
            self.assertEqual((self.root / name).read_bytes(), expected)

    def test_repeated_sync_is_noop_and_next_release_increments_build_once(self) -> None:
        version.synchronize(self.root)
        previous = self.snapshot()
        self.assertEqual(version.synchronize(self.root), ("0.3.0", 10, []))
        self.assertEqual(previous, self.snapshot())
        self.assertEqual(version.synchronize(self.root, "0.3.1")[:2], ("0.3.1", 11))
        self.assertEqual(self.harmony_build(), 10004)
        self.assertEqual(version.check_versions(self.root, "v0.3.1"), "0.3.1")

    def test_same_version_rebuild_requires_increasing_android_number(self) -> None:
        version.synchronize(self.root)
        for invalid in (0, 9, 10, version.MAX_ANDROID_BUILD + 1):
            with self.subTest(build=invalid), self.assertRaises(ValueError):
                version.synchronize(self.root, build_number=invalid)
        self.assertEqual(version.synchronize(self.root, build_number=20)[:2], ("0.3.0", 20))
        self.assertEqual(self.harmony_build(), 10003)

    def test_harmony_rebuild_has_independent_increasing_code(self) -> None:
        version.synchronize(self.root)
        self.assertEqual(version.synchronize(self.root, harmony_build_number=10010),
                         ("0.3.0", 10, ["HarmonyOS/AppScope/app.json5"]))
        previous = self.snapshot()
        for invalid in (0, 10009, 10010, 2_147_483_648):
            with self.subTest(code=invalid), self.assertRaises(ValueError):
                version.synchronize(self.root, "0.3.1", harmony_build_number=invalid)
            self.assertEqual(previous, self.snapshot())
        version.synchronize(self.root, harmony_build_number=2_147_483_647)
        previous = self.snapshot()
        with self.assertRaises(ValueError):
            version.synchronize(self.root, "0.3.1")
        self.assertEqual(previous, self.snapshot())

    def test_harmony_only_catchup_does_not_increase_android_number(self) -> None:
        version.synchronize(self.root)
        app = self.root / "HarmonyOS/AppScope/app.json5"
        app.write_bytes(app.read_bytes().replace(b"0.3.0", b"0.2.9"))
        self.assertEqual(version.synchronize(self.root), ("0.3.0", 10, ["HarmonyOS/AppScope/app.json5"]))
        self.assertEqual(self.harmony_build(), 10004)
        app.write_bytes(app.read_bytes().replace(b"0.3.0", b"0.3.1"))
        previous = self.snapshot()
        with self.assertRaises(ValueError):
            version.synchronize(self.root)
        self.assertEqual(previous, self.snapshot())

    def test_invalid_harmony_code_blocks_check_and_sync_without_writes(self) -> None:
        version.synchronize(self.root)
        app = self.root / "HarmonyOS/AppScope/app.json5"
        original = app.read_bytes()
        for code in (b'0', b'-1', b'"10003"', b'true', b'1.5', b'2147483648', b'10003, "versionCode": 10004'):
            with self.subTest(code=code):
                app.write_bytes(original.replace(b"10003", code))
                previous = self.snapshot()
                with self.assertRaises(ValueError):
                    version.check_versions(self.root)
                with self.assertRaises(ValueError):
                    version.synchronize(self.root, "0.3.1")
                self.assertEqual(previous, self.snapshot())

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

    def test_detects_mismatched_host_and_app_versions(self) -> None:
        version.synchronize(self.root)
        # 分别模拟只更新了部分文件，确保主机清单、锁文件和客户端清单都会参与校验。
        for name in ("Cargo.toml", "Cargo.lock", "APP/pubspec.yaml", "HarmonyOS/AppScope/app.json5",
                     "HarmonyOS/oh-package.json5", "HarmonyOS/entry/oh-package.json5"):
            path = self.root / name
            correct = path.read_bytes()
            with self.subTest(name=name):
                path.write_bytes(correct.replace(b"0.3.0", b"0.2.9"))
                with self.assertRaisesRegex(ValueError, name):
                    version.check_versions(self.root)
                path.write_bytes(correct)

    def test_arm64_version_code_leaves_room_for_abi_offset(self) -> None:
        # 末尾的可用编号能正常发布，继续递增时禁止生成超过平台上限的分包版本码。
        _, number, _ = version.synchronize(self.root, build_number=version.MAX_ANDROID_BUILD)
        self.assertEqual(number + 2_000, 2_100_000_000)
        previous = self.snapshot()
        with self.assertRaises(ValueError):
            version.synchronize(self.root, "0.3.1")
        self.assertEqual(previous, self.snapshot())

    def test_invalid_manifest_does_not_partially_update_other_files(self) -> None:
        (self.root / "APP/pubspec.yaml").write_text("version: invalid\n", encoding="utf-8")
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
