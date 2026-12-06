# CI and Pages

The project runs on **GitHub Actions**. GitHub Pages for the docs and reports arrives with issue #34
and will extend this page.

## GitHub Actions

| Workflow | When | Does |
|---|---|---|
| `ci.yml` | PRs, and pushes to `main` and `iteration/**` | Validation only, never publishes. See jobs below. |
| `release.yml` | push to `main`, or manual run | `make check`, then semantic-release: version, `CHANGELOG.md`, mod bundle, GitHub Release. See [Releasing](releasing.md). |

`ci.yml` has read-only permissions and one run per ref (a newer push cancels the older run).

| Job | Does |
|---|---|
| `checks` | `scripts/install-tools.sh` (Lua 5.2, busted, luacheck, luacov), `make check`, `make coverage`, builds a dev bundle (`0.0.0-ci`) and inspects it with `.github/scripts/verify-release-zip.py`. Uploads the `reports` artifact (`lua-junit.xml`, `tools-junit.xml`, `coverage/`) and the `dev-bundle` artifact (14 days). |
| `release-config` | `npm ci` and `npm run verify:bump`: checks the version-bump rules in `release.config.cjs`. |
| `docs` | `mkdocs build --strict`, only when `mkdocs.yml` exists (added by #34); otherwise a notice and no-op. |
| `pr-title` | PR title must be a Conventional Commit (`feat: ...`, `fix(scope): ...`), because squash merges use it as the release commit message. |

## Run the same steps locally

```sh
scripts/install-tools.sh     # once, Debian/Ubuntu
make check && make coverage
scripts/build-release.sh 0.0.0-ci dev && python3 .github/scripts/verify-release-zip.py dist 0.0.0-ci
npm ci && npm run verify:bump
```

!!! note "Untested on a runner"
    The workflows were validated for YAML syntax and their commands were run locally, but they have
    not yet run on GitHub-hosted runners. `scripts/install-tools.sh` in particular has not been run
    on a fresh `ubuntu-latest` image.
