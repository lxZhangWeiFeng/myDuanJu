import json
import sys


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


def inspect_requirements(tree):
    import ast
    imports, direct = {}, set(tree.body)
    dynamic = incomplete = False

    def add(name, conditional):
        nonlocal incomplete
        if len(name.encode()) > 128:
            incomplete = True
        elif name in imports:
            imports[name] = imports[name] and conditional
        elif len(imports) < 128:
            imports[name] = conditional
        else:
            incomplete = True

    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                add(alias.name, node not in direct)
        elif isinstance(node, ast.ImportFrom):
            add("." * node.level + (node.module or ""), node not in direct)
        elif isinstance(node, ast.Call):
            target = node.func
            name = target.id if isinstance(target, ast.Name) else target.attr if isinstance(target, ast.Attribute) else None
            if name in ("__import__", "import_module"):
                dynamic = True
                if node.args and isinstance(node.args[0], ast.Constant):
                    value = node.args[0].value
                    if isinstance(value, str) and all(part.isidentifier() for part in value.split(".")):
                        add(value, True)
    return {"version": 1, "imports": [{"name": name, "conditional": imports[name]} for name in sorted(imports)],
            "dynamic": dynamic, "incomplete": incomplete}


def inspect_script(script):
    import _ast
    tree = compile(script, "main.py", "exec", _ast.PyCF_ONLY_AST)
    compile(tree, "main.py", "exec")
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
    return {"name": title, "search": has_search(methods.get("searchContent")), "requirements": inspect_requirements(tree)}


def inspect_line(line):
    try:
        request = json.loads(line)
        if request["method"] != "inspect":
            raise ValueError("仅支持语法预检")
        return {"result": inspect_script(request["script"])}
    except BaseException as error:
        fatal = not isinstance(error, Exception) or isinstance(error, (MemoryError, SystemError, RecursionError))
        return {"error": f"{type(error).__name__}: {error}", "fatal": fatal,
                "errorCode": "python_syntax" if isinstance(error, SyntaxError) else ""}


for line in sys.stdin.buffer:
    print(json.dumps(inspect_line(line), ensure_ascii=False), flush=True)
    del line
