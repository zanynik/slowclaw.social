// Painted pictures of published pieces. A drawing is text; a painted picture is a file that a drawing only names by its SHA-256
// (supabase/migrations/20261231030000_painted_pictures.sql). It goes into a copy for drawing, never into a page.
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';

const PAINTED = /<image href="picture:([0-9a-f]{64})" width="1080" height="1350"\/>/g;

/** The drawing without them, for the check that forbids every other image. */
export const plain = svg => typeof svg === 'string' ? svg.replace(PAINTED, '') : svg;

async function read(address) {
  for (let i = 0; i < 3; i++) {
    const res = await fetch(address).catch(() => null);
    if (res?.ok) return Buffer.from(await res.arrayBuffer());
  }
  return null;
}

/** With the files put in. Null when one is missing: then the piece is shown as text. `from` is where they are, or a file for the tests. */
export async function filled(svg, piece, from) {
  if (typeof svg !== 'string') return svg;
  for (const [image, hash] of svg.matchAll(PAINTED)) {
    const file = from.startsWith('https:') ? await read(`${from}/${piece}/${hash}.jpg`) : await readFile(from);
    if (!file || createHash('sha256').update(file).digest('hex') !== hash) { console.warn(`A painted picture of ${piece} is missing.`); return null; }
    svg = svg.replaceAll(image, image.replace(`picture:${hash}`, `data:image/jpeg;base64,${file.toString('base64')}`));
  }
  return svg;
}
