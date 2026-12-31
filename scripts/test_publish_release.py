"""在临时目录中模拟 GitHub Release，不使用实际凭据或网络。"""
from contextlib import chdir
import hashlib
import json
from pathlib import Path
import struct
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import publish_release as release
from verify_hap import verify_hap


HAP = Path("codex-remote-client-harmonyos-unsigned.hap")


def write_hap(*, extra=None, **changes):
    """用真实的 HAP 清单结构构造最小测试包，不读取本机证书或曾安装的真机包。"""
    app = dict(bundleName="dev.codexremote.client", versionName="1.2.3", versionCode=10003,
               buildMode="release", debug=False)
    app.update(changes)
    module = dict(name="entry", type="entry", mainElement="EntryAbility")
    pack_app = dict(bundleName=app["bundleName"], version=dict(name=app["versionName"], code=app["versionCode"]))
    with zipfile.ZipFile(HAP, "w") as hap:
        hap.writestr("module.json", json.dumps(dict(app=app, module=module)))
        hap.writestr("pack.info", json.dumps(dict(summary=dict(app=pack_app))))
        hap.writestr("ets/modules.abc", b"abc")
        hap.writestr("resources.index", b"index")
        hap.writestr("resources/base/media/launcher_foreground.png", b"png")
        if extra:
            hap.writestr(extra, b"private")


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(chdir(self.enterContext(tempfile.TemporaryDirectory())))
        self.run = self.enterContext(patch("publish_release.subprocess.run"))
        for filename in release.PACKAGES:
            Path(filename).write_bytes(filename.encode())
        write_hap()

    def test_new_release(self):
        self.run.return_value.returncode = 1
        release.publish("owner/repo", "v1.2.3")
        args = self.run.call_args.args[0]
        self.assertEqual(args[:4], ["gh", "release", "create", "v1.2.3"])
        self.assertIn("--generate-notes", args)
        guide = args[args.index("--notes") + 1]
        checksums = Path("SHA256SUMS.txt").read_text().splitlines()
        self.assertEqual(len(checksums), 5)
        self.assertIn("codex-remote-client-windows-x64.zip", args)
        self.assertIn(HAP.name, args)
        self.assertIn("未签名", guide)
        self.assertIn("自行签名", guide)
        for filename in (*release.PACKAGES, release.CHECKSUMS):
            self.assertIn(filename, args)
            self.assertIn(f"https://github.com/owner/repo/releases/download/v1.2.3/{filename}", guide)
        for name in release.PACKAGES:
            self.assertIn(f"{hashlib.sha256(Path(name).read_bytes()).hexdigest()}  {name}", checksums)

    def test_version_notes_appear_once_below_downloads(self):
        # 模拟不同标签共用发布脚本，确保旧版中文说明不会出现在新版本中。
        with patch.object(release, "NOTES_DIR", Path.cwd()):
            Path("v1.2.3.md").write_text("## 本次更新\n\n支持网页预览。\n", encoding="utf-8")
            self.run.return_value.returncode = 1
            release.publish("owner/repo", "v1.2.3")
            args = self.run.call_args.args[0]
            body = args[args.index("--notes") + 1]
            self.assertIn(release.END + "\n\n## 本次更新", body)
            self.assertNotIn("支持网页预览", release.notes("owner/repo", "v1.2.4"))
            edited = body + "\n\n手工补充"
            self.assertEqual(release.notes("owner/repo", "v1.2.3", edited), edited)

    def test_rerun_preserves_manual_and_generated_notes(self):
        self.run.return_value.returncode = 0
        old = "手写说明\n\n## What's Changed\n* One fix"
        for previous in (old, release.notes("owner/repo", "v1.2.3", old)):
            self.run.return_value.stdout = json.dumps({"body": previous}).encode()
            release.publish("owner/repo", "v1.2.3")
            upload, edit = self.run.call_args_list[-2:]
            self.assertIn("--clobber", upload.args[0])
            self.assertEqual(upload.args[0].count(HAP.name), 1)
            self.assertIn(release.CHECKSUMS, upload.args[0])
            self.assertEqual(edit.args[0][2], "edit")
            result = edit.kwargs["input"].decode()
            self.assertEqual(result.count(release.START), 1)
            self.assertEqual(result.count(f"https://github.com/owner/repo/releases/download/v1.2.3/{HAP.name}"), 1)
            self.assertTrue(result.endswith(old))

    def test_missing_or_empty_client_blocks_publication(self):
        client = Path("codex-remote-client-windows-x64.zip")
        client.write_bytes(b"")
        with self.assertRaises(ValueError):
            release.publish("owner/repo", "v1.2.3")
        client.unlink()
        with self.assertRaises(FileNotFoundError):
            release.publish("owner/repo", "v1.2.3")
        self.run.assert_not_called()

    def test_hap_must_match_manifest_version_code(self):
        verify_hap(HAP, "v1.2.3", 10003)
        with self.assertRaisesRegex(ValueError, "versionCode"):
            verify_hap(HAP, "v1.2.3", 10004)

    def test_wrong_hap_blocks_publication_before_upload(self):
        for changes in (dict(versionName="1.2.2"), dict(versionCode=0), dict(bundleName="wrong.app"),
                        dict(debug=True), dict(buildMode="debug"), dict(extra="resources/rawfile/debug.p7b"),
                        dict(extra="device.udid"), dict(extra="debug.p12"),
                        dict(extra="resources/base/profile/signing-configs.json")):
            with self.subTest(changes=changes):
                write_hap(**changes)
                with self.assertRaises(ValueError):
                    release.publish("owner/repo", "v1.2.3")
        self.run.assert_not_called()

    def test_hap_with_block_before_zip_directory_is_not_unsigned(self):
        # 模拟带签名块的 HAP。普通 ZIP 完整性校验仍然会成功，检查附件名也发现不了它。
        raw = HAP.read_bytes()
        with zipfile.ZipFile(HAP) as archive:
            offset = archive.start_dir
        block = b"test signature block"
        updated = bytearray(raw[:offset] + block + raw[offset:])
        struct.pack_into("<I", updated, updated.rindex(b"PK\x05\x06") + 16, offset + len(block))
        HAP.write_bytes(updated)
        with zipfile.ZipFile(HAP) as archive:
            self.assertIsNone(archive.testzip())
        with self.assertRaisesRegex(ValueError, "签名"):
            release.publish("owner/repo", "v1.2.3")
        self.run.assert_not_called()

    def test_missing_or_invalid_hap_blocks_publication(self):
        for data in (b"", b"not a HAP", None):
            if data is None:
                HAP.unlink()
            else:
                HAP.write_bytes(data)
            with self.subTest(data=data), self.assertRaises((ValueError, FileNotFoundError)):
                release.publish("owner/repo", "v1.2.3")
        self.run.assert_not_called()
