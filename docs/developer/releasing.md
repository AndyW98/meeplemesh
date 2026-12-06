# Releasing

Releases are automatic and only ever publish to **GitHub Releases**. Nothing publishes to the Steam
Workshop; that stays a manual decision of the owner.

Every push to `main` runs `.github/workflows/release.yml`:

1. `make check` (forbidden files, lint, tests, build) and the bump-rule check must pass;
2. **semantic-release** reads the commits since the last `vX.Y.Z` tag and decides the next version;
3. `scripts/build-release.sh` builds `dist/meeplemesh-<v>.zip`, `dist/meeplemesh-<v>-INSTALL.md`
   and `dist/SHA256SUMS.txt` (reproducible: same commit and version, same bytes);
4. `.github/scripts/verify-release-zip.py` inspects the assets and **fails the release** if the ZIP
   holds anything outside the manifest's file list (saves, keys, `__pycache__`, other files);
5. `CHANGELOG.md` is committed back (`chore(release): X.Y.Z [skip ci]`);
6. the tag and a **GitHub Release** with notes, ZIP, INSTALL notes and checksums are published.

If no commit warrants a release (only `docs:`, `chore:`, `test:`, ...), nothing is published. The
version is never stored in a tracked file: it lives in the tag and in the built bundle, so nobody
hand-edits it. Needs only the built-in `GITHUB_TOKEN`; there is no signing key.

## Commit messages decide the version

[Conventional Commits](https://www.conventionalcommits.org/):

| Commit | Release | Example |
|---|---|---|
| `fix: ...` / `perf: ...` / `revert: ...` | patch (1.4.**1**) | `fix(sdk): keep zone order` |
| `feat: ...` | minor (1.**5**.0) | `feat: add inference provider` |
| `feat!: ...` or a `BREAKING CHANGE:` footer | major (**2**.0.0) | `feat!: new adapter interface` |
| `docs:` `refactor:` `test:` `build:` `ci:` `chore:` | none | `docs: explain install` |

Pull request titles are checked by CI because a squash merge uses the title as the commit message.
For the final iteration PR into `main`, title it with the highest bump the iteration contains (for
example `feat: iteration 1 foundation`, or `feat!:` if it breaks something), and put every
`BREAKING CHANGE:` footer in the squash body, so the aggregate release is not under-counted.

### Verified bump rules

`npm run verify:bump` imports semantic-release's own commit-analyzer with the config from
`release.config.cjs` and runs sample messages (no network, no tags). CI runs it on every PR.
Output recorded when the pipeline was written:

```
feat: add board scanner -> minor        fix: handle empty zone -> patch
perf: cache card index -> patch         revert: undo scanner change -> patch
feat!: new adapter interface -> major   fix(sdk)!: rename event -> major
feat + BREAKING CHANGE footer -> major  docs / test / chore / ci / refactor / build -> none
chore(release): 1.2.3 [skip ci] -> none mixed docs+fix+feat -> minor
```

## One-time setup

1. **Branch protection.** The workflow pushes the changelog commit to `main` with `GITHUB_TOKEN`.
   If `main` is protected, allow GitHub Actions to bypass the rule, or the release step fails at the
   push.
2. **Workflow permissions.** Settings, Actions, General: allow read and write permissions (the
   workflow also declares `contents`, `issues` and `pull-requests` write itself and nothing more).

## Trying it without publishing

```sh
npm ci                        # needs Node >= 26.13 (semantic-release 26); CI uses Node 26
npm run verify:bump           # offline, any Node able to import the plugins
export GITHUB_TOKEN=...       # a token that can push and create releases
npx semantic-release --dry-run --no-ci   # what would happen; publishes nothing
make release VERSION=1.2.3    # just build and inspect the assets locally
python3 .github/scripts/verify-release-zip.py dist 1.2.3
```

!!! note "Status of the dry run"
    `semantic-release --dry-run` needs Node >= 26.13 and a GitHub token with repository access. It
    could not be run end to end where this pipeline was written (Node 22, no token): only the
    commit-analyzer rules and the asset builder and inspector were exercised. The first real run on
    `main` is therefore the first full test of the publish steps. Until it succeeds, treat releases
    as not yet proven.

## When a tag exists but its GitHub Release doesn't

semantic-release pushes the tag and the `chore(release)` commit before it creates the GitHub Release.
If a later push or upload fails, a re-run won't help: the tag exists, so there is nothing new to
release. Publish the missing release instead:

1. **Actions, Release, Run workflow** on `main`.
2. Set **repair_tag** to the tag (for example `v1.0.1`) and run it.

That run checks out the tag, rebuilds its bundle, inspects it, and publishes the ZIP, INSTALL notes
and checksums with the tag's section of `CHANGELOG.md` as the notes. If the release already exists
it does nothing.

## Connector binaries (#37, #45)

`release.config.cjs`'s `prepareCmd` runs `connector/scripts/release.sh`, which cross-compiles
six Connector archives, generates a `THIRD_PARTY_NOTICES.txt` for each from the modules linked
into that binary, and packs it next to the program (`.zip` for Windows and macOS, `.tar.gz`
for Linux). `.github/scripts/verify-release-zip.py` fails the release if an archive lacks
the notices or a linked module is missing from them; the build itself fails on an unknown or
non-permissive licence. Details: docs/developer/connector.md. The github plugin's `assets` list
in `release.config.cjs` and `EXTRA_DIST_PATTERNS` in the inspector must stay in step.

The first release with notices (v1.0.0's assets had none and are not edited) should say so in
its notes; the fix commit's body states it.
