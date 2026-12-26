#!/usr/bin/env python3
"""
Add the AerialLandscapesTopShelf (tv-app-extension) target to
AerialLandscapes.xcodeproj — Top Shelf content for the tvOS Home Screen.

Mirrors add_saver_target.py: pbxproj -> XML -> patch -> XML plist (Xcode
re-normalises to OpenStep on next save). Run add_topshelf_embed.py after
this to embed the built .appex into the main tvOS app and wire the build
dependency — mirrors add_saver_target.py / add_saver_embed.py being two
separate steps.

NOTE: unlike the Mac targets added by add_saver_target.py (which use
GENERATE_INFOPLIST_FILE + INFOPLIST_KEY_* flat build settings), this target
uses a literal checked-in Info.plist (INFOPLIST_FILE) — NSExtension is a
nested dict (extension point + principal class), which has no flat
INFOPLIST_KEY_* equivalent the generated-Info.plist mechanism supports.
"""
import plistlib, shutil, os, sys

PBXPROJ = os.path.join(os.path.dirname(__file__),
                       "AerialLandscapes.xcodeproj", "project.pbxproj")
TEAM    = "D2GRT69L42"
BUNDLE  = "pjloury.AerialLandscapes.TopShelf"
TARGET  = "AerialLandscapesTopShelf"

U = {
    "group":         "EE0001000000000000000001",  # AerialLandscapesTopShelf synced folder
    "appex_ref":     "EE0001010000000000000001",  # product .appex
    "src_phase":     "EE0001020000000000000001",
    "fw_phase":      "EE0001030000000000000001",
    "res_phase":     "EE0001040000000000000001",
    "debug_cfg":     "EE0001050000000000000001",
    "release_cfg":   "EE0001060000000000000001",
    "cfg_list":      "EE0001070000000000000001",
    "target":        "EE0001080000000000000001",
}


def load():
    # project.pbxproj in this repo is already XML-plist format (confirmed by
    # reading it directly), so no plutil round-trip is needed here — unlike
    # add_saver_target.py, which was written assuming a Mac with plutil on
    # PATH. plistlib.dump() below still normalizes to XML either way.
    with open(PBXPROJ, "rb") as f:
        return plistlib.load(f)


def save(data):
    with open(PBXPROJ, "wb") as f:
        plistlib.dump(data, f)


def build_settings(extra=None):
    base = {
        "SDKROOT": "appletvos",
        "TVOS_DEPLOYMENT_TARGET": "18.0",
        "TARGETED_DEVICE_FAMILY": "3",
        "CODE_SIGN_STYLE": "Automatic",
        "DEVELOPMENT_TEAM": TEAM,
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE,
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "INFOPLIST_FILE": "AerialLandscapesTopShelf/Info.plist",
        "MARKETING_VERSION": "1.0",
        "CURRENT_PROJECT_VERSION": "1",
        "SWIFT_VERSION": "5.0",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
        "SKIP_INSTALL": "YES",
        "LD_RUNPATH_SEARCH_PATHS": [
            "$(inherited)",
            "@executable_path/Frameworks",
            "@executable_path/../../Frameworks",
        ],
    }
    if extra:
        base.update(extra)
    return base


def patch(data):
    objs = data["objects"]
    if U["target"] in objs:
        print("TopShelf target already present — nothing to do.")
        sys.exit(0)

    # ── Synced folder group (source + Info.plist both live here) ──
    objs[U["group"]] = {
        "isa": "PBXFileSystemSynchronizedRootGroup",
        "path": TARGET,
        "sourceTree": "<group>",
    }

    # ── Product reference ──────────────────────────────────
    objs[U["appex_ref"]] = {
        "isa": "PBXFileReference",
        "explicitFileType": "wrapper.app-extension",
        "includeInIndex": "0",
        "path": f"{TARGET}.appex",
        "sourceTree": "BUILT_PRODUCTS_DIR",
    }

    # ── Build phases (sources come from the synced group → empty) ──
    objs[U["src_phase"]] = {
        "isa": "PBXSourcesBuildPhase", "buildActionMask": "2147483647",
        "files": [], "runOnlyForDeploymentPostprocessing": "0",
    }
    objs[U["fw_phase"]] = {
        "isa": "PBXFrameworksBuildPhase", "buildActionMask": "2147483647",
        "files": [], "runOnlyForDeploymentPostprocessing": "0",
    }
    objs[U["res_phase"]] = {
        "isa": "PBXResourcesBuildPhase", "buildActionMask": "2147483647",
        "files": [], "runOnlyForDeploymentPostprocessing": "0",
    }

    # ── Build configs ──────────────────────────────────────
    objs[U["debug_cfg"]] = {
        "isa": "XCBuildConfiguration",
        "buildSettings": build_settings({"DEBUG_INFORMATION_FORMAT": "dwarf"}),
        "name": "Debug",
    }
    objs[U["release_cfg"]] = {
        "isa": "XCBuildConfiguration",
        "buildSettings": build_settings({
            "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
            "SWIFT_COMPILATION_MODE": "wholemodule",
        }),
        "name": "Release",
    }
    objs[U["cfg_list"]] = {
        "isa": "XCConfigurationList",
        "buildConfigurations": [U["debug_cfg"], U["release_cfg"]],
        "defaultConfigurationIsVisible": "0",
        "defaultConfigurationName": "Release",
    }

    # ── Native target (tv-app-extension) ───────────────────
    objs[U["target"]] = {
        "isa": "PBXNativeTarget",
        "buildConfigurationList": U["cfg_list"],
        "buildPhases": [U["src_phase"], U["fw_phase"], U["res_phase"]],
        "buildRules": [],
        "dependencies": [],
        "fileSystemSynchronizedGroups": [U["group"]],
        "name": TARGET,
        "productName": TARGET,
        "productReference": U["appex_ref"],
        "productType": "com.apple.product-type.tv-app-extension",
    }

    # ── Wire into project ──────────────────────────────────
    proj_uid = data["rootObject"]
    proj = objs[proj_uid]
    proj["targets"].append(U["target"])
    proj.setdefault("attributes", {}).setdefault("TargetAttributes", {})[U["target"]] = {
        "CreatedOnToolsVersion": "16.0",
    }

    # Add the folder group to the main group, product to Products.
    main_group = objs[proj["mainGroup"]]
    if U["group"] not in main_group["children"]:
        main_group["children"].append(U["group"])
    for uid, obj in objs.items():
        if obj.get("isa") == "PBXGroup" and obj.get("name") == "Products":
            obj["children"].append(U["appex_ref"])
            break

    print(f"✅  Patched project — added target '{TARGET}' "
          f"(run add_topshelf_embed.py next to embed it in the main app)")


if __name__ == "__main__":
    shutil.copy(PBXPROJ, PBXPROJ + ".bak3")
    data = load()
    patch(data)
    save(data)
