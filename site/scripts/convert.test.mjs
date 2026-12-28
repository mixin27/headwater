import assert from 'node:assert/strict';
import { test } from 'node:test';
import { convert, pubspecDescription, rewriteLink } from './convert.mjs';

const readme = 'packages/headwater/README.md';
const protocol = 'protocol/v1/README.md';
const github = 'https://github.com/mixin27/headwater';

test('links between pages stay on the site', () => {
  for (const [link, file, expected] of [
    ['https://pub.dev/packages/headwater_dio', readme, '/packages/headwater_dio/'],
    [`${github}/blob/main/COMPATIBILITY.md`, readme, '/reference/compatibility/'],
    [`${github}/tree/main/server/node`, readme, '/packages/headwater-server/'],
    [`${github}/tree/main/protocol/v1`, readme, '/reference/protocol/'],
    ['IMPLEMENTING.md', protocol, '/reference/implementing/'],
    ['README.md#the-shop', 'protocol/v1/IMPLEMENTING.md', '/reference/protocol/#the-shop'],
    ['../../packages/headwater_server', protocol, '/packages/headwater_server/'],
    ['protocol/v1', 'COMPATIBILITY.md', '/reference/protocol/'],
  ]) {
    assert.equal(rewriteLink(link, file), expected, link);
  }
});

test('other files of the repository are on GitHub', () => {
  assert.equal(rewriteLink('schema.json', protocol), `${github}/blob/main/protocol/v1/schema.json`);
  assert.equal(rewriteLink('fixtures', protocol), `${github}/tree/main/protocol/v1/fixtures`);
  const example = `${github}/tree/main/packages/headwater_protocol/example`;
  assert.equal(rewriteLink(example, readme), example);
});

test('links to other places and within a page do not change', () => {
  for (const link of [
    '#limits',
    'https://pub.dev/packages/dio',
    'https://dart.dev/get-dart',
    `${github}/issues`,
    'mailto:a@example.com',
  ]) {
    assert.equal(rewriteLink(link, readme), link);
  }
});

test('a link must not leave the repository', () => {
  assert.throws(() => rewriteLink('../../../secret.md', readme), /leaves the repository/);
});

test('the title and description move to the frontmatter, and code stays', () => {
  const link = '[dio](https://pub.dev/packages/headwater_dio)';
  const page = convert({
    text: `# A "name"\n\nSee ${link}.\n\n\`\`\`md\n# Not a title\n${link}\n\`\`\`\n\n${link}\n`,
    file: readme,
    description: 'Says: something',
  });
  const changed = '[dio](/packages/headwater_dio/)';
  assert.equal(
    page,
    `---\ntitle: "A \\"name\\""\ndescription: "Says: something"\n` +
      `editUrl: "${github}/edit/main/${readme}"\n---\n\n` +
      `See ${changed}.\n\n\`\`\`md\n# Not a title\n${link}\n\`\`\`\n\n${changed}\n`,
  );
});

test('a page without a title or description is an error', () => {
  assert.throws(() => convert({ text: 'Text', file: readme, description: 'a' }), /title/);
  assert.throws(() => convert({ text: '# A\n\nText', file: readme }), /description/);
});

test('reads descriptions on one line and on several', () => {
  assert.equal(pubspecDescription('name: a\ndescription: One line.\nversion: 1\n'), 'One line.');
  assert.equal(
    pubspecDescription('name: a\ndescription: >-\n  Two\n  lines.\nversion: 1\n'),
    'Two lines.',
  );
  assert.equal(pubspecDescription('name: a\n'), '');
});
