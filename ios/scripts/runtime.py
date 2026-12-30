"""Resolve QuickR's simulator roles. Only ensure and ci may change simulator state."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys

MODEL = "iPhone 16 Pro Max"
IOS = Path(__file__).resolve().parents[1]


def version(value):
    if not re.fullmatch(r"\d+\.\d+(?:\.\d+)?", value):
        raise ValueError(f"invalid iOS version {value!r}")
    major, minor, *patch = map(int, value.split("."))
    return major, minor, patch[0] if patch else 0


def minimum(spec):
    match = re.search(r'^    iOS: "([\d.]+)"$', spec, re.M)
    if not match:
        raise ValueError("missing deploymentTarget in project.yml")
    return match[1]


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def inventory(*args):
    return json.loads(output("xcrun", "simctl", *args, "-j"))


def current(floor):
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version")
    path = output("xcode-select", "-p")
    if "beta" in path.lower() or version(sdk) < version(floor):
        raise ValueError(f"select stable Xcode with an iOS {floor}+ SDK (found {sdk} at {path})")
    return sdk


def base_name(target):
    major, minor, patch = version(target)
    parts = [major, minor, patch] if patch else [major, minor] if minor else [major]
    return "quickR iOS" + "-".join(map(str, parts))


def runtime(target):
    return next(
        (
            r
            for r in inventory("list", "runtimes")["runtimes"]
            if ".SimRuntime.iOS-" in r["identifier"]
            and r["isAvailable"]
            and version(r["version"]) == version(target)
        ),
        None,
    )


def model_for(selected, model):
    return next((m for m in selected["supportedDeviceTypes"] if m["name"] == model), None)


def compatible(floor, sdk, model, provision=False):
    """An SDK may ship a device-specific runtime, e.g. 27.1 for iPhone Duo."""
    if version(floor) == version(sdk):
        return floor
    selected = runtime(sdk)
    # Both 27.1 images seen on Xcode 27.1 are Duo-only. Avoid a multi-GB
    # download on clean machines. Installed metadata always takes precedence.
    if not selected and version(sdk) == (27, 1, 0) and model == "iPhone 16 Pro Max":
        return floor
    if not selected and provision:
        selected = download(sdk)
    if not selected or model_for(selected, model):
        return sdk
    print(f"ios: iOS {sdk} does not support {model}; using iOS {floor}", file=sys.stderr)
    return floor


def download(target):
    subprocess.run(
        ["xcodebuild", "-downloadPlatform", "iOS", "-buildVersion", target], stdout=sys.stderr, check=True
    )
    selected = runtime(target)
    if not selected:
        raise ValueError(f"no available iOS {target} runtime after download")
    return selected


def installed(target, model):
    """The installed iOS `target` runtime that simulates `model`. Nothing is downloaded."""
    selected = next(
        (
            r
            for r in inventory("list", "runtimes")["runtimes"]
            if ".SimRuntime.iOS-" in r["identifier"]
            and r["isAvailable"]
            and version(r["version"]) == version(target)
            and model_for(r, model)
        ),
        None,
    )
    if not selected:
        raise ValueError(f"IOS_CI_RUNTIME: no installed iOS {target} runtime simulates {model}")
    return selected


def ensure(target, model, suffix="", selected=None):
    selected = selected or runtime(target) or download(target)
    device_type = model_for(selected, model)
    if not device_type:
        raise ValueError(f"iOS {target} cannot simulate {model}")
    key = selected["identifier"]
    devices = inventory("list", "devices")["devices"]
    name = base_name(target) + " " + model + suffix
    for runtime_key, group in devices.items():
        for device in group:
            if not device["isAvailable"]:
                continue
            if device["name"] == name or (not suffix and device["name"] == model and runtime_key == key):
                if runtime_key != key or device["deviceTypeIdentifier"] != device_type["identifier"]:
                    raise ValueError(f"unexpected runtime or device type for {name}")
                return device["udid"]
    print(f"ios: creating {name}", file=sys.stderr)
    return output("xcrun", "simctl", "create", name, device_type["identifier"], key)


def audit(floor, sdk, overrides):
    images = inventory("runtime", "list")
    devices = inventory("list", "devices")["devices"]
    matches = {k: v for k, v in inventory("runtime", "match", "list").items() if k.startswith("iphoneos")}
    pins = set(os.environ.get("IOS_RUNTIME_PINS", "").replace(",", " ").split())
    wanted = set(overrides) - {"@minimum", "@current"}
    unknown = wanted - {v for group in devices.values() for d in group for v in (d["name"], d["udid"])}
    if unknown:
        raise ValueError(f"unresolved simulator overrides: {sorted(unknown)}")
    if not matches or any(not m.get("chosenRuntimeBuild") for m in matches.values()):
        raise ValueError("unknown iOS SDK selection; cannot classify runtimes")
    print(f"Minimum / CI {floor}, current {sdk}, model {MODEL}")
    if version(sdk) > version(floor):
        print(f"Consider raising the minimum to {sdk} after CI passes there.")
    seen = set()
    for uuid, image in images.items():
        if image.get("platformIdentifier") != "com.apple.platform.iphonesimulator":
            continue
        build = image.get("build")
        key = image.get("runtimeIdentifier")
        os_version = image.get("version")
        linked = devices.get(key, [])
        reasons = []
        if (
            not all((key, build, os_version))
            or image.get("state") != "Ready"
            or image.get("deletable") is False
        ):
            reasons.append("incomplete runtime metadata")
        if os_version:
            seen.add(version(os_version))
            if version(os_version) == version(floor):
                reasons.append("minimum / CI")
            if version(os_version) == version(sdk):
                reasons.append("current")
        if sum(i.get("runtimeIdentifier") == key for i in images.values()) > 1:
            reasons.append("ambiguous device mapping")
        if pins.intersection((uuid, build, os_version)):
            reasons.append("pinned")
        for label, match in matches.items():
            for field, value in match.items():
                if field != "sdkBuild" and field.lower().endswith("build") and build and value == build:
                    reasons.append(f"{label} {field}")
        if any(d.get("state") != "Shutdown" for d in linked):
            reasons.append("active or unknown device state")
        if any(wanted.intersection((d["name"], d["udid"])) for d in linked):
            reasons.append("override")
        size = image.get("sizeBytes")
        display = f"{size / 2**30:.2f} GiB" if size else "unknown size"
        label = "KEEP " + ", ".join(reasons) if reasons else "WARNING spare — review shared use"
        print(
            f"iOS {os_version or '?'} ({build or '?'}) {uuid} {display} "
            f"last used {image.get('lastUsedAt') or 'unknown'}\n  {label}"
        )
        print("  Devices:", ", ".join(d["name"] for d in linked) or "none")
    for target in sorted({floor, sdk}):
        if version(target) not in seen:
            print(f"Missing iOS {target}; test setup will request it.")


def main(command, *args):
    spec = (IOS / "project.yml").read_text()
    floor = minimum(spec)
    if version(floor) < (27, 0, 0):
        raise ValueError("requires iOS 27+")
    if command == "audit":
        audit(floor, compatible(floor, current(floor), MODEL), args)
        return
    if command == "check":
        package = (IOS / "QuickrKit/Package.swift").read_text()
        if f'.iOS("{floor}")' not in package or f'IPHONEOS_DEPLOYMENT_TARGET: "{floor}"' not in spec:
            raise ValueError("align QuickrKit and IPHONEOS_DEPLOYMENT_TARGET with deploymentTarget")
        if args and version(floor) < version(minimum(Path(args[0]).read_text())):
            raise ValueError("deployment floor cannot move backwards")
        return
    if command == "ci":
        current(floor)
        model = args[0] or MODEL
        # ios.yml's way around a runner image whose floor runtime is broken: an installed, newer
        # runtime, named exactly. Unset, CI tests on the floor.
        override = os.environ.get("IOS_CI_RUNTIME", "")
        if not override:
            print(ensure(floor, model))
        elif version(override) < version(floor):
            raise ValueError(f"IOS_CI_RUNTIME {override} is below the deployment floor {floor}")
        else:
            print(f"ios: IOS_CI_RUNTIME: testing on iOS {override}, not the floor {floor}", file=sys.stderr)
            print(ensure(override, model, selected=installed(override, model)))
        return
    if command not in ("ensure", "name") or args[0] not in ("@minimum", "@current"):
        raise ValueError("expected check, audit, ci MODEL or ensure/name @minimum|@current")
    target = floor
    if args[0] == "@current":
        target = compatible(floor, current(floor), MODEL, provision=command == "ensure")
    if command == "name":
        print(base_name(target) + " " + MODEL)
    else:
        print(ensure(target, MODEL, args[1]))


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"ios: {error}")
