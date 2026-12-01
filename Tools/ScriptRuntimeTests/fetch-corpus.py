#!/usr/bin/env python3
"""Downloads a corpus of real BoxJS scripts for `run.sh --compat`.

    Tools/ScriptRuntimeTests/fetch-corpus.py <out dir> [index URL or file]
    Tools/ScriptRuntimeTests/fetch-corpus.py --deps <out dir>   # after a compat run

The index is BoxJs-Hub's store.json (a list of subscriptions with `boxjs_url`);
a plain text file with one subscription URL per line works too. For every app
in every subscription, its `script` and each `scripts[].script` are saved under
<out dir>/scripts/, and <out dir>/manifest.json lists them with the app's keys.

`--deps` then fetches the libraries those scripts downloaded during a compat run
(JavaScript files they eval), so the next run serves them for real.

Only public subscription, script and library files are fetched. Keep the corpus out of
this repository: the scripts belong to their authors.
"""

import concurrent.futures
import hashlib
import json
import os
import sys
import urllib.parse
import urllib.request

HUB = "https://tomcatxue.github.io/BoxJs-Hub/store.json"
HEADERS = {"User-Agent": "Relay-ScriptCompat/1.0"}


def get(url, timeout=25):
    request = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return response.read()


def subscription_urls(index):
    raw = open(index, "rb").read() if os.path.exists(index) else get(index)
    text = raw.decode("utf-8-sig").strip()
    if text.startswith("["):
        return [item["boxjs_url"] for item in json.loads(text) if item.get("boxjs_url")]
    return [line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")]


CODE_HOSTS = ("cdn.jsdelivr.net", "unpkg.com", "cdnjs.cloudflare.com", "fastly.jsdelivr.net", "gcore.jsdelivr.net")


def looks_like_code(url):
    path = urllib.parse.urlparse(url).path.lower()
    host = urllib.parse.urlparse(url).netloc.lower()
    return path.endswith(".js") or path.endswith(".min.js") or host in CODE_HOSTS


def mirrors_of(url):
    """The GitHub original behind a proxy or CDN address, when this machine can't reach the mirror."""
    marker = "/https://raw.githubusercontent.com/"
    if marker in url:
        return [url[url.index(marker) + 1:]]
    parsed = urllib.parse.urlparse(url)
    if parsed.netloc.endswith("jsdelivr.net") and parsed.path.startswith("/gh/"):
        user, rest = parsed.path[4:].split("/", 1)
        repo_ref, path = rest.split("/", 1)
        repo, _, ref = repo_ref.partition("@")
        return [f"https://raw.githubusercontent.com/{user}/{repo}/{ref or 'master'}/{path}"]
    return []


def fetch_deps(out):
    """Libraries the scripts asked for in the last `run.sh --compat` (report.tsv's last column)."""
    os.makedirs(os.path.join(out, "deps"), exist_ok=True)
    urls = set()
    for line in open(os.path.join(out, "report.tsv"), encoding="utf-8").read().splitlines()[1:]:
        requested = line.split("\t")[-1]
        for item in requested.split(" "):
            if item.startswith("http") and looks_like_code(item):
                urls.add(item)
    deps_path = os.path.join(out, "deps.json")
    deps = json.load(open(deps_path)) if os.path.exists(deps_path) else {}
    def fetch(url):
        name = "deps/" + hashlib.sha1(url.encode()).hexdigest()[:16] + ".js"
        path = os.path.join(out, name)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return url, name
        for source in [url] + mirrors_of(url):
            try:
                data = get(source)
                open(path, "wb").write(data)
                return url, name
            except Exception as error:
                last = error
        print(f"  skip library {url}: {last}")
        return url, None
    # Entries whose download came back empty are tried again.
    deps = {u: n for u, n in deps.items() if os.path.getsize(os.path.join(out, n)) > 0}
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        for url, name in pool.map(fetch, sorted(urls - set(deps))):
            if name:
                deps[url] = name
    json.dump(deps, open(deps_path, "w"), indent=1)
    print(f"{len(deps)} libraries in {deps_path}")


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    if sys.argv[1] == "--deps":
        fetch_deps(sys.argv[2])
        return
    out = sys.argv[1]
    index = sys.argv[2] if len(sys.argv) > 2 else HUB
    os.makedirs(os.path.join(out, "scripts"), exist_ok=True)

    subs = {}
    def fetch_sub(url):
        try:
            return url, json.loads(get(url).decode("utf-8-sig"))
        except Exception as error:  # unreachable, not JSON (install pages), …
            return url, error
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        for url, result in pool.map(fetch_sub, subscription_urls(index)):
            if isinstance(result, dict):
                subs[url] = result
            else:
                print(f"  skip subscription {url}: {result}")
    print(f"{len(subs)} subscriptions")

    entries = []
    for url, sub in subs.items():
        name = sub.get("name") or sub.get("id") or url
        for app in sub.get("apps") or []:
            if not isinstance(app, dict):
                continue
            scripts = []
            if isinstance(app.get("script"), str):
                scripts.append(app["script"])
            for item in app.get("scripts") or []:
                if isinstance(item, dict) and isinstance(item.get("script"), str):
                    scripts.append(item["script"])
            keys = [k for k in (app.get("keys") or []) if isinstance(k, str)]
            for script in dict.fromkeys(s.strip() for s in scripts if s.strip().startswith("http")):
                entries.append({"subscription": name, "app": str(app.get("id", "")), "appName": str(app.get("name") or app.get("id") or ""),
                                "keys": keys, "url": script})

    unique = sorted({e["url"] for e in entries})
    print(f"{len(entries)} app scripts, {len(unique)} distinct URLs")
    files = {}
    def fetch_script(url):
        name = hashlib.sha1(url.encode()).hexdigest()[:16] + ".js"
        path = os.path.join(out, "scripts", name)
        if os.path.exists(path) and os.path.getsize(path) > 0:
            return url, name
        try:
            data = get(url)
            if len(data) > 3_000_000:
                return url, None
            open(path, "wb").write(data)
            return url, name
        except Exception as error:
            print(f"  skip script {url}: {error}")
            return url, None
    with concurrent.futures.ThreadPoolExecutor(8) as pool:
        for url, name in pool.map(fetch_script, unique):
            if name:
                files[url] = name

    manifest = []
    seen = set()
    for entry in entries:
        name = files.get(entry["url"])
        # One run per script file: the same URL in several apps runs once.
        if not name or entry["url"] in seen:
            continue
        seen.add(entry["url"])
        manifest.append({**entry, "file": "scripts/" + name})
    json.dump(manifest, open(os.path.join(out, "manifest.json"), "w"), ensure_ascii=False, indent=1)
    print(f"manifest: {len(manifest)} scripts in {out}")


if __name__ == "__main__":
    main()
