"""只读扫描 QQ 邮箱，向票夹的私有暂存目录输出待核对的附件。仅依赖 Python 3.9 标准库。"""
import datetime
import email.policy
import email.parser
import hashlib
import imaplib
import json
import os
from pathlib import Path
import re
import socket
import ssl
import stat
import sys
import unicodedata

INVOICE = re.compile(
    r"发票|發票|开票|開票|取票|数电票|电子票据|电子普票|增值税专票|全电票|"
    r"票根|票通|百望|诺诺网|航信开票|invoice|fapiao|e[- ]?receipt|receipt\b", re.I)
INVALIDATED = re.compile(r"作废|已撤销|已冲红|红冲|红字发票|开票失败|退款|退票")
BRANDS = ("美团", "达美乐", "海底捞", "票通", "百望", "诺诺网", "滴滴", "京东", "饿了么", "携程", "12306")
BEIJING = datetime.timezone(datetime.timedelta(hours=8))
MIB = 1024 * 1024
MAX_MESSAGE = 25 * MIB
MAX_FILE = 18 * MIB
MAX_TOTAL = 256 * MIB
MAX_FILES = 500
MAX_NOTICES = 16


class Problem(Exception):
    """参数必须是本地生成的可展示提示，禁止传入底层错误文本。"""


class MailConnection(imaplib.IMAP4_SSL):
    # 同时限制服务器通告的字面量长度，避免仅信任 RFC822.SIZE。
    remaining = 512 * MIB

    def read(self, size):
        if size > MAX_MESSAGE or size > self.remaining:
            raise Problem("邮件下载量超出单次上限，请先在邮箱中筛选待下载的未读邮件。")
        self.remaining -= size
        return super().read(size)


def account():
    # Input arrives once through a private pipe, never via arguments or environment.
    try:
        value = json.loads(sys.stdin.buffer.read(513))
    except (ValueError, UnicodeError, OSError):
        raise Problem("无法读取本次邮箱配置。") from None
    if not isinstance(value, list) or len(value) != 2 or not all(isinstance(x, str) for x in value):
        raise Problem("请检查本次邮箱配置。")
    address, secret = value
    if not re.fullmatch(r"[a-zA-Z0-9_.+-]{1,64}@qq\.com", address, re.I):
        raise Problem("请检查 QQ 邮箱地址配置。")
    if not re.fullmatch(r"[a-zA-Z0-9]{16}", secret):
        raise Problem("请检查 QQ 邮箱 IMAP 授权码。")
    return address, secret


def authorize(client, address, secret):
    try:
        client.login(address, secret)
    except imaplib.IMAP4.abort:
        raise
    except imaplib.IMAP4.error as exc:
        if re.search(r"frequen|too many|rate limit|blocked|频繁", str(exc), re.I):
            raise Problem("QQ 邮箱限制登录频率，请稍后再试。") from None
        raise Problem("QQ 邮箱拒绝登录，请检查 IMAP 服务和授权码，必要时重新授权。") from None


def fetch(client, uids, headers):
    # QQ IMAP 的 ENVELOPE / BODYSTRUCTURE 和 HEADER.FIELDS 不够稳定。
    section = "HEADER" if headers else ""
    status, data = client.uid("FETCH", ",".join(map(str, uids)),
                              f"(UID INTERNALDATE RFC822.SIZE BODY.PEEK[{section}])")
    if status != "OK":
        raise Problem("QQ 邮箱暂时无法读取邮件，请稍后再试。")
    result = {}
    for index, item in enumerate(data):
        if not isinstance(item, tuple):
            continue
        tag, raw = item
        if index + 1 < len(data) and isinstance(data[index + 1], bytes):
            tag += b" " + data[index + 1]
        uid = re.search(rb"\bUID (\d+)", tag)
        if not uid or int(uid[1]) not in uids or not raw:
            continue
        size = re.search(rb"RFC822\.SIZE (\d+)", tag)
        stamp = re.search(rb'INTERNALDATE "([^"]+)"', tag)
        when = ""
        if stamp:
            try:
                date = datetime.datetime.strptime(stamp[1].decode().strip(), "%d-%b-%Y %H:%M:%S %z")
                when = date.astimezone(BEIJING).strftime("%m/%d %H:%M")
            except ValueError:
                pass
        result[int(uid[1])] = (raw, when, int(size[1]) if size else 0)
    return result


def source_of(raw, when):
    header = email.parser.BytesHeaderParser(policy=email.policy.default).parsebytes(raw)
    subject = str(header.get("Subject", ""))
    sender = str(header.get("From", ""))
    text = unicodedata.normalize("NFKC", subject + " " + sender)
    text = "".join(c for c in text if not unicodedata.category(c).startswith("C"))
    if not INVOICE.search(text):
        return None
    # 不输出原始标题、邮箱地址、外链、发票号或正文。
    brand = next((b for b in BRANDS if b in text), "发票邮件")
    return (when + " " + brand).strip(), bool(INVALIDATED.search(subject))


def attachment(part):
    if part.is_multipart():
        return None
    name = (part.get_filename() or "").lower()
    if "明细" in name or "对账单" in name:
        return None
    if not (name.endswith((".pdf", ".png", ".jpg", ".jpeg"))
            or part.get_content_type() in ("application/pdf", "image/png", "image/jpeg")):
        return None
    if (part.get_content_type().startswith("image/")
            and part.get_content_disposition() != "attachment" and not INVOICE.search(name)):
        return None
    raw = part.get_payload(decode=True)
    if not raw:
        return None
    # 部分平台 JPEG 使用 .png 名称，不用发件人给出的后缀或路径。
    for signature, ext in ((b"%PDF-", ".pdf"), (b"\x89PNG\r\n\x1a\n", ".png"), (b"\xff\xd8\xff", ".jpg")):
        if raw.startswith(signature):
            return raw, ext
    return None


class Scan:
    def __init__(self, directory):
        self.directory = directory
        self.report = dict(error=None, scanned=0, matched=0, files=[], sources={}, notices=[], duplicates=0)
        self.size = 0
        self.omitted = 0

    def notice(self, text):
        if len(self.report["notices"]) < MAX_NOTICES:
            self.report["notices"].append(text)
        else:
            self.omitted += 1

    def stage(self, raw, source):
        saved = False
        message = email.parser.BytesParser(policy=email.policy.default).parsebytes(raw)
        for index, part in enumerate(message.walk()):
            if index >= 128:
                self.notice(source + "　邮件内容过多，请在邮箱核对")
                return
            item = attachment(part)
            if item is None:
                continue
            saved = True
            payload, ext = item
            if len(payload) > MAX_FILE:
                self.notice(source + "　附件超过 18 MB，请手动下载")
                continue
            name = hashlib.sha256(payload).hexdigest() + ext
            if name in self.report["sources"]:
                self.report["duplicates"] += 1
                continue
            if len(self.report["files"]) >= MAX_FILES or self.size + len(payload) > MAX_TOTAL:
                raise Problem("附件超过本次处理上限，请改为仅下载未读邮件，或在邮箱中缩小范围。")
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                         0o600, dir_fd=self.directory)
            with os.fdopen(fd, "wb") as out:
                out.write(payload)
            self.report["files"].append(name)
            self.report["sources"][name] = source
            self.size += len(payload)
        if not saved:
            self.notice(source + "　没有可下载的 PDF 或图片，请在邮箱核对取票方式")

    def read(self, client, include_read):
        status, _ = client.select("INBOX", readonly=True)
        if status != "OK":
            raise Problem("无法只读打开收件箱，请检查 IMAP 设置。")
        status, data = client.uid("SEARCH", None, "ALL" if include_read else "UNSEEN")
        if status != "OK" or not data or not isinstance(data[0], bytes):
            raise Problem("QQ 邮箱未返回有效的收件箱列表。")
        ids = sorted(set(map(int, data[0].split())), reverse=True)
        for offset in range(0, len(ids), 100):
            batch = ids[offset:offset + 100]
            headers = fetch(client, batch, True)
            if not headers:
                raise Problem("没有读到邮件头，请稍后重新扫描。")
            for uid in batch:
                if uid not in headers:
                    self.notice("一封邮件的邮件头无法读取，请在邮箱核对")
                    continue
                header, when, size = headers[uid]
                self.report["scanned"] += 1
                try:
                    info = source_of(header, when)
                except (ValueError, LookupError, email.errors.MessageError, RecursionError):
                    self.notice(when + "　无法解析邮件头，请在邮箱核对")
                    continue
                if not info:
                    continue
                self.report["matched"] += 1
                source, invalidated = info
                if invalidated:
                    self.notice(source + "　可能为退款、开票失败或红冲通知，请手动核对")
                    continue
                if not 0 < size <= MAX_MESSAGE:
                    self.notice(source + "　邮件超过 25 MB 或大小未知，请手动核对")
                    continue
                found = fetch(client, [uid], False)
                if uid not in found:
                    self.notice(source + "　邮件暂时无法读取")
                    continue
                try:
                    self.stage(found[uid][0], source)
                except (ValueError, LookupError, email.errors.MessageError, RecursionError):
                    self.notice(source + "　无法解析邮件附件")
        if self.omitted:
            self.report["notices"].append(f"另有 {self.omitted} 项提示未展开，请在邮箱核对。")


def run(args):
    empty = Scan(None).report
    include_read = "--include-read" in args
    paths = [arg for arg in args if arg != "--include-read"]
    directory = None
    client = None
    try:
        if len(paths) != 1:
            raise Problem("未指定专用暂存目录。")
        directory = os.open(paths[0], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        info = os.fstat(directory)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077 or os.listdir(directory):
            raise Problem("请使用当前用户独享的空暂存目录。")
        address, secret = account()
        context = ssl.create_default_context()
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        client = MailConnection("imap.qq.com", 993, ssl_context=context, timeout=20)
        client.sock.settimeout(25)
        authorize(client, address, secret)
        del secret
        scan = Scan(directory)
        scan.read(client, include_read)
        return scan.report
    except Problem as exc:
        empty["error"] = str(exc)
    except (socket.timeout, TimeoutError):
        empty["error"] = "QQ 邮箱连接超时，请稍后再试。"
    except ssl.SSLError:
        empty["error"] = "未能建立可信的加密连接，请检查网络与系统时间。"
    except imaplib.IMAP4.error:
        empty["error"] = "QQ 邮箱连接中断或服务器响应异常，请稍后再试。"
    except OSError as exc:
        empty["error"] = ("无法写入暂存目录，请检查权限及可用空间。" if exc.filename or
                          isinstance(exc, PermissionError) or exc.errno == 28 else "QQ 邮箱网络连接失败。")
    except Exception:
        empty["error"] = "未能完成邮件扫描，请稍后再试。"
    finally:
        if client:
            try:
                client.sock.settimeout(3)
                client.logout()
            except Exception:
                pass
        if directory is not None:
            os.close(directory)
    return empty


if __name__ == "__main__":
    os.umask(0o077)
    for variable in ("SSL_CERT_FILE", "SSL_CERT_DIR", "SSLKEYLOGFILE"):
        os.environ.pop(variable, None)
    result = run(sys.argv[1:])
    sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode("utf-8") + b"\n")
    sys.exit(int(bool(result["error"])))
