"""Exercise the Release flow without credentials or requests to GitHub."""
from contextlib import chdir
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import publish_release as release


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(chdir(self.enterContext(tempfile.TemporaryDirectory())))
        self.run = self.enterContext(patch("publish_release.subprocess.run"))
        for filename in release.PACKAGES:
            Path(filename).write_bytes(filename.encode())

    def test_new_release(self):
        self.run.return_value.returncode = 1
        release.publish("owner/repo", "v1.2.3")
        args = self.run.call_args.args[0]
        self.assertEqual(args[:4], ["gh", "release", "create", "v1.2.3"])
        self.assertIn("--generate-notes", args)
        guide = args[args.index("--notes") + 1]
        checksums = Path("SHA256SUMS.txt").read_text().splitlines()
        self.assertEqual(len(checksums), 4)
        self.assertIn("codex-remote-client-windows-x64.zip", args)
        for filename in (*release.PACKAGES, release.CHECKSUMS):
            self.assertIn(filename, args)
            self.assertIn(f"https://github.com/owner/repo/releases/download/v1.2.3/{filename}", guide)
        for name in release.PACKAGES:
            self.assertIn(f"{hashlib.sha256(name.encode()).hexdigest()}  {name}", checksums)

    def test_rerun_preserves_manual_and_generated_notes(self):
        self.run.return_value.returncode = 0
        old = "手写说明\n\n## What's Changed\n* One fix"
        for previous in (old, release.notes("owner/repo", "v1.2.3", old)):
            self.run.return_value.stdout = json.dumps({"body": previous}).encode()
            release.publish("owner/repo", "v1.2.3")
            upload, edit = self.run.call_args_list[-2:]
            self.assertIn("--clobber", upload.args[0])
            self.assertEqual(edit.args[0][2], "edit")
            result = edit.kwargs["input"].decode()
            self.assertEqual(result.count(release.START), 1)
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
