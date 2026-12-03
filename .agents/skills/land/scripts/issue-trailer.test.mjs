import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { issueTrailer } from './issue-trailer.mjs';

const issue = 'https://gitlab.itmethods.com/engineering/reign/-/issues/5139';

for (const reference of [issue, issue.replace('/issues/', '/work_items/'), '#5139', 'engineering/reign#5139']) {
  test(`review fix preserves Part of ${reference}`, () => {
    assert.equal(issueTrailer(issue, `feat(factory): seed sandbox\n\nPart of ${reference}`, 'complete'), `Part of ${issue}`);
  });
}

test('preserves partial work even after a prior fix mistakenly added a closing trailer', () => {
  assert.equal(issueTrailer(issue, `Part of #5139\n\nCloses ${issue}`, 'complete'), `Part of ${issue}`);
});

test('resolves each issue independently in a mixed MR', () => {
  const history = `Part of #5139\nCloses #5208\nPart of other/project#5208`;
  const completed = issue.replace('5139', '5208');
  assert.equal(issueTrailer(issue, history, 'complete'), `Part of ${issue}`);
  assert.equal(issueTrailer(completed, history, 'complete'), `Closes ${completed}`);
});

test('does not confuse another project, host, or issue with this issue', () => {
  for (const ref of ['other/project#5139', '#51390', issue.replace('gitlab.itmethods.com', 'example.com')]) {
    assert.equal(issueTrailer(issue, `Part of ${ref}`, 'complete'), `Closes ${issue}`);
  }
});

test('new work closes only when acceptance is complete', () => {
  assert.equal(issueTrailer(issue, '', 'complete'), `Closes ${issue}`);
  assert.equal(issueTrailer(issue, '', 'partial'), `Part of ${issue}`);
});

test('rejects missing acceptance decision and invalid issue URLs', () => {
  assert.throws(() => issueTrailer(issue, '', undefined));
  assert.throws(() => issueTrailer('not-an-issue', '', 'complete'));
});

test('worker CLI emits a non-closing trailer from existing MR commits', () => {
  const directory = mkdtempSync(join(tmpdir(), 'issue-trailer-'));
  try {
    const history = join(directory, 'commits.txt');
    writeFileSync(history, 'feat(factory): seed sandbox\n\nPart of #5139\n');
    const output = execFileSync(process.execPath, [
      new URL('./issue-trailer.mjs', import.meta.url).pathname, issue, history, 'complete',
    ], { encoding: 'utf8' });
    assert.equal(output, `Part of ${issue}\n`);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});

test('keeps closing intent for completed MR acceptance', () => {
  assert.equal(issueTrailer(issue, 'Closes #5139', 'complete'), `Closes ${issue}`);
});

test('worker CLI fails when history cannot be read', () => {
  assert.throws(() => execFileSync(process.execPath, [
    new URL('./issue-trailer.mjs', import.meta.url).pathname,
    issue, '/nonexistent/reign-mr-history', 'complete',
  ], { stdio: 'pipe' }), { status: 1 });
});

// GitHub: an issue URL has no /-/ before issues.
const githubIssue = 'https://github.com/reignhqAI/petclinic-rest/issues/12';

test('accepts a GitHub issue URL', () => {
  assert.equal(issueTrailer(githubIssue, '', 'complete'), `Closes ${githubIssue}`);
  assert.equal(issueTrailer(githubIssue, '', 'partial'), `Part of ${githubIssue}`);
});

for (const reference of [githubIssue, '#12', 'reignhqAI/petclinic-rest#12']) {
  test(`review fix preserves Part of ${reference} on GitHub`, () => {
    assert.equal(issueTrailer(githubIssue, `feat(owners): add paging\n\nPart of ${reference}`, 'complete'), `Part of ${githubIssue}`);
  });
}

test('does not confuse another GitHub repository or issue with this issue', () => {
  for (const ref of ['other/repo#12', '#120', githubIssue.replace('petclinic-rest', 'other-repo')]) {
    assert.equal(issueTrailer(githubIssue, `Part of ${ref}`, 'complete'), `Closes ${githubIssue}`);
  }
});

test('rejects a GitHub URL that is not an issue', () => {
  assert.throws(() => issueTrailer(githubIssue.replace('/issues/', '/pull/'), '', 'complete'));
  assert.throws(() => issueTrailer('https://github.com/reignhqAI/petclinic-rest', '', 'complete'));
});

test('worker CLI accepts a GitHub issue URL', () => {
  const directory = mkdtempSync(join(tmpdir(), 'issue-trailer-'));
  try {
    const history = join(directory, 'commits.txt');
    writeFileSync(history, 'feat(owners): add paging\n');
    const output = execFileSync(process.execPath, [
      new URL('./issue-trailer.mjs', import.meta.url).pathname, githubIssue, history, 'complete',
    ], { encoding: 'utf8' });
    assert.equal(output, `Closes ${githubIssue}\n`);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
