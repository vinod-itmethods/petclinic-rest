// Tests for stale-doc-refs.mjs, the /land documentation-impact helper.
// Each case builds a throwaway git repository, changes code in the working
// tree, and checks which removed terms the script reports.
//
// Run:  node --test .agents/skills/land/scripts/stale-doc-refs.test.mjs

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = join(dirname(fileURLToPath(import.meta.url)), 'stale-doc-refs.mjs');
const repos = [];
after(() => repos.forEach((repo) => rmSync(repo, { recursive: true, force: true })));

function repository(files) {
  const repo = mkdtempSync(join(tmpdir(), 'stale-doc-refs-'));
  repos.push(repo);
  const git = (...args) => execFileSync('git', args, { cwd: repo, stdio: 'pipe' });
  git('init', '-q');
  git('config', 'user.email', 'test@example.com');
  git('config', 'user.name', 'Test');
  write(repo, files);
  git('add', '-A');
  git('commit', '-q', '-m', 'base');
  return repo;
}
function write(repo, files) {
  for (const [path, text] of Object.entries(files)) {
    mkdirSync(dirname(join(repo, path)), { recursive: true });
    writeFileSync(join(repo, path), text);
  }
}
function run(repo) {
  return JSON.parse(execFileSync('node', [script, '--base', 'HEAD'], { cwd: repo, encoding: 'utf8' }));
}

test('reports a removed UI label that a guide still names', () => {
  const repo = repository({
    'libs/ux-servers/src/page.tsx': 'export const Page = () => <h1>MCP Servers</h1>;\n',
    'docs/product/mcp.md': '# MCP\n\n1. Open **MCP Servers** and register a server.\n',
  });
  write(repo, { 'libs/ux-servers/src/page.tsx': 'export const Page = () => <h1>MCP</h1>;\n' });
  const result = run(repo);
  assert.deepEqual(result.stale, [
    { term: 'MCP Servers', from: ['libs/ux-servers/src/page.tsx'], refs: ['docs/product/mcp.md:3'] },
  ]);
});

test('reports a removed quoted navigation label that a guide still names', () => {
  const repo = repository({
    'apps/web/src/sidebar.tsx': "const items = [{ label: 'OIDC Providers', to: '/settings/oidc' }];\n",
    'docs/product/sign-in.md': 'Open **OIDC Providers** and add a provider.\n',
  });
  write(repo, {
    'apps/web/src/sidebar.tsx': "const items = [{ label: 'Identity Providers', to: '/settings/oidc' }];\n",
  });
  assert.deepEqual(
    run(repo).stale.map((entry) => [entry.term, entry.refs]),
    [['OIDC Providers', ['docs/product/sign-in.md:1']]],
  );
});

test('reports a removed environment variable that a runbook still names', () => {
  const repo = repository({
    'apps/api/config.go': 'var token = os.Getenv("REIGN_LEGACY_TOKEN")\n',
    'docs/runbooks/configuration-reference.md': '| `REIGN_LEGACY_TOKEN` | API token |\n',
  });
  write(repo, { 'apps/api/config.go': 'var token = os.Getenv("REIGN_API_TOKEN")\n' });
  assert.deepEqual(
    run(repo).stale.map((entry) => [entry.term, entry.refs]),
    [['REIGN_LEGACY_TOKEN', ['docs/runbooks/configuration-reference.md:1']]],
  );
});

test('reports a removed CLI flag that a skill still names', () => {
  const repo = repository({
    'tools/cli/main.go': 'flag.String("--old-target", "", "target")\n',
    '.agents/skills/deploy/SKILL.md': 'Run `forge deploy --old-target lab`.\n',
  });
  write(repo, { 'tools/cli/main.go': 'flag.String("--target", "", "target")\n' });
  assert.deepEqual(
    run(repo).stale.map((entry) => entry.term),
    ['--old-target'],
  );
});

test('reports a removed Cobra flag registration that a skill still names', () => {
  const repo = repository({
    'apps/cli/cmd/list.go': 'cmd.Flags().StringVarP(&opts.output, "output", "o", "", "format")\n',
    '.agents/skills/ops/SKILL.md': 'Run `reignctl worker list --output json`.\n',
  });
  write(repo, { 'apps/cli/cmd/list.go': 'cmd.Flags().StringVarP(&opts.format, "format", "f", "", "format")\n' });
  assert.deepEqual(
    run(repo).stale.map((entry) => [entry.term, entry.refs]),
    [['--output', ['.agents/skills/ops/SKILL.md:1']]],
  );
});

test('ignores a removed flag that another command still registers', () => {
  const repo = repository({
    'apps/cli/cmd/list.go': 'cmd.Flags().StringVarP(&opts.output, "output", "o", "", "format")\n',
    'apps/cli/cmd/show.go': 'cmd.Flags().StringVar(&opts.output, "output", "", "format")\n',
    'docs/runbooks/cli.md': 'Pass `--output json`.\n',
  });
  write(repo, { 'apps/cli/cmd/list.go': 'cmd.Flags().StringVarP(&opts.format, "format", "f", "", "format")\n' });
  assert.deepEqual(run(repo).stale, []);
});

test('reports an environment variable renamed to a longer name', () => {
  const repo = repository({
    'apps/api/config.go': 'var token = os.Getenv("REIGN_API_TOKEN")\n',
    'docs/runbooks/configuration-reference.md': '| `REIGN_API_TOKEN` | API token |\n| `REIGN_API_TOKEN_FILE` | later |\n',
  });
  write(repo, { 'apps/api/config.go': 'var token = os.Getenv("REIGN_API_TOKEN_FILE")\n' });
  assert.deepEqual(
    run(repo).stale.map((entry) => [entry.term, entry.refs]),
    [['REIGN_API_TOKEN', ['docs/runbooks/configuration-reference.md:1']]],
  );
});

test('reports a CLI flag renamed to a longer name', () => {
  const repo = repository({
    'tools/cli/main.go': 'deploy := "--target"\n',
    'docs/runbooks/deploy.md': 'Run `forge deploy --target lab`.\n',
  });
  write(repo, { 'tools/cli/main.go': 'deploy := "--target-file"\n' });
  assert.deepEqual(run(repo).stale.map((entry) => entry.term), ['--target']);
});

test('ignores a removed term that the code still uses elsewhere', () => {
  const repo = repository({
    'libs/ux-a/src/a.tsx': 'export const A = () => <h1>Rate Limits</h1>;\n',
    'libs/ux-b/src/b.tsx': 'export const B = () => <h2>Rate Limits</h2>;\n',
    'docs/product/limits.md': 'Open **Rate Limits**.\n',
  });
  write(repo, { 'libs/ux-a/src/a.tsx': 'export const A = () => <h1>Quotas</h1>;\n' });
  assert.deepEqual(run(repo).stale, []);
});

test('reports a label that only a story still uses', () => {
  const repo = repository({
    'libs/ux-a/src/a.tsx': 'export const A = () => <h1>Legacy Settings</h1>;\n',
    'libs/ux-a/src/a.stories.tsx': 'export const Story = () => <h1>Legacy Settings</h1>;\n',
    'docs/product/a.md': 'Open **Legacy Settings**.\n',
  });
  write(repo, { 'libs/ux-a/src/a.tsx': 'export const A = () => <h1>Settings</h1>;\n' });
  assert.deepEqual(run(repo).stale.map((entry) => entry.term), ['Legacy Settings']);
});

test('ignores terms removed only from tests and docs', () => {
  const repo = repository({
    'libs/ux-a/src/a.spec.tsx': "expect(screen.getByText('Legacy Banner')).toBeTruthy();\n",
    'docs/product/a.md': 'The Legacy Banner shows.\n',
  });
  write(repo, {
    'libs/ux-a/src/a.spec.tsx': "expect(screen.getByText('New Banner')).toBeTruthy();\n",
  });
  assert.deepEqual(run(repo).stale, []);
});

test('reports nothing when the working tree matches the base', () => {
  const repo = repository({ 'docs/a.md': 'Open **Routes**.\n', 'libs/a.tsx': '<h1>Routes</h1>\n' });
  assert.deepEqual(run(repo), { base: 'HEAD', terms: 0, stale: [] });
});
