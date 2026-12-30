#!/usr/bin/env python3
"""Validate all declarative games/*.json manifests against Athena Patch schema invariants."""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
GAMES_DIR = ROOT / "games"
SCHEMA_PATH = GAMES_DIR / "schema" / "game.schema.json"

ID_RE = re.compile(r"^[a-z0-9-]+$")
ENV_KEY_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
SHA256_RE = re.compile(r"^[0-9a-fA-F]{64}$")
TIERS = {"verified", "playable", "testing", "experimental"}
STRATEGIES = {"declarative", "runnerStack", "legacyScript", "notProtonPlugin"}
TARGET_SCOPES = {"gameDirectory", "notProtonRunner", "winePrefix", "notProtonPlugin"}
CHIPS = {"m1", "m2", "m3", "m4", "m5", "unknown"}


def is_plain_dylib_file_name(name: object) -> bool:
    """A bare .dylib filename: no directory part and no '..', so it stays inside NotProton's plugins folder."""
    return isinstance(name, str) and name.endswith(".dylib") and "/" not in name and ".." not in name


def is_plain_dll_file_name(name: object) -> bool:
    """A bare .dll filename: no directory part and no '..', so it stays inside NotProton's plugins folder."""
    return isinstance(name, str) and name.endswith(".dll") and "/" not in name and ".." not in name


def is_safe_relative_game_file(path: object) -> bool:
    """A relative file path inside a game's installation folder (no leading '/', '..', or '\\')."""
    return (
        isinstance(path, str)
        and bool(path)
        and path.strip() == path
        and not path.startswith("/")
        and ".." not in path
        and "\\" not in path
    )


# A legacy game-folder file is only removed while it contains its marker, so a marker has to be
# long enough to identify the file and plain text a compiler stores byte for byte.
LEGACY_MARKER_MIN_LENGTH = 16


def is_usable_legacy_marker(marker: object) -> bool:
    return (
        isinstance(marker, str)
        and len(marker) >= LEGACY_MARKER_MIN_LENGTH
        and all(0x20 <= ord(ch) <= 0x7E for ch in marker)
    )


def validate_env_map(path: pathlib.Path, label: str, env: object, errors: list[str]) -> None:
    if not isinstance(env, dict):
        errors.append(f"{path.name}: {label} must be an object")
        return
    for k, v in env.items():
        if not isinstance(k, str) or not ENV_KEY_RE.match(k):
            errors.append(f"{path.name}: invalid env key {k!r} in {label}")
        if not isinstance(v, str):
            errors.append(f"{path.name}: env value for {k!r} in {label} must be a string")


def validate_payload_item(path: pathlib.Path, label: str, item: object, errors: list[str]) -> None:
    if not isinstance(item, dict):
        errors.append(f"{path.name}: {label} must be an object")
        return
    for req in ("source", "destination"):
        if not isinstance(item.get(req), str) or not item[req].strip():
            errors.append(f"{path.name}: {label}.{req} must be non-empty string")
    scope = item.get("targetScope")
    if scope is not None and scope not in TARGET_SCOPES:
        errors.append(f"{path.name}: {label}.targetScope invalid ({scope!r})")
    fwd = item.get("forwardOriginalTo")
    if fwd is not None and (not isinstance(fwd, str) or not fwd.strip()):
        errors.append(f"{path.name}: {label}.forwardOriginalTo must be non-empty string or null")
    sha = item.get("sha256")
    if sha is not None and (not isinstance(sha, str) or not SHA256_RE.match(sha)):
        errors.append(f"{path.name}: {label}.sha256 must be 64-char hex or null")


def validate_manifest(path: pathlib.Path, seen_ids: set[str], seen_app_ids: set[int]) -> list[str]:
    errors: list[str] = []
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception as exc:
        return [f"{path.name}: invalid JSON ({exc})"]

    if not isinstance(data, dict):
        return [f"{path.name}: root must be an object"]

    for req in ("id", "title", "executable", "supportTier", "graphicsBackend", "summary", "strategy"):
        if req not in data or not isinstance(data[req], str) or not data[req].strip():
            errors.append(f"{path.name}: missing or empty string field {req!r}")

    tech_summary = data.get("technicalSummary")
    if tech_summary is not None and (not isinstance(tech_summary, str) or not tech_summary.strip()):
        errors.append(f"{path.name}: technicalSummary must be a non-empty string or null")

    gid = data.get("id")
    if isinstance(gid, str):
        if not ID_RE.match(gid):
            errors.append(f"{path.name}: id {gid!r} must match ^[a-z0-9-]+$")
        if path.stem != gid:
            errors.append(f"{path.name}: filename stem {path.stem!r} must match id {gid!r}")
        if gid in seen_ids:
            errors.append(f"{path.name}: duplicate id {gid!r}")
        seen_ids.add(gid)

    app_id = data.get("steamAppId")
    if app_id is not None:
        if not isinstance(app_id, int) or isinstance(app_id, bool) or app_id < 1:
            errors.append(f"{path.name}: steamAppId must be positive integer or null")
        elif app_id in seen_app_ids:
            errors.append(f"{path.name}: duplicate steamAppId {app_id}")
        else:
            seen_app_ids.add(app_id)

    if data.get("supportTier") not in TIERS:
        errors.append(f"{path.name}: invalid supportTier {data.get('supportTier')!r}")

    strategy = data.get("strategy")
    if strategy not in STRATEGIES:
        errors.append(f"{path.name}: invalid strategy {strategy!r}")

    payloads = data.get("payloads", [])
    variant_payload_count = 0
    runner_stack = data.get("runnerStack")
    if runner_stack is not None:
        if not isinstance(runner_stack, dict):
            errors.append(f"{path.name}: runnerStack must be an object or null")
        else:
            d3dm_env = runner_stack.get("d3dMetalEnv")
            if d3dm_env is not None:
                validate_env_map(path, "runnerStack.d3dMetalEnv", d3dm_env, errors)
            variants = runner_stack.get("runnerVariants")
            if variants is not None:
                if not isinstance(variants, list):
                    errors.append(f"{path.name}: runnerStack.runnerVariants must be a list or null")
                else:
                    for vidx, variant in enumerate(variants):
                        vlabel = f"runnerStack.runnerVariants[{vidx}]"
                        if not isinstance(variant, dict):
                            errors.append(f"{path.name}: {vlabel} must be an object")
                            continue
                        for req in ("runnerPattern", "label"):
                            if not isinstance(variant.get(req), str) or not variant[req].strip():
                                errors.append(f"{path.name}: {vlabel}.{req} must be non-empty string")
                        varch = variant.get("payloadArchive")
                        if varch is not None and (not isinstance(varch, str) or not varch.strip()):
                            errors.append(f"{path.name}: {vlabel}.payloadArchive must be non-empty string or null")
                        vpayloads = variant.get("payloads")
                        if not isinstance(vpayloads, list) or len(vpayloads) == 0:
                            errors.append(f"{path.name}: {vlabel}.payloads must be a non-empty list")
                        else:
                            variant_payload_count += len(vpayloads)
                            for pidx, item in enumerate(vpayloads):
                                validate_payload_item(path, f"{vlabel}.payloads[{pidx}]", item, errors)

    if not isinstance(payloads, list):
        errors.append(f"{path.name}: payloads must be a list")
    else:
        total_payloads = len(payloads) + variant_payload_count
        if strategy == "declarative" and len(payloads) == 0:
            errors.append(f"{path.name}: declarative strategy must declare at least one payload")
        if strategy == "runnerStack" and total_payloads == 0:
            errors.append(f"{path.name}: runnerStack strategy must declare at least one payload")
        if strategy == "runnerStack" and app_id is None:
            errors.append(f"{path.name}: runnerStack strategy requires a steamAppId")
        for idx, item in enumerate(payloads):
            validate_payload_item(path, f"payloads[{idx}]", item, errors)

    if strategy == "legacyScript":
        legacy = data.get("legacyInstaller")
        if not isinstance(legacy, str) or not legacy.strip():
            errors.append(f"{path.name}: legacyScript strategy requires legacyInstaller")
        elif not (ROOT / "legacy" / "fixes" / legacy).is_file():
            errors.append(f"{path.name}: legacyInstaller legacy/fixes/{legacy} does not exist")

    def validate_plugin_block(plugin: object, prefix: str) -> None:
        if not isinstance(plugin, dict):
            errors.append(f"{path.name}: {prefix} must be an object")
            return
        fname = plugin.get("fileName")
        if not isinstance(fname, str) or not fname.endswith(".conf") or "/" in fname or ".." in fname:
            errors.append(f"{path.name}: {prefix}.fileName must be a plain .conf filename")
        pid = plugin.get("pluginId")
        if not isinstance(pid, str) or not pid.startswith("NOTPROTON_") or not ENV_KEY_RE.match(pid):
            errors.append(f"{path.name}: {prefix}.pluginId must start with NOTPROTON_ and be a valid env key")
        for req in ("label", "description"):
            if not isinstance(plugin.get(req), str) or not plugin[req].strip():
                errors.append(f"{path.name}: {prefix}.{req} must be non-empty string")
        patches = plugin.get("patches", [])
        if not isinstance(patches, list) or any(not isinstance(p, str) or not p.strip() for p in patches):
            errors.append(f"{path.name}: {prefix}.patches must be a list of non-empty strings")
        if "env" in plugin:
            validate_env_map(path, f"{prefix}.env", plugin.get("env"), errors)
        inject_dylib = plugin.get("injectDylib")
        inject_dll = plugin.get("injectDll")
        if inject_dylib is not None and not is_plain_dylib_file_name(inject_dylib):
            errors.append(f"{path.name}: {prefix}.injectDylib must be a plain .dylib filename")
        if inject_dll is not None and not is_plain_dll_file_name(inject_dll):
            errors.append(f"{path.name}: {prefix}.injectDll must be a plain .dll filename")
        injection_kinds = int(inject_dylib is not None) + int(inject_dll is not None) + int(bool(plugin.get("injectAthenaEngine")))
        if injection_kinds > 1:
            errors.append(f"{path.name}: {prefix} must set only one of injectDll, injectDylib, or injectAthenaEngine")
        cleanup_files = plugin.get("cleanupGameFiles")
        if cleanup_files is not None:
            if not isinstance(cleanup_files, list) or any(not isinstance(f, dict) for f in cleanup_files):
                errors.append(f"{path.name}: {prefix}.cleanupGameFiles must be a list of {{path, marker}} objects")
            else:
                for legacy in cleanup_files:
                    if not is_safe_relative_game_file(legacy.get("path")):
                        errors.append(f"{path.name}: {prefix}.cleanupGameFiles path must be a relative path inside the game folder")
                    if not is_usable_legacy_marker(legacy.get("marker")):
                        errors.append(
                            f"{path.name}: {prefix}.cleanupGameFiles marker for {legacy.get('path')!r} must be at least "
                            f"{LEGACY_MARKER_MIN_LENGTH} printable ASCII characters"
                        )
        has_effect = (
            (isinstance(patches, list) and len(patches) > 0)
            or (isinstance(plugin.get("env"), dict) and len(plugin["env"]) > 0)
            or bool(plugin.get("overrides"))
            or bool(plugin.get("injectAthenaEngine"))
            or bool(inject_dylib)
            or bool(inject_dll)
        )
        if not has_effect:
            errors.append(f"{path.name}: {prefix} must declare at least one patch, env, override, injectDylib, injectDll, or injectAthenaEngine")

    if strategy == "notProtonPlugin":
        plugin = data.get("notProtonPlugin")
        if not isinstance(plugin, dict):
            errors.append(f"{path.name}: notProtonPlugin strategy requires notProtonPlugin object")
        else:
            validate_plugin_block(plugin, "notProtonPlugin")

    shared_plugins = data.get("sharedPlugins")
    if shared_plugins is not None:
        if not isinstance(shared_plugins, list):
            errors.append(f"{path.name}: sharedPlugins must be a list or null")
        else:
            if shared_plugins and strategy != "notProtonPlugin":
                errors.append(f"{path.name}: sharedPlugins requires the notProtonPlugin strategy")
            for idx, shared in enumerate(shared_plugins):
                validate_plugin_block(shared, f"sharedPlugins[{idx}]")
            # Two descriptors with one file name overwrite each other; NotProton refuses a repeated id.
            blocks = [b for b in [data.get("notProtonPlugin"), *shared_plugins] if isinstance(b, dict)]
            for field, key in (("fileName", str.lower), ("pluginId", str)):
                values = [key(b[field]) for b in blocks if isinstance(b.get(field), str)]
                for dup in sorted({v for v in values if values.count(v) > 1}):
                    errors.append(f"{path.name}: plugin descriptor {field} '{dup}' is used more than once")

    validate_env_map(path, "defaultEnv", data.get("defaultEnv", {}), errors)
    built_in = data.get("builtInEnv")
    if built_in is not None:
        validate_env_map(path, "builtInEnv", built_in, errors)
    if isinstance(built_in, dict) and isinstance(data.get("defaultEnv", {}), dict):
        for key in sorted(set(built_in) & set(data.get("defaultEnv", {}))):
            errors.append(f"{path.name}: '{key}' is in both defaultEnv and builtInEnv")

    rules = data.get("hardwareRules", [])
    if not isinstance(rules, list):
        errors.append(f"{path.name}: hardwareRules must be a list")
    else:
        for idx, rule in enumerate(rules):
            if not isinstance(rule, dict):
                errors.append(f"{path.name}: hardwareRules[{idx}] must be an object")
                continue
            for req in ("id", "reason"):
                if not isinstance(rule.get(req), str) or not rule[req].strip():
                    errors.append(f"{path.name}: hardwareRules[{idx}].{req} must be non-empty string")
            chips = rule.get("chipFamilies")
            if chips is not None:
                if not isinstance(chips, list) or any(c not in CHIPS for c in chips):
                    errors.append(f"{path.name}: hardwareRules[{idx}].chipFamilies has invalid entry")
            for int_field in ("minMemoryGB", "maxMemoryGB", "minMacOSMajor", "maxLogicalCores"):
                mv = rule.get(int_field)
                if mv is not None and (not isinstance(mv, int) or isinstance(mv, bool) or mv < 1):
                    errors.append(f"{path.name}: hardwareRules[{idx}].{int_field} must be positive integer or null")
            validate_env_map(path, f"hardwareRules[{idx}].env", rule.get("env"), errors)

    compat = data.get("recommendedCompatTool")
    if compat is not None:
        if not isinstance(compat, dict):
            errors.append(f"{path.name}: recommendedCompatTool must be an object or null")
        else:
            for req in ("pattern", "label", "reason"):
                if not isinstance(compat.get(req), str) or not compat[req].strip():
                    errors.append(f"{path.name}: recommendedCompatTool.{req} must be non-empty string")

    return errors


def main() -> int:
    # Ensure the schema itself is valid JSON.
    json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))

    manifests = sorted(GAMES_DIR.glob("*.json"))
    if not manifests:
        print("ERROR: no game manifests found in games/", file=sys.stderr)
        return 1

    all_errors: list[str] = []
    seen_ids: set[str] = set()
    seen_app_ids: set[int] = set()
    for path in manifests:
        all_errors.extend(validate_manifest(path, seen_ids, seen_app_ids))

    if all_errors:
        for err in all_errors:
            print(f"FAIL: {err}", file=sys.stderr)
        return 1

    print(f"OK: validated {len(manifests)} Athena Patch game manifest(s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
