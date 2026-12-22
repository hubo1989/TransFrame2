#!/usr/bin/env python3
"""Keep a Sparkle appcast and the asset names of its GitHub release in sync.

`generate_appcast` names a delta after the app ("TransFrame 2107-102.delta") and writes that name into the
enclosure URL, but GitHub stores an uploaded asset without spaces ("TransFrame.2107-102.delta"). The published
feed then points at a URL that 404s and every client silently falls back to the full DMG.

  appcast_assets.py reconcile <appcast.xml> --assets <names.txt> [--tag <tag>]
                                                                    rewrite enclosure URLs to the stored names
  appcast_assets.py verify <appcast.xml>                           every enclosure must resolve at its declared size
  appcast_assets.py --self-test                                    offline tests (Scripts/appcast_assets_test.py)
"""
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

ENCLOSURE_RE = re.compile(r"<enclosure\b[^>]*>")
ATTRIBUTE_RE = re.compile(r'([\w:.-]+)\s*=\s*"([^"]*)"')
URL_ATTRIBUTE_RE = re.compile(r'(\burl\s*=\s*")([^"]*)(")')
CONTENT_RANGE_RE = re.compile(r"bytes\s+\d+-\d+/(\d+)")


class AppcastError(Exception):
    """An appcast cannot be reconciled with the assets of its release."""


class Enclosure:
    def __init__(self, url, name, length):
        self.url = url  # as written in the feed
        self.name = name  # file name the URL asks for, percent-decoded
        self.length = length  # declared size in bytes, or None

    def __repr__(self):
        return f"Enclosure({self.name!r}, length={self.length!r})"


def _attributes(tag):
    return dict(ATTRIBUTE_RE.findall(tag))


def enclosures(text):
    """Every <enclosure> of the feed, in document order (full download and deltas)."""
    found = []
    for tag in ENCLOSURE_RE.findall(text):
        attributes = _attributes(tag)
        url = attributes.get("url")
        if url is None:
            continue
        name = urllib.parse.unquote(urllib.parse.urlsplit(url).path.rsplit("/", 1)[-1])
        found.append(Enclosure(url, name, attributes.get("length")))
    return found


def _stored_name(name, assets):
    """The asset GitHub stores for a file called `name`, or None when the release has no such asset.

    GitHub replaces spaces with dots in asset names; anything else is a real mismatch.
    """
    if name in assets:
        return name
    mangled = name.replace(" ", ".")
    return mangled if mangled in assets else None


def _release_tag(parts):
    """The release tag of a `…/releases/download/<tag>/<asset>` URL, or None for any other URL."""
    segments = parts.path.split("/")
    if "download" in segments:
        index = segments.index("download")
        if index + 2 < len(segments):
            return segments[index + 1]
    return None


def reconcile(text, asset_names, tag=None):
    """Rewrite enclosure URLs to the asset names the release actually has.

    Only the URL attributes change: lengths, signatures and every other byte of the feed stay as generated.
    With `tag`, enclosures that belong to another release are left to it. Returns (new_text, [(name_in_feed,
    stored_name), …]). Raises AppcastError when an enclosure of this release has no asset.
    """
    assets = set(asset_names)
    rewrites = []
    missing = []

    def replace(tag_match):
        tag_text = tag_match.group(0)
        url_match = URL_ATTRIBUTE_RE.search(tag_text)
        if url_match is None:
            return tag_text
        url = url_match.group(2)
        parts = urllib.parse.urlsplit(url)
        if tag is not None and _release_tag(parts) != tag:
            return tag_text
        name = urllib.parse.unquote(parts.path.rsplit("/", 1)[-1])
        stored = _stored_name(name, assets)
        if stored is None:
            missing.append(name)
            return tag_text
        if stored == name:
            return tag_text
        path = parts.path.rsplit("/", 1)[0] + "/" + urllib.parse.quote(stored)
        new_url = urllib.parse.urlunsplit(parts._replace(path=path))
        rewrites.append((name, stored))
        return tag_text[: url_match.start(2)] + new_url + tag_text[url_match.end(2) :]

    reconciled = ENCLOSURE_RE.sub(replace, text)
    if missing:
        raise AppcastError(
            "no release asset for: " + ", ".join(sorted(set(missing))) + f" (release has: {', '.join(sorted(assets))})"
        )
    return reconciled, rewrites


def check_response(status, headers, expected_length):
    """Why a fetched enclosure URL is unusable, or None when it resolves at the declared size."""
    if status not in (200, 206):
        return f"HTTP {status}"
    headers = {key.lower(): value for key, value in headers.items()}
    size = None
    content_range = headers.get("content-range")
    if content_range:
        match = CONTENT_RANGE_RE.search(content_range)
        if match:
            size = int(match.group(1))
    elif headers.get("content-length") is not None:
        size = int(headers["content-length"])
    if expected_length is None or size is None:
        return None  # nothing to compare against
    if size != int(expected_length):
        return f"serves {size} bytes, appcast declares {expected_length}"
    return None


def _fetch(url, timeout=60):
    """Ask for the first byte only: the status and the total size, without downloading the asset."""
    request = urllib.request.Request(url, headers={"Range": "bytes=0-0", "User-Agent": "transframe-appcast-check"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            response.read(1)
            return response.status, dict(response.headers)
    except urllib.error.HTTPError as error:
        return error.code, dict(error.headers or {})


def verify(text, fetch=None):
    """Every enclosure URL must resolve at the size the appcast declares. Returns the list of problems."""
    fetch = fetch or _fetch
    problems = []
    for enclosure in enclosures(text):
        status, headers = fetch(enclosure.url)
        problem = check_response(status, headers, enclosure.length)
        if problem:
            problems.append(f"{enclosure.url}: {problem}")
    return problems


def _reconcile_command(appcast_path, assets_path, tag=None):
    text = pathlib.Path(appcast_path).read_text(encoding="utf-8")
    asset_names = [line.strip() for line in pathlib.Path(assets_path).read_text(encoding="utf-8").splitlines() if line.strip()]
    try:
        reconciled, rewrites = reconcile(text, asset_names, tag=tag)
    except AppcastError as error:
        print(f"::error::{error}")
        return 1
    if reconciled != text:
        pathlib.Path(appcast_path).write_text(reconciled, encoding="utf-8")
    for name, stored in rewrites:
        print(f"::notice::appcast URL rewritten: {name} -> {stored}")
    print(f"appcast {appcast_path}: {len(rewrites)} URL(s) rewritten, {len(enclosures(reconciled))} enclosure(s) checked")
    return 0


def _verify_command(appcast_path, fetch=None):
    text = pathlib.Path(appcast_path).read_text(encoding="utf-8")
    found = enclosures(text)
    if not found:
        print(f"::error::{appcast_path} has no enclosure to verify")
        return 1
    problems = verify(text, fetch=fetch)
    for problem in problems:
        print(f"::error::{problem}")
    if problems:
        return 1
    print(f"appcast {appcast_path}: {len(found)} enclosure URL(s) resolve at the declared size")
    return 0


def main(argv, fetch=None):
    if argv == ["--self-test"]:
        return subprocess.call([sys.executable, str(pathlib.Path(__file__).with_name("appcast_assets_test.py"))])
    if len(argv) == 2 and argv[0] == "verify":
        return _verify_command(argv[1], fetch=fetch)
    if len(argv) >= 4 and argv[0] == "reconcile" and argv[2] == "--assets" and len(argv) in (4, 6):
        tag = argv[5] if len(argv) == 6 and argv[4] == "--tag" else None
        if len(argv) == 6 and argv[4] != "--tag":
            print(__doc__.strip())
            return 2
        return _reconcile_command(argv[1], argv[3], tag=tag)
    print(__doc__.strip())
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
