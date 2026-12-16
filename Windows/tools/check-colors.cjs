// Keep the native palette in sync without requiring a JSON reader at runtime.
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { roles, colors } = require('../../palette/palette.json');
const source = file => readFileSync(join(__dirname, '..', 'src', file), 'utf8');
const values = text => Array.from(text.matchAll(/RGB\((\d+),\s*(\d+),\s*(\d+)\)/g),
	([_, r, g, b]) => '#' + [r, g, b].map(n => Number(n).toString(16).padStart(2, '0')).join(''));
const modes = ['dark', 'light'];
const fields = ['background', 'sidebar', 'surface', 'border', 'text', 'text-muted',
	'accent', 'selection-background', 'button', 'fill', 'warning'];
const kit = source('ui_kit.hpp').match(/inline Palette palette\(bool dark\) \{([^}]*\}[^}]*\})/);
assert.deepEqual(values(kit[1]), modes.flatMap(mode => fields.map(key => roles[key][mode])), 'window and updater palette');
const tray = source('ui.cpp').match(/static COLORREF menuSectionColor\([^)]*\) \{([^}]+)\}/);
assert.deepEqual(values(tray[1]), modes.map(mode => colors.purple[mode]), 'tray heading colors');
