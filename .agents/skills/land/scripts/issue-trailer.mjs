import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

// The path of an issue URL: GitLab puts /-/ before issues, GitHub is
// /<owner>/<repository>/issues/<number>. Each gives the project and the number.
const ISSUE_PATHS = [
  /^\/(.+)\/-\/(?:issues|work_items)\/(\d+)\/?$/,
  /^\/([^/]+\/[^/]+)\/issues\/(\d+)\/?$/,
];

function issuePath(url) {
  for (const pattern of ISSUE_PATHS) {
    const match = url.pathname.match(pattern);
    if (match) return match;
  }
  return null;
}

function issueIdentity(reference, project) {
  const short = reference.match(/^(?:(.+)#|#)(\d+)$/);
  if (short) return `${short[1] ? `${project.origin}/${short[1]}` : project.url}#${short[2]}`;
  try {
    const url = new URL(reference);
    const match = issuePath(url);
    if (['http:', 'https:'].includes(url.protocol) && match) {
      return `${url.origin}/${match[1]}#${match[2]}`;
    }
  } catch {}
  return null;
}

/** Preserve an existing MR's non-closing reference for this issue. */
export function issueTrailer(issueUrl, history, acceptance) {
  if (!['complete', 'partial'].includes(acceptance)) {
    throw new Error('Acceptance must be complete or partial');
  }
  const url = new URL(issueUrl);
  const match = issuePath(url);
  if (!match || !['http:', 'https:'].includes(url.protocol)) throw new Error('Expected a GitLab or GitHub issue URL');
  const project = { origin: url.origin, url: `${url.origin}/${match[1]}` };
  const identity = issueIdentity(issueUrl, project);
  const partial = history.split('\n').some((line) => {
    const reference = line.match(/^\s*Part of\s+(.+)$/i);
    if (!reference) return false;
    return reference[1].split(/[\s,;<>()[\]]+/).some((token) =>
      issueIdentity(token.replace(/[.:]+$/, ''), project) === identity);
  });
  return `${partial || acceptance === 'partial' ? 'Part of' : 'Closes'} ${issueUrl}`;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [issueUrl, historyPath, acceptance] = process.argv.slice(2);
    if (!issueUrl || !historyPath || !acceptance || process.argv.length !== 5) {
      throw new Error('Usage: node issue-trailer.mjs <issue-url> <history-file> <complete|partial>');
    }
    console.log(issueTrailer(issueUrl, readFileSync(historyPath, 'utf8'), acceptance));
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
