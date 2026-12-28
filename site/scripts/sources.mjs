/** The files outside of `site` that become pages, in the order of the sidebar. */

export const repository = 'https://github.com/mixin27/headwater';

const dartPackages = [
  'headwater',
  'headwater_flutter',
  'headwater_dio',
  'headwater_drift',
  'headwater_entities',
  'headwater_realtime',
  'headwater_sync',
  'headwater_protocol',
  'headwater_server',
  'headwater_conformance',
  'headwater_devtools',
  'headwater_tracelens',
  'headwater_testing',
  'headwater_core',
];

/**
 * `slug` is the address, `file` the source, and `folder` a folder that also
 * stands for the page when something links to it.
 */
export const packagePages = [
  ...dartPackages.map((name) => ({
    slug: `packages/${name}`,
    folder: `packages/${name}`,
    file: `packages/${name}/README.md`,
    pubspec: `packages/${name}/pubspec.yaml`,
    pubName: name,
  })),
  {
    slug: 'packages/headwater-server',
    folder: 'server/node',
    file: 'server/node/README.md',
    packageJson: 'server/node/package.json',
    npmName: 'headwater-server',
  },
];

export const referencePages = [
  {
    slug: 'reference/compatibility',
    file: 'COMPATIBILITY.md',
    description: 'Platforms, versions, maturity, and what an upgrade does.',
  },
  {
    slug: 'reference/protocol',
    folder: 'protocol/v1',
    file: 'protocol/v1/README.md',
    description: 'How a device that works offline exchanges data with a server.',
  },
  {
    slug: 'reference/implementing',
    file: 'protocol/v1/IMPLEMENTING.md',
    description: 'What a server in any language has to do, and how to test it.',
  },
];

export const pages = [...packagePages, ...referencePages];
