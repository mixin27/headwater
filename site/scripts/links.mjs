// Finds links within the built site that lead nowhere.
import { existsSync, globSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const dist = join(import.meta.dirname, '..', 'dist');
const hasDemo = process.argv.includes('--demo');
const files = globSync('**/*.html', { cwd: dist }).filter(
  (file) => !file.replaceAll('\\', '/').startsWith('demo/market/'),
);
if (files.length === 0) throw new Error('Build the site first.');

const ids = new Map();
const unescape = (text) => text.replaceAll('&amp;', '&').replaceAll('&#38;', '&');
function idsOf(path) {
  if (!ids.has(path)) {
    const html = readFileSync(path, 'utf8');
    ids.set(path, new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => unescape(m[1]))));
  }
  return ids.get(path);
}

const problems = new Set();
let count = 0;
for (const file of files) {
  const from = `/${file.replaceAll('\\', '/').replace(/index\.html$/, '')}`;
  const html = readFileSync(join(dist, file), 'utf8');
  for (const [, raw] of html.matchAll(/\s(?:href|src|data-src)="([^"]*)"/g)) {
    const url = new URL(unescape(raw), `http://site${from}`);
    if (url.host !== 'site') continue;
    count++;
    const address = decodeURIComponent(url.pathname);
    if (address.startsWith('/demo/market/') && !hasDemo) continue;
    let path = join(dist, address);
    if (existsSync(path) && statSync(path).isDirectory()) path = join(path, 'index.html');
    if (!existsSync(path)) problems.add(`${from}: ${raw}`);
    else if (url.hash.length > 1 && path.endsWith('.html')) {
      const id = decodeURIComponent(url.hash.slice(1));
      if (id !== '_top' && !idsOf(path).has(id)) problems.add(`${from}: ${raw} has no such heading`);
    }
  }
}
for (const problem of problems) console.error(problem);
console.log(`${files.length} pages, ${count} links, ${problems.size} broken.`);
if (problems.size > 0) process.exitCode = 1;
