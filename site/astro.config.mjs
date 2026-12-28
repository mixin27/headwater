// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import { packagePages, repository } from './scripts/sources.mjs';

// Vercel says which domain the site has, so it is not written down here.
const domain = process.env.VERCEL_PROJECT_PRODUCTION_URL;

export default defineConfig({
	site: domain ? `https://${domain}` : undefined,
	trailingSlash: 'always',
	vite: {
		// Snippets come from the example of the Node.js server too.
		server: { fs: { allow: ['..'] } },
	},
	integrations: [
		starlight({
			title: 'headwater',
			description: 'A data client for Dart and Flutter.',
			social: [{ icon: 'github', label: 'GitHub', href: repository }],
			editLink: { baseUrl: `${repository}/edit/main/site/` },
			customCss: ['./src/styles/theme.css'],
			sidebar: [
				{
					label: 'Start',
					items: ['getting-started', 'choosing-packages', 'demo'],
				},
				{
					label: 'Guides',
					items: [
						'guides/reading',
						'guides/writing',
						'guides/lists',
						'guides/disk',
						'guides/live',
						'guides/offline',
						'guides/server',
						'guides/users',
						'guides/testing',
						'guides/devtools',
					],
				},
				{
					label: 'Reference',
					items: [
						'reference/compatibility',
						{ slug: 'reference/protocol', label: 'Sync protocol, version 1' },
						'reference/implementing',
					],
				},
				{
					label: 'Packages',
					items: packagePages.map(({ slug, npmName }) =>
						npmName ? { slug, label: `${npmName} (npm)` } : slug,
					),
				},
			],
		}),
	],
});
