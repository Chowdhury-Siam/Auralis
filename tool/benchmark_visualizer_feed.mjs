// Compare the original and current bridge on the same synthetic 1024-sample feeds.
// Usage: node tool/benchmark_visualizer_feed.mjs /path/to/original/bridge.js
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {performance} from 'node:perf_hooks';

const current = new URL('../assets/visualizer/bridge.js', import.meta.url);
const baseline = process.argv[2] ?? current;
const frames = Array.from({length: 64}, (_, frame) => {
  const samples = Buffer.alloc(1024);
  for (let i = 0; i < samples.length; i++) {
    samples[i] = Math.round(128 + 80 * Math.sin((i + frame * 91) * .13) +
      12 * Math.cos(i * .31));
  }
  return samples.toString('base64');
});

function harness(path) {
  const createHarness = new Function('frames', 'atob', 'realPerformance', `
    let now = 0, analyzer;
    const performance = {now: () => now};
    const elements = new Map(['status', 'milk', 'spectrum', 'surface'].map(id =>
      [id, {style: {}, clientWidth: 400, clientHeight: 240, addEventListener() {}}]));
    const document = {getElementById: id => elements.get(id), addEventListener() {}};
    const window = {
      devicePixelRatio: 1, addEventListener() {},
      AudioContext: class { suspend() { return Promise.resolve(); } },
    };
    const AudioMotionAnalyzer = class {
      constructor() { analyzer = this; this._analyzer = [{}]; this.options = {}; }
      start() {} stop() {} registerGradient() {} setOptions() {} setCanvasSize() {}
    };
    const cancelAnimationFrame = () => {};
    const ResizeObserver = class { observe() {} };
    ${fs.readFileSync(path, 'utf8')}
    const api = window.auralisVisuals;
    api.configure({mode: 'spectrum', active: true, mobile: true});
    return count => {
      const start = realPerformance.now();
      for (let i = 0; i < count; i++) {
        now += 1000 / 30;
        api.feed(frames[i % frames.length], 44100);
      }
      const elapsed = realPerformance.now() - start;
      const bins = new Float32Array(512);
      analyzer._analyzer[0].getFloatFrequencyData(bins);
      return {elapsed, bins: Array.from(bins)};
    }
  `);
  return createHarness(frames, atob, performance);
}

const before = harness(baseline), after = harness(current);
const original = before(4500).bins;
assert(original.some(value => value > -30), 'The fixture must produce visible bins.');
assert.deepEqual(original, after(4500).bins);
const trials = [[], []];
for (let i = 0; i < 9; i++) {
  for (const index of i % 2 === 0 ? [0, 1] : [1, 0]) {
    const result = [before, after][index](4500);
    trials[index].push(result.elapsed * 1000 / 4500);
  }
}
for (const [index, values] of trials.entries()) {
  values.sort((a, b) => a - b);
  console.log(`${['baseline', 'current'][index]}: median ${values[4].toFixed(2)} µs/feed, ` +
    `slowest trial mean ${values.at(-1).toFixed(2)} µs/feed`);
}
