"""Meaningful release-gate tests using synthetic, disposable fixtures only."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
import zipfile


SPEC = importlib.util.spec_from_file_location("privacy", Path(__file__).with_name("release_privacy_check.py"))
privacy = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(privacy)


class ReleasePrivacyTests(unittest.TestCase):
    def categories(self, text, *, artifact=False, name="example.txt", denied=()):
        data = text.encode() if isinstance(text, str) else text
        return privacy.content_categories(data, name, list(denied), artifact)

    def test_email_policy_keeps_examples_and_required_upstream_attribution(self):
        self.assertFalse(self.categories("reader@example.test demo@compute.example icon@2x.png"))
        mailbox = "reviewer" + "@" + "private-mail.example.edu"
        self.assertIn("non-example-email", self.categories(mailbox))
        self.assertFalse(self.categories(mailbox, name="windows/tools/licenses/Upstream.txt"))

    def test_user_paths_are_checked_in_both_windows_and_posix_forms(self):
        for text in ("/Users/" + "private-fixture/project", "C:\\Users\\" + "private-fixture\\project", "/home/" + "private-fixture/project"):
            self.assertIn("personal-absolute-path", self.categories(text))
        self.assertFalse(self.categories("C:/Users/test/AppData"))
        self.assertIn("personal-absolute-path", self.categories("C:/Users/test/AppData", artifact=True))
        self.assertFalse(self.categories("C:/Users/测试/AppData"))

    def test_private_values_in_utf16_and_utf32_binaries_are_found(self):
        for encoding in ("utf-8", "utf-16-le", "utf-16-be", "utf-32-le", "utf-32-be"):
            for prefix in (b"", b"X"):
                payload = prefix + "private-fixture-value".encode(encoding)
                self.assertIn("private-deny-list-match", self.categories(payload, denied=["private-fixture-value"]))

    def test_public_repo_exception_only_applies_to_source_deny_list(self):
        link = "https://github.com/synthetic-owner/synthetic-repository/releases"
        self.assertFalse(self.categories(link, denied=["synthetic-owner"]))
        self.assertIn("private-deny-list-match", self.categories(link, artifact=True, denied=["synthetic-owner"]))
        self.assertIn("private-deny-list-match", self.categories("synthetic-owner", denied=["synthetic-owner"]))

    def test_credentials_are_found_without_printing_values(self):
        token = "ghp_" + "a" * 36
        self.assertIn("github-token", self.categories(token))
        self.assertIn("github-token", self.categories(token.encode("utf-16-le")))
        self.assertIn("credential-url", self.categories("https://" + "demo:credential@" + "example.test/path"))

    def test_recursive_artifact_inspection_finds_ignored_state_and_nested_zip(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "nested").mkdir()
            (root / "nested" / "accounts.json").write_text("{}")
            with zipfile.ZipFile(root / "payload.zip", "w") as archive:
                archive.writestr("safe.txt", "reader@example.test")
                archive.writestr("nested/auth.json", "{}")
            count, findings = privacy.check_artifact(root, [])
            self.assertEqual(count, 4)
            self.assertEqual({finding["file"] for finding in findings}, {"nested/accounts.json", "payload.zip!/nested/auth.json"})
            self.assertTrue(all(finding["category"] == "private-or-generated-file" for finding in findings))

    def test_exported_source_uses_source_policy_without_git_and_checks_private_files(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "test.py").write_text('path = "C:/Users/测试/example"')
            (root / "auth.json").write_text("{}")
            (root / "dangling").symlink_to(root / "absent")
            count, findings = privacy.check_export(root, [])
            self.assertEqual(count, 3)
            self.assertEqual({(f["file"], f["category"]) for f in findings}, {
                ("auth.json", "private-or-generated-file"), ("dangling", "unreviewed-symlink")})

    def test_opaque_long_credentials_are_blockers(self):
        self.assertIn("opaque-credential-assignment", self.categories('access_token = "' + "a" * 30 + '"'))
        self.assertFalse(self.categories('access_token = "fixture"'))

    def test_artifact_developer_signature_and_opaque_container_are_blockers(self):
        signature = "Apple " + "Development: Synthetic Fixture"
        self.assertIn("identity-bearing-code-signature", self.categories(signature, artifact=True))
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "test.pkg"
            path.write_bytes(b"opaque payload")
            _, findings = privacy.check_artifact(path, [])
            self.assertIn("container-requires-extraction", {finding["category"] for finding in findings})

    def test_artifact_symlink_and_zip_traversal_are_blockers(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "link").symlink_to(root / "absent")
            with zipfile.ZipFile(root / "payload.zip", "w") as archive:
                archive.writestr("../outside.txt", "safe")
            _, findings = privacy.check_artifact(root, [])
            self.assertIn("unreviewed-symlink", {finding["category"] for finding in findings})
            self.assertIn("unsafe-archive-path", {finding["category"] for finding in findings})


if __name__ == "__main__":
    unittest.main()
