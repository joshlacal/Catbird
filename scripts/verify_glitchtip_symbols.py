#!/usr/bin/env python3
"""Verify uploaded dSYM UUID and architecture readiness via the GlitchTip API.

Queries GlitchTip's debug-files endpoint and exits 0 only when every expected
(uuid, arch) pair from dwarfdump is confirmed present and assembled on the
server. Never prints auth tokens, DSNs, or raw sensitive response bodies.
"""

import argparse
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

UUID_LINE_RE = re.compile(r"UUID:\s*([0-9A-Fa-f-]+)\s*\(([^)]+)\)")
HEX32_RE = re.compile(r"^[0-9a-f]{32}$")
UUID_PREFIX_RE = re.compile(
    r"^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?:-[0-9a-f]+)?$"
)
LINK_NEXT_RE = re.compile(r'<([^>]+)>;\s*rel="next"(?:;\s*results="([^"]+)")?')


def fail(message: str, code: int = 1) -> None:
  print(f"error: {message}", file=sys.stderr)
  raise SystemExit(code)


def normalize_uuid(value: str) -> str | None:
  if not isinstance(value, str):
    return None
  cleaned = value.strip().lower()
  match = UUID_PREFIX_RE.fullmatch(cleaned)
  if match:
    return match.group(1)
  if HEX32_RE.fullmatch(cleaned):
    return f"{cleaned[0:8]}-{cleaned[8:12]}-{cleaned[12:16]}-{cleaned[16:20]}-{cleaned[20:32]}"
  return None


def parse_dwarfdump_identities(text: str) -> set[tuple[str, str]]:
  identities: set[tuple[str, str]] = set()
  for raw_uuid, arch in UUID_LINE_RE.findall(text):
    normalized = normalize_uuid(raw_uuid)
    if normalized and arch.strip():
      identities.add((normalized, arch.strip().lower()))
  return identities


def extract_server_identities(items: list[dict]) -> dict[tuple[str, str], dict]:
  found: dict[tuple[str, str], dict] = {}
  for item in items:
    if not isinstance(item, dict):
      continue
    raw_id = item.get("debugId") or item.get("uuid") or ""
    normalized = normalize_uuid(raw_id)
    arch = (item.get("cpuName") or item.get("arch") or "").strip().lower()
    if not normalized or not arch:
      continue
    found[(normalized, arch)] = {
        "uuid": normalized,
        "arch": arch,
        "objectName": item.get("objectName") or "",
        "symbolType": item.get("symbolType") or "",
    }
  return found


def next_link_from_header(link_header: str | None) -> str | None:
  if not link_header:
    return None
  for part in link_header.split(","):
    match = LINK_NEXT_RE.search(part)
    if match:
      url, results_flag = match.group(1), match.group(2)
      if results_flag is None or results_flag.lower() == "true":
        return url
  return None


def fetch_project_dsyms(
    base_url: str,
    org: str,
    project: str,
    token: str,
    timeout: float,
    max_pages: int = 20,
) -> list[dict]:
  base_origin = urllib.parse.urlsplit(base_url)
  endpoint = (
      f"{base_url.rstrip('/')}/api/0/projects/"
      f"{urllib.parse.quote(org, safe='')}/{urllib.parse.quote(project, safe='')}/files/dsyms/"
  )
  url: str | None = endpoint
  all_items: list[dict] = []
  pages = 0

  while url and pages < max_pages:
    pages += 1
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme != base_origin.scheme or parsed.netloc != base_origin.netloc:
      fail("Refusing pagination redirect to a different origin.")
    request = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/json",
            "User-Agent": "catbird-ci-symbol-verifier/1.0",
        },
        method="GET",
    )
    try:
      with urllib.request.urlopen(request, timeout=timeout) as response:
        status = getattr(response, "status", 200)
        if status != 200:
          fail(f"GlitchTip API returned unexpected HTTP status {status}.")
        payload = json.loads(response.read().decode("utf-8"))
        if not isinstance(payload, list):
          fail("GlitchTip API returned an unexpected payload format (expected JSON array).")
        all_items.extend(payload)
        url = next_link_from_header(response.headers.get("Link"))
    except urllib.error.HTTPError as exc:
      fail(f"GlitchTip API verification request failed with HTTP {exc.code}.")
    except urllib.error.URLError as exc:
      fail(f"GlitchTip API verification request failed: {exc.reason}.")
    except json.JSONDecodeError:
      fail("GlitchTip API returned invalid JSON.")

  return all_items


def verify_identities(
    expected: set[tuple[str, str]],
    base_url: str,
    org: str,
    project: str,
    token: str,
    attempts: int,
    interval: float,
    timeout: float,
) -> dict[tuple[str, str], dict]:
  last_missing = expected
  for attempt in range(1, attempts + 1):
    items = fetch_project_dsyms(base_url, org, project, token, timeout=timeout)
    server_map = extract_server_identities(items)
    missing = expected - set(server_map.keys())
    if not missing:
      return {key: server_map[key] for key in sorted(expected)}
    last_missing = missing
    if attempt < attempts:
      print(
          f"Attempt {attempt}/{attempts}: waiting for {len(missing)} dSYM identity(ies) "
          f"to assemble on GlitchTip..."
      )
      time.sleep(interval)

  missing_desc = ", ".join(f"{u} ({a})" for u, a in sorted(last_missing))
  fail(
      f"GlitchTip server verification failed after {attempts} attempt(s); "
      f"missing assembled debug symbols: {missing_desc}"
  )
  return {}


def main() -> None:
  parser = argparse.ArgumentParser(description=__doc__)
  parser.add_argument(
      "--dwarfdump-file",
      type=Path,
      required=True,
      help="File containing `xcrun dwarfdump --uuid` output for the uploaded dSYM",
  )
  parser.add_argument(
      "--attempts",
      type=int,
      default=6,
      help="Maximum polling attempts while waiting for GlitchTip assembly (default: 6)",
  )
  parser.add_argument(
      "--interval",
      type=float,
      default=5.0,
      help="Seconds between polling attempts (default: 5.0)",
  )
  parser.add_argument(
      "--timeout",
      type=float,
      default=30.0,
      help="Per-request HTTP timeout in seconds (default: 30.0)",
  )
  parser.add_argument(
      "--report",
      type=Path,
      help="Optional path to write a sanitized JSON verification report",
  )
  args = parser.parse_args()

  base_url = os.environ.get("SENTRY_URL", "").strip()
  org = os.environ.get("SENTRY_ORG", "").strip()
  project = os.environ.get("SENTRY_PROJECT", "").strip()
  token = os.environ.get("SENTRY_AUTH_TOKEN", "")

  if not base_url or not org or not project or not token:
    fail("SENTRY_URL, SENTRY_ORG, SENTRY_PROJECT, and SENTRY_AUTH_TOKEN must be set.")
  if not re.fullmatch(r"[0-9a-f]{64}", token):
    fail("Only an approved opaque GlitchTip API token is accepted.")
  for slug in (org, project):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", slug):
      fail("Invalid organization/project slug.")

  if not args.dwarfdump_file.is_file():
    fail(f"dwarfdump output file not found: {args.dwarfdump_file}")
  expected = parse_dwarfdump_identities(args.dwarfdump_file.read_text(encoding="utf-8"))
  if not expected:
    fail("No UUID/architecture entries found in dwarfdump output.")

  verified = verify_identities(
      expected=expected,
      base_url=base_url,
      org=org,
      project=project,
      token=token,
      attempts=max(1, args.attempts),
      interval=max(0.0, args.interval),
      timeout=max(1.0, args.timeout),
  )

  summary = {
      "verified": True,
      "organization": org,
      "project": project,
      "identities": [verified[key] for key in sorted(verified)],
  }
  if args.report:
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8")

  verified_desc = ", ".join(f"{u} ({a})" for u, a in sorted(verified))
  print(f"Verified assembled GlitchTip debug symbols: {verified_desc}")


if __name__ == "__main__":
  main()
