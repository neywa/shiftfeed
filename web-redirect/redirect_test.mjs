// Checks the old-URL redirect stub. Not published: the workflow excludes it.
// Run from the repo root: node web-redirect/redirect_test.mjs
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = dirname(fileURLToPath(import.meta.url));
const index = readFileSync(join(dir, 'index.html'), 'utf8');
const notFound = readFileSync(join(dir, '404.html'), 'utf8');

let failures = 0;
function check(name, ok, detail = '') {
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? '  ' + detail : ''}`);
  if (!ok) failures++;
}

const m = index.match(/\/\/ redirect-target:begin\n([\s\S]*?)\/\/ redirect-target:end/);
if (!m) {
  console.log('FAIL  redirectTarget markers not found in index.html');
  process.exit(1);
}
const redirectTarget = new Function(`${m[1]}; return redirectTarget;`)();

const q = '?a=1';
const h = '#access_token=abc';
const cases = [
  ['/shiftfeed/', '', '', 'https://shiftfeed.tech/'],
  ['/shiftfeed', '', '', 'https://shiftfeed.tech/'],
  ['/shiftfeed/x/y', '', '', 'https://shiftfeed.tech/x/y'],
  ['/shiftfeed/', q, h, 'https://shiftfeed.tech/?a=1#access_token=abc'],
  ['/shiftfeed', q, h, 'https://shiftfeed.tech/?a=1#access_token=abc'],
  ['/shiftfeed/x/y', q, h, 'https://shiftfeed.tech/x/y?a=1#access_token=abc'],
  ['/shiftfeedx', '', '', 'https://shiftfeed.tech/shiftfeedx'],
];
for (const [path, search, hash, want] of cases) {
  const got = redirectTarget(path, search, hash);
  check(`map ${JSON.stringify(path + search + hash)}`, got === want, `-> ${got}`);
}

check('404.html is identical to index.html', notFound === index);
check('no robots noindex', !/noindex/i.test(index));
check('canonical is https://shiftfeed.tech/',
  index.includes('<link rel="canonical" href="https://shiftfeed.tech/">'));
check('meta refresh fallback',
  index.includes('<meta http-equiv="refresh" content="0; url=https://shiftfeed.tech/">'));
check('visible fallback link',
  />ShiftFeed has moved to <a href="https:\/\/shiftfeed.tech\/">shiftfeed.tech<\/a>/.test(index));
check('uses location.replace', index.includes('location.replace(redirectTarget('));
check('no external scripts, stylesheets or fonts',
  !/<script[^>]*\ssrc=/i.test(index) && !/<link[^>]*rel="(stylesheet|preload|preconnect)"/i.test(index)
    && !/@import|@font-face|url\(/i.test(index));

console.log(failures ? `\n${failures} failed` : '\nall passed');
process.exit(failures ? 1 : 0);
