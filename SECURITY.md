# Security policy

## Supported versions

Void is pre-1.0. Security fixes go into the latest code on `main` and the
next release; older releases are not patched.

| Version | Supported |
|---------|-----------|
| `main` (Nim build 0.4.0-dev, Python build 0.3.x) | Yes |
| Older tags | No |

## Reporting a vulnerability

**Please don't open a public issue for a security problem.**

Report it privately through GitHub:
**Security → Report a vulnerability** on
[the repository](https://github.com/cryybash/Void/security/advisories/new).

Please include:

- what an attacker can do, and what they need (a crafted file, a config
  value, a malicious program in the agent panel...);
- steps to reproduce, ideally a minimal file or key sequence;
- the build (`void --version`), your OS and terminal.

You can expect an acknowledgement within a week, and we'll keep you
updated until it's fixed. With your permission you'll be credited in the
release notes.

## Scope

Things we especially want to hear about:

- Opening, recovering or saving a file that corrupts data, executes code,
  or writes outside the intended path.
- Terminal escape sequences in file contents or in a pane's output that
  reach your real terminal and do something there.
- Anything Void stores (crash journal, undo history, recent files) that is
  readable by other users, kept longer than documented, or written for a
  file matching `sensitive_paths`.
- Buffer text reaching the agent, the clipboard or any process against the
  rules in [docs/privacy.md](docs/privacy.md), e.g. a non-local model seeing
  text with `allow_remote` off.
- Any network connection Void makes on its own.

Out of scope: what a program you start yourself in the shell pane or the
agent panel does (it runs with your permissions, as in any terminal), and
problems that need an attacker to already control your account or your
`config.toml`.
