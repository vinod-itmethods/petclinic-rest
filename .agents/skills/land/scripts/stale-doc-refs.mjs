#!/usr/bin/env node
// Lists text that the working tree removed from code but that documentation
// still names: UI labels, quoted strings, environment variables, and CLI
// flags. /land step 3 reads the output to find stale documentation. The
// script only reports and always exits 0 after a successful scan.
//
// Usage: node stale-doc-refs.mjs --base <ref>
// Output: {"base": "<ref>", "terms": <count>, "stale": [{"term", "from", "refs"}]}

import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const CODE_EXCLUDES = [
  ':(exclude)*.md',
  ':(exclude)docs/',
  ':(exclude)*.spec.*',
  ':(exclude)*.test.*',
  ':(exclude)*.stories.*',
  ':(exclude)*_test.go',
];
const DOC_PATHS = ['*.md', 'docs/'];
const ENV = /^[A-Z][A-Z0-9]*_[A-Z0-9_]{2,}$/;
// Cobra and pflag name a flag without dashes: StringVarP(&o, "output", ...).
const FLAG_REGISTRATION =
  /\.(?:String|Bool|Int|Int64|Uint|Float64|Duration|StringSlice|StringArray|StringToString|Count)(?:Var)?P?\(\s*(?:&[\w.]+\s*,\s*)?"([a-z][a-z0-9-]+)"/g;

function git(args) {
  return execFileSync('git', args, { encoding: 'utf8', maxBuffer: 512 * 1024 * 1024 });
}

export function termsOf(line) {
  const terms = new Set();
  // Quoted strings count only when they read as operator-facing text, such
  // as a button label. Class lists, paths, and identifiers match too much
  // code to be worth checking.
  for (const [, , text] of line.matchAll(/(["'`])((?:(?!\1)[^\\\n]|\\.)+)\1/g))
    if (/^[A-Z]/.test(text) && /[a-z]/.test(text) && !/[${}()<>=;/\\]/.test(text)) terms.add(text.trim());
  for (const [, text] of line.matchAll(/>([^<>{}\n]+)</g)) terms.add(text.trim());
  for (const [env] of line.matchAll(/\b[A-Z][A-Z0-9]*_[A-Z0-9_]{2,}\b/g)) terms.add(env);
  for (const [flag] of line.matchAll(/(?<![\w-])--[a-z][a-z0-9-]{2,}\b/g)) terms.add(flag);
  for (const [, name] of line.matchAll(FLAG_REGISTRATION)) terms.add(`--${name}`);
  return [...terms].filter(
    (term) => term.length >= 4 && term.length <= 80 && /[A-Za-z]/.test(term) && !/\s{2}/.test(term),
  );
}

function removedTerms(base) {
  const diff = git(['diff', '-U0', '--no-color', '--no-ext-diff', base, '--', '.', ...CODE_EXCLUDES]);
  const removed = new Map();
  let file = '';
  for (const line of diff.split('\n')) {
    if (line.startsWith('--- ')) file = line.replace(/^--- (a\/)?/, '');
    else if (line.startsWith('-') && file !== '/dev/null')
      for (const term of termsOf(line.slice(1))) removed.set(term, [...(removed.get(term) ?? []), file]);
  }
  return removed;
}

function escape(text) {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

// An environment variable or flag matches only as a whole name, so that
// REIGN_API_TOKEN_FILE does not count as REIGN_API_TOKEN.
export function namedBy(term) {
  if (ENV.test(term)) {
    const whole = new RegExp(`(?<![A-Za-z0-9_])${escape(term)}(?![A-Za-z0-9_])`);
    return (line) => whole.test(line);
  }
  if (term.startsWith('--')) {
    const whole = new RegExp(`(?<![\\w-])${escape(term)}(?![\\w-])`);
    const name = term.slice(2);
    return (line) =>
      whole.test(line) || [...line.matchAll(FLAG_REGISTRATION)].some(([, found]) => found === name);
  }
  return (line) => line.includes(term);
}

function docLines() {
  return git(['ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', ...DOC_PATHS])
    .split('\0')
    .filter(Boolean)
    .flatMap((path) => {
      let text;
      try {
        text = readFileSync(path, 'utf8');
      } catch {
        return [];
      }
      return text.split('\n').map((line, index) => ({ ref: `${path}:${index + 1}`, line }));
    });
}

function grepCode(patterns, flags) {
  if (!patterns.length) return '';
  const dir = mkdtempSync(join(tmpdir(), 'stale-doc-refs-'));
  try {
    const file = join(dir, 'patterns');
    writeFileSync(file, `${[...new Set(patterns)].join('\n')}\n`);
    return git(['grep', '--untracked', ...flags, '-h', '-I', '-F', '-f', file, '--', '.', ...CODE_EXCLUDES]);
  } catch (error) {
    // git grep exits 1 when nothing matches.
    if (error.status !== 1) throw error;
    return '';
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// One git grep for all candidates of a kind. A per-term grep costs up to a
// second on this repository. Labels use -o, which prints the leftmost-longest
// match, so a label inside a longer matched label counts as present. Names
// need whole lines, so that a longer name does not hide a removed one.
function termsInCode(terms) {
  const labels = terms.filter((term) => !ENV.test(term) && !term.startsWith('--'));
  const names = terms.filter((term) => !labels.includes(term));
  const matches = [...new Set(grepCode(labels, ['-o']).split('\n').filter(Boolean))];
  const lines = grepCode(
    names.flatMap((term) => (term.startsWith('--') ? [term, `"${term.slice(2)}"`] : [term])),
    [],
  ).split('\n');
  return new Set([
    ...labels.filter((term) => matches.some((match) => match.includes(term))),
    ...names.filter((term) => lines.some(namedBy(term))),
  ]);
}

function main(argv) {
  const index = argv.indexOf('--base');
  const base = index >= 0 ? argv[index + 1] : undefined;
  if (!base) {
    console.error('usage: stale-doc-refs.mjs --base <ref>');
    process.exit(2);
  }
  const mergeBase = git(['merge-base', base, 'HEAD']).trim();
  const removed = removedTerms(mergeBase);
  const docs = removed.size ? docLines() : [];
  const named = [...removed]
    .map(([term, files]) => {
      const names = namedBy(term);
      return {
        term,
        from: [...new Set(files)].sort(),
        refs: docs.filter(({ line }) => names(line)).map(({ ref }) => ref),
      };
    })
    .filter(({ refs }) => refs.length);
  const inCode = termsInCode(named.map(({ term }) => term));
  const stale = named
    .filter(({ term }) => !inCode.has(term))
    .sort((a, b) => a.term.localeCompare(b.term));
  console.log(JSON.stringify({ base, terms: removed.size, stale }, null, 2));
}

if (import.meta.url === `file://${process.argv[1]}`) main(process.argv.slice(2));
