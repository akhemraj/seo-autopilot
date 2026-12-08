#!/usr/bin/env python3
"""Turn one fetched HTML page into a JSON object of SEO facts (stdlib only).

usage: extract_page.py <body_file> <final_url> <headers_file> <status> <redirects>
"""
import json
import sys
from html.parser import HTMLParser
from urllib.parse import urljoin, urldefrag, urlparse

SKIP = ("script", "style", "noscript")
TEXT_MAX = 300
URL_MAX = 500
H1_MAX = 10
LINKS_MAX = 200
JSONLD_TYPES_MAX = 50
JSONLD_TYPE_LEN = 100


def clip(s, n):
    if s is None:
        return None
    return s if len(s) <= n else s[:n]


def host_key(url):
    h = (urlparse(url).hostname or "").lower()
    return h[4:] if h.startswith("www.") else h


class Facts(HTMLParser):
    def __init__(self, base):
        super().__init__(convert_charrefs=True)
        self.base = base
        self.title = None
        self.description = None
        self.canonical = None
        self.meta_robots = None
        self.lang = None
        self.has_og = False
        self.h1, self.h2 = [], []
        self.links = []
        self.imgs_no_alt = 0
        self.words = 0
        self.jsonld = []
        self._skip = 0
        self._in_title = False
        self._title_buf = []
        self._head = None  # (list, buffer) for h1/h2
        self._ld = None

    def handle_starttag(self, tag, attrs):
        a = {k.lower(): (v or "") for k, v in attrs}
        if tag == "html" and self.lang is None and a.get("lang"):
            self.lang = a["lang"]
        elif tag == "title" and self.title is None:
            self._in_title = True
        elif tag == "meta":
            name = a.get("name", "").lower()
            if name == "description" and self.description is None:
                self.description = a.get("content", "").strip()
            elif name == "robots" and self.meta_robots is None:
                self.meta_robots = a.get("content", "").strip()
            if a.get("property", "").lower().startswith("og:"):
                self.has_og = True
        elif tag == "link":
            if "canonical" in a.get("rel", "").lower().split() and self.canonical is None:
                self.canonical = a.get("href", "").strip()
        elif tag == "a":
            href = a.get("href", "").strip()
            if href:
                try:
                    u = urldefrag(urljoin(self.base, href))[0]
                    ok = urlparse(u).scheme in ("http", "https")
                    host_key(u)
                except ValueError:
                    ok = False
                if ok:
                    self.links.append(u)
        elif tag == "img":
            if "alt" not in a:
                self.imgs_no_alt += 1
        elif tag in ("h1", "h2"):
            self._head = (self.h1 if tag == "h1" else self.h2, [])
        if tag == "script" and a.get("type", "").lower().split(";")[0].strip() == "application/ld+json":
            self._ld = []
        if tag in SKIP:
            self._skip += 1

    def handle_endtag(self, tag):
        if tag == "title" and self._in_title:
            self._in_title = False
            self.title = " ".join("".join(self._title_buf).split())
        elif tag in ("h1", "h2") and self._head:
            text = " ".join("".join(self._head[1]).split())
            if text:
                self._head[0].append(text)
            self._head = None
        if tag == "script" and self._ld is not None:
            self.jsonld.append("".join(self._ld))
            self._ld = None
        if tag in SKIP and self._skip:
            self._skip -= 1

    def handle_data(self, data):
        if self._ld is not None:
            self._ld.append(data)
        if self._in_title:
            self._title_buf.append(data)
        if self._skip or self._in_title:
            return
        if self._head:
            self._head[1].append(data)
        self.words += len(data.split())


def collect_types(node, out):
    if isinstance(node, list):
        for n in node:
            collect_types(n, out)
    elif isinstance(node, dict):
        t = node.get("@type")
        for x in (t if isinstance(t, list) else [t]):
            if isinstance(x, str) and x not in out:
                out.append(x)
        for v in node.values():
            if isinstance(v, (list, dict)):
                collect_types(v, out)


def read_headers(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            text = f.read()
    except OSError:
        return {}
    blocks, cur = [], []
    for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if line.strip() == "":
            if cur:
                blocks.append(cur)
                cur = []
        else:
            cur.append(line)
    if cur:
        blocks.append(cur)
    hdrs = {}
    for line in (blocks[-1] if blocks else []):
        if ":" in line and not line.startswith("HTTP/"):
            k, v = line.split(":", 1)
            hdrs[k.strip().lower()] = v.strip()
    return hdrs


def to_int(s):
    try:
        return int(s)
    except (TypeError, ValueError):
        return 0


def main(argv):
    if len(argv) != 6:
        print("usage: extract_page.py <body_file> <final_url> <headers_file> <status> <redirects>", file=sys.stderr)
        return 2
    body_file, final_url, headers_file, status, redirects = argv[1:]
    try:
        with open(body_file, "rb") as f:
            raw = f.read()
    except OSError as e:
        print("cannot read body: %s" % e, file=sys.stderr)
        return 2
    hdrs = read_headers(headers_file)
    ctype = hdrs.get("content-type")
    out = {
        "url": clip(final_url, URL_MAX), "status": to_int(status), "redirects": to_int(redirects),
        "content_type": clip(ctype, URL_MAX), "title": None, "title_len": 0,
        "description": None, "description_len": 0, "canonical": None,
        "meta_robots": None, "x_robots_tag": clip(hdrs.get("x-robots-tag"), URL_MAX),
        "h1": [], "h2": [], "jsonld_types": [], "jsonld_invalid": 0,
        "word_count": 0, "internal_links": [], "images_missing_alt": 0,
        "lang": None, "has_og": False, "last_modified": clip(hdrs.get("last-modified"), URL_MAX),
    }
    is_html = ctype is None or "html" in ctype.lower()
    if is_html:
        p = Facts(final_url)
        parse_error = False
        try:
            p.feed(raw.decode("utf-8", errors="replace"))
            p.close()
        except Exception:
            parse_error = True
        types, invalid = [], 0
        for block in p.jsonld:
            try:
                collect_types(json.loads(block), types)
            except (ValueError, RecursionError):
                invalid += 1
        me = host_key(final_url)
        links = []
        for u in p.links:
            if len(links) >= LINKS_MAX:
                break
            if host_key(u) == me and u not in links:
                links.append(clip(u, URL_MAX))
        out.update({
            "title": clip(p.title, TEXT_MAX), "title_len": len(p.title or ""),
            "description": clip(p.description, TEXT_MAX), "description_len": len(p.description or ""),
            "canonical": clip(p.canonical, URL_MAX), "meta_robots": clip(p.meta_robots, TEXT_MAX),
            "h1": [clip(x, TEXT_MAX) for x in p.h1[:H1_MAX]],
            "h2": [clip(x, TEXT_MAX) for x in p.h2[:10]],
            "jsonld_types": [clip(t, JSONLD_TYPE_LEN) for t in types[:JSONLD_TYPES_MAX]],
            "jsonld_invalid": invalid,
            "word_count": p.words, "internal_links": links,
            "images_missing_alt": p.imgs_no_alt, "lang": clip(p.lang, TEXT_MAX), "has_og": p.has_og,
        })
        if parse_error:
            out["parse_error"] = True
    print(json.dumps(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
