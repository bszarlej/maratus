# maratus docs

The source of [maratus-dart.dev](https://maratus-dart.dev), built with
[Astro Starlight](https://starlight.astro.build). Pages live in
`src/content/docs/`; the sidebar is configured in `astro.config.mjs`.

## Work on the docs

Use Node.js 24, matching CI. From this directory:

```sh
npm ci
npm run dev      # http://localhost:4321, reloads on change
npm run build    # writes the site to dist/
npm run check    # builds, then checks internal links, anchors, and assets
```

## Content structure

- **Start here:** installation, step-by-step Dart and Flame tutorials, and
  runnable demos.
- **Concepts:** the architecture, session lifecycle, entities, roles, and protocol.
- **Guides:** a task index, then gameplay guides (RPCs, state synchronization,
  visibility, prediction) and networking guides (resume, host time, rate
  limits, delivery, admission).
- **Transports:** comparison and setup for WebSocket, ENet, and WebRTC.
- **Integrations:** Flame lifecycle and code generation.
- **Reference:** annotations and links to the published Dart API documentation.

Write for readers who are new to multiplayer: short sentences, plain words, and
terms explained where they first appear. Keep code examples short. Tutorials
build one program in numbered steps of a few lines each, then show the complete
program in a collapsed `<details>` block, with its expected output. Guides state
their prerequisites and explain one task, with links to related concepts and
next steps. Keep detailed behavior here; package READMEs contain installation,
one short entry example, and links to the matching guides.

Use root-relative links for site pages, including their trailing slash, and
absolute GitHub links for repository files. `npm run check` verifies rendered
internal destinations and heading anchors without requiring network access.
It does not check external websites or compile Dart snippets. When changing a
complete tutorial program, run it against the workspace packages too.

The site is deployed with each release, so it describes the versions on
pub.dev. Changes merged to `master` go live with the next release, so document
new APIs together with the code that adds them.

