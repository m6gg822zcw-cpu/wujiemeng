// Representative DOM contract test, not a live tags.gallery or WKWebView test.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const swift = fs.readFileSync(path.join(__dirname, '../App/BrowserEngine.swift'), 'utf8');
const script = swift.split('static let snapshotScript = """')[1].split('"""')[0].replaceAll('\\\\', '\\');
function element(tag, text, attrs = {}) {
  return {
    tagName: tag, innerText: text, type: '', value: '', href: attrs.href || '',
    getAttribute: k => attrs[k] ?? null,
    setAttribute(k, v) { attrs[k] = v; },
    getBoundingClientRect: () => ({width: 100, height: 30}),
    parentElement: {innerText: text}
  };
}
const button = element('BUTTON', 'COPY', {'data-clipboard-text': 'test artist'});
const code = element('CODE', '0.80::test artist::, 1girl');
const link = element('A', 'Next', {href: 'https://tags.gallery/zh-cn/v4-5?p=2'});
const document = {
  title: 'Fixture',
  body: {innerText: '画师法典\ntest artistCOPY\nother artist COPY'},
  querySelectorAll(query) {
    if (query.startsWith('pre,code,')) return [code];
    if (query.startsWith('[data-clipboard')) return [button];
    return [button, link];
  }
};
const context = {document, location: {href: 'https://tags.gallery/zh-cn/v4-5'}, Set};
const result = vm.runInNewContext('(function(){' + script + '})()', context);
assert.equal(result.url, context.location.href);
assert.equal(result.candidates[0].tag, 'test artist');
assert.ok(result.candidates.some(x => x.tag === 'other artist'));
assert.equal(result.artistStrings.length, 1);
assert.equal(result.elements[1].id, '1');
assert.equal(result.elements[1].href, link.href);
console.log('PASS DOM extractor: clipboard, COPY labels, weighted strings, element IDs, source URL');

document.body.innerText = '明亮水彩\n1.25::artist:first::, [artist:second]';
const mix = vm.runInNewContext('(function(){' + script + '})()', context);
assert.ok(mix.artistStrings.includes('1.25::artist:first::, [artist:second]'));
assert.equal(mix.weights.find(x => x.tag === 'artist:first').weight, 1.25);
assert.ok(mix.weights.find(x => x.tag === 'artist:second').weight < 1);

function articlePage(url, innerText, {query = '', groups = {}, headings = []} = {}) {
  const root = {
    innerText,
    querySelectorAll(selector) {
      if (selector.startsWith('h1,')) return headings.map(text => element('H2', text));
      return groups[selector] || [];
    }
  };
  const doc = {
    body: root, title: 'Source fixture',
    querySelector: selector => selector.startsWith('.markdown-body') ? root : null,
    querySelectorAll: () => []
  };
  return vm.runInNewContext('(function(){' + script + '})()', {
    document: doc, location: new URL(url), searchTerm: query, Set
  });
}

const late = articlePage('https://example.org/recipes', [
  ...Array.from({length: 900}, (_, i) => 'Unrelated heading from the catalog ' + i),
  '雨夜透明水彩', '1.35::artist:alpha, [artist:beta]::, -1::artist:excluded::',
  'Negative prompt', 'artist:negative_only', 'Negative prompt: artist:also_excluded',
  '正向', '0.7::artist:gamma::'
].join('\n'), {query:'雨夜透明水彩'});
assert.equal(late.matched, true);
assert.equal(late.weights.find(w => w.tag === 'artist:alpha').weight, 1.35);
assert.ok(Math.abs(late.weights.find(w => w.tag === 'artist:beta').weight - 1.35 / 1.05) < 1e-9);
assert.ok(late.candidates.some(x => x.tag === 'artist:gamma'));
assert.ok(late.candidates.every(x => !/exclude|negative/.test(x.tag)));
assert.ok(!late.proofText.includes('artist:negative_only'));
const miss = articlePage('https://example.org/', '1.2::artist:old::', {query:'画风不匹配'});
assert.equal(miss.matched, false);
assert.equal(miss.candidates.length, 0);

const cells = ['1', '甲画师 + beta + gamma', '1.3 / 0.8 / 0.4', '清透'];
const row = {querySelectorAll: () => cells.map(x => element('TD', x))};
const table = {querySelector: () => ({innerText:'组合\t比例\t说明'}), querySelectorAll: () => [row]};
const ratios = articlePage('https://github.com/renchonghan/NAI-Grimoire', 'artist:beta, watercolor\n' + cells.join('\t'), {groups:{'table':[table]}});
assert.equal(ratios.tables[0].ratio, cells[2]);
assert.ok(ratios.weights.some(x => x.tag === 'artist:beta' && x.weight === 0.8));
assert.ok(!ratios.candidates.some(x => x.tag === 'artist:gamma'));
assert.ok(!ratios.candidates.some(x => x.tag.includes('甲')));
const spells = articlePage('https://myspellstorage.com/example', 'アーティスト名１: red_brush アーティスト名2: blue_brush\n参照強度= 0.3');
assert.equal(spells.candidates.length, 2);
assert.equal(spells.weights.length, 0);
const guide = articlePage('https://sese2000ai.com/example', '複数の作家名を混ぜる\nred brush, blue brush, 1girl, blonde hair');
assert.equal(guide.candidates.length, 2);
assert.ok(!guide.candidates.some(x => x.tag.includes('1girl')));
console.log('PASS source adapters: grouped weights, negative sections, long-page search, ratio table and artist pairs');

const extensionDir = path.join(__dirname, '../Extensions/artist-source-picker');
const manifest = JSON.parse(fs.readFileSync(path.join(extensionDir, 'manifest.json'), 'utf8'));
assert.equal(manifest.apiVersion, 1);
assert.equal(manifest.kind, 'plugin');
assert.deepEqual(manifest.hooks, ['analysis']);
const extension = fs.readFileSync(path.join(extensionDir, manifest.entry), 'utf8');
const recommend = (id, sources = []) => vm.runInNewContext(extension + '\nanalyze(input)', {
  input: {targetNAI:{id, sources}, goal:'按参考图找画师串'}
});
const on45 = recommend('nai-diffusion-4-5-curated');
const on4 = recommend('nai-diffusion-4-full');
assert.equal(on45.split('\n')[2].split(' | ')[0], '社区 V4.5 画师串');
assert.equal(on4.split('\n')[2].split(' | ')[0], 'MySpellStorage 画风合成');
assert.equal((on45.match(/https:\/\//g) || []).length, 5);
assert.ok(on45.length < 1600);
assert.ok(!recommend('nai-diffusion-5-full', [{id:'grimoire'}]).includes('https://'));
console.log('PASS v1.5.0 import manifest and source suggestions by model');
