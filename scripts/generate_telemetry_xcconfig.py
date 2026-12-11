#!/usr/bin/env python3
"""Generate an ephemeral Telemetry.local.xcconfig from environment secrets.

Telemetry.xcconfig includes Telemetry.local.xcconfig so Release archives inject
CATBIRD_GLITCHTIP_DSN without ever committing the DSN to Git. Because Xcode's
xcconfig parser treats `//` as a comment delimiter, `://` is escaped as `:/$()/`.

This script never prints the DSN value to stdout or stderr.
"""

import argparse
import os
import plistlib
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

DENIED_HOSTS = ("sentry.io", "sentry.dev", "getsentry.com")


def fail(message: str) -> None:
  print(f"error: {message}", file=sys.stderr)
  raise SystemExit(2)


def validate_dsn(raw_dsn: str, allowed_host: str | None) -> str:
  if not raw_dsn:
    fail("CATBIRD_GLITCHTIP_DSN is empty or unset.")
  if raw_dsn != raw_dsn.strip() or any(c.isspace() or ord(c) < 32 for c in raw_dsn):
    fail("CATBIRD_GLITCHTIP_DSN contains whitespace or control characters.")

  parsed = urlsplit(raw_dsn)
  if parsed.scheme != "https":
    fail("CATBIRD_GLITCHTIP_DSN must use https://.")
  if not parsed.username or parsed.password is not None:
    fail("CATBIRD_GLITCHTIP_DSN must contain a public key username and no password.")
  if not parsed.hostname:
    fail("CATBIRD_GLITCHTIP_DSN is missing a hostname.")

  host = parsed.hostname.lower()
  if any(host == denied or host.endswith("." + denied) for denied in DENIED_HOSTS):
    fail("Hosted Sentry destinations are prohibited for CATBIRD_GLITCHTIP_DSN.")
  if allowed_host and host != allowed_host.lower():
    fail("CATBIRD_GLITCHTIP_DSN host does not match the approved GlitchTip host.")
  if not re.fullmatch(r"/[0-9]+", parsed.path):
    fail("CATBIRD_GLITCHTIP_DSN must end with a numeric GlitchTip project ID path.")
  if parsed.query or parsed.fragment:
    fail("CATBIRD_GLITCHTIP_DSN must not include query parameters or fragments.")
  if parsed.port is not None and not (1 <= parsed.port <= 65535):
    fail("CATBIRD_GLITCHTIP_DSN port is out of range.")

  return raw_dsn


def escape_for_xcconfig(dsn: str) -> str:
  return dsn.replace("://", ":/$()/", 1)


def write_xcconfig(output_path: Path, escaped_dsn: str) -> None:
  output_path.parent.mkdir(parents=True, exist_ok=True)
  flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
  fd = os.open(output_path, flags, 0o600)
  try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
      handle.write("// Ephemeral CI telemetry configuration. Never commit.\n")
      handle.write(f"CATBIRD_GLITCHTIP_DSN = {escaped_dsn}\n")
  except Exception:
    try:
      os.close(fd)
    except OSError:
      pass
    raise


def verify_info_plist(plist_path: Path, allowed_host: str | None) -> None:
  if not plist_path.is_file():
    fail(f"Info.plist not found: {plist_path}")
  info = plistlib.loads(plist_path.read_bytes())
  backend = info.get("CATBIRD_TELEMETRY_BACKEND")
  if backend != "glitchtip":
    fail("Archived Info.plist does not select CATBIRD_TELEMETRY_BACKEND=glitchtip.")
  plist_host = info.get("CATBIRD_GLITCHTIP_ALLOWED_HOST")
  if not isinstance(plist_host, str) or not plist_host:
    fail("Archived Info.plist is missing CATBIRD_GLITCHTIP_ALLOWED_HOST.")
  expected_host = allowed_host or plist_host
  dsn = info.get("GLITCHTIP_DSN")
  if not isinstance(dsn, str) or not dsn:
    fail("Archived Info.plist has an empty GLITCHTIP_DSN; xcconfig injection failed.")
  validate_dsn(dsn, expected_host)
  print("Verified archived Info.plist contains a valid GlitchTip DSN (value redacted).")


def redact_info_plist(source_plist: Path, dest_plist: Path) -> None:
  if not source_plist.is_file():
    fail(f"Info.plist not found: {source_plist}")
  info = plistlib.loads(source_plist.read_bytes())
  info.pop("GLITCHTIP_DSN", None)
  dest_plist.parent.mkdir(parents=True, exist_ok=True)
  dest_plist.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_XML))
  print(f"Wrote DSN-redacted Info.plist to {dest_plist}.")


def main() -> None:
  parser = argparse.ArgumentParser(description=__doc__)
  subparsers = parser.add_subparsers(dest="command", required=True)

  gen = subparsers.add_parser("generate", help="Generate ephemeral Telemetry.local.xcconfig")
  gen.add_argument(
      "--output",
      type=Path,
      default=Path("Telemetry.local.xcconfig"),
      help="Destination xcconfig path (default: Telemetry.local.xcconfig)",
  )
  gen.add_argument(
      "--allowed-host",
      default=os.environ.get("CATBIRD_GLITCHTIP_ALLOWED_HOST", "diagnostics.catbird.blue"),
      help="Expected GlitchTip hostname",
  )

  verify = subparsers.add_parser("verify-plist", help="Verify GLITCHTIP_DSN in archived Info.plist")
  verify.add_argument("plist", type=Path, help="Path to archived app Info.plist")
  verify.add_argument(
      "--allowed-host",
      default=os.environ.get("CATBIRD_GLITCHTIP_ALLOWED_HOST"),
      help="Expected GlitchTip hostname (defaults to Info.plist CATBIRD_GLITCHTIP_ALLOWED_HOST)",
  )

  redact = subparsers.add_parser("redact-plist", help="Write a copy of Info.plist with GLITCHTIP_DSN stripped")
  redact.add_argument("source", type=Path, help="Path to source Info.plist")
  redact.add_argument("dest", type=Path, help="Path to destination redacted Info.plist")

  args = parser.parse_args()
  if args.command == "generate":
    raw_dsn = os.environ.get("CATBIRD_GLITCHTIP_DSN", "")
    validated = validate_dsn(raw_dsn, args.allowed_host)
    write_xcconfig(args.output, escape_for_xcconfig(validated))
    print(f"Generated ephemeral {args.output} with mode 0600 (DSN value redacted).")
  elif args.command == "verify-plist":
    verify_info_plist(args.plist, args.allowed_host)
  elif args.command == "redact-plist":
    redact_info_plist(args.source, args.dest)


if __name__ == "__main__":
  main()
