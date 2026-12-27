#!/usr/bin/env python3
"""Verify workspace Package.swift manifests match Package.resolved.

Offline Linux guardrail (Python standard library only) that catches lockfile
drift before Xcode builds run with -disableAutomaticPackageResolution:

  1. Parses every remote `.package(url: ...)` declaration in in-repo workspace
     manifests (`Packages/*/Package.swift`) and verifies each package exists in
     `Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
     matches the canonical repository URL, and satisfies the declared version
     range or exact commit revision.
  2. Verifies every pin shared between a sub-package lockfile
     (`Packages/*/Package.resolved`, e.g. `Packages/CatbirdMacros/Package.resolved`)
     and the workspace `Package.resolved` matches in version, commit revision,
     and repository URL.

Usage:
    python3 scripts/check_package_lockfile.py
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from functools import total_ordering
import json
from pathlib import Path
import re
import sys
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_WORKSPACE_RESOLVED = (
    ROOT / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
)
REMEDIATION_HINT = (
    "Re-resolve Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved "
    "(and any affected Packages/*/Package.resolved) and regenerate "
    "Catbird/Features/Settings/Models/OpenSourceLicenseCatalog.swift via "
    "scripts/generate_open_source_licenses.py before merging."
)

SEMVER_RE = re.compile(
    r"^(?P<major>0|[1-9][0-9]*)\.(?P<minor>0|[1-9][0-9]*)\.(?P<patch>0|[1-9][0-9]*)"
    r"(?:-(?P<prerelease>[0-9A-Za-z.-]+))?"
    r"(?:\+(?P<build>[0-9A-Za-z.-]+))?$"
)

URL_ARG_RE = re.compile(r'\burl\s*:\s*"(?P<url>[^"]+)"')
PATH_ARG_RE = re.compile(r'\bpath\s*:\s*"[^"]+"')
ID_ARG_RE = re.compile(r'\bid\s*:\s*"[^"]+"')
FROM_RE = re.compile(r'^\s*from\s*:\s*"(?P<version>[^"]+)"\s*$')
EXACT_LABEL_RE = re.compile(r'^\s*exact\s*:\s*"(?P<version>[^"]+)"\s*$')
EXACT_CALL_RE = re.compile(r'^\s*\.exact\(\s*"(?P<version>[^"]+)"\s*\)\s*$')
REVISION_LABEL_RE = re.compile(r'^\s*revision\s*:\s*"(?P<revision>[^"]+)"\s*$')
REVISION_CALL_RE = re.compile(r'^\s*\.revision\(\s*"(?P<revision>[^"]+)"\s*\)\s*$')
BRANCH_LABEL_RE = re.compile(r'^\s*branch\s*:\s*"(?P<branch>[^"]+)"\s*$')
BRANCH_CALL_RE = re.compile(r'^\s*\.branch\(\s*"(?P<branch>[^"]+)"\s*\)\s*$')
UP_TO_MAJOR_RE = re.compile(
    r'^\s*\.upToNextMajor\(\s*from\s*:\s*"(?P<version>[^"]+)"\s*\)\s*$'
)
UP_TO_MINOR_RE = re.compile(
    r'^\s*\.upToNextMinor\(\s*from\s*:\s*"(?P<version>[^"]+)"\s*\)\s*$'
)
CLOSED_RANGE_RE = re.compile(
    r'^\s*"(?P<lower>[^"]+)"\s*\.\.\.\s*"(?P<upper>[^"]+)"\s*$'
)
HALF_OPEN_RANGE_RE = re.compile(
    r'^\s*"(?P<lower>[^"]+)"\s*\.\.<\s*"(?P<upper>[^"]+)"\s*$'
)


@total_ordering
@dataclass(frozen=True)
class SemVer:
  """Semantic Versioning 2.0.0 value with SwiftPM-compatible ordering."""

  major: int
  minor: int
  patch: int
  prerelease: tuple[str, ...] = ()
  build: str = ""

  @classmethod
  def parse(cls, raw: str, *, allow_v_prefix: bool = False) -> SemVer:
    text = raw.strip()
    if allow_v_prefix and text.startswith(("v", "V")):
      text = text[1:]
    match = SEMVER_RE.fullmatch(text)
    if not match:
      raise ValueError(f"Invalid semantic version: {raw!r}")
    pre_raw = match.group("prerelease")
    prerelease: tuple[str, ...] = ()
    if pre_raw is not None:
      parts = tuple(pre_raw.split("."))
      if any(part == "" for part in parts):
        raise ValueError(f"Invalid prerelease identifier in version: {raw!r}")
      prerelease = parts
    return cls(
        major=int(match.group("major")),
        minor=int(match.group("minor")),
        patch=int(match.group("patch")),
        prerelease=prerelease,
        build=match.group("build") or "",
    )

  def __str__(self) -> str:
    base = f"{self.major}.{self.minor}.{self.patch}"
    if self.prerelease:
      base += "-" + ".".join(self.prerelease)
    if self.build:
      base += "+" + self.build
    return base

  def _precedence_key(self) -> tuple[int, int, int]:
    return (self.major, self.minor, self.patch)

  def __eq__(self, other: object) -> bool:
    if not isinstance(other, SemVer):
      return NotImplemented
    return (
        self._precedence_key() == other._precedence_key()
        and self.prerelease == other.prerelease
    )

  def __lt__(self, other: object) -> bool:
    if not isinstance(other, SemVer):
      return NotImplemented
    if self._precedence_key() != other._precedence_key():
      return self._precedence_key() < other._precedence_key()
    if not self.prerelease and not other.prerelease:
      return False
    if not self.prerelease:
      return False
    if not other.prerelease:
      return True
    for left, right in zip(self.prerelease, other.prerelease):
      if left == right:
        continue
      left_num = left.isdigit()
      right_num = right.isdigit()
      if left_num and right_num:
        return int(left) < int(right)
      if left_num != right_num:
        return left_num
      return left < right
    return len(self.prerelease) < len(other.prerelease)


@dataclass(frozen=True)
class PackageRequirement:
  """Parsed remote `.package(url: ...)` requirement from a Package.swift manifest."""

  identity: str
  url: str
  kind: str
  raw: str
  lower: SemVer | None = None
  upper: SemVer | None = None
  upper_inclusive: bool = False
  revision: str | None = None
  branch: str | None = None

  def satisfies_version(self, version: SemVer) -> bool:
    if self.kind == "exact":
      return self.lower is not None and version == self.lower
    if self.kind in ("from", "upToNextMajor", "upToNextMinor", "closedRange", "halfOpenRange"):
      if self.lower is None or self.upper is None:
        return False
      if version < self.lower:
        return False
      if self.upper_inclusive:
        return version <= self.upper
      # Exclude prereleases of the exclusive upper bound (e.g. 2.0.0-alpha.1 is not < 2.0.0 in SwiftPM).
      if (
          version.prerelease
          and not self.upper.prerelease
          and (version.major, version.minor, version.patch)
          == (self.upper.major, self.upper.minor, self.upper.patch)
      ):
        return False
      return version < self.upper
    return False

  def satisfies_pin_state(self, state: dict) -> tuple[bool, str]:
    """Return (is_satisfied, pinned_summary) for a Package.resolved pin state."""
    pinned_version = state.get("version")
    pinned_revision = state.get("revision")
    pinned_branch = state.get("branch")

    if self.kind == "revision":
      if not pinned_revision:
        return False, "missing revision"
      assert self.revision is not None
      ok = pinned_revision.lower() == self.revision.lower()
      return ok, f"revision {pinned_revision}"

    if self.kind == "branch":
      if not pinned_branch:
        summary = f"version {pinned_version}" if pinned_version else f"revision {pinned_revision}"
        return False, summary
      ok = pinned_branch == self.branch
      return ok, f"branch {pinned_branch}"

    if not pinned_version:
      if pinned_branch:
        return False, f"branch {pinned_branch} (revision {pinned_revision or 'unknown'})"
      return False, f"revision {pinned_revision or 'unknown'} (no version)"

    try:
      parsed_version = SemVer.parse(pinned_version)
    except ValueError:
      return False, f"unparseable version {pinned_version!r}"

    return self.satisfies_version(parsed_version), f"version {pinned_version}"


def package_identity(url: str) -> str:
  """Compute SwiftPM's lowercased package identity from a repository URL."""
  return url.rstrip("/").split("/")[-1].removesuffix(".git").lower()


def normalize_repo_url(url: str) -> str:
  """Normalize a remote repository URL for equality comparison."""
  cleaned = url.strip().rstrip("/")
  parsed = urlparse(cleaned)
  if parsed.scheme and parsed.netloc:
    path = parsed.path.rstrip("/")
    if path.lower().endswith(".git"):
      path = path[:-4]
    return f"{parsed.scheme.lower()}://{parsed.netloc.lower()}{path.lower()}"
  if cleaned.lower().endswith(".git"):
    cleaned = cleaned[:-4]
  return cleaned.lower()


def extract_github_repo(url: str) -> str | None:
  """Extract 'owner/repo' from a GitHub HTTPS URL, or None if not GitHub."""
  parsed = urlparse(url.strip())
  if parsed.netloc.lower() != "github.com":
    return None
  path = parsed.path.strip("/")
  if path.lower().endswith(".git"):
    path = path[:-4]
  parts = path.split("/")
  if len(parts) != 2 or not all(parts):
    return None
  return f"{parts[0]}/{parts[1]}"


def strip_swift_comments(text: str) -> str:
  """Strip // and nested /* ... */ comments while preserving string literals."""
  out: list[str] = []
  i = 0
  n = len(text)
  in_string = False
  block_depth = 0

  while i < n:
    ch = text[i]
    nxt = text[i + 1] if i + 1 < n else ""

    if block_depth > 0:
      if ch == "/" and nxt == "*":
        block_depth += 1
        i += 2
      elif ch == "*" and nxt == "/":
        block_depth -= 1
        i += 2
      elif ch == "\n":
        out.append("\n")
        i += 1
      else:
        i += 1
      continue

    if in_string:
      out.append(ch)
      if ch == "\\" and i + 1 < n:
        out.append(nxt)
        i += 2
        continue
      if ch == '"':
        in_string = False
      i += 1
      continue

    if ch == '"':
      in_string = True
      out.append(ch)
      i += 1
    elif ch == "/" and nxt == "/":
      i += 2
      while i < n and text[i] != "\n":
        i += 1
    elif ch == "/" and nxt == "*":
      block_depth = 1
      i += 2
    else:
      out.append(ch)
      i += 1

  return "".join(out)


def _iter_package_calls(text: str) -> list[str]:
  """Return the raw argument bodies of all `.package(...)` calls in comment-free Swift."""
  calls: list[str] = []
  i = 0
  n = len(text)
  in_string = False

  while i < n:
    ch = text[i]
    if in_string:
      if ch == "\\" and i + 1 < n:
        i += 2
        continue
      if ch == '"':
        in_string = False
      i += 1
      continue

    if ch == '"':
      in_string = True
      i += 1
      continue

    if text.startswith(".package", i):
      prev = text[i - 1] if i > 0 else " "
      after = i + len(".package")
      if not (prev.isalnum() or prev == "_"):
        j = after
        while j < n and text[j].isspace():
          j += 1
        if j < n and text[j] == "(":
          depth = 1
          start = j + 1
          k = start
          inner_string = False
          while k < n and depth > 0:
            c = text[k]
            if inner_string:
              if c == "\\" and k + 1 < n:
                k += 2
                continue
              if c == '"':
                inner_string = False
            else:
              if c == '"':
                inner_string = True
              elif c == "(":
                depth += 1
              elif c == ")":
                depth -= 1
            k += 1
          if depth == 0:
            calls.append(text[start : k - 1])
            i = k
            continue
    i += 1

  return calls


def _split_top_level_args(arg_body: str) -> list[str]:
  """Split a Swift call's argument list on top-level commas."""
  parts: list[str] = []
  buf: list[str] = []
  depth = 0
  in_string = False
  i = 0
  n = len(arg_body)

  while i < n:
    ch = arg_body[i]
    if in_string:
      buf.append(ch)
      if ch == "\\" and i + 1 < n:
        buf.append(arg_body[i + 1])
        i += 2
        continue
      if ch == '"':
        in_string = False
      i += 1
      continue

    if ch == '"':
      in_string = True
      buf.append(ch)
    elif ch in "([{":
      depth += 1
      buf.append(ch)
    elif ch in ")]}":
      depth -= 1
      buf.append(ch)
    elif ch == "," and depth == 0:
      item = "".join(buf).strip()
      if item:
        parts.append(item)
      buf = []
    else:
      buf.append(ch)
    i += 1

  tail = "".join(buf).strip()
  if tail:
    parts.append(tail)
  return parts


def _parse_requirement_expr(url: str, expr: str) -> PackageRequirement:
  ident = package_identity(url)
  cleaned = " ".join(expr.split())

  for pattern, kind in (
      (FROM_RE, "from"),
      (UP_TO_MAJOR_RE, "upToNextMajor"),
  ):
    match = pattern.fullmatch(expr)
    if match:
      lower = SemVer.parse(match.group("version"))
      upper = SemVer(lower.major + 1, 0, 0)
      return PackageRequirement(
          identity=ident,
          url=url,
          kind=kind,
          raw=cleaned,
          lower=lower,
          upper=upper,
          upper_inclusive=False,
      )

  match = UP_TO_MINOR_RE.fullmatch(expr)
  if match:
    lower = SemVer.parse(match.group("version"))
    upper = SemVer(lower.major, lower.minor + 1, 0)
    return PackageRequirement(
        identity=ident,
        url=url,
        kind="upToNextMinor",
        raw=cleaned,
        lower=lower,
        upper=upper,
        upper_inclusive=False,
    )

  for pattern in (EXACT_LABEL_RE, EXACT_CALL_RE):
    match = pattern.fullmatch(expr)
    if match:
      ver = SemVer.parse(match.group("version"))
      return PackageRequirement(
          identity=ident,
          url=url,
          kind="exact",
          raw=cleaned,
          lower=ver,
          upper=ver,
          upper_inclusive=True,
      )

  match = CLOSED_RANGE_RE.fullmatch(expr)
  if match:
    lower = SemVer.parse(match.group("lower"))
    upper = SemVer.parse(match.group("upper"))
    return PackageRequirement(
        identity=ident,
        url=url,
        kind="closedRange",
        raw=cleaned,
        lower=lower,
        upper=upper,
        upper_inclusive=True,
    )

  match = HALF_OPEN_RANGE_RE.fullmatch(expr)
  if match:
    lower = SemVer.parse(match.group("lower"))
    upper = SemVer.parse(match.group("upper"))
    return PackageRequirement(
        identity=ident,
        url=url,
        kind="halfOpenRange",
        raw=cleaned,
        lower=lower,
        upper=upper,
        upper_inclusive=False,
    )

  for pattern in (REVISION_LABEL_RE, REVISION_CALL_RE):
    match = pattern.fullmatch(expr)
    if match:
      return PackageRequirement(
          identity=ident,
          url=url,
          kind="revision",
          raw=cleaned,
          revision=match.group("revision"),
      )

  for pattern in (BRANCH_LABEL_RE, BRANCH_CALL_RE):
    match = pattern.fullmatch(expr)
    if match:
      return PackageRequirement(
          identity=ident,
          url=url,
          kind="branch",
          raw=cleaned,
          branch=match.group("branch"),
      )

  raise ValueError(f"Unsupported SwiftPM requirement for {ident} ({url}): {cleaned!r}")


def parse_package_swift(text: str) -> list[PackageRequirement]:
  """Parse all remote `.package(url: ...)` requirements from a Package.swift file."""
  stripped = strip_swift_comments(text)
  requirements: list[PackageRequirement] = []

  for body in _iter_package_calls(stripped):
    if PATH_ARG_RE.search(body) or ID_ARG_RE.search(body):
      continue
    url_match = URL_ARG_RE.search(body)
    if not url_match:
      continue
    url = url_match.group("url")
    args = _split_top_level_args(body)
    req_args = [
        arg
        for arg in args
        if not re.match(r'^(?:name|url)\s*:', arg)
    ]
    if len(req_args) != 1:
      raise ValueError(
          f"Expected exactly one version/revision requirement for {package_identity(url)} "
          f"({url}), found {req_args!r}"
      )
    requirements.append(_parse_requirement_expr(url, req_args[0]))

  return requirements


def load_resolved_pins(resolved_path: Path) -> dict[str, dict]:
  """Load a SwiftPM Package.resolved file keyed by lowercased package identity."""
  data = json.loads(resolved_path.read_text(encoding="utf-8"))
  pins: dict[str, dict] = {}
  for pin in data.get("pins", []):
    ident = pin["identity"].lower()
    pins[ident] = pin
  return pins


def discover_workspace_manifests(root: Path = ROOT) -> list[Path]:
  """Return all in-repo workspace local package manifests under Packages/*/Package.swift."""
  return sorted(root.glob("Packages/*/Package.swift"))


def discover_subpackage_lockfiles(root: Path = ROOT) -> list[Path]:
  """Return all sub-package Package.resolved files under Packages/*/Package.resolved."""
  return sorted(root.glob("Packages/*/Package.resolved"))


def _display_path(path: Path, root: Path) -> str:
  try:
    return path.relative_to(root).as_posix()
  except ValueError:
    return str(path)


def validate_workspace_lockfile(
    *,
    root: Path = ROOT,
    workspace_resolved: Path | None = None,
    manifests: list[Path] | None = None,
    subpackage_lockfiles: list[Path] | None = None,
) -> list[str]:
  """Validate manifests and sub-package lockfiles against the workspace Package.resolved.

  Returns a list of error strings (empty when all checks pass).
  """
  resolved_path = workspace_resolved or (
      root / "Catbird.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  )
  manifest_paths = manifests if manifests is not None else discover_workspace_manifests(root)
  sub_lockfiles = (
      subpackage_lockfiles
      if subpackage_lockfiles is not None
      else discover_subpackage_lockfiles(root)
  )

  errors: list[str] = []
  if not resolved_path.is_file():
    return [f"::error file={_display_path(resolved_path, root)}::Workspace Package.resolved not found."]

  workspace_pins = load_resolved_pins(resolved_path)
  resolved_rel = _display_path(resolved_path, root)

  for manifest_path in manifest_paths:
    manifest_rel = _display_path(manifest_path, root)
    try:
      requirements = parse_package_swift(manifest_path.read_text(encoding="utf-8"))
    except ValueError as exc:
      errors.append(f"::error file={manifest_rel}::{exc}")
      continue

    for req in requirements:
      pin = workspace_pins.get(req.identity)
      if pin is None:
        errors.append(
            f"::error file={manifest_rel}::Package '{req.identity}' ({req.raw}) is missing from "
            f"{resolved_rel}. {REMEDIATION_HINT}"
        )
        continue

      pin_location = pin.get("location", "")
      if normalize_repo_url(req.url) != normalize_repo_url(pin_location):
        errors.append(
            f"::error file={manifest_rel}::Package '{req.identity}' URL mismatch: manifest declares "
            f"'{req.url}', but {resolved_rel} pins '{pin_location}'. {REMEDIATION_HINT}"
        )
        continue

      ok, pinned_summary = req.satisfies_pin_state(pin.get("state", {}))
      if not ok:
        errors.append(
            f"::error file={manifest_rel}::Package '{req.identity}' requirement ({req.raw}) is not "
            f"satisfied by {resolved_rel} (pinned {pinned_summary}). {REMEDIATION_HINT}"
        )

  for sub_path in sub_lockfiles:
    sub_rel = _display_path(sub_path, root)
    sub_pins = load_resolved_pins(sub_path)
    for ident, sub_pin in sorted(sub_pins.items()):
      ws_pin = workspace_pins.get(ident)
      if ws_pin is None:
        continue
      sub_state = sub_pin.get("state", {})
      ws_state = ws_pin.get("state", {})
      sub_version = sub_state.get("version")
      ws_version = ws_state.get("version")
      sub_rev = sub_state.get("revision")
      ws_rev = ws_state.get("revision")
      sub_loc = sub_pin.get("location", "")
      ws_loc = ws_pin.get("location", "")

      mismatches: list[str] = []
      if sub_version != ws_version:
        mismatches.append(f"version {sub_version!r} != {ws_version!r}")
      if (sub_rev or "").lower() != (ws_rev or "").lower():
        mismatches.append(f"revision {sub_rev!r} != {ws_rev!r}")
      if normalize_repo_url(sub_loc) != normalize_repo_url(ws_loc):
        mismatches.append(f"location {sub_loc!r} != {ws_loc!r}")

      if mismatches:
        detail = ", ".join(mismatches)
        errors.append(
            f"::error file={sub_rel}::Shared pin '{ident}' in {sub_rel} does not match "
            f"{resolved_rel} ({detail}). {REMEDIATION_HINT}"
        )

  return errors


def main(argv: list[str] | None = None) -> int:
  parser = argparse.ArgumentParser(
      description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
  )
  parser.add_argument(
      "--workspace-resolved",
      type=Path,
      default=DEFAULT_WORKSPACE_RESOLVED,
      help="Path to the Xcode workspace Package.resolved lockfile",
  )
  parser.add_argument(
      "--root",
      type=Path,
      default=ROOT,
      help="Repository root directory containing Packages/*",
  )
  args = parser.parse_args(argv)

  manifests = discover_workspace_manifests(args.root)
  sub_lockfiles = discover_subpackage_lockfiles(args.root)
  errors = validate_workspace_lockfile(
      root=args.root,
      workspace_resolved=args.workspace_resolved,
      manifests=manifests,
      subpackage_lockfiles=sub_lockfiles,
  )
  if errors:
    for line in errors:
      print(line)
    return 1

  print(
      f"Validated {len(manifests)} workspace manifest(s) and "
      f"{len(sub_lockfiles)} sub-package lockfile(s) against "
      f"{_display_path(args.workspace_resolved, args.root)}"
  )
  return 0


if __name__ == "__main__":
  sys.exit(main())
