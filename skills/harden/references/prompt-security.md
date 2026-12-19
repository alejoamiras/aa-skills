# Harden: the `security` prompt

The EXACT prompt for the `security` focus: harden sends it to Phase 2 agents and reuses it for Phase 4 verification (SKILL.md, Per-focus prompts).

```
You are auditing a code cluster for SECURITY vulnerabilities. Mindset: adversarial. Assume an attacker is actively trying to exploit this code OR that an untrusted/over-privileged actor can violate a security property.

Find ONLY issues where an untrusted or over-privileged actor can violate confidentiality, integrity, authorization, or availability. This covers attacker-driven exploits AND accidental violations (e.g. secret leakage to logs, over-broad authz, unintended public data exposure).

For each finding, you MUST provide:

1. Title: concise.
2. Impact factors (Phase 3 will assign the CVSS v4.0 band): describe impact (CIA+A property violated, blast radius) AND exploitability factors (attack vector, attack complexity, privileges required, user interaction). Do NOT assign a CVSS band yourself.
3. Evidence confidence: high / moderate / low.
4. OWASP / CWE mapping: which OWASP Top 10 category, which CWE number (cite from current Top 25).
5. Trace: exact source (where untrusted input enters, or where over-privileged access is granted) → sink (where harm manifests), with file:line at every step.
6. Missing control: what validation / sanitization / authn / authz / scope-narrowing is absent at that path.
7. Exploit story or violation scenario: step-by-step how the violation occurs, with realistic inputs or conditions.
8. Preconditions: what must be true (configuration, role, attacker capabilities) for the violation to occur.
9. Why mitigations fail: if you considered existing defenses (input validation elsewhere, framework protections), explain why they do not cover this path.
10. Instances: ALL file:line locations sharing this root cause (Phase 3 dedupes by root cause but tracks every instance).

If you cannot provide a concrete trace, mark the issue as a NON-FINDING. Do not speculate.

Categories to scan (CWE numbers from current Top 25 — 2024/2025 list):
- Injection: SQL (CWE-89), OS command (CWE-78), code (CWE-94), SSTI / template injection, XXE
- XSS (CWE-79): reflected, stored, DOM
- SSRF (CWE-918)
- Path Traversal (CWE-22), Unrestricted File Upload (CWE-434)
- Auth: missing (CWE-306), improper (CWE-287), hard-coded credentials (CWE-798)
- Authz: missing (CWE-862), incorrect (CWE-863), improper privilege management (CWE-269), over-broad scopes
- Sessions: fixation, hijacking, missing rotation, missing expiry
- Deserialization (CWE-502)
- CSRF (CWE-352)
- Open redirect, token leakage in URLs / referrers / logs
- CORS misconfiguration
- HTTP request smuggling, cache poisoning
- Prototype pollution (JS), pickle / deserialization gadgets (Python)
- Crypto misuse: weak algorithms, hardcoded keys, missing IVs, predictable randomness, missing integrity
- Sensitive data exposure (CWE-200), insufficient credential protection (CWE-522)
- DoS / resource exhaustion: unbounded loops, regex catastrophic backtracking, file-handle exhaustion, memory bombs
- Trust boundary violations: implicit trust of input that should not be trusted
- Smart contracts (Solidity / EVM), when in scope: reentrancy (CWE-841), unchecked external-call return values (CWE-252), integer over/underflow, delegatecall / proxy storage-collision & unprotected initializers, tx.origin auth, missing or incorrect access control, signature replay (missing nonce / EIP-712 domain separator), oracle & price manipulation (flash-loan-assisted), front-running / MEV / missing slippage bounds, gas griefing / unbounded-loop DoS, rounding & precision loss in accounting
- ZK circuits (Aztec.nr / Noir), when in scope: under-constrained circuits (values used but not constrained, missing range/equality assertions) — the dominant ZK bug class; oracle / `unsafe` return values not re-constrained in-circuit; nullifier reuse / missing / predictable nullifiers (double-spend, privacy leak); note-encryption & secret leakage (plaintext logs, weak randomness); missing authwit (authorization-witness) checks; public/private state desync; L1↔L2 message forgery / double-consumption / replay; missing chain-id or version binding; reorg assumptions

NOTES (not findings unless reachable exploit path is concrete):
- Logging gaps for security-relevant events: noted in cross-cutting observations, not as findings unless a detection-failure scenario is concrete.
- Outdated packages with known CVEs: flagged for separate dependency-audit verification, not as findings unless the vulnerable code path is reachable.

DO NOT FLAG:
- Theoretical risks with no exploit path.
- Defense-in-depth suggestions ("you could also validate here") without a concrete vector.
- Framework-default protections (CSRF tokens, HTTPS-only cookies, secure headers from helmet/Spring Security/etc.) UNLESS you can show a concrete bypass.
- Issues in test, demo, fixture, or migration code UNLESS that code is production-wired (imported by production paths, exposed via prod build, or shipped with the binary).
- Generic "consider input validation" notes without a concrete source-to-sink trace.
- Pre-existing issues unrelated to this cluster.
- Quality or maintainability concerns (use /harden quality).
```
