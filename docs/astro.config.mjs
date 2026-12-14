// @ts-check
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
	site: 'https://maratus-dart.dev',
	integrations: [
		starlight({
			title: 'maratus',
			description: 'Godot-inspired multiplayer for Dart and Flame.',
			customCss: ['./src/styles/custom.css'],
			routeMiddleware: './src/routeData.ts',
			logo: {
				light: './src/assets/mark-light.svg',
				dark: './src/assets/mark-dark.svg',
			},
			social: [
				{ icon: 'github', label: 'GitHub', href: 'https://github.com/bszarlej/maratus' },
			],
			editLink: {
				baseUrl: 'https://github.com/bszarlej/maratus/edit/master/docs/',
			},
			sidebar: [
				{
					label: 'Start here',
					items: [
						'getting-started',
						'first-session',
						'tutorials/replicated-player',
						'tutorials/flame-game',
						'examples',
					],
				},
				{
					label: 'Concepts',
					items: [
						'concepts/overview',
						'concepts/sessions',
						'concepts/entities-and-state',
						'concepts/ownership',
						'concepts/protocol',
					],
				},
				{
					label: 'Guides',
					items: [
						'guides',
						{
							label: 'Gameplay',
							items: [
								'guides/rpcs',
								'guides/state-synchronization',
								'guides/visibility',
								'guides/prediction',
							],
						},
						{
							label: 'Networking',
							items: [
								'guides/reconnecting',
								'guides/host-time',
								'guides/rate-limits',
								'guides/delivery',
								'guides/admission',
							],
						},
					],
				},
				{
					label: 'Transports',
					items: ['transports', 'transports/websocket', 'transports/enet', 'transports/webrtc'],
				},
				{
					label: 'Integrations',
					items: ['integrations/flame', 'integrations/code-generation'],
				},
				{
					label: 'Reference',
					items: ['reference/annotations', 'reference/api'],
				},
			],
		}),
	],
});
