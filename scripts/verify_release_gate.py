#!/usr/bin/env python3
"""Automated release gate and archived Info.plist version verifier for Release CD.

Validates release tags before signing, notarization, symbol upload, TestFlight
promotion, or GitHub Release publication:

  1. Semantic version tag format (vMAJOR.MINOR.PATCH[-PRERELEASE]) and
     prerelease detection (`is_prerelease`).
  2. Git ancestry check (`git merge-base --is-ancestor`) confirming the tagged
     commit is merged into `origin/main`.
  3. GitHub Check Runs verification for the tagged commit SHA requiring passing
     conclusions for active CI workflows (such as Release Build and Workflow
     Lint).
  4. `Catbird.xcodeproj/project.pbxproj` version parity: all shipping
     app/extension target build configurations (excluding test targets
     `CatbirdTests` and `CatbirdUITests`) must match the tag's 3-part
     `MAJOR.MINOR.PATCH` for `MARKETING_VERSION` and share a strictly higher
     `CURRENT_PROJECT_VERSION` than the previous semantic version release tag.
  5. Archived `Info.plist` verification (`verify-plist` subcommand) confirming
     `CFBundleShortVersionString` and `CFBundleVersion` match the validated
     release version and build number before packaging.
  6. Authenticated symmetric artifact encryption/decryption (`encrypt-artifact`
     and `decrypt-artifact` subcommands) using PBKDF2-HMAC-SHA256 +
     AES-256-CBC + HMAC-SHA256 (Encrypt-then-MAC) so signed iOS IPAs are never
     uploaded unencrypted as GitHub Actions artifacts on a public repository.

Uses only the Python 3 standard library and never prints authentication tokens.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import hmac
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request

SEMVER_TAG_RE = re.compile(
    r"^v(?P<major>[0-9]+)\.(?P<minor>[0-9]+)\.(?P<patch>[0-9]+)"
    r"(?:-(?P<prerelease>[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$"
)
LINK_NEXT_RE = re.compile(r'<([^>]+)>;\s*rel="next"')

WORKFLOW_LINT_PATHS = (
    ".github/actions/**",
    ".github/workflows/**",
    ".github/actionlint.yaml",
    "scripts/**",
    "ci_scripts/**",
    "Catbird.xcodeproj/project.pbxproj",
)

MACOS_RELEASE_CHECK_NAME = "Release Build (macOS)"
MACOS_REUSABLE_WORKFLOW_CHECK_NAME = "Verify macOS Release Build / Release Build (macOS)"

CHECK_NAME_ALIASES: dict[str, tuple[str, ...]] = {
    MACOS_RELEASE_CHECK_NAME: (
        MACOS_RELEASE_CHECK_NAME,
        MACOS_REUSABLE_WORKFLOW_CHECK_NAME,
    ),
}

CHECK_REMEDIATION_HINTS: dict[str, str] = {
    MACOS_RELEASE_CHECK_NAME: (
        "Remediation: run `.github/workflows/release-build-macos.yml` via `workflow_dispatch` "
        "on the tagged ref (or re-run Release CD) and retry once the unsigned macOS Release "
        "build succeeds on this exact commit SHA."
    ),
}

DEFAULT_REQUIRED_CHECKS = (
    "Release Build (iOS)",
    MACOS_RELEASE_CHECK_NAME,
    "gitleaks",
)
DEFAULT_CONDITIONAL_CHECKS = ("workflow-lint",)

TEST_TARGET_PRODUCT_TYPES = frozenset(
    {
        "com.apple.product-type.bundle.unit-test",
        "com.apple.product-type.bundle.ui-testing",
    }
)
EXCLUDED_TEST_TARGET_NAMES = frozenset({"CatbirdTests", "CatbirdUITests"})

ARTIFACT_ENC_MAGIC = b"CATBIRD_ENC_V1\x00\x00"
ARTIFACT_ENC_SALT_LEN = 32
ARTIFACT_ENC_IV_LEN = 16
ARTIFACT_ENC_MAC_LEN = 32
ARTIFACT_ENC_PBKDF2_ITERATIONS = 600_000
ARTIFACT_ENC_CHUNK_SIZE = 1024 * 1024


@dataclass(frozen=True)
class ParsedTag:
  raw: str
  major: int
  minor: int
  patch: int
  prerelease: str | None

  @property
  def marketing_version(self) -> str:
    return f"{self.major}.{self.minor}.{self.patch}"

  @property
  def is_prerelease(self) -> bool:
    return self.prerelease is not None

  def sort_key(self) -> tuple:
    if self.prerelease is None:
      return (self.major, self.minor, self.patch, 1, ())
    identifiers: list[tuple[int, int | str]] = []
    for part in self.prerelease.split("."):
      if part.isdigit():
        identifiers.append((0, int(part)))
      else:
        identifiers.append((1, part))
    return (self.major, self.minor, self.patch, 0, tuple(identifiers))


@dataclass(frozen=True)
class BuildConfigVersion:
  config_id: str
  config_name: str
  bundle_id: str | None
  marketing_version: str | None
  build_number: str | None
  target_name: str | None = None
  product_type: str | None = None


def fail(message: str, code: int = 1) -> None:
  print(f"error: {message}", file=sys.stderr)
  raise SystemExit(code)


def parse_release_tag(tag: str) -> ParsedTag:
  cleaned = tag.strip()
  match = SEMVER_TAG_RE.fullmatch(cleaned)
  if not match:
    fail(
        f"Release tag {tag!r} does not match semantic version pattern "
        "vMAJOR.MINOR.PATCH[-PRERELEASE]."
    )
  return ParsedTag(
      raw=cleaned,
      major=int(match.group("major")),
      minor=int(match.group("minor")),
      patch=int(match.group("patch")),
      prerelease=match.group("prerelease"),
  )


def run_git(repo_dir: Path, args: list[str], check: bool = True) -> subprocess.CompletedProcess[str]:
  proc = subprocess.run(
      ["git", *args],
      cwd=str(repo_dir),
      text=True,
      capture_output=True,
  )
  if check and proc.returncode != 0:
    detail = proc.stderr.strip() or proc.stdout.strip() or f"exit status {proc.returncode}"
    fail(f"git {' '.join(args)} failed: {detail}")
  return proc


def verify_main_ancestry(repo_dir: Path, commit_sha: str, main_ref: str) -> None:
  verify_ref = run_git(repo_dir, ["rev-parse", "--verify", main_ref], check=False)
  if verify_ref.returncode != 0:
    fail(
        f"Unable to resolve main branch ref {main_ref!r}; ensure the checkout "
        "fetches full history (fetch-depth: 0)."
    )

  ancestry = run_git(
      repo_dir,
      ["merge-base", "--is-ancestor", commit_sha, main_ref],
      check=False,
  )
  if ancestry.returncode != 0:
    fail(
        f"Tagged commit {commit_sha} is not an ancestor of {main_ref}. "
        "Merge the release commit into main before tagging a release."
    )
  print(f"Verified commit {commit_sha} is an ancestor of {main_ref}.")


def _unquote_pbxproj_value(raw: str) -> str:
  value = raw.strip()
  if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
    return value[1:-1]
  return value


def _extract_pbxproj_objects(text: str, isa_types: set[str]) -> list[tuple[str, str, str, str]]:
  """Extract (id, comment_name, isa, body) for matching pbxproj object blocks."""
  header_re = re.compile(
      r"([0-9A-Fa-f]{24})\s*(?:/\*\s*([^*]+?)\s*\*/)?\s*=\s*\{",
  )
  blocks: list[tuple[str, str, str, str]] = []
  pos = 0
  length = len(text)
  while True:
    match = header_re.search(text, pos)
    if not match:
      break
    block_id = match.group(1)
    comment_name = (match.group(2) or "").strip()
    start = match.end()
    depth = 1
    in_string = False
    escaped = False
    idx = start
    while idx < length and depth > 0:
      ch = text[idx]
      if in_string:
        if escaped:
          escaped = False
        elif ch == "\\":
          escaped = True
        elif ch == '"':
          in_string = False
      else:
        if ch == '"':
          in_string = True
        elif ch == "{":
          depth += 1
        elif ch == "}":
          depth -= 1
      idx += 1
    body = text[start : idx - 1]
    isa_match = re.search(r"\bisa\s*=\s*([A-Za-z0-9_]+)\s*;", body)
    if isa_match and isa_match.group(1) in isa_types:
      blocks.append((block_id, comment_name, isa_match.group(1), body))
    pos = idx
  return blocks


def _map_config_ids_to_targets(
    objects: list[tuple[str, str, str, str]],
) -> dict[str, tuple[str, str | None]]:
  """Map XCBuildConfiguration ID -> (target_name, product_type) via PBXNativeTarget."""
  config_lists: dict[str, list[str]] = {}
  for obj_id, _, isa, body in objects:
    if isa != "XCConfigurationList":
      continue
    configs_match = re.search(r"\bbuildConfigurations\s*=\s*\((.*?)\);", body, re.S)
    if not configs_match:
      continue
    config_ids = re.findall(r"([0-9A-Fa-f]{24})", configs_match.group(1))
    config_lists[obj_id] = config_ids

  mapping: dict[str, tuple[str, str | None]] = {}
  for _, comment_name, isa, body in objects:
    if isa != "PBXNativeTarget":
      continue
    name_match = re.search(r"\bname\s*=\s*([^;]+);", body)
    target_name = _unquote_pbxproj_value(name_match.group(1)) if name_match else comment_name
    cfg_list_match = re.search(r"\bbuildConfigurationList\s*=\s*([0-9A-Fa-f]{24})", body)
    product_type_match = re.search(r"\bproductType\s*=\s*([^;]+);", body)
    product_type = (
        _unquote_pbxproj_value(product_type_match.group(1)) if product_type_match else None
    )
    if not cfg_list_match:
      continue
    for config_id in config_lists.get(cfg_list_match.group(1), ()):
      mapping[config_id] = (target_name, product_type)
  return mapping


def _is_test_target_config(cfg: BuildConfigVersion, body: str) -> bool:
  if cfg.product_type in TEST_TARGET_PRODUCT_TYPES:
    return True
  if cfg.target_name in EXCLUDED_TEST_TARGET_NAMES:
    return True
  if cfg.bundle_id and any(
      cfg.bundle_id == name or cfg.bundle_id.endswith(f".{name}")
      for name in EXCLUDED_TEST_TARGET_NAMES
  ):
    return True
  if re.search(r"\b(?:TEST_HOST|TEST_TARGET_NAME)\s*=", body):
    return True
  return False


def parse_pbxproj_versions(
    text: str,
    include_tests: bool = False,
) -> list[BuildConfigVersion]:
  objects = _extract_pbxproj_objects(
      text,
      {"PBXNativeTarget", "XCConfigurationList", "XCBuildConfiguration"},
  )
  config_to_target = _map_config_ids_to_targets(objects)
  results: list[BuildConfigVersion] = []
  for config_id, comment_name, isa, body in objects:
    if isa != "XCBuildConfiguration":
      continue
    mv_match = re.search(r"\bMARKETING_VERSION\s*=\s*([^;]+);", body)
    cpv_match = re.search(r"\bCURRENT_PROJECT_VERSION\s*=\s*([^;]+);", body)
    if not mv_match and not cpv_match:
      continue
    name_match = re.search(r"\bname\s*=\s*([^;]+);", body)
    bundle_match = re.search(r"\bPRODUCT_BUNDLE_IDENTIFIER\s*=\s*([^;]+);", body)
    config_name = _unquote_pbxproj_value(name_match.group(1)) if name_match else comment_name
    bundle_id = _unquote_pbxproj_value(bundle_match.group(1)) if bundle_match else None
    marketing_version = _unquote_pbxproj_value(mv_match.group(1)) if mv_match else None
    build_number = _unquote_pbxproj_value(cpv_match.group(1)) if cpv_match else None
    target_name, product_type = config_to_target.get(config_id, (None, None))
    cfg = BuildConfigVersion(
        config_id=config_id,
        config_name=config_name or config_id,
        bundle_id=bundle_id,
        marketing_version=marketing_version,
        build_number=build_number,
        target_name=target_name,
        product_type=product_type,
    )
    if not include_tests and _is_test_target_config(cfg, body):
      continue
    results.append(cfg)
  return results


def _parse_positive_int(raw: str, label: str) -> int:
  if not re.fullmatch(r"[0-9]+", raw) or int(raw) <= 0:
    fail(f"{label} must be a positive integer (got {raw!r}).")
  return int(raw)


def verify_pbxproj_version_parity(pbxproj_text: str, expected_marketing_version: str) -> int:
  configs = parse_pbxproj_versions(pbxproj_text, include_tests=False)
  if not configs:
    fail(
        "No shipping app/extension XCBuildConfiguration version settings found in project.pbxproj."
    )

  marketing_mismatches: list[str] = []
  build_numbers: dict[str, int] = {}
  missing_marketing: list[str] = []
  missing_build: list[str] = []

  for cfg in configs:
    target_prefix = f"{cfg.target_name} / " if cfg.target_name else ""
    label = f"{target_prefix}{cfg.bundle_id or cfg.config_id} ({cfg.config_name})"
    if cfg.marketing_version is None:
      missing_marketing.append(label)
    elif cfg.marketing_version != expected_marketing_version:
      marketing_mismatches.append(
          f"{label}: expected MARKETING_VERSION={expected_marketing_version!r}, "
          f"got {cfg.marketing_version!r}"
      )

    if cfg.build_number is None:
      missing_build.append(label)
    else:
      build_numbers[label] = _parse_positive_int(
          cfg.build_number, f"CURRENT_PROJECT_VERSION in {label}"
      )

  if missing_marketing:
    fail(
        "Missing MARKETING_VERSION in shipping project.pbxproj target configuration(s): "
        + ", ".join(missing_marketing)
    )
  if marketing_mismatches:
    fail(
        "MARKETING_VERSION drift detected in shipping project.pbxproj target(s). "
        "All shipping app/extension targets (excluding CatbirdTests and CatbirdUITests) "
        "must use a 3-part MAJOR.MINOR.PATCH MARKETING_VERSION matching release tag "
        f"v{expected_marketing_version} (e.g. {expected_marketing_version!r}, not 2-part '1.0'):\n  - "
        + "\n  - ".join(marketing_mismatches)
    )
  if missing_build:
    fail(
        "Missing CURRENT_PROJECT_VERSION in shipping project.pbxproj target configuration(s): "
        + ", ".join(missing_build)
    )

  distinct_builds = sorted(set(build_numbers.values()))
  if len(distinct_builds) != 1:
    details = ", ".join(f"{label}={val}" for label, val in sorted(build_numbers.items()))
    fail(
        "CURRENT_PROJECT_VERSION mismatch across shipping project.pbxproj target configurations: "
        f"{details}"
    )

  build_number = distinct_builds[0]
  print(
      f"Verified MARKETING_VERSION={expected_marketing_version} and "
      f"CURRENT_PROJECT_VERSION={build_number} across {len(configs)} shipping target configuration(s)."
  )
  return build_number


def find_previous_release_tag(repo_dir: Path, current_tag: ParsedTag) -> ParsedTag | None:
  proc = run_git(repo_dir, ["tag", "--list"])
  candidates: list[ParsedTag] = []
  current_key = current_tag.sort_key()
  for line in proc.stdout.splitlines():
    name = line.strip()
    if not name or name == current_tag.raw:
      continue
    match = SEMVER_TAG_RE.fullmatch(name)
    if not match:
      continue
    parsed = ParsedTag(
        raw=name,
        major=int(match.group("major")),
        minor=int(match.group("minor")),
        patch=int(match.group("patch")),
        prerelease=match.group("prerelease"),
    )
    if parsed.sort_key() < current_key:
      candidates.append(parsed)

  if not candidates:
    return None
  return max(candidates, key=lambda item: item.sort_key())


def verify_build_number_monotonic(
    repo_dir: Path,
    pbxproj_rel_path: str,
    current_tag: ParsedTag,
    current_build_number: int,
) -> None:
  previous_tag = find_previous_release_tag(repo_dir, current_tag)
  if previous_tag is None:
    print(
        f"No previous semantic version release tag found before {current_tag.raw}; "
        f"accepting CURRENT_PROJECT_VERSION={current_build_number}."
    )
    return

  show_proc = run_git(
      repo_dir,
      ["show", f"{previous_tag.raw}:{pbxproj_rel_path}"],
      check=False,
  )
  if show_proc.returncode != 0:
    fail(
        f"Unable to read {pbxproj_rel_path} from previous release tag "
        f"{previous_tag.raw}: {show_proc.stderr.strip()}"
    )

  prev_configs = parse_pbxproj_versions(show_proc.stdout)
  prev_builds = [
      _parse_positive_int(cfg.build_number, f"CURRENT_PROJECT_VERSION in {previous_tag.raw}")
      for cfg in prev_configs
      if cfg.build_number is not None
  ]
  if not prev_builds:
    fail(
        f"Previous release tag {previous_tag.raw} has no CURRENT_PROJECT_VERSION entries "
        f"in {pbxproj_rel_path}."
    )

  previous_build_number = max(prev_builds)
  if current_build_number <= previous_build_number:
    fail(
        f"CURRENT_PROJECT_VERSION ({current_build_number}) for {current_tag.raw} must be "
        f"strictly greater than previous release tag {previous_tag.raw} "
        f"({previous_build_number})."
    )

  print(
      f"Verified CURRENT_PROJECT_VERSION={current_build_number} > "
      f"{previous_build_number} (from previous release tag {previous_tag.raw})."
  )


def _glob_to_regex(pattern: str) -> re.Pattern[str]:
  normalized = pattern.strip().replace("\\", "/")
  if normalized.endswith("/"):
    normalized = f"{normalized}**"
  parts: list[str] = ["^"]
  idx = 0
  length = len(normalized)
  while idx < length:
    if normalized.startswith("/**/", idx):
      parts.append("/(?:.*/)?")
      idx += 4
    elif normalized.startswith("**/", idx):
      parts.append("(?:.*/)?")
      idx += 3
    elif normalized.startswith("/**", idx) and idx + 3 == length:
      parts.append("/.*")
      idx += 3
    elif normalized.startswith("**", idx):
      parts.append(".*")
      idx += 2
    elif normalized[idx] == "*":
      parts.append("[^/]*")
      idx += 1
    elif normalized[idx] == "?":
      parts.append("[^/]")
      idx += 1
    else:
      parts.append(re.escape(normalized[idx]))
      idx += 1
  parts.append("$")
  return re.compile("".join(parts))


def matches_workflow_lint_path(
    path: str,
    patterns: tuple[str, ...] = WORKFLOW_LINT_PATHS,
) -> bool:
  normalized = path.strip().replace("\\", "/")
  while normalized.startswith("./"):
    normalized = normalized[2:]
  normalized = normalized.lstrip("/")
  if not normalized:
    return False
  return any(_glob_to_regex(pattern).match(normalized) is not None for pattern in patterns)


def commit_touches_workflow_lint_paths(repo_dir: Path, commit_sha: str) -> bool:
  proc = run_git(
      repo_dir,
      ["diff-tree", "--no-commit-id", "--name-only", "-r", "--diff-merges=first-parent", commit_sha],
      check=False,
  )
  if proc.returncode != 0:
    return False
  for changed in proc.stdout.splitlines():
    if matches_workflow_lint_path(changed):
      return True
  return False


def _next_link_from_header(link_header: str | None) -> str | None:
  if not link_header:
    return None
  for part in link_header.split(","):
    match = LINK_NEXT_RE.search(part)
    if match:
      return match.group(1)
  return None


def fetch_commit_check_runs(
    api_url: str,
    repo: str,
    commit_sha: str,
    token: str,
    timeout: float = 30.0,
    max_pages: int = 20,
) -> list[dict]:
  if not token:
    fail("GITHUB_TOKEN is required to query commit check runs.")
  if "/" not in repo:
    fail(f"Repository must be in 'owner/repo' format (got {repo!r}).")

  base_origin = urllib.parse.urlsplit(api_url)
  owner, name = repo.split("/", 1)
  endpoint = (
      f"{api_url.rstrip('/')}/repos/"
      f"{urllib.parse.quote(owner, safe='')}/{urllib.parse.quote(name, safe='')}"
      f"/commits/{urllib.parse.quote(commit_sha, safe='')}/check-runs?per_page=100"
  )

  url: str | None = endpoint
  all_runs: list[dict] = []
  pages = 0

  while url and pages < max_pages:
    pages += 1
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != base_origin.scheme or parsed.netloc != base_origin.netloc:
      fail("Refusing GitHub API pagination redirect to a different origin.")
    request = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "catbird-release-gate/1.0",
        },
        method="GET",
    )
    try:
      with urllib.request.urlopen(request, timeout=timeout) as response:
        status = getattr(response, "status", 200)
        if status != 200:
          fail(f"GitHub check-runs API returned unexpected HTTP status {status}.")
        payload = json.loads(response.read().decode("utf-8"))
        if not isinstance(payload, dict) or not isinstance(payload.get("check_runs"), list):
          fail("GitHub check-runs API returned an unexpected payload format.")
        all_runs.extend(payload["check_runs"])
        url = _next_link_from_header(response.headers.get("Link"))
    except urllib.error.HTTPError as exc:
      fail(f"GitHub check-runs API request failed with HTTP {exc.code}.")
    except urllib.error.URLError as exc:
      fail(f"GitHub check-runs API request failed: {exc.reason}.")
    except json.JSONDecodeError:
      fail("GitHub check-runs API returned invalid JSON.")

  return all_runs


def latest_check_runs_by_name(check_runs: list[dict]) -> dict[str, dict]:
  latest: dict[str, dict] = {}
  for run in check_runs:
    if not isinstance(run, dict):
      continue
    name = run.get("name")
    if not isinstance(name, str) or not name:
      continue
    run_id = run.get("id")
    numeric_id = run_id if isinstance(run_id, int) else 0
    existing = latest.get(name)
    existing_id = existing.get("id") if isinstance(existing, dict) and isinstance(existing.get("id"), int) else -1
    if existing is None or numeric_id >= existing_id:
      latest[name] = run
  return latest


def accepted_check_names(check_name: str) -> tuple[str, ...]:
  return CHECK_NAME_ALIASES.get(check_name, (check_name,))


def find_matching_check_run(
    by_name: dict[str, dict],
    check_name: str,
) -> tuple[str | None, dict | None]:
  """Find the best matching latest check run for a required or conditional check.

  If any accepted exact check name has a passing latest run
  (status == 'completed' and conclusion == 'success'), return that passing run.
  Otherwise, return the most recent (highest id) non-passing matching run if any
  exists, or (None, None) if none have run on this commit.
  """
  passing: list[tuple[int, str, dict]] = []
  non_passing: list[tuple[int, str, dict]] = []

  for candidate in accepted_check_names(check_name):
    run = by_name.get(candidate)
    if run is None:
      continue
    run_id = run.get("id")
    numeric_id = run_id if isinstance(run_id, int) else 0
    if run.get("status") == "completed" and run.get("conclusion") == "success":
      passing.append((numeric_id, candidate, run))
    else:
      non_passing.append((numeric_id, candidate, run))

  if passing:
    _, matched_name, matched_run = max(passing, key=lambda item: item[0])
    return matched_name, matched_run
  if non_passing:
    _, matched_name, matched_run = max(non_passing, key=lambda item: item[0])
    return matched_name, matched_run
  return None, None


def _format_check_failure(check_name: str, detail: str) -> str:
  hint = CHECK_REMEDIATION_HINTS.get(check_name)
  if hint:
    return f"{detail}. {hint}"
  return detail


def verify_check_runs(
    check_runs: list[dict],
    required_checks: list[str],
    conditional_checks: list[str],
) -> None:
  by_name = latest_check_runs_by_name(check_runs)
  failures: list[str] = []
  verified_names: list[str] = []

  for check_name in required_checks:
    matched_name, run = find_matching_check_run(by_name, check_name)
    if run is None:
      accepted = accepted_check_names(check_name)
      if len(accepted) > 1:
        accepted_desc = " or ".join(repr(name) for name in accepted)
        detail = (
            f"required check {check_name!r} has not run on this commit "
            f"(accepted: {accepted_desc})"
        )
      else:
        detail = f"required check {check_name!r} has not run on this commit"
      failures.append(_format_check_failure(check_name, detail))
      continue
    status = run.get("status")
    conclusion = run.get("conclusion")
    if status != "completed" or conclusion != "success":
      if matched_name == check_name:
        detail = (
            f"required check {check_name!r} is not passing "
            f"(status={status!r}, conclusion={conclusion!r})"
        )
      else:
        detail = (
            f"required check {check_name!r} (matched {matched_name!r}) is not passing "
            f"(status={status!r}, conclusion={conclusion!r})"
        )
      failures.append(_format_check_failure(check_name, detail))
      continue
    verified_names.append(matched_name or check_name)

  for check_name in conditional_checks:
    if check_name in required_checks:
      continue
    matched_name, run = find_matching_check_run(by_name, check_name)
    if run is None:
      continue
    status = run.get("status")
    conclusion = run.get("conclusion")
    if status != "completed" or conclusion != "success":
      detail = (
          f"check {check_name!r} is not passing "
          f"(status={status!r}, conclusion={conclusion!r})"
      )
      failures.append(_format_check_failure(check_name, detail))
      continue
    verified_names.append(matched_name or check_name)

  if failures:
    fail("CI check run verification failed:\n  - " + "\n  - ".join(failures))

  print(f"Verified passing CI check runs: {', '.join(verified_names)}.")


def verify_archived_plist(
    plist_path: Path,
    expected_version: str,
    expected_build: str,
) -> None:
  if not plist_path.is_file():
    fail(f"Archived Info.plist not found: {plist_path}")
  try:
    info = plistlib.loads(plist_path.read_bytes())
  except Exception as exc:
    fail(f"Unable to parse Info.plist {plist_path}: {exc}")

  short_version = info.get("CFBundleShortVersionString")
  bundle_version = info.get("CFBundleVersion")

  if not isinstance(short_version, str) or short_version != expected_version:
    fail(
        f"Archived Info.plist CFBundleShortVersionString mismatch in {plist_path}: "
        f"expected {expected_version!r}, got {short_version!r}."
    )
  if not isinstance(bundle_version, str) or bundle_version != expected_build:
    fail(
        f"Archived Info.plist CFBundleVersion mismatch in {plist_path}: "
        f"expected {expected_build!r}, got {bundle_version!r}."
    )

  print(
      f"Verified {plist_path}: CFBundleShortVersionString={short_version}, "
      f"CFBundleVersion={bundle_version}."
  )


def write_github_outputs(output_path: Path, values: dict[str, str]) -> None:
  with output_path.open("a", encoding="utf-8") as handle:
    for key, value in values.items():
      if "\n" in value or "\r" in value:
        fail(f"Refusing to write multiline GitHub output for {key!r}.")
      handle.write(f"{key}={value}\n")


def cmd_gate(args: argparse.Namespace) -> None:
  repo_dir = args.repo_dir.resolve()
  parsed_tag = parse_release_tag(args.tag)

  commit_sha = args.commit_sha
  if not commit_sha:
    commit_sha = run_git(repo_dir, ["rev-parse", "HEAD"]).stdout.strip()
  if not re.fullmatch(r"[0-9a-f]{40}", commit_sha):
    fail(f"Invalid commit SHA {commit_sha!r} (expected 40-character lowercase hex).")

  # 1. Verify tagged commit is merged into main.
  verify_main_ancestry(repo_dir, commit_sha, args.main_ref)

  # 2. Verify project.pbxproj MARKETING_VERSION parity and strictly increasing build number.
  pbxproj_path = (repo_dir / args.pbxproj).resolve()
  if not pbxproj_path.is_file():
    fail(f"Xcode project file not found: {pbxproj_path}")
  pbxproj_rel = pbxproj_path.relative_to(repo_dir).as_posix()
  pbxproj_text = pbxproj_path.read_text(encoding="utf-8")
  build_number = verify_pbxproj_version_parity(pbxproj_text, parsed_tag.marketing_version)
  verify_build_number_monotonic(repo_dir, pbxproj_rel, parsed_tag, build_number)

  # 3. Verify active CI check runs on the tagged commit SHA.
  required_checks = list(args.required_check) if args.required_check else list(DEFAULT_REQUIRED_CHECKS)
  conditional_checks = (
      list(args.conditional_check)
      if args.conditional_check is not None
      else list(DEFAULT_CONDITIONAL_CHECKS)
  )
  if "workflow-lint" in conditional_checks and commit_touches_workflow_lint_paths(repo_dir, commit_sha):
    if "workflow-lint" not in required_checks:
      required_checks.append("workflow-lint")

  token = args.github_token if args.github_token is not None else os.environ.get("GITHUB_TOKEN", "")
  check_runs = fetch_commit_check_runs(
      api_url=args.github_api_url,
      repo=args.github_repo,
      commit_sha=commit_sha,
      token=token,
      timeout=args.timeout,
  )
  verify_check_runs(check_runs, required_checks, conditional_checks)

  is_prerelease_str = "true" if parsed_tag.is_prerelease else "false"
  outputs = {
      "tag": parsed_tag.raw,
      "commit_sha": commit_sha,
      "marketing_version": parsed_tag.marketing_version,
      "build_number": str(build_number),
      "is_prerelease": is_prerelease_str,
  }
  if args.github_output:
    write_github_outputs(args.github_output, outputs)

  print(
      f"Release gate passed for {parsed_tag.raw} "
      f"(version={parsed_tag.marketing_version}, build={build_number}, "
      f"is_prerelease={is_prerelease_str}, commit={commit_sha})."
  )


def _derive_artifact_keys(secret: str, salt: bytes, context: str) -> tuple[bytes, bytes]:
  if not secret:
    fail("IPA encryption secret must not be empty.")
  if not context:
    fail("Artifact encryption context must not be empty.")
  derived = hashlib.pbkdf2_hmac(
      "sha256",
      secret.encode("utf-8"),
      salt + b"\x00" + context.encode("utf-8"),
      ARTIFACT_ENC_PBKDF2_ITERATIONS,
      dklen=64,
  )
  return derived[:32], derived[32:]


def encrypt_artifact(
    input_path: Path,
    output_path: Path,
    secret: str,
    context: str,
) -> None:
  if not input_path.is_file():
    fail(f"Artifact input file not found: {input_path}")

  salt = os.urandom(ARTIFACT_ENC_SALT_LEN)
  iv = os.urandom(ARTIFACT_ENC_IV_LEN)
  enc_key, mac_key = _derive_artifact_keys(secret, salt, context)
  output_path.parent.mkdir(parents=True, exist_ok=True)

  tmp_ct_fd, tmp_ct_name = tempfile.mkstemp(prefix=".catbird-ct-", dir=str(output_path.parent))
  os.close(tmp_ct_fd)
  tmp_ct = Path(tmp_ct_name)
  try:
    proc = subprocess.run(
        [
            "openssl",
            "enc",
            "-aes-256-cbc",
            "-e",
            "-in",
            str(input_path),
            "-out",
            str(tmp_ct),
            "-K",
            enc_key.hex(),
            "-iv",
            iv.hex(),
        ],
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
      fail(f"openssl encryption failed: {proc.stderr.strip() or f'exit status {proc.returncode}'}")

    mac = hmac.new(mac_key, digestmod=hashlib.sha256)
    mac.update(ARTIFACT_ENC_MAGIC)
    mac.update(context.encode("utf-8"))
    mac.update(b"\x00")
    mac.update(salt)
    mac.update(iv)
    with tmp_ct.open("rb") as ct_handle:
      while True:
        chunk = ct_handle.read(ARTIFACT_ENC_CHUNK_SIZE)
        if not chunk:
          break
        mac.update(chunk)
    tag = mac.digest()

    with output_path.open("wb") as out_handle:
      out_handle.write(ARTIFACT_ENC_MAGIC)
      out_handle.write(salt)
      out_handle.write(iv)
      out_handle.write(tag)
      with tmp_ct.open("rb") as ct_handle:
        while True:
          chunk = ct_handle.read(ARTIFACT_ENC_CHUNK_SIZE)
          if not chunk:
            break
          out_handle.write(chunk)
  finally:
    tmp_ct.unlink(missing_ok=True)

  print(f"Encrypted artifact {input_path.name} -> {output_path.name}.")


def decrypt_artifact(
    input_path: Path,
    output_path: Path,
    secret: str,
    context: str,
) -> None:
  if not input_path.is_file():
    fail(f"Encrypted artifact not found: {input_path}")

  header_len = (
      len(ARTIFACT_ENC_MAGIC)
      + ARTIFACT_ENC_SALT_LEN
      + ARTIFACT_ENC_IV_LEN
      + ARTIFACT_ENC_MAC_LEN
  )
  output_path.parent.mkdir(parents=True, exist_ok=True)

  tmp_ct_fd, tmp_ct_name = tempfile.mkstemp(prefix=".catbird-ct-", dir=str(output_path.parent))
  os.close(tmp_ct_fd)
  tmp_ct = Path(tmp_ct_name)
  try:
    with input_path.open("rb") as in_handle:
      header = in_handle.read(header_len)
      if len(header) < header_len:
        fail(f"Encrypted artifact {input_path} is truncated or malformed.")
      magic = header[: len(ARTIFACT_ENC_MAGIC)]
      if magic != ARTIFACT_ENC_MAGIC:
        fail(f"Encrypted artifact {input_path} has an unrecognized header.")
      offset = len(ARTIFACT_ENC_MAGIC)
      salt = header[offset : offset + ARTIFACT_ENC_SALT_LEN]
      offset += ARTIFACT_ENC_SALT_LEN
      iv = header[offset : offset + ARTIFACT_ENC_IV_LEN]
      offset += ARTIFACT_ENC_IV_LEN
      expected_tag = header[offset : offset + ARTIFACT_ENC_MAC_LEN]

      enc_key, mac_key = _derive_artifact_keys(secret, salt, context)
      mac = hmac.new(mac_key, digestmod=hashlib.sha256)
      mac.update(ARTIFACT_ENC_MAGIC)
      mac.update(context.encode("utf-8"))
      mac.update(b"\x00")
      mac.update(salt)
      mac.update(iv)
      with tmp_ct.open("wb") as ct_handle:
        while True:
          chunk = in_handle.read(ARTIFACT_ENC_CHUNK_SIZE)
          if not chunk:
            break
          mac.update(chunk)
          ct_handle.write(chunk)

    if not hmac.compare_digest(mac.digest(), expected_tag):
      fail(
          f"Encrypted artifact authentication failed for {input_path.name} "
          "(wrong secret, mismatched release context, or tampered ciphertext)."
      )

    proc = subprocess.run(
        [
            "openssl",
            "enc",
            "-aes-256-cbc",
            "-d",
            "-in",
            str(tmp_ct),
            "-out",
            str(output_path),
            "-K",
            enc_key.hex(),
            "-iv",
            iv.hex(),
        ],
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
      output_path.unlink(missing_ok=True)
      fail(f"openssl decryption failed: {proc.stderr.strip() or f'exit status {proc.returncode}'}")
    os.chmod(output_path, 0o600)
  finally:
    tmp_ct.unlink(missing_ok=True)

  print(f"Decrypted and authenticated artifact {input_path.name} -> {output_path.name}.")


def cmd_check_run(args: argparse.Namespace) -> None:
  repo_dir = args.repo_dir.resolve()
  commit_sha = args.commit_sha
  if not commit_sha:
    commit_sha = run_git(repo_dir, ["rev-parse", "HEAD"]).stdout.strip()
  if not re.fullmatch(r"[0-9a-f]{40}", commit_sha):
    fail(f"Invalid commit SHA {commit_sha!r} (expected 40-character lowercase hex).")

  if args.caller_sha is not None:
    caller_sha = args.caller_sha.strip()
    if not re.fullmatch(r"[0-9a-f]{40}", caller_sha):
      fail(f"Invalid caller commit SHA {args.caller_sha!r} (expected 40-character lowercase hex).")
    if caller_sha != commit_sha:
      fail(
          f"Caller workflow commit SHA {caller_sha} does not match checked-out release tag "
          f"commit SHA {commit_sha}. Dispatch Release CD directly against the requested tag ref "
          "so any fallback macOS Release build qualifies this exact commit."
      )

  token = args.github_token if args.github_token is not None else os.environ.get("GITHUB_TOKEN", "")
  check_runs = fetch_commit_check_runs(
      api_url=args.github_api_url,
      repo=args.github_repo,
      commit_sha=commit_sha,
      token=token,
      timeout=args.timeout,
  )
  by_name = latest_check_runs_by_name(check_runs)
  matched_name, run = find_matching_check_run(by_name, args.check)
  has_passing = (
      run is not None
      and run.get("status") == "completed"
      and run.get("conclusion") == "success"
  )
  has_passing_str = "true" if has_passing else "false"

  if args.github_output:
    write_github_outputs(
        args.github_output,
        {
            "commit_sha": commit_sha,
            "has_passing_build": has_passing_str,
        },
    )

  if has_passing:
    print(
        f"Found passing check run {matched_name!r} on commit {commit_sha}; "
        "on-demand build not required."
    )
  elif run is not None:
    print(
        f"Latest check run {matched_name!r} on commit {commit_sha} is not passing "
        f"(status={run.get('status')!r}, conclusion={run.get('conclusion')!r}); "
        "on-demand build required."
    )
  else:
    print(
        f"No passing check run for {args.check!r} found on commit {commit_sha}; "
        "on-demand build required."
    )


def cmd_verify_plist(args: argparse.Namespace) -> None:
  verify_archived_plist(args.plist, args.expected_version, args.expected_build)


def cmd_encrypt_artifact(args: argparse.Namespace) -> None:
  secret = os.environ.get(args.secret_env, "")
  if not secret:
    fail(f"Environment variable {args.secret_env} is required for artifact encryption.")
  encrypt_artifact(args.input, args.output, secret, args.context)


def cmd_decrypt_artifact(args: argparse.Namespace) -> None:
  secret = os.environ.get(args.secret_env, "")
  if not secret:
    fail(f"Environment variable {args.secret_env} is required for artifact decryption.")
  decrypt_artifact(args.input, args.output, secret, args.context)


def build_parser() -> argparse.ArgumentParser:
  parser = argparse.ArgumentParser(description=__doc__)
  subparsers = parser.add_subparsers(dest="command", required=True)

  gate = subparsers.add_parser("gate", help="Run full release-gate validation")
  gate.add_argument("--tag", required=True, help="Release tag (e.g. v1.2.0 or v1.2.0-rc.1)")
  gate.add_argument(
      "--commit-sha",
      default=None,
      help="Tagged commit SHA (defaults to HEAD in --repo-dir)",
  )
  gate.add_argument(
      "--repo-dir",
      type=Path,
      default=Path("."),
      help="Path to the checked-out Git repository (default: .)",
  )
  gate.add_argument(
      "--main-ref",
      default="origin/main",
      help="Main branch ref for ancestry check (default: origin/main)",
  )
  gate.add_argument(
      "--pbxproj",
      default="Catbird.xcodeproj/project.pbxproj",
      help="Relative path to project.pbxproj inside --repo-dir",
  )
  gate.add_argument(
      "--github-repo",
      default=os.environ.get("GITHUB_REPOSITORY", ""),
      help="GitHub repository in owner/repo format (defaults to GITHUB_REPOSITORY)",
  )
  gate.add_argument(
      "--github-api-url",
      default=os.environ.get("GITHUB_API_URL", "https://api.github.com"),
      help="GitHub REST API base URL (defaults to GITHUB_API_URL or https://api.github.com)",
  )
  gate.add_argument(
      "--github-token",
      default=None,
      help="GitHub token with checks:read permission (defaults to GITHUB_TOKEN env var)",
  )
  gate.add_argument(
      "--required-check",
      action="append",
      default=None,
      help="Check run name required to pass (repeatable; defaults to Release Build (iOS), Release Build (macOS), gitleaks)",
  )
  gate.add_argument(
      "--conditional-check",
      action="append",
      default=None,
      help="Check run name required to pass if present or triggered by modified paths (repeatable; defaults to workflow-lint)",
  )
  gate.add_argument(
      "--timeout",
      type=float,
      default=30.0,
      help="HTTP request timeout in seconds (default: 30)",
  )
  gate.add_argument(
      "--github-output",
      type=Path,
      default=None,
      help="Optional path to GitHub Actions GITHUB_OUTPUT file",
  )

  check_run_cmd = subparsers.add_parser(
      "check-run",
      help="Check whether a passing CI check run already exists on a commit SHA",
  )
  check_run_cmd.add_argument(
      "--check",
      default=MACOS_RELEASE_CHECK_NAME,
      help=f"Check run name to inspect (default: {MACOS_RELEASE_CHECK_NAME})",
  )
  check_run_cmd.add_argument(
      "--commit-sha",
      default=None,
      help="Commit SHA to query (defaults to HEAD in --repo-dir)",
  )
  check_run_cmd.add_argument(
      "--caller-sha",
      default=None,
      help="Optional workflow caller commit SHA (github.sha); fails if it differs from the checked-out commit SHA",
  )
  check_run_cmd.add_argument(
      "--repo-dir",
      type=Path,
      default=Path("."),
      help="Path to the checked-out Git repository (default: .)",
  )
  check_run_cmd.add_argument(
      "--github-repo",
      default=os.environ.get("GITHUB_REPOSITORY", ""),
      help="GitHub repository in owner/repo format (defaults to GITHUB_REPOSITORY)",
  )
  check_run_cmd.add_argument(
      "--github-api-url",
      default=os.environ.get("GITHUB_API_URL", "https://api.github.com"),
      help="GitHub REST API base URL (defaults to GITHUB_API_URL or https://api.github.com)",
  )
  check_run_cmd.add_argument(
      "--github-token",
      default=None,
      help="GitHub token with checks:read permission (defaults to GITHUB_TOKEN env var)",
  )
  check_run_cmd.add_argument(
      "--timeout",
      type=float,
      default=30.0,
      help="HTTP request timeout in seconds (default: 30)",
  )
  check_run_cmd.add_argument(
      "--github-output",
      type=Path,
      default=None,
      help="Optional path to GitHub Actions GITHUB_OUTPUT file",
  )

  plist_cmd = subparsers.add_parser(
      "verify-plist",
      help="Verify CFBundleShortVersionString and CFBundleVersion in an archived Info.plist",
  )
  plist_cmd.add_argument("plist", type=Path, help="Path to archived app Info.plist")
  plist_cmd.add_argument(
      "--expected-version",
      required=True,
      help="Expected CFBundleShortVersionString (MAJOR.MINOR.PATCH)",
  )
  plist_cmd.add_argument(
      "--expected-build",
      required=True,
      help="Expected CFBundleVersion (CURRENT_PROJECT_VERSION)",
  )

  for cmd_name, help_text in (
      ("encrypt-artifact", "Encrypt a staged release artifact using AES-256-CBC + HMAC-SHA256"),
      ("decrypt-artifact", "Authenticate and decrypt a staged release artifact"),
  ):
    art_cmd = subparsers.add_parser(cmd_name, help=help_text)
    art_cmd.add_argument("--input", type=Path, required=True, help="Input file path")
    art_cmd.add_argument("--output", type=Path, required=True, help="Output file path")
    art_cmd.add_argument(
        "--context",
        required=True,
        help="Domain-separation context (e.g. catbird-release-ios-ipa:<tag>:<run_id>)",
    )
    art_cmd.add_argument(
        "--secret-env",
        default="IPA_ENCRYPTION_SECRET",
        help="Environment variable holding the encryption secret (default: IPA_ENCRYPTION_SECRET)",
    )

  return parser


def main(argv: list[str] | None = None) -> int:
  parser = build_parser()
  args = parser.parse_args(argv)
  if args.command == "gate":
    cmd_gate(args)
  elif args.command == "check-run":
    cmd_check_run(args)
  elif args.command == "verify-plist":
    cmd_verify_plist(args)
  elif args.command == "encrypt-artifact":
    cmd_encrypt_artifact(args)
  elif args.command == "decrypt-artifact":
    cmd_decrypt_artifact(args)
  return 0


if __name__ == "__main__":
  sys.exit(main())
