import base64
import json
import sys

input_stream = sys.stdin.buffer
output_stream = sys.stdout.buffer
sys.stdout = sys.stderr
spider = None


def send(message):
    output_stream.write((json.dumps(message, ensure_ascii=False) + "\n").encode())
    output_stream.flush()


def encode64(data):
    return base64.b64encode(data).decode("ascii")


HOST_BYTES = 8 << 20


def host_op(op, data, **options):
    if len(data) > HOST_BYTES:
        raise ValueError("Python 宿主运算数据超过 8 MiB")
    send({"hostOp": {"op": op, "data": encode64(data), **options}})
    reply = json.loads(input_stream.readline())
    if "error" in reply:
        raise ValueError(reply["error"])
    reply["data"] = base64.b64decode(reply.get("data", ""))
    return reply


class ZlibError(Exception):
    pass


def zlib_op(op, data, **options):
    try:
        return host_op(op, data, **options)
    except ValueError as err:
        raise ZlibError(str(err)) from err


def crc32(data, value=0):
    return zlib_op("crc32", data, value=value & 0xffffffff)["value"]


def adler32(data, value=1):
    return zlib_op("adler32", data, value=value & 0xffffffff)["value"]


def check_window(wbits, decompressing=False):
    if 9 <= abs(wbits) <= 15 or 25 <= wbits <= 31 or decompressing and 41 <= wbits <= 47:
        return
    raise ValueError("无效的压缩窗口")


class Compressor:
    def __init__(self, level=-1, method=8, wbits=15, memLevel=8, strategy=0, zdict=None):
        check_window(wbits)
        if not -1 <= level <= 9 or method != 8 or not 1 <= memLevel <= 9 or strategy != 0 or zdict:
            raise ValueError("不支持的压缩参数")
        self.wbits, self.level = wbits, level
        self.value = 1 if 9 <= wbits <= 15 else 0
        self.size = 0
        self.started = self.finished = False

    def _write(self, data, final):
        if self.finished:
            raise ZlibError("压缩流已结束")
        result = zlib_op("compress", data, level=self.level, wbits=self.wbits, final=final,
                         continued=self.started, value=self.value, size=self.size)
        self.size = (self.size + len(data)) & 0xffffffff
        self.value = result["value"]
        self.started, self.finished = True, final
        return result["data"]

    def compress(self, data):
        return self._write(data, False) if data or self.finished else b""

    def flush(self, mode=4):
        if mode not in (0, 2, 3, 4):
            raise ValueError("不支持的刷新方式")
        if mode == 0:
            return b""
        return self._write(b"", mode == 4)


def compress(data, level=-1, wbits=15):
    return Compressor(level, wbits=wbits)._write(data, True)


def decompress(data, wbits=15, bufsize=16384):
    if bufsize < 0:
        raise ValueError("缓冲区大小无效")
    reply = zlib_op("decompress", data, wbits=wbits)
    if not reply["eof"]:
        raise ZlibError("压缩数据不完整")
    return reply["data"]


class Decompressor:
    def __init__(self, wbits=15, zdict=None):
        check_window(wbits, True)
        if zdict:
            raise ValueError("不支持预设字典")
        self.wbits = wbits
        self.eof = False
        self.needs_input = True
        self.unused_data = self.unconsumed_tail = b""
        self._input = self._pending = self._unused = b""
        self._produced = 0
        self._complete = False

    def decompress(self, data, max_length=0):
        if max_length < 0:
            raise ValueError("解压长度无效")
        if self.eof:
            self.unused_data += bytes(data)
            return b""
        data = bytes(data)
        if self.unconsumed_tail and data.startswith(self.unconsumed_tail):
            data = data[len(self.unconsumed_tail):]
        self.unconsumed_tail = b""
        if self._complete:
            self._unused += data
        elif data:
            if len(self._input) + len(data) > HOST_BYTES:
                raise ZlibError("压缩流输入超过 8 MiB")
            self._input += data
            reply = zlib_op("decompress", self._input, wbits=self.wbits)
            self._pending += reply["data"][self._produced:]
            self._produced = len(reply["data"])
            self._complete = reply["eof"]
            if reply["unused"]:
                self._unused = self._input[-reply["unused"]:]
        if max_length and len(self._pending) > max_length:
            result, self._pending = self._pending[:max_length], self._pending[max_length:]
            self.needs_input = False
            self.unconsumed_tail = self._input[-len(self._unused)-1:]
            return result
        self.eof = self._complete
        self.needs_input = not self.eof
        if self.eof:
            self.unused_data = self._unused
            self._input = b""
        result, self._pending = self._pending, b""
        return result

    def flush(self, length=16384):
        if length <= 0:
            raise ValueError("缓冲区大小无效")
        return self.decompress(b"")


def install_zlib():
    try:
        import zlib
        return
    except ImportError:
        pass
    module = sys.modules["zlib"] = type(sys)("zlib")
    module.error = ZlibError
    module.MAX_WBITS, module.DEFLATED, module.DEF_MEM_LEVEL = 15, 8, 8
    module.Z_DEFAULT_COMPRESSION, module.Z_DEFAULT_STRATEGY = -1, 0
    module.Z_NO_FLUSH, module.Z_SYNC_FLUSH, module.Z_FULL_FLUSH, module.Z_FINISH = 0, 2, 3, 4
    module.crc32, module.adler32 = crc32, adler32
    module.compress, module.decompress = compress, decompress
    module.compressobj, module.decompressobj = Compressor, Decompressor
    module._ZlibDecompressor = Decompressor


def pad(data, block_size, style="pkcs7"):
    if not 1 <= block_size <= 255:
        raise ValueError("填充分组大小无效")
    size = block_size - len(data) % block_size
    if style == "pkcs7":
        padding = bytes([size]) * size
    elif style == "x923":
        padding = bytes(size - 1) + bytes([size])
    elif style == "iso7816":
        padding = b"\x80" + bytes(size - 1)
    else:
        raise ValueError("不支持的填充方式")
    return bytes(data) + padding


def unpad(padded_data, block_size, style="pkcs7"):
    if not 1 <= block_size <= 255 or not padded_data or len(padded_data) % block_size:
        raise ValueError("填充长度无效")
    data = bytes(padded_data)
    size = len(data) - data.rfind(b"\x80") if style == "iso7816" else data[-1]
    if not 1 <= size <= block_size or pad(data[:-size], block_size, style) != data:
        raise ValueError("填充数据无效")
    return data[:-size]


class AESCipher:
    block_size = 16

    def __init__(self, key, mode, iv=None, *, nonce=None, initial_value=0):
        import os
        if len(key) not in (16, 24, 32) or mode not in (1, 2, 6, 11):
            raise ValueError("AES 密钥长度或模式无效")
        self._key, self._mode = encode64(key), mode
        self._iv = self._aad = b""
        self._direction = self._tag = None
        if mode == 2:
            self.iv = self.IV = self._iv = os.urandom(16) if iv is None else bytes(iv)
            if len(self.iv) != 16:
                raise ValueError("CBC 初始向量须为 16 字节")
        elif mode == 6:
            self.nonce = os.urandom(8) if nonce is None else bytes(nonce)
            length = 16 - len(self.nonce)
            if length < 1:
                raise ValueError("CTR nonce 过长")
            if not isinstance(initial_value, int):
                if len(initial_value) != length:
                    raise ValueError("CTR 初始值长度无效")
                initial_value = int.from_bytes(initial_value, "big")
            self._modulus = 1 << (length * 8)
            if not 0 <= initial_value < self._modulus:
                raise ValueError("CTR 初始值无效")
            self._counter, self._position = initial_value, 0
        elif mode == 11:
            if iv is not None:
                if nonce is not None:
                    raise ValueError("重复指定 GCM nonce")
                nonce = iv
            self.nonce = self._iv = os.urandom(16) if nonce is None else bytes(nonce)
            if not 1 <= len(self.nonce) <= 256:
                raise ValueError("GCM nonce 长度无效")

    def update(self, data):
        if self._mode != 11 or self._direction is not None:
            raise TypeError("仅支持在 GCM 运算前设置关联数据")
        self._aad += bytes(data)
        return self

    def _crypt(self, data, decrypt):
        if self._direction is not None and (self._mode == 11 or decrypt != self._direction):
            raise TypeError("不可复用此 AES 上下文")
        data = bytes(data)
        iv, offset = self._iv, 0
        if self._mode == 6:
            block, offset = divmod(self._position, 16)
            if self._position + len(data) > self._modulus * 16:
                raise OverflowError("CTR 计数器已耗尽")
            count = (self._counter + block) % self._modulus
            iv = self.nonce + count.to_bytes(16 - len(self.nonce), "big")
            until_wrap = (self._modulus - count) * 16 - offset
            if len(data) > until_wrap:
                return self._crypt(data[:until_wrap], decrypt) + self._crypt(data[until_wrap:], decrypt)
        result = host_op("aes", bytes(offset) + data, key=self._key, mode=self._mode, decrypt=decrypt,
                         iv=encode64(iv), aad=encode64(self._aad))["data"][offset:]
        self._direction = decrypt
        if self._mode == 2 and data:
            self._iv = (data if decrypt else result)[-16:]
        elif self._mode == 6:
            self._position += len(data)
        elif self._mode == 11 and not decrypt:
            result, self._tag = result[:-16], result[-16:]
        return result

    def encrypt(self, data):
        return self._crypt(data, False)

    def decrypt(self, data):
        if self._mode == 11:
            raise TypeError("GCM 解密请使用 decrypt_and_verify")
        return self._crypt(data, True)

    def digest(self):
        if self._mode != 11:
            raise TypeError("仅 GCM 模式支持认证标签")
        if self._tag is None:
            self.encrypt(b"")
        return self._tag

    def encrypt_and_digest(self, data):
        if self._mode != 11:
            raise TypeError("仅 GCM 模式支持认证标签")
        return self.encrypt(data), self.digest()

    def decrypt_and_verify(self, data, tag):
        if self._mode != 11 or len(tag) != 16:
            raise ValueError("GCM 认证标签无效")
        return self._crypt(bytes(data) + bytes(tag), True)


def install_crypto():
    try:
        import Crypto
        return
    except ImportError:
        pass
    crypto = sys.modules["Crypto"] = type(sys)("Crypto")
    cipher = crypto.Cipher = sys.modules["Crypto.Cipher"] = type(sys)("Crypto.Cipher")
    aes = cipher.AES = sys.modules["Crypto.Cipher.AES"] = type(sys)("Crypto.Cipher.AES")
    aes.block_size, aes.new = 16, AESCipher
    aes.MODE_ECB, aes.MODE_CBC, aes.MODE_CTR, aes.MODE_GCM = 1, 2, 6, 11
    util = crypto.Util = sys.modules["Crypto.Util"] = type(sys)("Crypto.Util")
    padding = util.Padding = sys.modules["Crypto.Util.Padding"] = type(sys)("Crypto.Util.Padding")
    padding.pad, padding.unpad = pad, unpad


class RequestException(OSError):
    def __init__(self, message, response=None):
        super().__init__(message)
        self.response = response


class HTTPError(RequestException):
    pass


class Timeout(RequestException):
    pass


class ConnectionError(RequestException):
    pass


class Headers(dict):
    def __getitem__(self, key):
        return super().__getitem__(key.lower())

    def __setitem__(self, key, value):
        super().__setitem__(key.lower(), str(value))

    def __contains__(self, key):
        return super().__contains__(key.lower())

    def get(self, key, default=None):
        return super().get(key.lower(), default)

    def update(self, values):
        for key, value in values.items():
            self[key] = value

    def setdefault(self, key, default=None):
        return super().setdefault(key.lower(), default)


class Response:
    def __init__(self, data):
        self.status_code = data["status"]
        self.url = data["url"]
        self.headers = Headers()
        for key, values in (data.get("headers") or {}).items():
            self.headers[key] = ", ".join(values) if isinstance(values, list) else values
        self.encoding = "utf-8"
        for param in self.headers.get("Content-Type", "").split(";")[1:]:
            name, _, value = param.partition("=")
            if name.strip().lower() == "charset" and value:
                self.encoding = value.strip().strip('"\'')
        self.content = base64.b64decode(data["bodyBase64"]) if "bodyBase64" in data else data["text"].encode()
        self.ok = self.status_code < 400

    @property
    def text(self):
        try:
            return self.content.decode(self.encoding or "utf-8", "replace")
        except LookupError:
            return self.content.decode("utf-8", "replace")

    def json(self, **kwargs):
        return json.loads(self.text, **kwargs)

    def raise_for_status(self):
        if not self.ok:
            raise HTTPError(f"HTTP {self.status_code}", response=self)

    def iter_content(self, chunk_size=1, decode_unicode=False):
        content = self.text if decode_unicode else self.content
        if chunk_size is None:
            chunk_size = len(content) or 1
        if chunk_size <= 0:
            raise ValueError("分块长度须大于零")
        for start in range(0, len(content), chunk_size):
            yield content[start:start + chunk_size]

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()


def encode_params(values):
    from urllib.parse import urlencode
    return urlencode(values, doseq=True)


class Session:
    def __init__(self):
        self.headers = Headers()
        self.cookies = {}
        self.auth = None

    def request(self, method, url, params=None, data=None, json=None, headers=None, timeout=12,
                allow_redirects=True, verify=True, stream=False, proxies=None, cert=None, auth=None, cookies=None):
        import json as codec
        merged = Headers()
        merged.update(self.headers)
        merged.update(headers or {})
        if params:
            query = params if isinstance(params, str) else encode_params(params)
            path, sep, fragment = url.partition("#")
            url = path + ("&" if "?" in path else "?") + query + sep + fragment
        if self.cookies or cookies:
            pairs = [merged.get("Cookie", "")]
            pairs.extend(f"{k}={v}" for k, v in {**self.cookies, **(cookies or {})}.items())
            merged["Cookie"] = "; ".join(filter(None, pairs))
        auth = auth or self.auth
        if isinstance(auth, tuple) and len(auth) == 2:
            merged["Authorization"] = "Basic " + encode64(f"{auth[0]}:{auth[1]}".encode())
        if isinstance(timeout, (tuple, list)):
            connect, read = timeout
            timeout = (connect or 0) + (read or 0)
        if json is not None:
            data = codec.dumps(json)
            merged.setdefault("Content-Type", "application/json")
        elif data is not None and not isinstance(data, (str, bytes, bytearray, memoryview)):
            data = encode_params(data)
            merged.setdefault("Content-Type", "application/x-www-form-urlencoded")
        request = {"method": method.upper(), "url": url, "headers": merged,
                   "timeout": float(timeout or 12), "redirects": bool(allow_redirects)}
        if isinstance(data, (bytes, bytearray, memoryview)):
            request["bodyBase64"] = encode64(data)
        else:
            request["body"] = data or ""
        send({"fetch": request})
        reply = codec.loads(input_stream.readline())
        if "error" in reply:
            error = Timeout if reply.get("timeout") else ConnectionError
            raise error(reply["error"])
        return Response(reply)

    def get(self, url, params=None, **kwargs):
        return self.request("GET", url, params=params, **kwargs)

    def post(self, url, data=None, json=None, **kwargs):
        return self.request("POST", url, data=data, json=json, **kwargs)

    def head(self, url, **kwargs):
        kwargs.setdefault("allow_redirects", False)
        return self.request("HEAD", url, **kwargs)

    def put(self, url, data=None, **kwargs):
        return self.request("PUT", url, data=data, **kwargs)

    def delete(self, url, **kwargs):
        return self.request("DELETE", url, **kwargs)

    def close(self):
        pass

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()


class BaseSpider:
    def init(self, extend=""):
        self.extend = extend

    def getName(self):
        return type(self).__name__

    def proxyUrl(self, params=None, local=True):
        return ""

    def fetch(self, url, **kwargs):
        return Session().get(url, **kwargs)

    def post(self, url, **kwargs):
        return Session().post(url, **kwargs)


def load_spider(code):
    install_zlib()
    install_crypto()
    import tempfile
    try:
        tempfile.gettempdir()
    except OSError:
        tempfile.tempdir = "/tmp"
    requests = sys.modules["requests"] = type(sys)("requests")
    requests.Session, requests.Response = Session, Response
    session = Session()
    for name in ("request", "get", "post", "put", "head", "delete"):
        setattr(requests, name, getattr(session, name))
    exceptions = requests.exceptions = sys.modules["requests.exceptions"] = type(sys)("requests.exceptions")
    for error in (RequestException, HTTPError, Timeout, ConnectionError):
        setattr(exceptions, error.__name__, error)
        setattr(requests, error.__name__, error)
    base = sys.modules["base"] = type(sys)("base")
    base.spider = sys.modules["base.spider"] = type(sys)("base.spider")
    base.spider.Spider = BaseSpider
    import os
    sys.path.extend(filter(None, os.environ.get("GUOAPP_PYTHON_DEPS", "").split(":")))
    scope = {"__name__": "main", "__file__": "main.py"}
    exec(compile(code, "main.py", "exec"), scope)
    instance = scope["Spider"]()
    if hasattr(instance, "init"):
        instance.init("")
    return instance


def text(value):
    return "" if value is None else str(value).strip()


def drama(item):
    key, title = text(item.get("vod_id")), text(item.get("vod_name"))
    return {"id": source + ":" + key, "source": source, "sourceId": key, "title": title, "name": title,
            "cover": text(item.get("vod_pic")), "desc": text(item.get("vod_content")),
            "remark": text(item.get("vod_remarks")), "category": text(item.get("type_name"))}


def page_result(data, page):
    items = [drama(item) for item in data.get("list", []) if text(item.get("vod_id"))]
    count = data.get("pagecount")
    more = page < int(count) if text(count).isdigit() else bool(items)
    return {"items": items, "hasMore": more and bool(items)}


def home_rows(rows):
    if isinstance(rows, (list, tuple)):
        for row in rows:
            if isinstance(row, dict):
                yield row


def read_home():
    global category_list
    data = spider.homeContent(False) or {}
    category_list = [{"id": text(row["type_id"]), "name": text(row.get("type_name"))}
                     for row in home_rows(data.get("class")) if text(row.get("type_id"))]
    return data


def discover():
    data = read_home()
    items = [drama(item) for item in home_rows(data.get("list"))
             if text(item.get("vod_id")) and text(item.get("vod_name"))]
    return {"categories": category_list, "items": items}


def episode_key(label):
    name = label.casefold().strip()
    number = name.removeprefix("第").removeprefix("ep").removesuffix("集").strip()
    if number.isdecimal():
        return number.lstrip("0") or "0"
    return name


def detail(key):
    global detail_key
    detail_key = None
    videos = spider.detailContent([key]).get("list", [])
    if not videos:
        raise ValueError("未返回影片详情")
    item = videos[0]
    video = drama({"vod_id": key, **item})
    flags = text(item.get("vod_play_from")).split("$$$")
    groups = text(item.get("vod_play_url")).split("$$$")
    chapters = []
    by_label = {}
    for group, entries in enumerate(groups):
        flag = flags[group] if group < len(flags) else ""
        occurrences = {}
        for index, entry in enumerate(entries.split("#")):
            label, _, token = entry.partition("$") if "$" in entry else ("", "", entry)
            if not token.strip():
                continue
            label = label.strip() or f"第 {index + 1} 集"
            name = episode_key(label)
            occurrences[name] = occurrences.get(name, 0) + 1
            identity = (name, occurrences[name])
            if identity in by_label:
                chapter = by_label[identity]
                route = {"flag": flag, "token": token.strip()}
                if (chapter["pageUrl"], chapter["videoUrl"]) != (flag, token.strip()):
                    backups = chapter.setdefault("python", {"backups": []})["backups"]
                    if route not in backups:
                        backups.append(route)
                continue
            chapter = {"id": f"{source}:{key}:{group}-{index}", "source": source, "title": label,
                       "currentEpisode": len(chapters) + 1, "videoUrl": token.strip(), "pageUrl": flag}
            chapters.append(chapter)
            by_label[identity] = chapter
    detail_key = key
    video["totalEpisode"] = len(chapters)
    return {"drama": video, "chapters": chapters}


def media(key, flag, token):
    try:
        result = spider.playerContent(flag, token, [])
        if not result or not text(result.get("url")):
            raise ValueError("未返回播放地址")
    except Exception:
        if not key or detail_key == key:
            raise
        detail(key)
        result = spider.playerContent(flag, token, [])
    if text(result.get("parse", 0)) not in ("0", "False") or result.get("playUrl"):
        raise ValueError("暂不支持二次解析播放")
    headers = result.get("header") or result.get("headers") or {}
    if isinstance(headers, str):
        headers = json.loads(headers)
    headers = {key.lower(): text(value) for key, value in headers.items()}
    output = {"url": text(result.get("url")), "referer": headers.get("referer", ""),
              "credentials": {"userAgent": headers.get("user-agent", ""), "referer": headers.get("referer", ""),
                              "cookie": headers.get("cookie", ""), "origin": headers.get("origin", "")}}
    cenc_key = result.get("cencKey") or result.get("cenc_key")
    if cenc_key:
        if not isinstance(cenc_key, str) or len(cenc_key) != 32 or not all(c in "0123456789abcdefABCDEF" for c in cenc_key):
            raise ValueError("CENC 密钥格式无效")
        output["cencKey"] = encode64(bytes.fromhex(cenc_key))
    return output


def invoke(request):
    global spider, source, category_list, detail_key
    method, args = request["method"], request["args"]
    if "script" in request:
        spider = None
        source, category_list, detail_key = request["source"], None, None
        spider = load_spider(request["script"])
    if spider is None:
        raise RuntimeError("Spider 尚未初始化，请重新加载站源")
    if method == "categories":
        read_home()
        return category_list
    if method == "discover":
        return discover()
    if method == "catalogPage":
        page, category = args
        if not category:
            if category_list is None:
                read_home()
            if category_list:
                category = category_list[0]["id"]
            elif callable(getattr(spider, "homeVideoContent", None)):
                result = page_result((spider.homeVideoContent() or {}) if page == 1 else {}, page)
                result["hasMore"] = False
                return result
        return page_result(spider.categoryContent(category, page, False, {}), page)
    if method == "search":
        page, query = args
        return page_result(spider.searchContent(query, False, page), page)
    if method == "detail":
        return detail(*args)
    if method == "resolveMedia":
        return media(*args)
    raise ValueError("不支持的站源接口")


def failure(error):
    message = str(error)
    code, dependency = "", None
    if isinstance(error, ModuleNotFoundError):
        code, dependency = "python_dependency_missing", error.name
    elif isinstance(error, SyntaxError):
        code = "python_syntax"
    elif isinstance(error, (ImportError, OSError)):
        text = message.lower()
        if any(marker in text for marker in ("dynamic loading", "dlopen(", "cannot open shared object file",
                                             "dynamic module does not define", "wrong elf class", "invalid elf header",
                                             "extension modules are not supported")):
            code = "python_native_extension"
        elif isinstance(error, ImportError):
            code = "python_import_failed"
        if isinstance(error, ImportError):
            dependency = error.name
    return {
        "error": f"{type(error).__name__}: {message}",
        "errorCode": code,
        "dependency": dependency if isinstance(dependency, str) else "",
        "fatal": spider is None or not isinstance(error, Exception) or isinstance(error, (MemoryError, SystemError, RecursionError)),
    }


while line := input_stream.readline():
    try:
        send({"result": invoke(json.loads(line))})
    except BaseException as error:
        send(failure(error))
