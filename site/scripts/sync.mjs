// Copies the READMEs and reference pages of the repository into the site.
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { convert, pubspecDescription } from './convert.mjs';
import { pages, repository } from './sources.mjs';

const root = join(import.meta.dirname, '..', '..');
const docs = join(import.meta.dirname, '..', 'src', 'content', 'docs');

function read(file) {
  const path = join(root, file);
  if (!existsSync(path)) {
    throw new Error(
      `${file} is missing. On Vercel, turn on "Include files outside the root directory".`,
    );
  }
  return readFileSync(path, 'utf8');
}

for (const folder of ['packages', 'reference']) {
  rmSync(join(docs, folder), { recursive: true, force: true });
}

for (const page of pages) {
  let { description } = page;
  const links = [];
  if (page.pubName) {
    description = pubspecDescription(read(page.pubspec));
    links.push(
      `[pub.dev](https://pub.dev/packages/${page.pubName})`,
      `[API reference](https://pub.dev/documentation/${page.pubName}/latest/)`,
    );
  }
  if (page.npmName) {
    ({ description } = JSON.parse(read(page.packageJson)));
    links.push(`[npm](https://www.npmjs.com/package/${page.npmName})`);
  }
  if (links.length > 0) links.push(`[Source](${repository}/tree/main/${page.folder})`);

  const target = join(docs, `${page.slug}.md`);
  mkdirSync(dirname(target), { recursive: true });
  writeFileSync(
    target,
    convert({ text: read(page.file), file: page.file, description, intro: links.join(' · ') }),
  );
}
console.log(`Copied ${pages.length} pages.`);
