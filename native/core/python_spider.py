import json
import sys

input_stream = sys.stdin.buffer
output_stream = sys.stdout.buffer
sys.stdout = sys.stderr
spider = None


def send(message):
    output_stream.write((json.dumps(message, ensure_ascii=False) + "\n").encode())
    output_stream.flush()


def has_search(method):
    import _ast
    if method is None:
        return False
    body = [node for node in method.body if not (isinstance(node, _ast.Expr) and isinstance(node.value, _ast.Constant))]
    if not body or (len(body) == 1 and isinstance(body[0], _ast.Pass)):
        return False
    if len(body) != 1 or not isinstance(body[0], _ast.Return):
        return True
    result = body[0].value
    if not isinstance(result, _ast.Dict):
        return result is not None and not isinstance(result, _ast.Constant)
    for key, value in zip(result.keys, result.values):
        if isinstance(key, _ast.Constant) and key.value == "list":
            return not (isinstance(value, _ast.List) and not value.elts)
    return bool(result.keys)


def inspect_script(script):
    import _ast
    tree = compile(script, "main.py", "exec", _ast.PyCF_ONLY_AST)
    spider = next((node for node in tree.body if isinstance(node, _ast.ClassDef) and node.name == "Spider"), None)
    if not spider:
        raise ValueError("未找到 Spider 类")
    methods = {node.name: node for node in spider.body if isinstance(node, _ast.FunctionDef)}
    for name in ("homeContent", "categoryContent", "detailContent", "playerContent"):
        if name not in methods:
            raise ValueError("缺少 Spider." + name)
    title = ""
    if "getName" in methods:
        for node in methods["getName"].body:
            if isinstance(node, _ast.Return) and isinstance(node.value, _ast.Constant) and isinstance(node.value.value, str):
                title = node.value.value
    return {"name": title, "search": has_search(methods.get("searchContent"))}


class Response:
    def __init__(self, data):
        self.status_code = data["status"]
        self.url = data["url"]
        self.headers = {key: ", ".join(values) for key, values in (data["headers"] or {}).items()}
        self.text = data["text"]
        self.content = self.text.encode()
        self.ok = self.status_code < 400

    def json(self):
        return json.loads(self.text)

    def raise_for_status(self):
        if not self.ok:
            raise OSError(f"HTTP {self.status_code}")


class Session:
    def __init__(self):
        self.headers = {}

    def request(self, method, url, params=None, data=None, json=None, headers=None, timeout=12, allow_redirects=True):
        import json as codec
        from urllib.parse import urlencode
        merged = {**self.headers, **(headers or {})}
        if params:
            url += ("&" if "?" in url else "?") + urlencode(params, doseq=True)
        if json is not None:
            data = codec.dumps(json)
            merged.setdefault("Content-Type", "application/json")
        elif data is not None and not isinstance(data, str):
            data = urlencode(data, doseq=True)
            merged.setdefault("Content-Type", "application/x-www-form-urlencoded")
        send({"fetch": {"method": method.upper(), "url": url, "headers": merged, "body": data or "",
                        "timeout": int(timeout), "redirects": bool(allow_redirects)}})
        reply = codec.loads(input_stream.readline())
        if "error" in reply:
            raise OSError(reply["error"])
        return Response(reply)

    def get(self, url, params=None, **kwargs):
        return self.request("GET", url, params=params, **kwargs)

    def post(self, url, data=None, json=None, **kwargs):
        return self.request("POST", url, data=data, json=json, **kwargs)


class BaseSpider:
    def fetch(self, url, **kwargs):
        return Session().get(url, **kwargs)

    def post(self, url, **kwargs):
        return Session().post(url, **kwargs)


def load_spider(code):
    requests = sys.modules["requests"] = type(sys)("requests")
    requests.Session = Session
    requests.get, requests.post = Session().get, Session().post
    base = sys.modules["base"] = type(sys)("base")
    base.spider = sys.modules["base.spider"] = type(sys)("base.spider")
    base.spider.Spider = BaseSpider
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


def categories():
    global category_list
    rows = spider.homeContent(False).get("class", [])
    category_list = [{"id": text(row["type_id"]), "name": text(row["type_name"])} for row in rows if text(row.get("type_id"))]
    return category_list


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
    return {"url": text(result.get("url")), "referer": headers.get("referer", ""),
            "credentials": {"userAgent": headers.get("user-agent", ""), "referer": headers.get("referer", ""),
                            "cookie": headers.get("cookie", ""), "origin": headers.get("origin", "")}}


def invoke(request):
    global spider, source, category_list, detail_key
    method, args = request["method"], request["args"]
    if method == "inspect":
        return inspect_script(request["script"])
    if "script" in request:
        spider = None
        source, category_list, detail_key = request["source"], [], None
        spider = load_spider(request["script"])
    if spider is None:
        raise RuntimeError("Spider 尚未初始化，请重新加载站源")
    if method == "categories":
        return categories()
    if method == "catalogPage":
        page, category = args
        if not category:
            options = category_list or categories()
            if options:
                category = options[0]["id"]
            elif hasattr(spider, "homeVideoContent"):
                return page_result(spider.homeVideoContent() if page == 1 else {}, page)
        return page_result(spider.categoryContent(category, page, False, {}), page)
    if method == "search":
        page, query = args
        return page_result(spider.searchContent(query, False, page), page)
    if method == "detail":
        return detail(*args)
    if method == "resolveMedia":
        return media(*args)
    raise ValueError("不支持的站源接口")


while line := input_stream.readline():
    try:
        send({"result": invoke(json.loads(line))})
    except BaseException as error:
        send({
            "error": f"{type(error).__name__}: {error}",
            "fatal": spider is None or not isinstance(error, Exception) or isinstance(error, (MemoryError, SystemError, RecursionError)),
        })
