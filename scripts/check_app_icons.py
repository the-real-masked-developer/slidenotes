"""Fail the build if the expected app icons are not present in the compiled bundle."""
import pathlib
import plistlib
import sys

app = pathlib.Path(sys.argv[1])
with (app / "Info.plist").open("rb") as stream:
    info = plistlib.load(stream)

expected = {"AppIconLavande", "AppIconPrune", "AppIconPorcelaine"}
for key in ("CFBundleIcons", "CFBundleIcons~ipad"):
    if key.endswith("~ipad") and key not in info:
        continue  # iPad uses the generic declaration when no override exists.
    icons = info[key]
    primary = icons["CFBundlePrimaryIcon"]
    if primary.get("CFBundleIconName") != "AppIcon":
        raise ValueError(f"{key}: Prune is not the primary AppIcon")
    alternates = icons.get("CFBundleAlternateIcons", {})
    if not expected.issubset(alternates):
        raise ValueError(f"{key}: missing alternate icons: {expected - alternates.keys()}")
    for name in expected:
        if not alternates[name].get("CFBundleIconFiles") and not alternates[name].get("CFBundleIconName"):
            raise ValueError(f"{key}: empty alternate icon declaration: {name}")

if not (app / "Assets.car").stat().st_size:
    raise ValueError("Empty asset catalog")
print("Icon catalog: Prune primary; Lavande, legacy Prune and Porcelaine declared.")
