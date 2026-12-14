#!/usr/bin/env python3
"""Attach an uploaded build to a new App Store version and (optionally) submit it.

Uses the App Store Connect REST API with the team API key (no Xcode GUI).
Requires: pip install pyjwt cryptography

  python3 asc_release.py --version 1.5 --build 6 --whats-new "..."            # prepare only
  python3 asc_release.py --version 1.5 --build 6 --whats-new "..." --submit   # + submit for review
  python3 asc_release.py --status                                              # read-only status

Steps (each is idempotent, so re-running after a fix is safe):
  1. Wait for the build to finish processing (state VALID).
  2. Set the build's usesNonExemptEncryption=false if unanswered.
  3. Create the App Store version (or reuse an editable one) with the build attached.
  4. Set "What's New" on every localization.
  5. Ensure App Review contact details exist — copied from the previous
     version if this one is blank; aborts if none can be found.
  6. --submit: create/reuse a review submission, add the version, submit.

Known gotchas (hit on iOS 1.4, 2026-12-13):
  * Apple adds required age-rating questions over time (e.g. `socialMedia`).
    They must be answered on the PREPARE_FOR_SUBMISSION appInfo, not the live
    one. The script prints Apple's associatedErrors so you can see which.
"""
import argparse, json, sys, time, urllib.error, urllib.request
from pathlib import Path

try:
    import jwt
except ImportError:
    sys.exit("pyjwt missing: pip install pyjwt cryptography")

KEY_ID = "43JTC2KZZS"
ISSUER = "69a6de82-9bc5-47e3-e053-5b8c7c11a4d1"
KEY_PATH = Path.home() / ".appstoreconnect/private_keys" / f"AuthKey_{KEY_ID}.p8"
BUNDLE_ID = "pjloury.AerialLandscapes"
API = "https://api.appstoreconnect.apple.com"
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"}


class ASCError(Exception):
    pass


def token():
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      KEY_PATH.read_text(), algorithm="ES256", headers={"kid": KEY_ID})


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + token(),
                                          "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        lines = [f"HTTP {e.code} {method} {path}"]
        try:
            for err in json.loads(raw)["errors"]:
                lines.append(f"  {err.get('detail') or err.get('title')}")
                for src, errs in err.get("meta", {}).get("associatedErrors", {}).items():
                    for x in errs:
                        lines.append(f"    {src}: {x['detail']}")
        except Exception:
            lines.append(raw[:1000])
        raise ASCError("\n".join(lines)) from None


def patch(kind, id_, attrs):
    return call("PATCH", f"/v1/{kind}/{id_}", {"data": {"type": kind, "id": id_, "attributes": attrs}})


def app_id():
    data = call("GET", f"/v1/apps?filter[bundleId]={BUNDLE_ID}")["data"]
    if not data:
        raise ASCError(f"No app with bundle id {BUNDLE_ID}")
    return data[0]["id"]


def wait_for_build(aid, build, platform, timeout_min):
    deadline = time.time() + timeout_min * 60
    while True:
        data = call("GET", f"/v1/builds?filter[app]={aid}&filter[version]={build}"
                           f"&filter[preReleaseVersion.platform]={platform}")["data"]
        state = data[0]["attributes"]["processingState"] if data else "NOT_FOUND"
        print(f"build {build}: {state}")
        if state == "VALID":
            return data[0]
        if state in ("FAILED", "INVALID"):
            raise ASCError(f"Build {build} processing {state}")
        if time.time() > deadline:
            raise ASCError(f"Build {build} not VALID after {timeout_min} min")
        time.sleep(60)


def ensure_version(aid, version, build_id, platform):
    versions = call("GET", f"/v1/apps/{aid}/appStoreVersions?filter[platform]={platform}&limit=10")["data"]
    for v in versions:
        if v["attributes"]["versionString"] == version:
            state = v["attributes"]["appStoreState"]
            if state not in EDITABLE:
                raise ASCError(f"Version {version} exists in state {state}; bump MARKETING_VERSION")
            call("PATCH", f"/v1/appStoreVersions/{v['id']}/relationships/build",
                 {"data": {"type": "builds", "id": build_id}})
            print(f"reusing version {version} ({state}), build attached")
            return v["id"], versions
    v = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": platform, "versionString": version},
        "relationships": {"app": {"data": {"type": "apps", "id": aid}},
                          "build": {"data": {"type": "builds", "id": build_id}}}}})["data"]
    print(f"created version {version}, build attached")
    return v["id"], versions


def ensure_review_contact(vid, previous_versions):
    detail = call("GET", f"/v1/appStoreVersions/{vid}/appStoreReviewDetail")["data"]
    if detail["attributes"].get("contactEmail"):
        return
    keys = ["contactFirstName", "contactLastName", "contactPhone", "contactEmail"]
    for v in previous_versions:
        if v["id"] == vid:
            continue
        try:
            old = call("GET", f"/v1/appStoreVersions/{v['id']}/appStoreReviewDetail")["data"]["attributes"]
        except ASCError:
            continue
        if all(old.get(k) for k in keys):
            patch("appStoreReviewDetails", detail["id"],
                  {**{k: old[k] for k in keys}, "demoAccountRequired": bool(old.get("demoAccountRequired"))})
            print(f"review contact copied from {v['attributes']['versionString']}")
            return
    raise ASCError("No App Review contact details found on this or earlier versions — "
                   "fill them in once in App Store Connect (App Review Information), then re-run.")


def submit(aid, vid, platform):
    open_subs = call("GET", f"/v1/reviewSubmissions?filter[app]={aid}&filter[platform]={platform}"
                            "&filter[state]=READY_FOR_REVIEW")["data"]
    if open_subs:
        rs = open_subs[0]["id"]
    else:
        rs = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": platform},
            "relationships": {"app": {"data": {"type": "apps", "id": aid}}}}})["data"]["id"]
    items = call("GET", f"/v1/reviewSubmissions/{rs}/items")["data"]
    if not items:
        call("POST", "/v1/reviewSubmissionItems", {"data": {
            "type": "reviewSubmissionItems",
            "relationships": {"reviewSubmission": {"data": {"type": "reviewSubmissions", "id": rs}},
                              "appStoreVersion": {"data": {"type": "appStoreVersions", "id": vid}}}}})
    state = patch("reviewSubmissions", rs, {"submitted": True})["data"]["attributes"]["state"]
    print(f"review submission {rs}: {state}")


def status(aid, platform):
    for v in call("GET", f"/v1/apps/{aid}/appStoreVersions?filter[platform]={platform}&limit=5")["data"]:
        print(f"{v['attributes']['versionString']:>8}  {v['attributes']['appStoreState']}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--version", help="marketing version, e.g. 1.5")
    p.add_argument("--build", help="build number, e.g. 6")
    p.add_argument("--whats-new", help="release notes text")
    p.add_argument("--platform", default="IOS", choices=["IOS", "TV_OS", "MAC_OS"])
    p.add_argument("--submit", action="store_true", help="submit for App Review (otherwise prepare only)")
    p.add_argument("--status", action="store_true", help="print recent versions and exit")
    p.add_argument("--wait-min", type=int, default=45, help="max minutes to wait for build processing")
    a = p.parse_args()
    try:
        aid = app_id()
        if a.status:
            return status(aid, a.platform)
        if not (a.version and a.build and a.whats_new):
            p.error("--version, --build and --whats-new are required")
        build = wait_for_build(aid, a.build, a.platform, a.wait_min)
        if build["attributes"].get("usesNonExemptEncryption") is None:
            patch("builds", build["id"], {"usesNonExemptEncryption": False})
            print("encryption: none (exempt)")
        vid, versions = ensure_version(aid, a.version, build["id"], a.platform)
        for loc in call("GET", f"/v1/appStoreVersions/{vid}/appStoreVersionLocalizations")["data"]:
            patch("appStoreVersionLocalizations", loc["id"], {"whatsNew": a.whats_new})
            print(f"What's New set ({loc['attributes']['locale']})")
        ensure_review_contact(vid, versions)
        if a.submit:
            submit(aid, vid, a.platform)
        else:
            print("Prepared. Re-run with --submit to send for review.")
    except ASCError as e:
        sys.exit(str(e))


if __name__ == "__main__":
    main()
