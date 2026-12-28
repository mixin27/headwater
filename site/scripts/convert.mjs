import { posix } from 'node:path';
import { pages, repository } from './sources.mjs';

const byPath = new Map();
const byPubName = new Map();
for (const page of pages) {
  byPath.set(page.file, page.slug);
  if (page.folder) byPath.set(page.folder, page.slug);
  if (page.pubName) byPubName.set(page.pubName, page.slug);
}

/** Returns the address that a link in [file] has on the site. */
export function rewriteLink(link, file) {
  if (link.startsWith('#')) return link;
  const [, address, anchor = ''] = /^([^#]*)(#.*)?$/.exec(link);

  const pub = /^https:\/\/pub\.dev\/packages\/(\w+)\/?$/.exec(address);
  if (pub) {
    const slug = byPubName.get(pub[1]);
    return slug ? `/${slug}/${anchor}` : link;
  }

  let path;
  if (address.startsWith(`${repository}/`)) {
    path = /^\/(?:blob|tree)\/main\/(.+)$/.exec(address.slice(repository.length))?.[1];
    if (!path) return link;
  } else if (/^[a-z][a-z+.-]*:/i.test(address)) {
    return link;
  } else {
    path = posix.normalize(posix.join(posix.dirname(file), address));
    if (path.startsWith('..')) throw new Error(`${file}: "${link}" leaves the repository`);
  }
  path = path.replace(/\/$/, '');
  const slug = byPath.get(path);
  if (slug) return `/${slug}/${anchor}`;
  const kind = posix.extname(path) ? 'blob' : 'tree';
  return `${repository}/${kind}/main/${path}${anchor}`;
}

/** Splits [text] at fenced code blocks and changes only what is outside. */
function outsideCode(text, change) {
  const lines = [];
  let fence = null;
  for (const line of text.split('\n')) {
    const mark = /^\s*(`{3,}|~{3,})/.exec(line)?.[1];
    if (fence === null && mark) fence = mark;
    else if (fence !== null && mark?.startsWith(fence)) fence = null;
    else if (fence === null) {
      lines.push(change(line));
      continue;
    }
    lines.push(line);
  }
  return lines.join('\n');
}

/** Turns a Markdown file of the repository into a page. */
export function convert({ text, file, description, intro = '' }) {
  const match = /^# (.+)\n+/.exec(text.replaceAll('\r\n', '\n'));
  if (!match) throw new Error(`${file} does not start with a title`);
  if (!description) throw new Error(`${file} has no description`);
  const body = outsideCode(text.replaceAll('\r\n', '\n').slice(match[0].length), (line) =>
    line.replace(/\]\(([^)\s]+)\)/g, (_, link) => `](${rewriteLink(link, file)})`),
  );
  const frontmatter = [
    `title: ${JSON.stringify(match[1])}`,
    `description: ${JSON.stringify(description)}`,
    `editUrl: ${JSON.stringify(`${repository}/edit/main/${file}`)}`,
  ];
  return `---\n${frontmatter.join('\n')}\n---\n\n${intro ? `${intro}\n\n` : ''}${body}`;
}

/** Reads the description from a pubspec, on one line or folded over several. */
export function pubspecDescription(text) {
  const match = /^description:[ \t]*(>-?)?[ \t]*(.*)\n((?:[ \t]+.*\n)*)/m.exec(text);
  if (!match) return '';
  return `${match[2]} ${match[3]}`.replace(/\s+/g, ' ').trim();
}
