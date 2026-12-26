#!/usr/bin/env python3
"""
Embed AerialLandscapesTopShelf.appex inside AerialLandscapes.app (PlugIns)
and make the tvOS app depend on the extension target so it's built first.
Run AFTER add_topshelf_target.py — mirrors add_saver_embed.py.
"""
import plistlib, shutil, os, sys

PBXPROJ = os.path.join(os.path.dirname(__file__),
                       "AerialLandscapes.xcodeproj", "project.pbxproj")

APP_TARGET       = "604BFF6D2D238120004DA734"  # AerialLandscapes (tvOS) native target
TOPSHELF_TARGET  = "EE0001080000000000000001"
TOPSHELF_PRODUCT = "EE0001010000000000000001"  # AerialLandscapesTopShelf.appex ref

U = {
    "embed_phase": "EE0002000000000000000001",
    "bf_topshelf": "EE0002010000000000000001",  # PBXBuildFile for embed
    "dep":         "EE0002020000000000000001",  # PBXTargetDependency
    "container":   "EE0002030000000000000001",  # PBXContainerItemProxy
}


def load():
    with open(PBXPROJ, "rb") as f:
        return plistlib.load(f)


def save(data):
    with open(PBXPROJ, "wb") as f:
        plistlib.dump(data, f)


def patch(data):
    objs = data["objects"]
    if U["embed_phase"] in objs:
        print("Embed phase already present — nothing to do.")
        sys.exit(0)

    proj_uid = data["rootObject"]
    project_container = proj_uid

    # Build file that copies the extension, with code-sign-on-copy.
    objs[U["bf_topshelf"]] = {
        "isa": "PBXBuildFile",
        "fileRef": TOPSHELF_PRODUCT,
        "settings": {"ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]},
    }

    # Copy Files phase → PlugIns (dstSubfolderSpec 13) — same as the saver
    # embed into the Mac app, just a different target type (.appex).
    objs[U["embed_phase"]] = {
        "isa": "PBXCopyFilesBuildPhase",
        "buildActionMask": "2147483647",
        "dstPath": "",
        "dstSubfolderSpec": "13",
        "files": [U["bf_topshelf"]],
        "name": "Embed App Extensions",
        "runOnlyForDeploymentPostprocessing": "0",
    }

    # Dependency: app target depends on the extension target so it builds first.
    objs[U["container"]] = {
        "isa": "PBXContainerItemProxy",
        "containerPortal": project_container,
        "proxyType": "1",
        "remoteGlobalIDString": TOPSHELF_TARGET,
        "remoteInfo": "AerialLandscapesTopShelf",
    }
    objs[U["dep"]] = {
        "isa": "PBXTargetDependency",
        "target": TOPSHELF_TARGET,
        "targetProxy": U["container"],
    }

    app = objs[APP_TARGET]
    app["buildPhases"].append(U["embed_phase"])
    app.setdefault("dependencies", []).append(U["dep"])

    print("✅  Embedded AerialLandscapesTopShelf into AerialLandscapes.app/PlugIns + added build dependency")


if __name__ == "__main__":
    shutil.copy(PBXPROJ, PBXPROJ + ".bak4")
    data = load()
    patch(data)
    save(data)
