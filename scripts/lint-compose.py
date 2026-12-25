#!/usr/bin/env python3
"""Lint Compose files for hardcoded secrets, leaked identifiers, and bind hygiene.

Defaults to every */docker-compose*.yml under the repository root. Pass explicit
paths to scan those files instead. Diagnostics go to stderr as:

    <file>: <rule>: <detail>

Exit 0 when every scanned file is clean, 1 on any violation.
"""
from __future__ import annotations

import argparse
import ipaddress
import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover - environment setup
    sys.stderr.write("lint-compose: PyYAML is required (python3-yaml)\n")
    sys.exit(1)

ROOT = Path(__file__).resolve().parent.parent

# Beszel's host agent needs the host network to read interface counters.
# qBittorrent uses network_mode: service:gluetun, which is not host mode.
HOST_NETWORK_ALLOWLIST = {
    ("beszel/docker-compose.agent.yml", "beszel-agent"),
}

SECRET_KEY_MARKERS = (
    "PASSWORD",
    "PASSWD",
    "SECRET",
    "TOKEN",
    "API_KEY",
    "APIKEY",
    "PRIVATE_KEY",
    "AUTH_KEY",
    "ACCESS_KEY",
    "WEBHOOK",
)

ALLOWED_DOC_NETS = (
    ipaddress.ip_network(".".join(("192", "0", "2", "0")) + "/24"),
    ipaddress.ip_network(".".join(("198", "51", "100", "0")) + "/24"),
    ipaddress.ip_network(".".join(("203", "0", "113", "0")) + "/24"),
)
PRIVATE_V4_NETS = (
    ipaddress.ip_network(".".join(("10", "0", "0", "0")) + "/8"),
    ipaddress.ip_network(".".join(("172", "16", "0", "0")) + "/12"),
    ipaddress.ip_network(".".join(("192", "168", "0", "0")) + "/16"),
    ipaddress.ip_network(".".join(("100", "64", "0", "0")) + "/10"),
    ipaddress.ip_network(".".join(("169", "254", "0", "0")) + "/16"),
)
LOOPBACK_V4 = ipaddress.ip_address(".".join(("127", "0", "0", "1")))
UNSPEC_V4 = ipaddress.ip_address(".".join(("0", "0", "0", "0")))

TAILSCALE_ULA = ipaddress.ip_network(
    ":".join(("fd7a", "115c", "a1e0", "")) + ":/48"
)
ULA_V6 = ipaddress.ip_network("fc00" + "::/7")
LINK_LOCAL_V6 = ipaddress.ip_network("fe80" + "::/10")

TOKEN_PATTERNS = (
    ("github-token", re.compile(r"gh[pous]_" + r"[A-Za-z0-9_]{8,}")),
    ("github-pat", re.compile("github_" + "pat_" + r"[A-Za-z0-9_]{8,}")),
    ("aws-access-key", re.compile(r"AKIA" + r"[0-9A-Z]{16}")),
    ("tailscale-key", re.compile(r"tskey-" + r"[A-Za-z0-9]")),
    ("pem-private-key", re.compile(r"BEGIN [A-Z0-9 ]*PRIVATE KEY")),
    ("argon2-hash", re.compile(re.escape("$") + "argon2")),
    ("bcrypt-hash", re.compile(re.escape("$") + r"2[aby]" + re.escape("$"))),
    ("slack-token", re.compile(r"xox[baprs]-")),
    ("openai-style-token", re.compile(r"sk-" + r"[A-Za-z0-9]{20,}")),
)

IPV4_RE = re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b")
IPV6_RE = re.compile(
    r"\b(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}\b"
)
MAC_RE = re.compile(r"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b")
EMAIL_RE = re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b")
TS_NET_RE = re.compile(r"\b(?:[A-Za-z0-9-]+\.)+ts\.net\b", re.IGNORECASE)
INTERP_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*")
LAN_OR_TS_BIND_RE = re.compile(r"^\$\{(?:LAN_IP|TS_IP)(?:[:?}].*)?\}$")


class Finding:
    def __init__(self, path: str, rule: str, detail: str) -> None:
        self.path = path
        self.rule = rule
        self.detail = detail

    def format(self) -> str:
        return f"{self.path}: {self.rule}: {self.detail}"


def relpath(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


def is_secret_key(name: str) -> bool:
    upper = name.upper()
    return any(marker in upper for marker in SECRET_KEY_MARKERS)


def find_matching_brace(text: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def interpolations_only(value: str) -> bool:
    i = 0
    n = len(value)
    if n == 0:
        return True
    while i < n:
        if value.startswith("${", i):
            end = find_matching_brace(value, i + 1)
            if end < 0:
                return False
            i = end + 1
            continue
        return False
    return True


def secret_defaults_ok(value: str) -> bool:
    """True when every ${VAR...} default/replacement is empty or nested vars."""
    i = 0
    n = len(value)
    while i < n:
        if not value.startswith("${", i):
            return False
        end = find_matching_brace(value, i + 1)
        if end < 0:
            return False
        inner = value[i + 2 : end]
        name_match = INTERP_NAME_RE.match(inner)
        if not name_match:
            return False
        rest = inner[name_match.end() :]
        if rest == "":
            pass
        elif rest.startswith(":?") or rest.startswith("?"):
            pass
        elif rest.startswith(":-") or rest.startswith(":+"):
            default = rest[2:]
            if default and not (
                interpolations_only(default) and secret_defaults_ok(default)
            ):
                return False
        elif rest.startswith("-") or rest.startswith("+"):
            default = rest[1:]
            if default and not (
                interpolations_only(default) and secret_defaults_ok(default)
            ):
                return False
        else:
            return False
        i = end + 1
    return True


def secret_value_ok(value: object) -> bool:
    if value is None:
        return True
    if isinstance(value, bool):
        return False
    text = str(value).strip()
    if text == "":
        return True
    return interpolations_only(text) and secret_defaults_ok(text)


def parse_env_entry(entry: object) -> tuple[str, object] | None:
    if isinstance(entry, str):
        if "=" in entry:
            key, value = entry.split("=", 1)
            return key, value
        return entry, None
    return None


def allowed_ts_name(name: str) -> bool:
    lowered = name.lower().rstrip(".")
    return lowered == "example.ts.net" or lowered.endswith(".example.ts.net")


def classify_ipv4(raw: str) -> str | None:
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        return None
    if addr.version != 4:
        return None
    if addr == LOOPBACK_V4 or addr == UNSPEC_V4:
        return None
    if any(addr in net for net in ALLOWED_DOC_NETS):
        return None
    if any(addr in net for net in PRIVATE_V4_NETS):
        return f"non-documentation IPv4 {raw}"
    return None


def classify_ipv6(raw: str) -> str | None:
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        return None
    if addr.version != 6:
        return None
    if addr in TAILSCALE_ULA:
        return f"Tailscale IPv6 {raw}"
    if addr in ULA_V6:
        return f"ULA IPv6 {raw}"
    if addr in LINK_LOCAL_V6:
        return f"link-local IPv6 {raw}"
    return None


def interpolation_names(text: str) -> list[str]:
    names = []
    i = 0
    while i < len(text):
        if text.startswith("${", i):
            end = find_matching_brace(text, i + 1)
            if end < 0:
                break
            inner = text[i + 2 : end]
            match = INTERP_NAME_RE.match(inner)
            if match:
                names.append(match.group(0))
            i = end + 1
            continue
        i += 1
    return names


def bind_target_ok(host_ip: str) -> bool:
    value = host_ip.strip().strip("'\"")
    if value == "127.0.0.1":
        return True
    if LAN_OR_TS_BIND_RE.match(value):
        return True
    names = interpolation_names(value)
    return interpolations_only(value) and names and all(
        name in {"LAN_IP", "TS_IP"} for name in names
    )


def check_secrets(path_label: str, data: object, findings: list[Finding]) -> None:
    if not isinstance(data, dict):
        return
    services = data.get("services")
    if not isinstance(services, dict):
        return
    for service_name, spec in services.items():
        if not isinstance(spec, dict):
            continue
        env = spec.get("environment")
        entries: list[tuple[str, object]] = []
        if isinstance(env, dict):
            entries = [(str(k), v) for k, v in env.items()]
        elif isinstance(env, list):
            for item in env:
                parsed = parse_env_entry(item)
                if parsed:
                    entries.append(parsed)
        for key, value in entries:
            if is_secret_key(key) and not secret_value_ok(value):
                findings.append(
                    Finding(
                        path_label,
                        "hardcoded-secret",
                        f"{service_name}.{key} must be empty or a ${{VAR}} reference",
                    )
                )


def check_tokens_and_identifiers(path_label: str, text: str, findings: list[Finding]) -> None:
    for label, pattern in TOKEN_PATTERNS:
        if pattern.search(text):
            findings.append(
                Finding(path_label, "token-signature", f"matched {label} pattern")
            )

    for match in IPV4_RE.finditer(text):
        detail = classify_ipv4(match.group(0))
        if detail:
            findings.append(Finding(path_label, "private-identifier", detail))

    for match in IPV6_RE.finditer(text):
        candidate = match.group(0)
        if candidate.count(":") < 2:
            continue
        detail = classify_ipv6(candidate)
        if detail:
            findings.append(Finding(path_label, "private-identifier", detail))

    for match in MAC_RE.finditer(text):
        findings.append(
            Finding(path_label, "private-identifier", f"MAC address {match.group(0)}")
        )

    for match in EMAIL_RE.finditer(text):
        findings.append(
            Finding(path_label, "private-identifier", f"email address {match.group(0)}")
        )

    for match in TS_NET_RE.finditer(text):
        name = match.group(0)
        if not allowed_ts_name(name):
            findings.append(
                Finding(path_label, "private-identifier", f"tailnet name {name}")
            )


def extract_short_host(entry: str) -> str | None:
    """Return the host IP field of a short-syntax ports entry, if present."""
    text = entry.strip().strip("'\"")
    if "/" in text:
        # Protocol suffix is on the container port, not the host.
        slash = text.rfind("/")
        if slash > text.rfind(":"):
            text = text[:slash]
    # Walk interpolations so colons inside ${VAR:?msg} are ignored.
    fields = []
    current = []
    i = 0
    while i < len(text):
        if text.startswith("${", i):
            end = find_matching_brace(text, i + 1)
            if end < 0:
                current.append(text[i])
                i += 1
                continue
            current.append(text[i : end + 1])
            i = end + 1
            continue
        if text[i] == ":":
            fields.append("".join(current))
            current = []
            i += 1
            continue
        current.append(text[i])
        i += 1
    fields.append("".join(current))
    if len(fields) >= 3:
        return fields[0]
    return None


def check_ports(path_label: str, data: object, findings: list[Finding]) -> None:
    if not isinstance(data, dict):
        return
    services = data.get("services")
    if not isinstance(services, dict):
        return
    for service_name, spec in services.items():
        if not isinstance(spec, dict):
            continue
        ports = spec.get("ports")
        if not ports:
            continue
        if not isinstance(ports, list):
            findings.append(
                Finding(
                    path_label,
                    "port-binding",
                    f"{service_name} ports must be a list",
                )
            )
            continue
        for entry in ports:
            host_ip = None
            rendered = entry
            if isinstance(entry, dict):
                rendered = entry
                raw_ip = entry.get("host_ip")
                host_ip = None if raw_ip is None else str(raw_ip)
            elif isinstance(entry, (str, int)):
                rendered = str(entry)
                host_ip = extract_short_host(str(entry))
            else:
                findings.append(
                    Finding(
                        path_label,
                        "port-binding",
                        f"{service_name} has an unrecognized ports entry",
                    )
                )
                continue
            if host_ip is None or not bind_target_ok(host_ip):
                findings.append(
                    Finding(
                        path_label,
                        "port-binding",
                        f"{service_name} publishes {rendered!s} without "
                        "127.0.0.1, ${LAN_IP...}, or ${TS_IP...}",
                    )
                )


def truthy(value: object) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.strip().lower() in {"true", "yes", "1"}
    return False


def check_container_hygiene(
    path: Path, path_label: str, data: object, findings: list[Finding]
) -> None:
    if not isinstance(data, dict):
        return
    services = data.get("services")
    if not isinstance(services, dict):
        return
    rel = relpath(path)
    for service_name, spec in services.items():
        if not isinstance(spec, dict):
            continue
        if truthy(spec.get("privileged")):
            findings.append(
                Finding(
                    path_label,
                    "container-hygiene",
                    f"{service_name} sets privileged: true",
                )
            )
        network_mode = spec.get("network_mode")
        if isinstance(network_mode, str) and network_mode.strip().lower() == "host":
            if (rel, str(service_name)) not in HOST_NETWORK_ALLOWLIST:
                findings.append(
                    Finding(
                        path_label,
                        "container-hygiene",
                        f"{service_name} uses network_mode: host",
                    )
                )
        if "restart" not in spec or spec.get("restart") in (None, ""):
            findings.append(
                Finding(
                    path_label,
                    "container-hygiene",
                    f"{service_name} is missing a restart: policy",
                )
            )


def lint_file(path: Path) -> list[Finding]:
    findings: list[Finding] = []
    path_label = relpath(path)
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as exc:
        return [Finding(path_label, "read-error", str(exc))]

    check_tokens_and_identifiers(path_label, text, findings)

    try:
        data = yaml.safe_load(text)
    except yaml.YAMLError as exc:
        findings.append(Finding(path_label, "yaml-error", str(exc).splitlines()[0]))
        return findings

    if data is None:
        findings.append(Finding(path_label, "yaml-error", "empty compose file"))
        return findings

    check_secrets(path_label, data, findings)
    check_ports(path_label, data, findings)
    check_container_hygiene(path, path_label, data, findings)
    return findings


def default_files() -> list[Path]:
    return sorted(ROOT.glob("*/docker-compose*.yml"))


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Lint Compose files for secrets, identifiers, and bind hygiene."
    )
    parser.add_argument(
        "paths",
        nargs="*",
        help="Compose files to scan (default: */docker-compose*.yml)",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    if args.paths:
        files = [Path(p) for p in args.paths]
    else:
        files = default_files()
        if not files:
            sys.stderr.write("lint-compose: no compose files found\n")
            return 1

    findings: list[Finding] = []
    missing = False
    for path in files:
        if not path.is_file():
            sys.stderr.write(f"{path}: read-error: file not found\n")
            missing = True
            continue
        findings.extend(lint_file(path))

    for finding in findings:
        sys.stderr.write(finding.format() + "\n")

    if findings or missing:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
