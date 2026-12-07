// Offline bridge tests. Synthetic tones are test input only, not app playback.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import vm from 'node:vm';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import {butterchurnAudio} from './visualizer-audio-fixture.mjs';
import inspectPreset from './visualizer-preset-quality.cjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const source = fs.readFileSync(`${root}assets/visualizer/bridge.js`, 'utf8');
let time = 0, nextFrame = 0, destroyed = false, renders = 0, lastWave;
let resizeCallback, windowResizeCallback, visibilityCallback, rendererSize, createdSize, mesh;
let presetReads=0, renderCost=0, trigCalls=0;
const {audio,levels}=butterchurnAudio();
const transform=audio.fft.timeToFrequencyDomain.bind(audio.fft);
let transforms=0;
audio.fft.timeToFrequencyDomain=samples=>{
  transforms++;
  return transform(samples);
};
let lastLevels, lastPreset, lastEquation, lastElapsed;
const registered = new Map();
const presetA='Martin - charisma', presetB='Martin - acid wiring';
const removedStock='Geiss - Spiral Artifact';
const testPresets={
  [presetA]:{id:'A',baseVals:{zoom:1,wave_scale:1,warp:.1,rot:0},frame_eqs_str:''},
  [presetB]:{id:'B',baseVals:{zoom:1,wave_scale:1,warp:.1,rot:0},frame_eqs_str:''},
  [removedStock]:{id:'excluded',baseVals:{},frame_eqs_str:''},
};
const math=Object.create(Math);
math.cos=value=>{trigCalls++;return Math.cos(value);};
math.sin=value=>{trigCalls++;return Math.sin(value);};
const callbacks = new Map(), messages = [], loaded = [], blends = [];
const elements = new Map(['status','milk','spectrum','surface'].map(id => [id, {
  style: {}, clientWidth: 800, clientHeight: 500,
  addEventListener() {}, getContext() { return null; },
}]));
class Analyzer {
  static current;
  constructor(_, options) {
    this.options = options;
    this._analyzer = [{}, {}];
    this._bars = [{peak:[0,0],hold:[0,0],alpha:[0,0],value:[0,0]}];
    Analyzer.current = this;
  }
  registerGradient(name, options) { registered.set(name, options); }
  setOptions(options) { Object.assign(this.options, options); }
  setCanvasSize(width, height) { this.size = [width, height]; }
  start() { this.running = true; }
  stop() { this.running = false; }
  destroy() { destroyed = true; }
}
const engine = {
  audio, renderer:{audioLevels:levels},
  loadPreset(preset, blend) { loaded.push(preset.id);blends.push(blend);lastPreset=preset; },
  setRendererSize(width, height, options) {
    assert(width <= 4096); assert(height <= 4096);
    assert(width*height <= 8388608+4096);
    rendererSize = [width, height];
    mesh = options;
  },
  render(options) {
    renders++; lastWave = [...options.audioLevels.timeByteArray];time+=renderCost;
    const input=options.audioLevels;
    audio.updateAudio(input.timeByteArray,input.timeByteArrayL,input.timeByteArrayR);
    levels.updateAudioLevels(30,renders);
    lastLevels={instant:[...levels.val],smooth:[...levels.att]};
    lastElapsed=options.elapsedTime;
    assert(Number.isFinite(lastElapsed) && lastElapsed>=.001 && lastElapsed<=.1,
      'Every renderer frame needs a positive bounded elapsedTime');
    const vars={...lastPreset.baseVals,bass:levels.bass,bass_att:levels.bass_att,
      mid:levels.mid,mid_att:levels.mid_att,treb:levels.treb,treb_att:levels.treb_att};
    lastEquation=new Function('a',lastPreset.frame_eqs_str+'\nreturn a;')(vars);
  },
};
const sandbox = {
  Uint8Array, Float32Array, Float64Array, Math:math, Number, String, JSON, Error,
  setTimeout, clearTimeout, queueMicrotask,
  performance: {now: () => time},
  requestAnimationFrame(fn) { callbacks.set(++nextFrame, fn); return nextFrame; },
  cancelAnimationFrame(id) { callbacks.delete(id); },
  atob: value => Buffer.from(value, 'base64').toString('binary'),
  document: {
    getElementById: id => elements.get(id),
    addEventListener(event, callback) {
      if (event==='visibilitychange') visibilityCallback=callback;
    }, hidden: false,
  },
  ResizeObserver: class {
    constructor(callback) { resizeCallback = callback; }
    observe() {} disconnect() {}
  },
  butterchurn: {default: {createVisualizer: (_, canvas, options) => {
    createdSize=[options.width,options.height];
    assert.deepEqual([canvas.width,canvas.height],createdSize);
    return engine;
  }}},
  butterchurnPresets: {getPresets: () => {presetReads++;return testPresets;}},
  AudioMotionAnalyzer: Analyzer,
};
sandbox.window = {
  devicePixelRatio: 1,
  AuralisVisuals: {postMessage: message => messages.push(JSON.parse(message))},
  AudioContext: class {
    sampleRate = 44100;
    suspend() { return Promise.resolve(); }
    close() { return Promise.resolve(); }
  },
  addEventListener(event, callback) {
    if (event==='resize') windowResizeCallback=callback;
  },
  removeEventListener() {},
};
vm.runInNewContext(source, sandbox);
const api = sandbox.window.auralisVisuals;
function advance(ms) {
  time += ms;
  const work = [...callbacks.values()];
  callbacks.clear();
  for (const fn of work) fn(time);
}
function tone(frequency, amplitude=100, offset=0) {
  return Buffer.from(Array.from({length:1024}, (_, i) =>
    Math.round(128+amplitude*Math.sin(2*Math.PI*frequency*(i+offset)/44100)))).toString('base64');
}
assert.equal(messages[0].type, 'ready');
assert.equal(presetReads,0,'Preset data must stay lazy until animated visuals are selected');
api.configure({mode:'spectrum',active:true});
assert.equal(presetReads,0,'Spectrum must not parse the preset pack');
assert.deepEqual(Analyzer.current.size, [800,500]);
assert.equal(Analyzer.current.options.loRes,false, 'Desktop Spectrum preserves display resolution');
assert.equal(registered.size,10);
assert.equal(callbacks.size,0,'Spectrum must use only the analyzer animation loop');
for (const fps of [23,29,90,100,120,144]) {
  api.configure({fps,spectrum:'led',palette:'sakura'});
  assert.equal(Analyzer.current.options.maxFPS,fps);
  assert(Analyzer.current.options.ledBars);
  assert.equal(Analyzer.current.options.gradient,'sakura');
}
for (const element of elements.values()) {
  element.clientWidth=1200;element.clientHeight=675;
}
resizeCallback();
assert.deepEqual(Analyzer.current.size,[1200,675], 'Spectrum follows expanded panel dimensions');
const bootstrapTrigCalls=trigCalls;
api.feed(tone(1000), 44100);
assert.equal(trigCalls,bootstrapTrigCalls,'FFT tables must be precomputed, not trig-heavy per sample');
const bins = new Float32Array(512);
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
const peak = bins.indexOf(Math.max(...bins));
assert(Math.abs(peak * 44100/1024 - 1000) < 50, 'FFT must follow captured tone');
assert(bins[peak]>-30,'Spectrum attack should follow real transients promptly');
const attack=bins[peak];
api.feed(Buffer.alloc(1024,128).toString('base64'),44100);
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
assert(bins[peak]<attack && bins[peak]>-100,'Release must decay rather than flicker to silence');
assert(Analyzer.current.running);
const marker=Analyzer.current._bars[0];
marker.peak[0]=.9;
marker.hold[0]=30;
advance(250);
const sampleRate=48000, newFrequency=2200;
const moved=new Float32Array(2048).map((_,i)=>
  .35*Math.sin(2*Math.PI*newFrequency*i/sampleRate));
api.feed(Buffer.from(moved.buffer).toString('base64'),sampleRate,{format:'float32le'});
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
const movedPeak=bins.indexOf(Math.max(...bins));
assert(Math.abs(movedPeak*44100/1024-newFrequency)<45,
  'A 48 kHz source must land in the correct labelled Spectrum band');
assert(bins[peak]<-60 && marker.peak[0]===0 && marker.hold[0]===0,
  'Data after a capture gap must drop old bins and peak markers');

const {minDecibels,maxDecibels}=Analyzer.current.options;
assert(minDecibels>=-68 && maxDecibels>=-4,'Keep a useful display range for dense mixes');
for (let i=0;i<20;i++) { advance(25);api.feed(tone(1000,2,i*1102),44100); }
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
const quietPeak=bins[peak];
assert(quietPeak>minDecibels+24 && quietPeak<maxDecibels,
  `Quiet tones should remain visible without filling the bars (${quietPeak} dB)`);
let seed=3245;
for (let frame=0;frame<20;frame++) {
  const noise=Buffer.alloc(1024);
  for (let i=0;i<noise.length;i++) {
    seed=(Math.imul(seed,1664525)+1013904223)>>>0;
    noise[i]=127+(seed%3);
  }
  advance(25);api.feed(noise.toString('base64'),44100);
}
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
assert(Math.max(...bins)<minDecibels,`One-count waveform noise must not paint active bars (${Math.max(...bins)} dB)`);

let androidPeak;
for (const [deviceVolume,gain] of [[12,1],[8,.3],[4,.08],[12,1]]) {
  for (let i=0;i<20;i++) {
    advance(25);
    api.feed(tone(1000,64*gain),44100,{deviceVolume,gain});
  }
  Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
  androidPeak ??= bins[peak];
  assert(Math.abs(bins[peak]-androidPeak)<1,'Android volume must preserve Spectrum levels');
}

api.configure({mode:'spectrum',spectrum:'radial',palette:'classic',active:true});
assert(Analyzer.current.options.radial);
assert.equal(Analyzer.current.options.gradient,'classic');
api.configure({mode:'visualizer',active:true,cycle:true,songMotion:false,cycleSeconds:15,fps:30});
assert.equal(presetReads,1);
assert.deepEqual(messages.find(message => message.type==='presets').presets, [presetA,presetB],
  'Only curated stock presets may appear in the picker and rotation');
assert.equal(inspectPreset({frame_eqs_str:"a['rot'] = a['time'];"}), 'No authored beat response');
assert.equal(inspectPreset({baseVals:{wave_a:0,mv_a:0},frame_eqs_str:'a.zoom=a.bass;'}),
  'No visible drawing layer');
assert.equal(inspectPreset({frame_eqs_str:'a.zoom+=a.bass_att;'}), null);
assert.equal(inspectPreset({waves:[{baseVals:{enabled:1},point_eqs_str:'a.y=.5+a.value1;'}]}), null);

assert.deepEqual(createdSize,[1200,675], 'Initial render targets must also use the full drawing size');
assert.deepEqual([elements.get('milk').width,elements.get('milk').height],[1200,675],
  'The visible animated canvas must not retain its default 300 by 150 buffer');
for (const ratio of [1,1.25,2,3]) {
  sandbox.window.devicePixelRatio=ratio;
  windowResizeCallback();
  assert.deepEqual(rendererSize ?? createdSize,[Math.round(1200*ratio),Math.round(675*ratio)],
    'Animated visuals must track the physical pixel density');
}
for (const element of elements.values()) {
  element.clientWidth=10000;element.clientHeight=5000;
}
sandbox.window.devicePixelRatio=4;
resizeCallback();
assert.deepEqual(rendererSize,[4096,2048], 'Huge surfaces still obey the safety budget');
for (const element of elements.values()) {
  element.clientWidth=1200;element.clientHeight=675;
}
sandbox.window.devicePixelRatio=1;
resizeCallback();
api.feed(tone(440),44100);
Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
assert(bins.every(value=>value===-100),'Animated energy analysis must skip unused Spectrum decibel/smoothing work');
const firstTransform=transforms;
advance(40);
assert.equal(transforms-firstTransform,1,'Three identical mono inputs need only one Butterchurn FFT');
assert.deepEqual(audio.freqArrayL,transform(audio.timeByteArraySignedL));
assert.deepEqual(audio.freqArrayR,transform(audio.timeByteArraySignedR));
advance(34);
assert.equal(transforms-firstTransform,1,'A reused capture must not repeat its FFT');
assert(renders > 0);
assert(lastWave.some(sample => sample !== 128), 'Render consumes actual input samples');
assert.equal(Math.max(...lastWave),228,'Captured samples must reach Butterchurn without artificial gain');
advance(300);
assert(lastWave.every(sample => sample === 128), 'Stale audio must become silence');
advance(19000);
assert.equal(loaded.at(-1), 'B');
api.step(-1);
assert.equal(loaded.at(-1), 'A');
api.configure({active:false});
assert.equal(callbacks.size, 0);
const count = renders;
advance(1000);
assert.equal(renders,count);
api.configure({mode:'visualizer',active:true,cycle:false,mobile:true,fps:30});
const sharpWidth=rendererSize[0];
assert(sharpWidth<=960);
assert.deepEqual([mesh.meshWidth,mesh.meshHeight],[36,27]);
renderCost=30;
for (let i=0;i<90;i++) advance(34);
assert(rendererSize[0]<sharpWidth,'Slow phone frames should reduce only animated pixel work');
assert(rendererSize[0]>=sharpWidth*.5-1,'Adaptive quality has a lower bound');
assert(mesh.meshWidth<36,'A heavy preset must also run its equations on fewer mesh points');
renderCost=0;
for (let i=0;i<500;i++) advance(34);
assert.equal(rendererSize[0],sharpWidth,'Phone quality should recover when there is headroom');
for (const element of elements.values()) {
  element.clientWidth=2000;element.clientHeight=1500;
}
sandbox.window.devicePixelRatio=2;
resizeCallback();
assert(rendererSize[0]<=960 && rendererSize[1]<=960);
assert(rendererSize[0]*rendererSize[1]<=400000+1024,'Phones need a separate GPU pixel budget');
sandbox.window.devicePixelRatio=4;
api.configure({mode:'spectrum',active:true});
assert.equal(Analyzer.current.options.loRes,true,'Phone Spectrum uses a lower drawing resolution');
const [spectrumWidth,spectrumHeight]=Analyzer.current.size;
assert(spectrumWidth*spectrumHeight*4<=320000+1024,'Dense phones cap Spectrum backing pixels');
assert(Math.abs(spectrumWidth/spectrumHeight-4/3)<.01,'The Spectrum keeps the panel aspect ratio');
assert.equal(Analyzer.current.options.radial,true,'The mobile pixel budget preserves radial rendering');
const drawSpectrum=cost=>{
  time+=34;
  const timestamp=time;
  Analyzer.current._analyzer[0].getFloatFrequencyData(bins);
  time+=cost;
  Analyzer.current.options.onCanvasDraw(Analyzer.current,{timestamp});
};
for (let i=0;i<45;i++) drawSpectrum(25);
assert.equal(Analyzer.current.size[0],spectrumWidth,'Spectrum does not resize inside a draw');
await Promise.resolve();
assert(Analyzer.current.size[0]<spectrumWidth,'Spectrum reduces canvas work under load');
for (let i=0;i<500;i++) drawSpectrum(0);
await Promise.resolve();
assert.equal(Analyzer.current.size[0],spectrumWidth,'Spectrum recovers detail when frames run on time');
for (const element of elements.values()) {
  element.clientWidth=1200;element.clientHeight=675;
}
sandbox.window.devicePixelRatio=1;
api.configure({mode:'visualizer',active:true,mobile:false,fps:30});
const paced=renders;
for (let i=0;i<60;i++) advance(16.5);
assert(renders-paced>=28 && renders-paced<=31,'30 FPS pacing must not drift down to 20 FPS');
const desktopSharp=rendererSize[0];
api.configure({fps:144,cycle:false});
for (let i=0;i<180;i++) advance(1000/60);
assert.equal(rendererSize[0],desktopSharp,'A 60 Hz display keeps sharp visuals with a 144 FPS limit');
renderCost=15;
for (let i=0;i<100;i++) advance(1000/60);
assert(rendererSize[0]<desktopSharp,'Costly Windows presets must reduce animated pixel work');
renderCost=0;
for (let i=0;i<1200;i++) advance(1000/60);
assert.equal(rendererSize[0],desktopSharp,'Windows recovers the full drawing size when frames are fast again');
api.configure({mode:'visualizer',active:true,cycle:false,fps:30});
for (let i=0;i<25;i++) {
  api.feed(tone(90,20),44100);advance(50);
}
assert.equal(Math.max(...lastWave),148,'Steady input must not create a repeating artificial beat');
api.feed(tone(90,100),44100);advance(34);
assert(lastLevels.instant[0]>.5,'A real bass/energy onset should reach the preset equations');
assert.equal(Math.max(...lastWave),228,'Energy response must not clip or inflate the waveform');
api.feed(tone(90,127),44100);advance(34);
assert(Math.max(...lastWave)<=255 && Math.min(...lastWave)>=1,
  'Transient emphasis must respect available sample headroom');
api.feed(Buffer.alloc(1024,128).toString('base64'),44100);advance(34);
assert(lastWave.every(sample=>sample===128),'Live silence must stay silent, not generate pulses');
// Android as-played capture can have only a few quantization steps at low volume.
// Such attacks still need to cross the pack's authored beat thresholds.
api.configure({mode:'visualizer',active:true,cycle:false,songMotion:true,song:'quiet beats'});
for (let i=0;i<90;i++) { api.feed(tone(86,1),44100);advance(34); }
api.feed(tone(86,4),44100);advance(34);
assert(lastLevels.instant[0]>1.3,
  'A quiet real bass attack must cross the imported presets beat thresholds');
const quiet=tone(90,16), accent=tone(90,110);
const silence=Buffer.alloc(1024,128).toString('base64');
function capture(samples) {
  api.feed(samples,44100);
  advance(34);
}
function hold(samples,ms) {
  for (let elapsed=0;elapsed<ms;elapsed+=34) capture(samples);
}
function cycleSong(song,cycleSeconds=15,mobile=false) {
  api.configure({mode:'visualizer',active:true,cycle:true,songMotion:true,
    cycleSeconds,song,mobile});
  return loaded.length;
}
const beforeRepeatedBeats=cycleSong('steady rhythm');
for (let i=0;i<180;i++) {
  hold(quiet,170);
  capture(accent);
}
assert.equal(loaded.length,beforeRepeatedBeats,'Repeated beats animate one preset without cycling it');
hold(silence,2000);
advance(61000);
assert.equal(loaded.length,beforeRepeatedBeats,'Silence or missing samples cannot force a switch');

const milkStyle=elements.get('milk').style;
for (const [cycleSeconds,mobile,blend] of [[15,false,1.35],[60,true,1]]) {
  const before=cycleSong(`level shift ${cycleSeconds}`,cycleSeconds,mobile);
  const started=time;
  hold(quiet,9200);
  hold(accent,170);
  hold(quiet,1500);
  assert.equal(loaded.length,before,'A short accent is not a new section');
  for (let i=0;i<120 && loaded.length===before;i++) capture(accent);
  assert.equal(loaded.length,before+1,'A sustained level shift changes the scene');
  assert.equal(blends.at(-1),blend);
  assert(time-started<15000,'Song-driven switching is independent of the timer');
  const initialOpacity=Number(milkStyle.opacity);
  hold(accent,blend*500);
  const blendOpacity=Number(milkStyle.opacity);
  assert(blendOpacity>.85 && blendOpacity<initialOpacity*.95,
    'Mid-blend opacity should soften the transition while staying visible');
  hold(accent,blend*700);
  assert(Number(milkStyle.opacity)>blendOpacity*1.05,'Opacity returns smoothly after the blend');
  hold(accent,15000);
  assert.equal(loaded.length,before+1,'The same new section cannot trigger another switch');
}

const beforeToneShift=cycleSong('tone shift at constant loudness');
const bassTone=tone(90,76), trebleTone=tone(5000,76);
hold(bassTone,10000);
hold(trebleTone,3200);
assert.equal(loaded.length,beforeToneShift+1,'Sustained tone shifts work at constant loudness');

const beforeRhythmShift=cycleSong('rhythm shift at a consistent average level');
for (let i=0;i<12;i++) {
  hold(quiet,680);
  hold(accent,136);
}
assert.equal(loaded.length,beforeRhythmShift);
for (let i=0;i<26 && loaded.length===beforeRhythmShift;i++) {
  hold(quiet,170);
  capture(accent);
}
assert.equal(loaded.length,beforeRhythmShift+1,'A sustained attack-rate change can change the scene');

const beforeBeatEntry=cycleSong('section transition on the next beat');
hold(quiet,10000);
hold(accent,2074);
assert.equal(loaded.length,beforeBeatEntry,'A section can wait briefly for a beat');
capture(quiet);
capture(accent);
assert.equal(loaded.length,beforeBeatEntry+1,'The new scene starts on the next detected attack');

api.configure({cycle:false});
const beforeDisabled=loaded.length;
hold(bassTone,10000);
hold(trebleTone,5000);
assert.equal(loaded.length,beforeDisabled,'Turning off preset cycling also disables section changes');
api.configure({cycle:true,songMotion:false,cycleSeconds:15});
const beforeTimer=loaded.length;
advance(16000);
assert.equal(loaded.length,beforeTimer);
advance(600);
assert.equal(loaded.length,beforeTimer+1,'The selected timer still works with song-driven motion off');
assert.equal(blends.at(-1),1.2);
sandbox.document.hidden=true;
visibilityCallback();
assert.equal(callbacks.size,1,'Desktop occlusion must not cancel the render loop');
api.configure({mode:'visualizer',active:false});
assert.equal(callbacks.size,0,'Explicit desktop minimize/lifecycle stop must cancel rendering');
api.configure({mode:'visualizer',active:true,mobile:true});
visibilityCallback();
assert.equal(callbacks.size,0,'Android background visibility must still stop rendering');
sandbox.document.hidden=false;
api.configure({mode:'spectrum',active:true});
assert.deepEqual(Analyzer.current.size,[1200,675], 'Switching back restores spectrum dimensions');
// These exercise the real pinned engine's audio path, not a sample-only mock.
api.configure({mode:'visualizer',active:true,cycle:false,mobile:false});
levels.longAvg.fill(0);levels.avg.fill(0); // The native long-silence steady state.
for (let i=0;i<120;i++) {
  api.feed(Buffer.alloc(1024,128).toString('base64'),44100);advance(34);
}
assert(lastLevels.instant.every(value=>value===0),
  'Actual Butterchurn preset energy must be zero in silence, not its native neutral value of one');
assert(lastLevels.smooth.every(value=>value<.001),'Silence must also release attenuated energy');
function settleEnergy(amplitude) {
  for (let i=0;i<240;i++) { api.feed(tone(90,amplitude),44100);advance(34); }
  return lastLevels.instant[0];
}
const quietBass=settleEnergy(12), loudBass=settleEnergy(90);
assert(loudBass>quietBass*2,
  'Sustained loud and quiet music must not normalize to the same preset energy');
assert(lastLevels.instant.every(Number.isFinite));
assert(lastLevels.instant.every(value=>value>=0 && value<=4));
console.log(`Real Butterchurn bass energy: quiet=${quietBass.toFixed(3)}, loud=${loudBass.toFixed(3)} (${(loudBass/quietBass).toFixed(1)}x).`);
assert(lastLevels.instant[0]>lastLevels.instant[1]*10 &&
  lastLevels.instant[0]>lastLevels.instant[2]*10,
  'A bass tone must not falsely drive the mid and treble bands');
const onsetLevels=[...lastLevels.instant];
for (let i=0;i<100;i++) { api.feed(tone(6000,90),44100);advance(34); }
assert(lastLevels.instant[2]>lastLevels.instant[0]*10,
  'Treble changes must reach the treble equations independently of bass');
assert(lastLevels.instant[2]>onsetLevels[2]*10);
const loudTreble=lastLevels.instant[2];
advance(130);
assert(lastLevels.instant[2]<loudTreble,'Missing samples should release energy before the stale cutoff');
advance(150);
assert(lastLevels.instant.every(value=>value===0),'Stale input must not leave preset energy frozen');
function scale() { return Number(milkStyle.transform.match(/scale\(([^)]+)\)/)?.[1]||1); }
api.configure({mode:'visualizer',active:true,songMotion:true,cycle:false});
for (let i=0;i<90;i++) { api.feed(tone(90,18),44100);advance(34); }
const quietOpacity=Number(milkStyle.opacity);
assert(scale()<1.001,'Steady bass must not generate periodic fake kicks');
api.feed(tone(90,90),44100);advance(34);
assert(scale()>1.005,'A real bass onset must visibly move even a non-reactive preset');
assert(lastEquation.zoom>1,'Bass attacks must reach preset feedback geometry as well as the compositor');
assert(lastEquation.warp>.1,'Preset warp must receive the bounded real-audio kick');
assert.equal(testPresets[presetA].frame_eqs_str,'','Original preset equations must not be mutated');
assert(scale()<=1.08,'A stronger pulse must stay bounded and cover the panel');
assert(Number(milkStyle.opacity)>quietOpacity,'Louder passages must be visibly distinct');
for (let i=0;i<90;i++) { api.feed(tone(90,90),44100);advance(34); }
assert(scale()<1.001,'Held notes must release to a steady view, not keep pumping');
const heldOpacity=Number(milkStyle.opacity);
for (let i=0;i<30;i++) { api.feed(Buffer.alloc(1024,128).toString('base64'),44100);advance(34); }
assert(Number(milkStyle.opacity)<.01,'Silence must fade preset-authored autonomous motion');
assert(Number(milkStyle.opacity)<heldOpacity*.05);
api.configure({songMotion:false,active:true});
assert.equal(milkStyle.opacity,'1');
assert.equal(milkStyle.transform,'none','Original preset appearance remains available');
api.feed(tone(90,90),44100);advance(34);
assert.equal(milkStyle.opacity,'1');
assert.equal(milkStyle.transform,'none');
assert.equal(lastPreset.frame_eqs_str,'','Disabling song motion restores untouched preset equations');
assert.equal(lastEquation.zoom,1);
api.configure({songMotion:true,active:true});
// Equal-power band changes exercise spectral novelty when RMS barely changes.
for (let i=0;i<60;i++) { api.feed(tone(86,70),44100);advance(34); }
const beforeBandShift=lastLevels.instant[0];
api.feed(tone(258,70),44100);advance(34);
assert(scale()>1.003,'A constant-loudness bass spectral attack must drive visible response');
assert(lastLevels.instant[0]>beforeBandShift,'Spectral attacks must also accent preset equations');
for (let i=0;i<30;i++) advance(34);
assert(Number(milkStyle.opacity)<.01,'Missing sample release also reaches the master compositor');
// Exercise quantized phone-level attacks at different user frame limits.
for (const fps of [20,23,29,30,60,90,100,120,144]) {
  for (const [frequency,band] of [[86,0],[1200,1],[6000,2]]) {
    api.configure({song:`quiet attack ${fps}/${frequency}`,fps,cycle:false,songMotion:true});
    const frameMs=1000/fps;
    for (let i=0;i<Math.ceil(3000/frameMs);i++) {
      api.feed(tone(frequency,1),44100);advance(frameMs);
    }
    api.feed(tone(frequency,4),44100);advance(frameMs);
    assert(lastLevels.instant[band]>1.3,
      `Quiet ${frequency} Hz attacks must trigger preset beats at ${fps} FPS`);
    assert(scale()>1.002,'Each measured frequency band must move the visualizer');
    assert(lastEquation.zoom>1,'Each band attack must reach the preset geometry');
    for (let i=0;i<Math.ceil(1500/frameMs);i++) {
      // Real captures have continuously advancing phase, even on held notes.
      api.feed(tone(frequency,4,Math.round(i*frameMs*44.1)),44100);
      advance(frameMs);
    }
    assert(scale()<1.002,'A phase-changing held note must not generate false beats');
    assert(Math.abs(lastEquation.rot)<.0001,'Extra rotation must follow attacks instead of steady volume');
  }
}
api.configure({song:'separate percussion accents',fps:30,cycle:false,songMotion:true});
const percussion=[];
for (const frequency of [86,1200,6000]) {
  api.configure({active:false});
  api.configure({active:true});
  hold(tone(frequency,16),2000);
  capture(tone(frequency,100));
  percussion.push({scale:scale(),...lastEquation});
}
const [lowHit,midHit,highHit]=percussion;
assert(lowHit.scale>1.038 && lowHit.scale>midHit.scale && midHit.scale>highHit.scale,
  'The panel should visibly bloom on bass, with smaller mid and treble pulses');
assert(lowHit.zoom>midHit.zoom && midHit.zoom>highHit.zoom,
  'Bass has the strongest effect on feedback zoom');
assert(Math.abs(midHit.rot)>Math.abs(lowHit.rot) && Math.abs(midHit.rot)>Math.abs(highHit.rot),
  'Midrange hits contribute most of the rotation');
assert(highHit.wave_scale>lowHit.wave_scale,'High percussion accents the waveform');

api.configure({song:'quiet verse after loud chorus',fps:30,cycle:false,songMotion:true});
hold(tone(86,90),4000);
hold(tone(86,1),3000);
capture(tone(86,4));
assert(lastLevels.instant[0]>1.3,'A preceding loud passage must not suppress the next quiet beat');
api.configure({fps:30});
// Keep the same song and its dynamics while changing mpv's cubic volume.
// Float capture must retain the signal even when 8-bit capture would be silent.
function capturedFloatTone(frequency,amplitude,gain) {
  const samples=Buffer.alloc(4096);
  for (let i=0;i<1024;i++) {
    samples.writeFloatLE(amplitude*gain*Math.sin(2*Math.PI*frequency*i/44100),i*4);
  }
  return samples.toString('base64');
}
api.configure({song:'listening volume regression',cycle:true,fps:30,songMotion:true});
const volumePresets=loaded.length;
let referenceLevel,referenceOpacity;
for (const volume of [100,75,50,25,10,1,25,50,100,1]) {
  const gain=(volume/100)**3;
  for (let i=0;i<90;i++) {
    api.feed(capturedFloatTone(1200,.1,gain),44100,{format:'float32le',gain});
    advance(34);
  }
  if (referenceLevel===undefined) {
    referenceLevel=lastLevels.instant[1];
    referenceOpacity=Number(milkStyle.opacity);
  }
  assert(Math.abs(lastLevels.instant[1]-referenceLevel)<.002,
    `Listening volume ${volume}% must preserve the song's measured energy`);
  assert(Math.abs(Number(milkStyle.opacity)-referenceOpacity)<.003,
    'The canvas must not fade away when listening volume changes');
  assert(scale()<1.001,'A volume change must not become a musical beat');
}
assert.equal(loaded.length,volumePresets,'Volume changes must not change song sections');
api.feed(capturedFloatTone(1200,.4,.000001),44100,{format:'float32le',gain:.000001});
advance(34);
assert(scale()>1.002,'A genuine beat must still respond at one percent volume');
const quietGain=.000001;
for (let i=0;i<90;i++) {
  api.feed(capturedFloatTone(1200,.002,quietGain),44100,{format:'float32le',gain:quietGain});
  advance(34);
}
assert(Number(milkStyle.opacity)>=.94,'An actual quiet passage must remain visible');
const muted=Buffer.alloc(4096).toString('base64');
for (let i=0;i<60;i++) {
  api.feed(muted,44100,{format:'float32le',gain:0});advance(34);
}
assert(lastLevels.instant.every(value=>value===0),'Mute must not synthesize music');
assert(Number(milkStyle.opacity)<.01,'True silence must still release the visual response');
api.feed(Buffer.alloc(4097).toString('base64'),44100,{format:'float32le',gain:1});
api.feed(muted,44100,{format:'unsupported',gain:1});
api.feed(muted,44100,{format:'float32le',gain:NaN});

const beforeAndroidVolume=cycleSong('Android media volume',30,true);
function holdAndroid(amplitude,deviceVolume,gain,ms) {
  const samples=tone(1200,amplitude);
  for (let elapsed=0;elapsed<ms;elapsed+=34) {
    api.feed(samples,44100,{deviceVolume,gain});
    advance(34);
    assert(scale()<1.001,'A system volume step must not become a beat');
  }
}
for (let i=0;i<300;i++) {
  api.feed(tone(1200,32),44100,{deviceVolume:12,gain:1});
  advance(34);
}
const androidLevel=lastLevels.instant[1];
holdAndroid(8,6,.25,4000);
assert(Math.abs(lastLevels.instant[1]-androidLevel)<.02,
  'Android volume compensation must preserve Visualizer energy');
// Some outputs provide the media volume index but no usable gain curve.
holdAndroid(64,13,undefined,4000);
holdAndroid(12,5,undefined,4000);
holdAndroid(0,0,0,2000);
assert(lastLevels.instant.every(value=>value===0),'Android mute must release the visual response');
holdAndroid(32,12,1,4000);
assert.equal(loaded.length,beforeAndroidVolume,'Android volume must not change song sections');
hold(tone(1200,100),4000);
assert.equal(loaded.length,beforeAndroidVolume+1,
  'A sustained musical level change must still switch presets after volume changes');

api.configure({mode:'visualizer',active:true,cycle:false,song:'Japanese song'});
const firstEquation=lastPreset.frame_eqs_str;
const nextSet=new Set();
for (let i=0;i<4;i++) {
  api.step(0);
  nextSet.add(loaded.at(-1));
}
assert.equal(nextSet.size,2,'Automatic selection uses every preset before recycling');
api.configure({song:'Another song'});
assert.notEqual(lastPreset.frame_eqs_str,firstEquation,'Different songs receive different motion');
api.destroy();
assert(destroyed);
assert.equal(callbacks.size,0);
api.feed(tone(440),44100);
assert.equal(messages.filter(message => message.type === 'error').length,0);
// Imported presets load one at a time, and rotation resumes from a saved cursor.
function openRotation(position) {
  vm.runInNewContext(source,sandbox);
  const bridge=sandbox.window.auralisVisuals;
  bridge.addPresetNames(['Imported 0','Imported 1','Imported 2']);
  bridge.usePresetRotation(413,position);
  bridge.configure({mode:'visualizer',active:false,song:'new session'});
  return bridge;
}
function receivePreset(bridge) {
  const message=messages.at(-1);
  if (message.type==='requestPreset') {
    assert(message.index>=0 && message.index<3);
    bridge.deliverPreset(message.ticket,{
      id:`Imported ${message.index}`,baseVals:{},frame_eqs_str:'',
    });
  }
  const selected=messages.at(-1);
  assert.equal(selected.type,'preset');
  return selected;
}
const firstSession=openRotation(0);
const draws=[receivePreset(firstSession).name];
firstSession.configure({song:'new session:second playback'});
const saved=receivePreset(firstSession);
draws.push(saved.name);
assert.equal(saved.rotationPosition,2);
firstSession.destroy();

const secondSession=openRotation(saved.rotationPosition);
draws.push(receivePreset(secondSession).name);
for (let i=0;i<2;i++) {
  secondSession.step(0);
  draws.push(receivePreset(secondSession).name);
}
assert.equal(new Set(draws).size,5,'All distinct presets play before rotation wraps across sessions');
secondSession.step(0);
assert.notEqual(receivePreset(secondSession).name,draws.at(-1),'Rotation does not repeat at the boundary');

secondSession.configure({preset:'Imported 0'});
const staleRequest=messages.at(-1);
secondSession.configure({preset:'Imported 1'});
const currentRequest=messages.at(-1);
assert.notEqual(staleRequest.ticket,currentRequest.ticket);
secondSession.configure({preset:removedStock});
assert.equal(messages.at(-1),currentRequest,'A retired preset cannot cancel a valid load');
secondSession.deliverPreset(staleRequest.ticket,{id:'stale',baseVals:{}});
assert.equal(messages.at(-1),currentRequest,'A stale asset cannot overwrite a newer choice');
assert.equal(receivePreset(secondSession).name,'Imported 1');

secondSession.configure({preset:'Imported 2'});
secondSession.deliverPreset(messages.at(-1).ticket,null);
assert.equal(messages.at(-1).name,'Imported 1','Missing preset data preserves the current preset');
secondSession.configure({song:'saved retired preset',cycle:false,preset:removedStock});
assert.equal(messages.at(-1).name,presetA,'A retired saved preset falls back to the curated default');
secondSession.destroy();

// Use the shipped shader to catch feedback regressions independently of the
// final CSS highlight filter. Keep preset data and authored effects intact.
const require = createRequire(import.meta.url);
const fractalDrop = 'Rovastar + Loadus + Geiss - FractalDrop (Triple Mix)';
const stockFractalDrop = require('../assets/visualizer/presets.js').getPresets()[fractalDrop];
const originalFractalDrop = JSON.stringify(stockFractalDrop);
testPresets[fractalDrop] = stockFractalDrop;
vm.runInNewContext(source,sandbox);
const feedback = sandbox.window.auralisVisuals;
feedback.configure({mode:'visualizer', active:true, preset:fractalDrop, songMotion:false});
const originalWarp = stockFractalDrop.warp.replace(/}\s*$/, '').trim();
assert(lastPreset.warp.trim().startsWith(originalWarp));
assert.match(lastPreset.warp, /ret \*= mix\(1\.0, 0\.48, smoothstep\(0\.32, 0\.82, auralisFeedbackPeak\)\)/);
assert.equal(lastPreset.comp,stockFractalDrop.comp);
assert.equal(lastPreset.frame_eqs_str,stockFractalDrop.frame_eqs_str);
feedback.configure({songMotion:true});
assert.match(lastPreset.warp, /auralisFeedbackPeak/);
assert.equal(JSON.stringify(stockFractalDrop),originalFractalDrop);
feedback.configure({preset:presetA});
assert.equal(lastPreset.warp,testPresets[presetA].warp);
feedback.destroy();

const packDirectory=`${root}assets/visualizer/projectm`;
const readJson=path=>JSON.parse(fs.readFileSync(path,'utf8'));
const pack=readJson(`${packDirectory}/catalog.json`);
const selected=readJson(`${root}tool/projectm-preset-selection.json`);
assert(pack.names.length>0);
assert(!pack.names.includes(removedStock), 'Imported presets must not offer Spiral Artifact');
assert.deepEqual(pack.names, [...new Set(selected)].sort());
const pages=fs.readdirSync(packDirectory).filter(name=>/^page-\d+\.json$/.test(name));
assert.equal(pages.length,Math.ceil(pack.names.length/pack.pageSize));
const shipped=Array.from({length:pages.length},(_,index)=>{
  const page=readJson(`${packDirectory}/page-${index}.json`);
  assert.equal(page.length,Math.min(pack.pageSize,pack.names.length-index*pack.pageSize));
  return page;
}).flat();
const records=shipped.map((preset,index)=>{
  const name=pack.names[index];
  assert.equal(inspectPreset(preset),null,`Missing authored audio response for ${name}`);
  return {name,preset};
});
const packVersion=createHash('sha256').update(JSON.stringify(records)).digest('hex').slice(0,16);
assert.equal(pack.version,packVersion,'Changing the preset catalogue resets saved rotation');

const html=fs.readFileSync(`${root}assets/visualizer/index.html`,'utf8');
assert.match(html, /#milk\s*\{[^}]*filter:url\(#visualizer-highlight-limit\)/,
  'Screen highlight compression must cover every animated preset');
assert.doesNotMatch(html, /#(?:surface|spectrum)\s*\{[^}]*filter:/,
  'Do not compress Spectrum colors');
assert.match(html, /html,body,#surface\s*\{[^}]*background:#[a-f0-9]{6}/,
  'Both renderers need a solid backdrop');
const curves=[...html.matchAll(/<feFunc[RGB] type="table" tableValues="([^"]+)"/g)]
  .map(([, values]) => values.split(' ').map(Number));
assert.equal(curves.length,3);
for (const curve of curves) {
  assert.deepEqual(curve,curves[0],'All channels must use the same peak curve');
  assert(curve[0]===0 && curve[2]>.25 && curve[4]>.5,'Preserve blacks and lift midtones');
  assert(curve.at(-1)<=.70 && curve.every((value,index)=>!index || value>curve[index-1]),
    'Limit white while retaining detail through the highlights');
}
assert.match(html, /#spectrum canvas\s*\{[^}]*width:\s*100%[^}]*height:\s*100%/,
  'Spectrum canvases must fill the CSS panel at every pixel density');
console.log('Visualizer bridge checks passed: real Butterchurn audio/equation energy, quiet beat thresholds at every frame limit, Android and Windows volume compensation, held-note rejection, loud-to-quiet recovery, sustained loud/quiet contrast, independent bands, silence/stale release, unmodified samples, lazy presets, FFT tables, Android and Windows adaptation/recovery, refresh-aware pacing, DPI, section-driven cycling, softened blends, lazy preset loading, persistent rotation and cleanup.');
