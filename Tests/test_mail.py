"""离线测试，不读取实际邮箱、钥匙串或真实个人配置。"""
import io
import types
import email.message
import email.policy
import hashlib
import imaplib
import json
import os
import ssl
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Resources"))
import mail


def message(subject="【美团】开票申请处理成功通知", files=(), sender="orders@example.invalid"):
    msg = email.message.EmailMessage(policy=email.policy.SMTP)
    msg["Subject"] = subject
    msg["From"] = sender
    msg.set_content("请访问 https://example.invalid/SECRET，下载发票")
    for name, data, mime in files:
        major, minor = mime.split("/")
        msg.add_attachment(data, maintype=major, subtype=minor, filename=name)
    return msg.as_bytes()


class Inbox:
    def __init__(self):
        self.messages = {}
        self.sizes = {}
        self.seen = set()
        self.logins = 0
        self.logouts = 0
        self.body_reads = []
        self.mode = None
        self.sock = self

    def settimeout(self, timeout):
        pass

    def login(self, address, code):
        self.logins += 1
        assert address == "test@qq.com" and code == "x" * 16

    def select(self, folder, readonly):
        assert folder == "INBOX" and readonly is True
        return "OK", [str(len(self.messages)).encode()]

    def uid(self, cmd, arg, query):
        if cmd == "SEARCH":
            assert query in ("ALL", "UNSEEN")
            self.mode = query
            ids = [str(x) for x in self.messages if query == "ALL" or x not in self.seen]
            return "OK", [" ".join(ids).encode()]
        assert cmd == "FETCH" and "BODY.PEEK[" in query
        responses = []
        for uid in map(int, arg.split(",")):
            msg = self.messages[uid]
            if "[HEADER]" in query:
                data = msg.split(b"\r\n\r\n")[0] + b"\r\n\r\n"
            else:
                self.body_reads.append(uid)
                data = msg
            # UID 可能在正文后面的片段，和服务器的实际方言保持一致。
            tag = f'42 (INTERNALDATE " 3-Dec-2026 13:28:16 +0000" RFC822.SIZE {self.sizes.get(uid, len(msg))}'
            responses.extend([(tag.encode(), data), f" UID {uid})".encode()])
        return "OK", responses

    def logout(self):
        self.logouts += 1


class MailTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.out = Path(tmp.name) / "incoming"
        self.out.mkdir(mode=0o700)
        self.inbox = Inbox()
        self.conn = self.mock(mail, "MailConnection", return_value=self.inbox)
        self.pipe = types.SimpleNamespace()
        self.mock(mail.sys, "stdin", self.pipe)
        self.address = "test@qq.com"
        self.code = "x" * 16
    def mock(self, obj, name, *args, **kwargs):
        p = patch.object(obj, name, *args, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def scan(self, *flags):
        self.pipe.buffer = io.BytesIO(mail.json.dumps([self.address, self.code]).encode())
        return mail.run([str(self.out), *flags])

    def test_readonly_binary_selection_privacy(self):
        pdf = b"%PDF-1.7\nexample"
        jpg = b"\xff\xd8\xffjpeg"
        png = b"\x89PNG\r\n\x1a\nimage"
        self.inbox.messages = {
            1: message("普通邮件", [("private.pdf", pdf, "application/pdf")]),
            2: message("达美乐电子发票 SECRET"),
            3: message(files=[("../../invoice.pdf", pdf, "application/pdf"),
                              ("堂食明细.pdf", pdf + b"detail", "application/pdf"),
                              ("发票文件1.png", jpg, "image/png"),
                              ("发票附件.png", png, "image/png"),
                              ("发票.xml", b"<invoice/>", "application/xml"),
                              ("wrong.pdf", b"This is not a PDF", "application/pdf")]),
            4: message(files=[("重复发票.pdf", pdf, "application/pdf")]),
            5: message("已读发票"),
            6: message("已作废发票"),
            7: message("新邮件", sender="fapiao@example.invalid")
        }
        self.inbox.seen.add(5)
        r = self.scan()
        self.assertIsNone(r["error"])
        self.assertEqual((r["scanned"], r["matched"], r["duplicates"]), (6, 5, 1))
        self.assertEqual(self.inbox.mode, "UNSEEN")
        self.assertEqual(self.inbox.body_reads, [7, 4, 3, 2])
        self.assertEqual((self.inbox.logins, self.inbox.logouts), (1, 1))
        self.assertEqual(self.conn.call_args.args, ("imap.qq.com", 993))
        context = self.conn.call_args.kwargs["ssl_context"]
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        self.assertEqual(context.minimum_version, ssl.TLSVersion.TLSv1_2)
        self.assertEqual(len(r["files"]), 3)
        for data, ext in ((pdf, ".pdf"), (png, ".png"), (jpg, ".jpg")):
            expected = hashlib.sha256(data).hexdigest() + ext
            self.assertIn(expected, r["files"])
            self.assertEqual(r["sources"][expected], "12/03 21:28 美团")
            self.assertEqual((self.out / expected).read_bytes(), data)
            self.assertEqual((self.out / expected).stat().st_mode & 0o777, 0o600)
        self.assertTrue(any("达美乐" in s for s in r["notices"]))
        output = json.dumps(r)
        for leaked in ("SECRET", "@", "example.invalid", "xx" * 8, "invoice.pdf"):
            self.assertNotIn(leaked, output)

    def test_all_and_limits(self):
        self.inbox.messages = {1: message(), 2: message(files=[("large.pdf", b"%PDF-long", "application/pdf")])}
        self.inbox.sizes[1] = mail.MAX_MESSAGE + 1
        self.inbox.seen.update([1, 2])
        self.mock(mail, "MAX_FILE", 8)
        r = self.scan("--include-read")
        self.assertEqual(self.inbox.mode, "ALL")
        self.assertEqual(self.inbox.body_reads, [2])
        self.assertEqual(r["files"], [])
        self.assertEqual(len(r["notices"]), 2)

    def test_empty(self):
        r = self.scan()
        self.assertIsNone(r["error"])
        self.assertEqual((r["scanned"], r["matched"], r["notices"]), (0, 0, []))

    def test_paginated_header_filter(self):
        regular = message("非候选")
        self.inbox.messages = dict.fromkeys(range(1, 301), regular)
        self.inbox.messages[1] = message()
        r = self.scan()
        self.assertEqual((r["scanned"], r["matched"]), (300, 1))
        self.assertEqual(self.inbox.body_reads, [1])

    def test_notice_limit(self):
        self.inbox.messages = dict.fromkeys(range(1, 80), message())
        r = self.scan()
        self.assertEqual(len(r["notices"]), mail.MAX_NOTICES + 1)
        self.assertIn("另有", r["notices"][-1])

    def test_no_retry_and_no_credential_echo(self):
        failure = self.mock(self.inbox, "login", side_effect=imaplib.IMAP4.error("rate limit SECRET"))
        r = self.scan()
        self.assertIn("频率", r["error"])
        self.assertNotIn("SECRET", str(r))
        failure.assert_called_once()
        self.assertEqual(self.inbox.logouts, 1)
        self.assertEqual(self.inbox.body_reads, [])

    def test_wrong_key(self):
        self.code = "invalid"
        self.assertIn("授权码", self.scan()["error"])
        self.assertEqual(self.inbox.logins, 0)

    def test_reject_wrong_account(self):
        self.address = "other@example.invalid"
        self.assertIn("配置", self.scan()["error"])
        self.conn.assert_not_called()

    def test_reject_nonprivate_nonempty_and_symlink(self):
        alias = self.out.parent / "alias"
        alias.symlink_to(self.out)
        self.assertIsNotNone(mail.run([str(alias)])["error"])
        os.chmod(self.out, 0o755)
        self.assertIsNotNone(self.scan()["error"])
        os.chmod(self.out, 0o700)
        (self.out / "already-here").touch()
        self.assertIsNotNone(self.scan()["error"])
        self.conn.assert_not_called()

    def test_fetch_failure_does_not_look_empty(self):
        self.mock(self.inbox, "uid", return_value=("NO", [b"SECRET"]))
        r = self.scan()
        self.assertTrue(r["error"])
        self.assertNotIn("SECRET", str(r))


if __name__ == "__main__":
    unittest.main()
