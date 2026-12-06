# CI and Pages

The project runs on **GitHub Actions**. Docs and test reports are published to GitHub Pages (see below).

## GitHub Actions

| Workflow | When | Does |
|---|---|---|
| `ci.yml` | PRs, and pushes to `main` and `iteration/**` | Validation only, never publishes. See jobs below. |
| `pages.yml` | push to `main`, or manual run | Builds the docs and the mocked-test and coverage reports, deploys to **GitHub Pages**. See [GitHub Pages](#github-pages). |
| `release.yml` | push to `main`, or manual run | `make check`, then semantic-release: version, `CHANGELOG.md`, mod bundle, GitHub Release. See [Releasing](releasing.md). |

`ci.yml` has read-only permissions and one run per ref (a newer push cancels the older run).

| Job | Does |
|---|---|
| `checks` | `scripts/install-tools.sh` (Lua 5.2, busted, luacheck, luacov), `make check`, `make coverage`, builds a dev bundle (`0.0.0-ci`) and inspects it with `.github/scripts/verify-release-zip.py`. Uploads the `reports` artifact (`lua-junit.xml`, `tools-junit.xml`, `coverage/`) and the `dev-bundle` artifact (14 days). |
| `release-config` | `npm ci` and `npm run verify:bump`: checks the version-bump rules in `release.config.cjs`. |
| `docs` | `mkdocs build --strict` (catches broken links and nav errors); never publishes. |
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

## GitHub Pages

`pages.yml` publishes the site on every push to `main` and on manual runs (`workflow_dispatch`). It
uses concurrency group `pages` and permissions `contents: read`, `pages: write`, `id-token: write`.

1. **Install and test:** `scripts/install-tools.sh`, then `make check || true` and `make coverage || true`.
   The `|| true` lets the site publish even when tests fail, so failures are visible. Release gating
   stays in `release.yml` and `ci.yml`.
2. **Build:** `mkdocs build --strict -d public` with `SITE_URL` from `actions/configure-pages` and
   `REPO_URL` from the workflow context.
3. **Reports:** `build/reports/tests` and `build/reports/coverage` are copied to `public/reports/`, and
   `tools/reports/junit_to_html.py` renders the JUnit XML into `reports/tests/index.html`. The page is
   labelled **mocked unit tests (no TTS runtime)**; in-game results only appear in checkpoint pages.
4. **Deploy:** `upload-pages-artifact`, then `deploy-pages` in the `github-pages` environment.

**One-time owner setup (done):** Settings, Pages, Source: **GitHub Actions**.

**Local preview:**

```sh
pip install -r docs/requirements.txt
mkdocs serve                     # live preview at http://127.0.0.1:8000/
NO_MKDOCS_2_WARNING=1 mkdocs build --strict -d public   # what CI runs
```

Add a page by creating the Markdown file under `docs/` and adding one line to `nav` in `mkdocs.yml`.
Links to files outside `docs/` must be absolute GitHub URLs, or the strict build fails.

The site must not contain secrets, saves, rulebook text, Workshop assets or proprietary images.

!!! note "Not yet verified on GitHub"
    The first Pages deploy run and the live URL are not recorded yet. The build steps were run locally
    only.
