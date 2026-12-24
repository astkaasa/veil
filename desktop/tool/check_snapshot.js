// Run with node desktop/tool/check_snapshot.js. Exercise the JS actually shipped.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const script = fs.readFileSync(__dirname + '/../../lib/player_snapshot.dart', 'utf8')
  .split("const playerSnapshot = r'''")[1].split("'''")[0];
const current = 'https://surrit.com/current/index.m3u8';
const unrelated = 'https://surrit.com/related/master.m3u8';
const video = { currentSrc: current, closest: () => null, querySelectorAll: () => [] };
function read(videos, hls) {
  const result = vm.runInNewContext(script, {
    document: { title: '', querySelector: () => null, querySelectorAll: () => videos },
    location: { href: 'https://missav.ws/cn/sample-001' },
    window: { hls }, navigator: { userAgent: 'fixture' },
    performance: { getEntriesByType: () => [{name: unrelated}] }
  });
  return JSON.parse(result)?.stream;
}
assert.equal(read([video]), current);
assert.equal(read([video, {...video}]), undefined);
video.currentSrc = 'blob:test';
assert.equal(read([video], {media: {}, url: unrelated}), undefined);
assert.equal(read([video], {media: video, url: current}), current);
assert.equal(read([video], {media: video, url: current.replace('index','preview')}), undefined);

assert.equal(read([video], {media: video, levels: [{url:[current]}], currentLevel:0}), current);
assert.equal(read([video], {media: {}, levels: [{url:[unrelated]}], currentLevel:0}), undefined);
assert.equal(read([{...video, src:current, closest:()=>true}]),undefined);
