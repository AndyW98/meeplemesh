// Offline check of the release bump rules in release.config.cjs, using semantic-release's own
// commit-analyzer. No GitHub access, tags or publishing involved.
//   npm run verify:bump
const assert = require('node:assert');

const config = require('../../release.config.cjs');

const analyzerEntry = config.plugins.find((p) => Array.isArray(p) && p[0] === '@semantic-release/commit-analyzer');
assert(analyzerEntry, 'commit-analyzer missing from release.config.cjs');

const cases = [
  ['feat: add board scanner', 'minor'],
  ['feat(sdk): add inference provider', 'minor'],
  ['fix: handle empty zone', 'patch'],
  ['perf: cache card index', 'patch'],
  ['revert: undo scanner change', 'patch'],
  ['feat!: new adapter interface', 'major'],
  ['fix(sdk)!: rename event', 'major'],
  ['feat: add thing\n\nBREAKING CHANGE: old API removed', 'major'],
  ['docs: explain install', null],
  ['test: add zone spec', null],
  ['chore: bump tooling', null],
  ['ci: tweak workflow', null],
  ['refactor: tidy module', null],
  ['build: update script', null],
  ['chore(release): 1.2.3 [skip ci]', null],
];

(async () => {
  const { analyzeCommits } = await import('@semantic-release/commit-analyzer');
  let failed = 0;
  for (const [message, expected] of cases) {
    const got = await analyzeCommits(analyzerEntry[1], {
      cwd: process.cwd(),
      commits: [{ message, hash: 'abc1234' }],
      logger: { log() {}, error: console.error },
    });
    const ok = got === expected;
    if (!ok) failed += 1;
    console.log(`${ok ? 'ok  ' : 'FAIL'} ${JSON.stringify(message.split('\n')[0]).padEnd(46)} -> ${got === null ? 'none' : got}${ok ? '' : ` (expected ${expected === null ? 'none' : expected})`}`);
  }
  // Highest bump wins across a mixed range (as for the final iteration squash merge).
  const mixed = await analyzeCommits(analyzerEntry[1], {
    cwd: process.cwd(),
    commits: [{ message: 'docs: x', hash: '1' }, { message: 'fix: y', hash: '2' }, { message: 'feat: z', hash: '3' }],
    logger: { log() {}, error: console.error },
  });
  const okMixed = mixed === 'minor';
  if (!okMixed) failed += 1;
  console.log(`${okMixed ? 'ok  ' : 'FAIL'} mixed docs+fix+feat -> ${mixed}`);
  if (failed) process.exit(1);
  console.log('all bump rules verified');
})().catch((e) => { console.error(e); process.exit(1); });
