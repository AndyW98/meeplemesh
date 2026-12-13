/**
 * semantic-release: version from Conventional Commits, CHANGELOG.md, and a GitHub Release carrying
 * the MeepleMesh mod bundle and the MeepleMesh Connector binaries.
 *   feat: -> minor   fix:/perf:/revert: -> patch   "!" or "BREAKING CHANGE:" -> major   other types -> no release
 * Nothing here publishes to the Steam Workshop. See docs/developer/releasing.md.
 */
const types = [
  { type: 'feat', section: 'Features' },
  { type: 'fix', section: 'Bug fixes' },
  { type: 'perf', section: 'Performance' },
  { type: 'revert', section: 'Reverts' },
  { type: 'docs', section: 'Documentation', hidden: true },
  { type: 'refactor', section: 'Refactoring', hidden: true },
  { type: 'test', section: 'Tests', hidden: true },
  { type: 'build', section: 'Build', hidden: true },
  { type: 'ci', section: 'CI', hidden: true },
  { type: 'chore', section: 'Chores', hidden: true },
];

const releaseRules = [{ type: 'perf', release: 'patch' }, { type: 'revert', release: 'patch' }];

module.exports = {
  branches: ['main'],
  tagFormat: 'v${version}',
  plugins: [
    ['@semantic-release/commit-analyzer', { preset: 'conventionalcommits', releaseRules }],
    ['@semantic-release/release-notes-generator', { preset: 'conventionalcommits', presetConfig: { types } }],
    ['@semantic-release/changelog', { changelogFile: 'CHANGELOG.md', changelogTitle: '# Changelog' }],
    // Builds dist/meeplemesh-<v>.zip, dist/meeplemesh-<v>-INSTALL.md and dist/SHA256SUMS.txt, then
    // inspects the ZIP and fails the release if it holds anything outside the expected file list.
    ['@semantic-release/exec', {
      // Then cross-compiles the MeepleMesh Connector (#37) for Windows/macOS/Linux (x64, arm64) and
      // merges its SHA-256 lines into SHA256SUMS.txt before the inspection.
      prepareCmd: './scripts/build-release.sh ${nextRelease.version} && '
        + './connector/scripts/release.sh ${nextRelease.version} && '
        + 'python3 .github/scripts/verify-release-zip.py dist ${nextRelease.version} && '
        // Audit SA-9 (#75): no key-shaped content inside any built asset or archive member.
        + 'python3 scripts/scan_secrets.py archives dist',
    }],
    // The version lives only in the tag and the built bundle (no tracked version file), so only
    // the generated changelog is committed back.
    ['@semantic-release/git', {
      assets: ['CHANGELOG.md'],
      message: 'chore(release): ${nextRelease.version} [skip ci]\n\n${nextRelease.notes}',
    }],
    ['@semantic-release/github', {
      assets: [
        { path: 'dist/meeplemesh-*.zip', label: 'MeepleMesh mod bundle (ZIP)' },
        { path: 'dist/meeplemesh-*-INSTALL.md', label: 'Installation instructions' },
        { path: 'dist/SHA256SUMS.txt', label: 'SHA-256 checksums' },
        // MeepleMesh Connector (#37): unsigned binaries with THIRD_PARTY_NOTICES.txt (#45), checksummed in SHA256SUMS.txt.
        { path: 'dist/meeplemesh-connector-*-windows-x64.zip', label: 'MeepleMesh Connector (Windows x64)' },
        { path: 'dist/meeplemesh-connector-*-windows-arm64.zip', label: 'MeepleMesh Connector (Windows Arm)' },
        { path: 'dist/meeplemesh-connector-*-macos-arm64.zip', label: 'MeepleMesh Connector (macOS Apple silicon)' },
        { path: 'dist/meeplemesh-connector-*-macos-x64.zip', label: 'MeepleMesh Connector (macOS Intel)' },
        { path: 'dist/meeplemesh-connector-*-linux-x64.tar.gz', label: 'MeepleMesh Connector (Linux x64)' },
        { path: 'dist/meeplemesh-connector-*-linux-arm64.tar.gz', label: 'MeepleMesh Connector (Linux Arm)' },
      ],
      successComment: false,
    }],
  ],
};
