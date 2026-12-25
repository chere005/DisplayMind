// Windows/Resources/App.ico, drawn from assets/logo.svg by MindSuite's one renderer (the sibling checkout's
// tools/make-app-icons.mjs), with a picture for every size Windows asks for. The notification area wants 20 px at 125 %
// display scale and 24 px at 150 %; without them it shrinks the 32 px picture and blurs the letters.
//   node Windows/tools/make-icon.cjs                    draw App.ico again (after a change of the mark)
//   node Windows/tools/make-icon.cjs --check [exe...]   every size is in App.ico and in each exe
// MindSuite's tools/check-icons.mjs --root <this repo> also compares each picture with the mark; --check runs it when it is there.
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const SIZES = [16, 20, 24, 32, 40, 48, 64, 128, 256];
const root = path.join(__dirname, '../..');
const destination = path.join(__dirname, '../Resources/App.ico');
const suite = path.join(process.env.MINDSUITE_ROOT || path.join(root, '../MindSuite'), 'tools');
const run = (tool, ...args) => {
	const result = spawnSync(process.execPath, [path.join(suite, tool), ...args], { stdio: 'inherit', windowsHide: true });
	if (result.status !== 0) throw new Error(`${tool} failed`);
};
function pictures(icon) {
	if (icon.readUInt32LE(0) !== 0x10000) throw new Error('App.ico is not an icon file');
	return Array.from({ length: icon.readUInt16LE(4) }, (_, i) => {
		const entry = 6 + 16 * i, offset = icon.readUInt32LE(entry + 12);
		return [icon[entry] || 256, icon.subarray(offset, offset + icon.readUInt32LE(entry + 8))];
	});
}
if (process.argv[2] === '--check') {
	const entries = pictures(fs.readFileSync(destination));
	if (entries.map(([size]) => size).join() !== SIZES.join()) throw new Error(`App.ico must hold ${SIZES.join(', ')} px. Run node Windows/tools/make-icon.cjs from the repository root.`);
	for (const file of process.argv.slice(3)) {
		const exe = fs.readFileSync(file);
		for (const [size, data] of entries) {
			if (!exe.includes(data)) throw new Error(`${file} is missing the current ${size} px icon. Rebuild it.`);
		}
	}
	if (fs.existsSync(path.join(suite, 'check-icons.mjs'))) run('check-icons.mjs', '--root', root);
} else {
	if (!fs.existsSync(path.join(suite, 'make-app-icons.mjs'))) throw new Error('Clone MindSuite beside this repository (or set MINDSUITE_ROOT) to draw the icon.');
	run('make-app-icons.mjs', '--svg', path.join(root, 'assets/logo.svg'), '--ico', destination);
}
