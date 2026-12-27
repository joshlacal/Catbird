#!/usr/bin/env bash
set -euo pipefail

# Entitlement Audit Script
# Checks that:
#   1. Only expected app groups and keychain access groups are configured.
#   2. No forbidden com.apple.security.cs.* hardened runtime exceptions are
#      declared in *.entitlements files (only com.apple.security.cs.disable-library-validation
#      is permitted in Catbird/Catbird-Debug.entitlements).
#   3. No forbidden com.apple.security.hardened-process.* keys (such as
#      com.apple.security.hardened-process.checked-allocations.soft-mode) are
#      declared in non-Debug *.entitlements files (permitted only in
#      Catbird/Catbird-Debug.entitlements).
#   4. Every non-Debug *.entitlements file declares all six required Enhanced
#      Security (com.apple.security.hardened-process*) keys with expected values
#      (Catbird/Catbird-Debug.entitlements is exempt for local macOS debugging).
#   5. No Release XCBuildConfiguration in Catbird.xcodeproj/project.pbxproj
#      enables any RUNTIME_EXCEPTION_* build setting, and every non-test
#      Release target sets ENABLE_HARDENED_RUNTIME = YES.
#   6. No non-Debug *.xcconfig file enables any RUNTIME_EXCEPTION_* build setting.
# Run from repo root: ./scripts/audit_entitlements.sh [repo_root]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${1:-$(cd "$SCRIPT_DIR/.." && pwd)}"

python3 - "$REPO_ROOT" <<'PYEOF'
import os
import plistlib
import re
import sys
from pathlib import Path

repo_root = Path(sys.argv[1]).resolve()

ALLOWED_APP_GROUPS = {
    "group.blue.catbird.shared",
}
ALLOWED_KEYCHAIN_GROUPS = {
    "$(AppIdentifierPrefix)blue.catbird",
    "$(AppIdentifierPrefix)blue.catbird.shared",
}
ALLOWED_CS_KEYS_BY_FILE = {
    "Catbird/Catbird-Debug.entitlements": {
        "com.apple.security.cs.disable-library-validation",
    },
}
FORBIDDEN_HARDENED_PROCESS_KEYS = {
    "com.apple.security.hardened-process.checked-allocations.soft-mode",
}
ALLOWED_HARDENED_PROCESS_KEYS_BY_FILE = {
    "Catbird/Catbird-Debug.entitlements": {
        "com.apple.security.hardened-process.checked-allocations.soft-mode",
    },
}
REQUIRED_HARDENED_PROCESS_ENTITLEMENTS = {
    "com.apple.security.hardened-process": True,
    "com.apple.security.hardened-process.checked-allocations": True,
    "com.apple.security.hardened-process.dyld-ro": True,
    "com.apple.security.hardened-process.enhanced-security-version-string": "2",
    "com.apple.security.hardened-process.hardened-heap": True,
    "com.apple.security.hardened-process.platform-restrictions-string": "2",
}
HARDENED_PROCESS_EXEMPT_FILES = {
    "Catbird/Catbird-Debug.entitlements",
}
TEST_PRODUCT_TYPES = {
    "com.apple.product-type.bundle.unit-test",
    "com.apple.product-type.bundle.ui-testing",
}

SKIP_DIRS = {".git", ".build", "DerivedData", "SourcePackages"}
TRUTHY_VALUES = {"YES", "TRUE", "1"}

errors = 0


def iter_files(root: Path, suffix: str):
    matched = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for filename in sorted(filenames):
            if filename.endswith(suffix):
                matched.append(Path(dirpath) / filename)
    return matched


def audit_entitlements():
    global errors
    print(f"Auditing entitlements in {repo_root}")

    entitlement_files = iter_files(repo_root, ".entitlements")
    if not entitlement_files:
        print("ERROR: No entitlements files found")
        errors += 1
        return

    for file_path in entitlement_files:
        rel_path = file_path.relative_to(repo_root).as_posix()
        print(f"Checking: {rel_path}")

        try:
            with file_path.open("rb") as f:
                plist = plistlib.load(f)
        except Exception as exc:
            print(f"  ERROR: Failed to parse plist {rel_path}: {exc}")
            errors += 1
            continue

        if not isinstance(plist, dict):
            print(f"  ERROR: Expected top-level dict in {rel_path}")
            errors += 1
            continue

        # 1. Check app groups
        app_groups = plist.get("com.apple.security.application-groups", [])
        if isinstance(app_groups, list):
            for group in app_groups:
                if group not in ALLOWED_APP_GROUPS:
                    print(f"  UNEXPECTED app group: {group}")
                    errors += 1
                else:
                    print(f"  App group ok: {group}")

        # 2. Check keychain access groups
        keychain_groups = plist.get("keychain-access-groups", [])
        if isinstance(keychain_groups, list):
            for group in keychain_groups:
                if group not in ALLOWED_KEYCHAIN_GROUPS:
                    print(f"  UNEXPECTED keychain group: {group}")
                    errors += 1
                else:
                    print(f"  Keychain group ok: {group}")

        # 3. Check com.apple.security.cs.* keys
        allowed_cs_keys = ALLOWED_CS_KEYS_BY_FILE.get(rel_path, set())
        for key in sorted(plist.keys()):
            if key.startswith("com.apple.security.cs."):
                if key in allowed_cs_keys:
                    print(f"  Allowed Debug CS entitlement: {key}")
                else:
                    print(f"  FORBIDDEN CS entitlement in {rel_path}: {key}")
                    errors += 1

        # 4. Check forbidden hardened-process keys (e.g. checked-allocations soft-mode)
        allowed_hp_keys = ALLOWED_HARDENED_PROCESS_KEYS_BY_FILE.get(rel_path, set())
        for key in sorted(plist.keys()):
            if key in FORBIDDEN_HARDENED_PROCESS_KEYS:
                if key in allowed_hp_keys:
                    print(f"  Allowed Debug hardened-process entitlement: {key}")
                else:
                    print(f"  FORBIDDEN hardened-process entitlement in {rel_path}: {key}")
                    errors += 1

        # 5. Check required Enhanced Security (hardened-process) entitlements
        if rel_path in HARDENED_PROCESS_EXEMPT_FILES:
            print(f"  Exempt Debug file (hardened-process parity skipped): {rel_path}")
        else:
            for key, expected in REQUIRED_HARDENED_PROCESS_ENTITLEMENTS.items():
                if key not in plist:
                    print(f"  MISSING required hardened-process entitlement in {rel_path}: {key}")
                    errors += 1
                else:
                    actual = plist[key]
                    if type(actual) is not type(expected) or actual != expected:
                        print(
                            f"  INVALID hardened-process entitlement in {rel_path}: "
                            f"{key} = {actual!r} (expected {expected!r})"
                        )
                        errors += 1
                    else:
                        print(f"  Required hardened-process entitlement ok: {key} = {actual!r}")


def find_matching_brace(text: str, open_idx: int) -> int:
    """Return index of '}' matching '{' at open_idx, ignoring strings and comments."""
    depth = 0
    i = open_idx
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            end = text.find("*/", i + 2)
            if end == -1:
                return -1
            i = end + 2
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            nl = text.find("\n", i + 2)
            if nl == -1:
                return -1
            i = nl + 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def strip_pbxproj_comments(text: str) -> str:
    """Remove /* ... */ and // ... comments outside double-quoted strings."""
    out = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if ch == '"':
            start = i
            i += 1
            while i < n:
                if text[i] == "\\":
                    i += 2
                    continue
                if text[i] == '"':
                    i += 1
                    break
                i += 1
            out.append(text[start:i])
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "*":
            end = text.find("*/", i + 2)
            if end == -1:
                break
            i = end + 2
            continue
        if ch == "/" and i + 1 < n and text[i + 1] == "/":
            nl = text.find("\n", i + 2)
            if nl == -1:
                break
            out.append("\n")
            i = nl + 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def extract_pbxproj_section(text: str, section_name: str):
    match = re.search(
        rf"/\*\s*Begin {re.escape(section_name)} section\s*\*/(.*?)/\*\s*End {re.escape(section_name)} section\s*\*/",
        text,
        re.S,
    )
    return match.group(1) if match else None


def parse_native_targets(text: str) -> dict:
    """Return mapping of buildConfigurationList ID -> (target_name, product_type)."""
    section = extract_pbxproj_section(text, "PBXNativeTarget")
    if not section:
        return {}

    entry_re = re.compile(r"([A-F0-9]{24})\s*(?:/\*.*?\*/\s*)?=\s*\{", re.S)
    targets = {}
    pos = 0
    while True:
        match = entry_re.search(section, pos)
        if not match:
            break
        brace_open = match.end() - 1
        brace_close = find_matching_brace(section, brace_open)
        if brace_close == -1:
            break
        block = section[brace_open + 1 : brace_close]
        pos = brace_close + 1

        clean = strip_pbxproj_comments(block)
        if not re.search(r"\bisa\s*=\s*PBXNativeTarget\s*;", clean):
            continue
        list_match = re.search(r"\bbuildConfigurationList\s*=\s*([A-F0-9]{24})\s*;", clean)
        name_match = re.search(r'\bname\s*=\s*"?([^";\n]+?)"?\s*;', clean)
        ptype_match = re.search(r'\bproductType\s*=\s*"?([^";\n]+?)"?\s*;', clean)
        if list_match and name_match:
            targets[list_match.group(1)] = (
                name_match.group(1).strip(),
                ptype_match.group(1).strip() if ptype_match else "",
            )
    return targets


def parse_config_list_targets(text: str, native_targets: dict):
    """Return mapping of XCBuildConfiguration ID -> (target_name, product_type) for native targets."""
    section = extract_pbxproj_section(text, "XCConfigurationList")
    if not section:
        return None

    entry_re = re.compile(r"([A-F0-9]{24})\s*(/\*.*?\*/)?\s*=\s*\{", re.S)
    comment_target_re = re.compile(r'Build configuration list for PBXNativeTarget "([^"]+)"')
    config_to_target = {}
    pos = 0
    while True:
        match = entry_re.search(section, pos)
        if not match:
            break
        list_id = match.group(1)
        comment = match.group(2) or ""
        brace_open = match.end() - 1
        brace_close = find_matching_brace(section, brace_open)
        if brace_close == -1:
            break
        block = section[brace_open + 1 : brace_close]
        pos = brace_close + 1

        clean = strip_pbxproj_comments(block)
        if not re.search(r"\bisa\s*=\s*XCConfigurationList\s*;", clean):
            continue

        if list_id in native_targets:
            target_info = native_targets[list_id]
        else:
            comment_match = comment_target_re.search(comment)
            if not comment_match:
                continue
            target_info = (comment_match.group(1).strip(), "")

        configs_match = re.search(r"\bbuildConfigurations\s*=\s*\((.*?)\)\s*;", clean, re.S)
        if not configs_match:
            continue
        for config_id in re.findall(r"\b([A-F0-9]{24})\b", configs_match.group(1)):
            config_to_target[config_id] = target_info

    return config_to_target


def is_test_target(target_name: str, product_type: str) -> bool:
    return product_type in TEST_PRODUCT_TYPES or target_name.endswith("Tests")


def audit_pbxproj():
    global errors
    pbxproj_path = repo_root / "Catbird.xcodeproj" / "project.pbxproj"
    rel_path = "Catbird.xcodeproj/project.pbxproj"
    print(f"Checking: {rel_path}")

    if not pbxproj_path.is_file():
        print(f"  ERROR: Missing {rel_path}")
        errors += 1
        return

    text = pbxproj_path.read_text(encoding="utf-8")
    section = extract_pbxproj_section(text, "XCBuildConfiguration")
    if section is None:
        print(f"  ERROR: Could not locate XCBuildConfiguration section in {rel_path}")
        errors += 1
        return

    native_targets = parse_native_targets(text)
    config_to_target = parse_config_list_targets(text, native_targets)
    if config_to_target is None:
        print(f"  ERROR: Could not locate XCConfigurationList section in {rel_path}")
        errors += 1
        return

    expected_non_test_targets = {
        name for name, ptype in config_to_target.values() if not is_test_target(name, ptype)
    }

    config_header_re = re.compile(r"([A-F0-9]{24})\s*(?:/\*.*?\*/\s*)?=\s*\{", re.S)
    runtime_exception_re = re.compile(
        r'(?:^|[;\n])\s*"?(RUNTIME_EXCEPTION_[A-Z0-9_]+(?:\[[^\]]+\])?)"?\s*=\s*"?([^";\n]+?)"?\s*;',
        re.M,
    )
    hardened_runtime_re = re.compile(
        r'(?:^|[;\n])\s*"?(ENABLE_HARDENED_RUNTIME(?:\[[^\]]+\])?)"?\s*=\s*"?([^";\n]+?)"?\s*;',
        re.M,
    )

    release_configs_checked = 0
    checked_hardened_runtime_targets = set()
    pos = 0
    while True:
        match = config_header_re.search(section, pos)
        if not match:
            break
        config_id = match.group(1)
        brace_open = match.end() - 1
        brace_close = find_matching_brace(section, brace_open)
        if brace_close == -1:
            print(f"  ERROR: Unmatched brace in XCBuildConfiguration {config_id}")
            errors += 1
            break

        block = section[brace_open + 1 : brace_close]
        pos = brace_close + 1

        if not re.search(r"\bisa\s*=\s*XCBuildConfiguration\s*;", block):
            continue

        # Extract top-level buildSettings block so we can parse name & settings cleanly
        bs_match = re.search(r"\bbuildSettings\s*=\s*\{", block)
        build_settings = ""
        outer_block = block
        if bs_match:
            bs_open = bs_match.end() - 1
            bs_close = find_matching_brace(block, bs_open)
            if bs_close == -1:
                print(f"  ERROR: Unmatched brace in buildSettings for {config_id}")
                errors += 1
                continue
            build_settings = block[bs_open + 1 : bs_close]
            outer_block = block[:bs_open] + block[bs_close + 1 :]

        name_match = re.search(r'\bname\s*=\s*"?([^";\n]+?)"?\s*;', strip_pbxproj_comments(outer_block))
        if not name_match:
            continue
        config_name = name_match.group(1).strip()

        if config_name != "Release":
            continue

        release_configs_checked += 1
        clean_settings = strip_pbxproj_comments(build_settings)
        for setting_match in runtime_exception_re.finditer(clean_settings):
            key = setting_match.group(1).strip()
            val = setting_match.group(2).strip()
            if val.upper() in TRUTHY_VALUES:
                print(
                    f"  FORBIDDEN Release build setting in {rel_path} "
                    f"(XCBuildConfiguration {config_id} / {config_name}): {key} = {val}"
                )
                errors += 1
            else:
                print(f"  Release build setting ok ({config_id}): {key} = {val}")

        if config_id in config_to_target:
            target_name, product_type = config_to_target[config_id]
            if not is_test_target(target_name, product_type):
                checked_hardened_runtime_targets.add(target_name)
                base_values = []
                conditional_values = []
                for hr_match in hardened_runtime_re.finditer(clean_settings):
                    hr_key = hr_match.group(1).strip()
                    hr_val = hr_match.group(2).strip()
                    if hr_key == "ENABLE_HARDENED_RUNTIME":
                        base_values.append(hr_val)
                    else:
                        conditional_values.append((hr_key, hr_val))

                if not base_values:
                    print(
                        f"  MISSING ENABLE_HARDENED_RUNTIME = YES in {rel_path} "
                        f"(target {target_name} / {config_id} / {config_name})"
                    )
                    errors += 1
                elif base_values[-1].upper() != "YES":
                    print(
                        f"  INVALID ENABLE_HARDENED_RUNTIME in {rel_path} "
                        f"(target {target_name} / {config_id} / {config_name}): "
                        f"{base_values[-1]} (expected YES)"
                    )
                    errors += 1
                else:
                    print(f"  Release ENABLE_HARDENED_RUNTIME ok ({target_name} / {config_id}): YES")

                for cond_key, cond_val in conditional_values:
                    if cond_val.upper() != "YES":
                        print(
                            f"  INVALID conditional {cond_key} in {rel_path} "
                            f"(target {target_name} / {config_id} / {config_name}): "
                            f"{cond_val} (expected YES)"
                        )
                        errors += 1

    if release_configs_checked == 0:
        print(f"  ERROR: No Release XCBuildConfiguration blocks found in {rel_path}")
        errors += 1
    else:
        print(f"  Checked {release_configs_checked} Release XCBuildConfiguration block(s)")

    if not expected_non_test_targets or not checked_hardened_runtime_targets:
        print(f"  ERROR: No non-test Release targets found in {rel_path}")
        errors += 1
    else:
        missing_release_targets = sorted(expected_non_test_targets - checked_hardened_runtime_targets)
        for target_name in missing_release_targets:
            print(f"  ERROR: Missing Release XCBuildConfiguration for non-test target {target_name} in {rel_path}")
            errors += 1
        print(
            f"  Checked ENABLE_HARDENED_RUNTIME on {len(checked_hardened_runtime_targets)} "
            f"non-test Release target(s): {', '.join(sorted(checked_hardened_runtime_targets))}"
        )


def audit_xcconfigs():
    global errors
    xcconfig_files = iter_files(repo_root, ".xcconfig")
    runtime_exception_line_re = re.compile(
        r'^\s*(RUNTIME_EXCEPTION_[A-Z0-9_]+(?:\[[^\]]+\])?)\s*=\s*(.+?)\s*$'
    )

    for file_path in xcconfig_files:
        rel_path = file_path.relative_to(repo_root).as_posix()
        if "debug" in file_path.name.lower():
            print(f"Skipping Debug xcconfig: {rel_path}")
            continue
        print(f"Checking: {rel_path}")
        for lineno, raw_line in enumerate(file_path.read_text(encoding="utf-8").splitlines(), start=1):
            line = raw_line.split("//", 1)[0].strip()
            if not line:
                continue
            m = runtime_exception_line_re.match(line)
            if m:
                key = m.group(1).strip()
                val = m.group(2).strip().strip('"')
                if val.upper() in TRUTHY_VALUES:
                    print(f"  FORBIDDEN xcconfig setting in {rel_path}:{lineno}: {key} = {val}")
                    errors += 1
                else:
                    print(f"  xcconfig setting ok ({rel_path}:{lineno}): {key} = {val}")


audit_entitlements()
audit_pbxproj()
audit_xcconfigs()

if errors > 0:
    print(f"FAILED: {errors} unexpected or forbidden entitlement/build setting(s) found")
    sys.exit(1)

print("PASSED: All entitlements and Release build settings match policy")
PYEOF
