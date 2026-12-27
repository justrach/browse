#!/usr/bin/env node
// node tools/make-guides.mjs [--from strips] [--seed pacific] [--out folder] [names...]
// Without --from, render the 3D characters locally in Blender.
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: { from: { type: 'string' }, out: { type: 'string' }, seed: { type: 'string', default: 'pacific' } }
});
const names = positionals.length ? positionals : ['scout', 'tally', 'pip', 'atlas', 'echo', 'muse', 'sage', 'patch'];
if (!names.every(name => /^[a-z][a-z0-9-]{0,31}$/.test(name))) throw new Error('Use lowercase agent IDs');
const output = values.out ?? fileURLToPath(new URL('../Resources/Guides/', import.meta.url));
const size = 192, count = 24, seconds = 1.7;
const still = k => ({ a: 0, k });
const transform = {
    o: still(100), r: still(0), a: still([0, 0, 0]),
    p: still([0, 0, 0]), s: still([100, 100, 100]),
};

function exportGuide(name, temp) {
    const source = values.from ?? temp;
    const strip = join(source, name + '-strip.png');
    const file = existsSync(strip) ? strip : join(source, name + '-motion-v1.webp');
    const dimensions = execFileSync('magick', ['identify', '-format', '%wx%h', file], {encoding:'utf8'});
    if (dimensions !== `${size * count}x${size}`) throw new Error('Unexpected strip dimensions for ' + file);
    // Clear the virtual canvas left by +append before tiling. Each frame
    // gets its own indexed palette, including transparent edge pixels.
    execFileSync('magick', [file, '+repage', '-crop', `${size}x${size}`, '+repage',
        '-strip', '+dither', '-colors', '256', '-define', 'png:compression-level=9',
        join(temp, name + '-%d.png')]);

    const animation = {
        v: '5.12.2', nm: name[0].toUpperCase() + name.slice(1), ddd: 0,
        w: size, h: size, fr: count / seconds, ip: 0, op: count, assets: [], layers: [],
    };
    for (let i = 0; i < count; i++) {
        const data = readFileSync(join(temp, name + '-' + i + '.png'), 'base64');
        const id = 'image_' + i;
        animation.assets.push({
            id, w: size, h: size, u: '', e: 1, p: 'data:image/png;base64,' + data,
        });
        animation.layers.push({
            ty: 2, ind: i + 1, nm: name + ' ' + (i + 1), refId: id,
            ip: i, op: i + 1, st: i, sr: 1, ks: transform, ddd: 0, ao: 0, bm: 0,
        });
    }
    writeFileSync(join(output, name + '.json'), JSON.stringify(animation) + '\n');
}

mkdirSync(output, {recursive:true});
const temp = mkdtempSync(join(tmpdir(), 'browse-guides-'));
try {
    if (!values.from) {
        const blender = process.env.BLENDER || '/Applications/Blender.app/Contents/MacOS/Blender';
        const scene = fileURLToPath(new URL('./guide-scene.py', import.meta.url));
        execFileSync(blender, ['-b', '--factory-startup', '--python-exit-code', '1', '-P', scene, '--', ...names], {
            env: { ...process.env, FRAME_DIR: temp, MOTION: '1', GUIDE_SEED: values.seed }, stdio: 'inherit'
        });
        for (const name of names) {
            const frames = Array.from({ length: count }, (_, i) => join(temp, name + String(i).padStart(2, '0') + '.png'));
            execFileSync('magick', [...frames, '-resize', `${size}x${size}`, '+append', join(temp, name + '-strip.png')]);
        }
    }
    for (const name of names) exportGuide(name, temp);
} finally {
    rmSync(temp, {recursive:true, force:true});
}
