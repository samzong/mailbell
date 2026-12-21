#!/usr/bin/env python3
"""Regenerate Resources/dmg/DS_Store, the Finder window layout that `make dmg` copies into the disk image.

The file is written directly, without Finder, so it holds no data from the machine that made it:
the background picture is found by volume name and path only. Run `make dmg-layout` after changing
anything in the constants below.

Needs two packages, at the versions the committed file was made with:
`python3 -m pip install ds-store==1.3.4 mac-alias==2.2.4`.
"""

import datetime
import pathlib
import sys

try:
    import ds_store
    import mac_alias
except ImportError:
    sys.exit("error: run `python3 -m pip install ds-store==1.3.4 mac-alias==2.2.4` first")

VOLUME = "Mailbell"
APP = "Mailbell.app"
BACKGROUND = ".background/background.tiff"
OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "Resources" / "dmg" / "DS_Store"

# The background is 660x400 points. The window bounds include the 28-point title bar, and the
# origin is measured from the bottom-left corner of the screen.
WINDOW_ORIGIN = (200, 300)
WINDOW_SIZE = (660, 428)
ICON_SIZE = 128
TEXT_SIZE = 13
POSITIONS = {APP: (170, 180), "Applications": (490, 180)}

# A fixed date keeps the output identical on every run. Finder does not check it.
EPOCH = datetime.datetime(2026, 1, 1, tzinfo=datetime.timezone.utc)


def background_alias() -> bytes:
    folder, filename = BACKGROUND.split("/")
    volume = mac_alias.VolumeInfo(
        name=VOLUME,
        creation_date=EPOCH,
        fs_type=b"H+",
        disk_type=mac_alias.ALIAS_FIXED_DISK,
        attribute_flags=0,
        fs_id=b"\x00\x00",
    )
    target = mac_alias.TargetInfo(
        kind=mac_alias.ALIAS_KIND_FILE,
        filename=filename,
        folder_cnid=0,
        cnid=0,
        creation_date=EPOCH,
        creator_code=b"\x00\x00\x00\x00",
        type_code=b"\x00\x00\x00\x00",
        folder_name=folder,
        carbon_path=f"{VOLUME}:{folder}:{filename}",
    )
    return mac_alias.Alias(volume=volume, target=target).to_bytes()


def main() -> None:
    window = {
        "ContainerShowSidebar": False,
        "PreviewPaneVisibility": False,
        "ShowPathbar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "SidebarWidth": 180,
        "WindowBounds": "{{%d, %d}, {%d, %d}}" % (*WINDOW_ORIGIN, *WINDOW_SIZE),
    }
    icons = {
        "viewOptionsVersion": 1,
        "arrangeBy": "none",
        "backgroundType": 2,
        "backgroundImageAlias": background_alias(),
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(ICON_SIZE),
        "textSize": float(TEXT_SIZE),
        "labelOnBottom": True,
        "showIconPreview": False,
        "showItemInfo": False,
        "scrollPositionX": 0.0,
        "scrollPositionY": 0.0,
    }

    OUTPUT.unlink(missing_ok=True)
    with ds_store.DSStore.open(str(OUTPUT), "w+") as store:
        store["."]["vSrn"] = ("long", 1)
        store["."]["bwsp"] = window
        store["."]["icvl"] = ("type", b"icnv")
        store["."]["icvp"] = icons
        for name, position in POSITIONS.items():
            store[name]["Iloc"] = position

    print(f"DMG layout regenerated at {OUTPUT}")


if __name__ == "__main__":
    main()
