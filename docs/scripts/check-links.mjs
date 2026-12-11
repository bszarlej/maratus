import { readdir, readFile, stat } from 'node:fs/promises';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../dist');
const origin = 'https://maratus-dart.dev';

async function htmlFiles(directory) {
  const files = [];
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    const path = join(directory, entry.name);
    if (entry.isDirectory()) files.push(...await htmlFiles(path));
    else if (entry.name.endsWith('.html')) files.push(path);
  }
  return files;
}

const decode = (value) => value.replace(/&amp;/g, '&').replace(/&quot;/g, '"')
  .replace(/&#39;|&apos;/g, "'")
  .replace(/&#(x[0-9a-f]+|[0-9]+);/gi, (_, code) =>
    String.fromCodePoint(code[0].toLowerCase() === 'x'
      ? parseInt(code.slice(1), 16) : Number(code)));

const pages = new Map();
for (const file of await htmlFiles(root)) {
  const html = await readFile(file, 'utf8');
  const path = '/' + relative(root, file).split(sep).join('/');
  const url = new URL(path.replace(/index\.html$/, ''), origin);
  const ids = new Set([...html.matchAll(/\bid="([^"]*)"/g)].map((m) => decode(m[1])));
  pages.set(file, { html, url, ids });
}

if (pages.size === 0) throw new Error('No built pages found. Run npm run build first.');
const errors = [];
let checked = 0;
for (const { html, url } of pages.values()) {
  // Inspect rendered tags, not example source text or embedded script strings.
  const markup = html.replace(/(<(script|style)\b[^>]*>)[\s\S]*?<\/\2>/gi, '$1');
  for (const tag of markup.matchAll(/<(?:a|link|img|script)\b[^>]*>/gi)) {
    // Canonical URLs are metadata; Astro's 404 canonical is not an output file.
    if (/^<link\b/i.test(tag[0]) && /\brel="canonical"/i.test(tag[0])) continue;
    const attribute = /\b(?:href|src)="([^"]*)"/i.exec(tag[0]);
    if (!attribute) continue;
    const href = decode(attribute[1]);
    const target = new URL(href, url);
    if (target.origin !== origin) continue;
    checked++;
    let path = resolve(root, '.' + decodeURIComponent(target.pathname));
    if (path !== root && !path.startsWith(root + sep)) {
      errors.push(`${url.pathname}: path outside dist: ${href}`);
      continue;
    }
    try {
      if ((await stat(path)).isDirectory()) path = join(path, 'index.html');
      if (!(await stat(path)).isFile()) throw new Error('not a file');
    } catch {
      errors.push(`${url.pathname}: missing destination ${href}`);
      continue;
    }
    const fragment = decodeURIComponent(target.hash.slice(1));
    if (fragment && pages.has(path) && !pages.get(path).ids.has(fragment)) {
      errors.push(`${url.pathname}: missing anchor ${href}`);
    }
  }
}

if (errors.length) {
  console.error([...new Set(errors)].join('\n'));
  process.exitCode = 1;
} else {
  console.log(`Checked ${checked} internal links and assets across ${pages.size} pages.`);
}
