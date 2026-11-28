# Contributing to Void

Thanks for your interest. Bug reports, conformance cases, fixes and ideas
are all welcome. Please read this page first; it keeps reviews short.

By taking part you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).

## Ways to help

- **Report a bug** with the bug-report template: what you typed, what you
  expected, what happened. A failing conformance case (below) is the best
  bug report there is.
- **Report a Vim difference.** If a Vim key behaves differently in Void,
  that's a bug unless the docs say otherwise.
- **Suggest a feature** with the feature-request template. Explain the
  problem it solves before the solution.
- **Send a pull request.** For anything bigger than a small fix, open an
  issue first so we can agree on the approach.

Security problems: don't open an issue; see [SECURITY.md](SECURITY.md).

## Setting up

```bash
git clone https://github.com/cryybash/Void.git
cd Void

# Python build + all tests (needs uv: https://docs.astral.sh/uv/)
uv run --extra dev pytest -q

# Nim build (needs Nim 2.2.x, e.g. `choosenim 2.2.14`)
cd voidcore
nimble install -y --depsOnly
nimble app            # bin/void
nimble test           # unit tests + the conformance suite, two node sizes
```

The Python differential tests compare both builds and are skipped if `nim`
isn't on `PATH`.

## Tests

Every behaviour change needs a test, and every Vim behaviour needs a
conformance case.

| Command | What it runs | Time |
|---------|--------------|------|
| `uv run --extra dev pytest -q` | Everything Python, plus differential and PTY tests of the Nim build | ~2 min |
| `uv run --extra dev pytest -q --ignore=tests/test_smoke_pty.py` | The fast loop | ~1 min |
| `cd voidcore && nimble test` | Nim unit tests + conformance (release, default and tiny node sizes) | ~1 min |
| `cd voidcore && nimble sanitize` | Nim tests under ASan + UBSan | a few min |
| `uv run --extra dev python -m void --headless-test tests/conformance/*.toml` | Conformance through the Python build | seconds |
| `cd voidcore && nimble conformance` | Conformance through the Nim build | seconds |

CI (GitHub Actions) runs all of these on Linux with Python 3.11 and 3.14
and Nim 2.2.14. A pull request needs a green CI.

### Conformance cases

`tests/conformance/*.toml` define Vim behaviour independently of either
build:

```toml
[[case]]
name = "ciw changes the word under the cursor"
before = "foo b|ar baz"      # | marks the cursor
keys = "ciwX<Esc>"           # Vim notation
after = "foo |X baz"
```

Optional fields: `mode` (the mode after the keys), `modified`,
`xfail = "reason"` (a known gap; strict, so it fails once fixed) and
`vim = "reason"` (a Void-only behaviour the Vim oracle skips).

`tests/vim_oracle.py` checks every case against real Vim, and
`tests/vim_casegen.py SPEC.py OUT.toml` generates new cases from Vim's own
behaviour.

### Scratch scripts

Settings read `~` when imported, so a script that imports `void` must set
`os.environ["HOME"] = tempfile.mkdtemp()` first, or it will read your real
config and state.

## Conventions

- **Privacy first.** No telemetry, no network calls Void wasn't asked to
  make. Anything stored about the user goes under `$XDG_STATE_HOME/void/`,
  with `0700` directories and `0600` files, capped, cleaned up, and skipping
  `sensitive_paths`. Features that keep extra copies of user text are opt-in.
  Privacy behaviour gets tests. See [docs/privacy.md](docs/privacy.md).
- **Dependencies.** Python: standard library only at runtime (pytest,
  hypothesis and coverage are dev-only). Nim: the pinned packages in
  `voidcore/voidcore.nimble`; ask before adding one.
- **Layers.** Lower layers never import higher ones (`core` ← `edit` ←
  `modes` ← `ui`/`app` in Python; `voidcore` never imports `voidui`). The
  editor never touches the terminal. See
  [docs/architecture.md](docs/architecture.md).
- **Keep the builds in step.** A behaviour change in one build needs the
  same change in the other, or a note in `docs/g4-parity.md` saying why
  not. The Document semantics must stay identical.
- **Speed.** Don't regress the benchmarks (`bench/`); the idle editor must
  stay at ~0 % CPU.
- **Style.** Python: PEP 8, 4 spaces, docstrings that say *why*. Nim: the
  standard library's style, 2 spaces, `##` doc comments. Plain, precise
  comments; no commented-out code.
- **Docs.** Update `docs/` (keys, configuration) and `CHANGELOG.md` with
  any user-visible change.

## Commits and pull requests

- One logical change per commit. A subject line under ~72 characters in the
  imperative ("Fix dw at the end of a line"), a blank line, then the why.
- Reference the issue (`Fixes #12`).
- Fill in the pull request template: what changed, how it was tested, and
  the privacy impact if any.
- Keep pull requests focused; refactors go in their own pull request.

## License

Void is licensed under the [Apache License 2.0](LICENSE.txt). By
contributing you agree that your contributions are licensed under the same
terms (Apache 2.0, section 5).
