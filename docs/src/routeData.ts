import { defineRouteMiddleware } from '@astrojs/starlight/route-data';

export const onRequest = defineRouteMiddleware((context) => {
	const { entry } = context.locals.starlightRoute;
	entry.data.banner ??= {
		content:
			'<strong>Early development:</strong> maratus is pre-1.0, so a minor release such as 0.5 → 0.6 can include breaking changes. ' +
			'<a href="https://github.com/bszarlej/maratus/issues">Report issues on GitHub</a>.',
	};
});
