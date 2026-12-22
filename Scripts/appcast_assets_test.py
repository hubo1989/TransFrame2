#!/usr/bin/env python3
"""Self-test for appcast_assets.py (offline; no network). Run: appcast_assets.py --self-test"""
import importlib.util
import pathlib
import sys

SCRIPT = pathlib.Path(__file__).with_name("appcast_assets.py")

APPCAST = """<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
    <channel>
        <title>TransFrame 2</title>
        <item>
            <title>0.0.009</title>
            <sparkle:version>107</sparkle:version>
            <enclosure url="https://github.com/hubo1989/TransFrame2/releases/download/v0.0.009/TransFrame-2-0.0.009.dmg" length="11647797" type="application/octet-stream" sparkle:edSignature="gKZBfvzcjnGjkMu/Gv5NwGPZYhV8grKp4RvvYCFPrkvHJadlasaxhJJcnBp0QGbP+Ngn2m6rHLZYxd0dXWDXDw=="/>
            <sparkle:deltas>
                <enclosure url="https://github.com/hubo1989/TransFrame2/releases/download/v0.0.009/TransFrame%202107-102.delta" sparkle:deltaFrom="102" length="1700210" type="application/octet-stream" sparkle:deltaFromSparkleExecutableSize="979056" sparkle:deltaFromSparkleLocales="de,he,ar,el,ja,fa,uk" sparkle:edSignature="kOY30oNC8izRUVqhO8eb0Ktai6mDu3gQwlOcrrvSqgapcJC+EdreaMXb4/RFSnJLBQYEdGJDXC99rwwbPyi5AQ=="/>
                <enclosure url="https://github.com/hubo1989/TransFrame2/releases/download/v0.0.009/TransFrame%202107-97.delta" sparkle:deltaFrom="97" length="2285626" type="application/octet-stream" sparkle:deltaFromSparkleExecutableSize="979056" sparkle:deltaFromSparkleLocales="de,he,ar,el,ja,fa,uk" sparkle:edSignature="X4FicR1gAicSCtCBgC8oLv1UEltIhI11O3gshJrJnndjL2oQ01ypx/xy/N4KLCYcp/AtEy4iZEQelTqYY2cLCw=="/>
                <enclosure url="https://github.com/hubo1989/TransFrame2/releases/download/v0.0.009/TransFrame%202107-92.delta" sparkle:deltaFrom="92" length="2302074" type="application/octet-stream" sparkle:deltaFromSparkleExecutableSize="979056" sparkle:deltaFromSparkleLocales="de,he,ar,el,ja,fa,uk" sparkle:edSignature="XVsWLOql3x0xlYKyKkho9TS1eC9hbiMp+Za4X19V1rJx4GezF1PVO3w7yvXUpASPNTDvxb6wFHiLWJ7r70QBCw=="/>
            </sparkle:deltas>
        </item>
    </channel>
</rss>
"""

ASSETS = [
    "TransFrame-2-0.0.009.dmg",
    "TransFrame.2107-102.delta",
    "TransFrame.2107-97.delta",
    "TransFrame.2107-92.delta",
]


def load():
    spec = importlib.util.spec_from_file_location("appcast_assets", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main() -> int:
    mod = load()
    failures = []

    def check(name, condition, detail=""):
        if condition:
            print(f"  ok   {name}")
        else:
            print(f"  FAIL {name} {detail}")
            failures.append(name)

    # 1. enclosures(): every enclosure, with its declared length.
    encs = mod.enclosures(APPCAST)
    check("enclosures: four entries", len(encs) == 4, f"got {len(encs)}")
    check(
        "enclosures: url + length",
        [(e.name, e.length) for e in encs]
        == [
            ("TransFrame-2-0.0.009.dmg", "11647797"),
            ("TransFrame 2107-102.delta", "1700210"),
            ("TransFrame 2107-97.delta", "2285626"),
            ("TransFrame 2107-92.delta", "2302074"),
        ],
        f"got {[(e.name, e.length) for e in encs]}",
    )

    # 2. reconcile(): URLs rewritten to the names the release actually has; nothing else touched.
    fixed, rewrites = mod.reconcile(APPCAST, ASSETS)
    check("reconcile: three rewrites", len(rewrites) == 3, f"got {rewrites}")
    check("reconcile: no %20 left", "%20" not in fixed)
    check(
        "reconcile: delta URLs use the stored asset names",
        all(f"TransFrame.{n}.delta" in fixed for n in ("2107-102", "2107-97", "2107-92")),
    )
    check("reconcile: DMG URL untouched", fixed.count("TransFrame-2-0.0.009.dmg") == 1)
    check(
        "reconcile: signatures and lengths untouched",
        all(sig in fixed for sig in (
            "gKZBfvzcjnGjkMu/Gv5NwGPZYhV8grKp4RvvYCFPrkvHJadlasaxhJJcnBp0QGbP+Ngn2m6rHLZYxd0dXWDXDw==",
            "kOY30oNC8izRUVqhO8eb0Ktai6mDu3gQwlOcrrvSqgapcJC+EdreaMXb4/RFSnJLBQYEdGJDXC99rwwbPyi5AQ==",
            "X4FicR1gAicSCtCBgC8oLv1UEltIhI11O3gshJrJnndjL2oQ01ypx/xy/N4KLCYcp/AtEy4iZEQelTqYY2cLCw==",
            "XVsWLOql3x0xlYKyKkho9TS1eC9hbiMp+Za4X19V1rJx4GezF1PVO3w7yvXUpASPNTDvxb6wFHiLWJ7r70QBCw==",
        ))
        and 'length="1700210"' in fixed
        and 'sparkle:deltaFrom="102"' in fixed,
    )
    check(
        "reconcile: only the URL attributes changed",
        fixed.replace("TransFrame.", "TransFrame%20") == APPCAST,
        "differs beyond the delta URLs",
    )

    # 3. reconcile(): idempotent on an already-correct appcast.
    again, rewrites2 = mod.reconcile(fixed, ASSETS)
    check("reconcile: idempotent", again == fixed and rewrites2 == [], f"got {rewrites2}")

    # 4. reconcile(): an enclosure with no matching asset is an error, not a silent 404.
    try:
        mod.reconcile(APPCAST, ["TransFrame-2-0.0.009.dmg"])
        check("reconcile: missing asset raises", False, "no error raised")
    except mod.AppcastError as error:
        check("reconcile: missing asset raises", "TransFrame 2107-102.delta" in str(error), str(error))

    # 5. check_response(): status and size validation.
    check("check_response: 200 with matching size", mod.check_response(200, {"Content-Length": "1700210"}, "1700210") is None)
    check("check_response: 206 with matching range", mod.check_response(206, {"Content-Range": "bytes 0-0/1700210"}, "1700210") is None)
    bad_size = mod.check_response(200, {"Content-Length": "1700211"}, "1700210")
    check("check_response: size mismatch reported", bad_size is not None and "1700210" in bad_size and "1700211" in bad_size, str(bad_size))
    not_found = mod.check_response(404, {}, "1700210")
    check("check_response: 404 reported", not_found is not None and "404" in not_found, str(not_found))
    check("check_response: unknown size is not a failure", mod.check_response(200, {}, None) is None)

    # 6. verify(): every enclosure must resolve at the declared size.
    sizes = {name: length for name, length in (
        ("TransFrame-2-0.0.009.dmg", "11647797"),
        ("TransFrame.2107-102.delta", "1700210"),
        ("TransFrame.2107-97.delta", "2285626"),
        ("TransFrame.2107-92.delta", "2302074"),
    )}

    def fake_fetch(url):
        name = url.rsplit("/", 1)[1]
        if name in sizes:
            return 200, {"Content-Length": sizes[name]}
        return 404, {}

    check("verify: clean feed has no errors", mod.verify(fixed, fetch=fake_fetch) == [])

    def broken_fetch(url):
        if url.endswith("TransFrame.2107-102.delta"):
            return 404, {}
        return fake_fetch(url)

    errors = mod.verify(fixed, fetch=broken_fetch)
    check(
        "verify: unreachable delta reported",
        len(errors) == 1 and "TransFrame.2107-102.delta" in errors[0] and "404" in errors[0],
        str(errors),
    )

    def wrong_size_fetch(url):
        if url.endswith("TransFrame.2107-97.delta"):
            return 200, {"Content-Length": "1"}
        return fake_fetch(url)

    errors = mod.verify(fixed, fetch=wrong_size_fetch)
    check("verify: size mismatch reported", len(errors) == 1 and "TransFrame.2107-97.delta" in errors[0], str(errors))

    # 7. main(): the command line the release workflow calls.
    import contextlib
    import io
    import tempfile

    def quiet(call):
        with contextlib.redirect_stdout(io.StringIO()):
            return call()

    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / "appcast.xml").write_text(APPCAST, encoding="utf-8")
        (tmp / "assets.txt").write_text("\n".join(ASSETS) + "\n", encoding="utf-8")

        clean = quiet(lambda: mod.main(["verify", str(tmp / "appcast.xml")], fetch=lambda url: (200, {})))
        check("main: verify returns 0 on a clean feed", clean == 0, f"got {clean}")
        broken = quiet(lambda: mod.main(["verify", str(tmp / "appcast.xml")], fetch=lambda url: (404, {})))
        check("main: verify returns 1 on a broken feed", broken == 1, f"got {broken}")
        reconciled = quiet(lambda: mod.main(["reconcile", str(tmp / "appcast.xml"), "--assets", str(tmp / "assets.txt")]))
        check(
            "main: reconcile rewrites the file in place",
            reconciled == 0 and "%20" not in (tmp / "appcast.xml").read_text(encoding="utf-8"),
            f"got {reconciled}",
        )
        unknown = quiet(lambda: mod.main(["frobnicate"]))
        check("main: unknown invocation returns 2", unknown == 2, f"got {unknown}")

        tagged = quiet(
            lambda: mod.main(["reconcile", str(tmp / "appcast.xml"), "--assets", str(tmp / "assets.txt"), "--tag", "v0.0.009"])
        )
        check("main: reconcile accepts --tag", tagged == 0, f"got {tagged}")

    # 8. reconcile(): with a tag, enclosures of another release are left to their own release.
    foreign = APPCAST.replace("/releases/download/v0.0.009/", "/releases/download/v0.0.008/")
    text, rewrites = mod.reconcile(foreign, ASSETS, tag="v0.0.007")
    check("reconcile: enclosure of another release untouched", text == foreign and rewrites == [], f"got {rewrites}")
    text, rewrites = mod.reconcile(APPCAST, ASSETS, tag="v0.0.009")
    check("reconcile: own release reconciled", len(rewrites) == 3, f"got {rewrites}")
    text, rewrites = mod.reconcile(foreign, ASSETS, tag="v0.0.009")
    check("reconcile: foreign release not an error", text == foreign and rewrites == [], f"got {rewrites}")

    if failures:
        print(f"appcast_assets self-test FAILED ({len(failures)}): {', '.join(failures)}")
        return 1
    print("appcast_assets self-test passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
