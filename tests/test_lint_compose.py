#!/usr/bin/env python3
"""Unit tests for scripts/lint-compose.py.

Fixture strings are assembled at runtime so scripts/check-scrub.sh does not
treat this file as a leak of addresses, tokens, or mail addresses.
"""
from __future__ import annotations

import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LINTER = ROOT / "scripts" / "lint-compose.py"


def dotted(*octets: int) -> str:
    return ".".join(str(part) for part in octets)


def tailscale_ipv6() -> str:
    return ":".join(("fd7a", "115c", "a1e0", "", "1"))


def fake_github_token() -> str:
    return "gh" + "p_" + ("A" * 24)


def compose_doc(
    *,
    environment: str = "",
    ports: str = "",
    extra: str = "",
    restart: str | None = "unless-stopped",
    comment: str = "",
) -> str:
    lines = ["services:", "  app:", "    image: example"]
    if restart is not None:
        lines.append(f"    restart: {restart}")
    if extra:
        lines.extend(extra.splitlines())
    if environment:
        lines.append("    environment:")
        lines.extend(environment.splitlines())
    if ports:
        lines.append("    ports:")
        lines.extend(ports.splitlines())
    body = "\n".join(lines) + "\n"
    if comment:
        return f"# {comment}\n{body}"
    return body


class LintComposeTests(unittest.TestCase):
    def run_linter(self, *paths: Path) -> subprocess.CompletedProcess[str]:
        cmd = [str(LINTER), *[str(path) for path in paths]]
        return subprocess.run(
            cmd,
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )

    def lint_text(self, text: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "docker-compose.yml"
            path.write_text(text, encoding="utf-8")
            return self.run_linter(path)

    def assert_fails(self, text: str, rule: str) -> str:
        result = self.lint_text(text)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(f": {rule}:", result.stderr)
        return result.stderr

    def test_repo_compose_files_pass(self) -> None:
        files = sorted(ROOT.glob("*/docker-compose*.yml"))
        self.assertTrue(files, "expected compose files in the repository")
        result = self.run_linter()
        self.assertEqual(result.returncode, 0, result.stderr)
        explicit = self.run_linter(*files)
        self.assertEqual(explicit.returncode, 0, explicit.stderr)

    def test_private_ipv4_rfc1918_and_cgnat(self) -> None:
        for addr in (dotted(192, 168, 1, 50), dotted(100, 80, 1, 2), dotted(10, 0, 0, 5)):
            with self.subTest(addr=addr):
                self.assert_fails(
                    compose_doc(comment=f"peer {addr}"),
                    "private-identifier",
                )

    def test_tailscale_ipv6(self) -> None:
        self.assert_fails(
            compose_doc(comment=f"peer {tailscale_ipv6()}"),
            "private-identifier",
        )

    def test_hardcoded_db_password(self) -> None:
        self.assert_fails(
            compose_doc(environment="      DB_PASSWORD: not-a-var"),
            "hardcoded-secret",
        )

    def test_secret_literal_default(self) -> None:
        defaulted = "${DB_PASSWORD:-" + "hardcoded}"
        self.assert_fails(
            compose_doc(environment=f"      DB_PASSWORD: {defaulted}"),
            "hardcoded-secret",
        )

    def test_list_syntax_hardcoded_secret(self) -> None:
        self.assert_fails(
            compose_doc(environment="      - DB_PASSWORD=not-a-var"),
            "hardcoded-secret",
        )

    def test_empty_and_var_secrets_pass(self) -> None:
        text = compose_doc(
            environment="\n".join(
                (
                    "      DB_PASSWORD: ${DB_PASSWORD}",
                    "      API_TOKEN: ${API_TOKEN:-}",
                    "      ADMIN_TOKEN: ${ADMIN_TOKEN:?set ADMIN_TOKEN}",
                    "      WEBHOOK_SECRET:",
                )
            )
        )
        result = self.lint_text(text)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_fake_token_pattern(self) -> None:
        self.assert_fails(
            compose_doc(comment=f"token {fake_github_token()}"),
            "token-signature",
        )

    def test_unpinned_port(self) -> None:
        self.assert_fails(
            compose_doc(ports='      - "8080:80"'),
            "port-binding",
        )

    def test_all_interfaces_port(self) -> None:
        bind = dotted(0, 0, 0, 0)
        self.assert_fails(
            compose_doc(ports=f'      - "{bind}:8080:80"'),
            "port-binding",
        )

    def test_localhost_and_var_ports_pass(self) -> None:
        text = compose_doc(
            ports="\n".join(
                (
                    '      - "127.0.0.1:8080:80"',
                    '      - "${LAN_IP:?set LAN_IP}:53:53/udp"',
                    '      - "${TS_IP}:443:443"',
                )
            )
        )
        result = self.lint_text(text)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_unspecified_address_allowed_outside_ports(self) -> None:
        text = compose_doc(
            environment=f"      ROCKET_ADDRESS: {dotted(0, 0, 0, 0)}",
            ports='      - "127.0.0.1:8222:80"',
        )
        result = self.lint_text(text)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_privileged(self) -> None:
        self.assert_fails(
            compose_doc(extra="    privileged: true"),
            "container-hygiene",
        )

    def test_missing_restart(self) -> None:
        self.assert_fails(
            compose_doc(restart=None),
            "container-hygiene",
        )

    def test_host_network_rejected_outside_allowlist(self) -> None:
        self.assert_fails(
            compose_doc(extra="    network_mode: host"),
            "container-hygiene",
        )

    def test_documentation_addresses_pass(self) -> None:
        text = compose_doc(
            comment="see " + dotted(192, 0, 2, 10) + " and homelab.example.ts.net"
        )
        result = self.lint_text(text)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
