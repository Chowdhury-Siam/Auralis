/* Auralis output-waveform bridge. No microphone, media URL, socket or network.
 * Butterchurn's documented audioLevels input consumes the native waveform.
 * A pinned equation-level adapter preserves absolute loudness and band dynamics
 * instead of relying only on Butterchurn's long-average normalization.
 * audioMotion 4.5.4 consumes our Hann-windowed FFT through its pinned analyser
 * readers, not a second audio player or an oscillator masquerading as music.
 */
(() => {
  'use strict';
  const status = document.getElementById('status');
  const milk = document.getElementById('milk');
  const spectrum = document.getElementById('spectrum');
  let visualizer, analyzer, audioContext, request = 0, lastFrame = 0;
  let lastAudio = -Infinity, lastCycle = 0, destroyed = false;
  const qualityScale={visualizer:1,spectrum:1};
  let qualityAt=0, qualityFrames=0, slowFrames=0, lastDraw=0;
  let spectrumDraw=0, spectrumBinsAt=0;
  let lastRaf=0, refreshInterval=1000/60, cadenceTotal=0, cadenceSamples=0;
  let song='', take=0, songInitialized=false;
  let activePreset='', activeSource, pendingPreset, presetTicket=0;
  let rotationSeed=0, rotationPosition=0, orderRound=-1, order=[];
  const unavailablePresets=new Set(), projectmIndexes=new Map();
  let lastTransform='', lastOpacity='', audioRevision=0, silent=true;
  let lastBeat=-Infinity, energyAverage=0, bassAverage=0, highAverage=0;
  let sectionAudioMs=0, sectionShiftMs=0, sectionSwitchDeadline=0;
  const sectionSample=new Float32Array(5);
  const sectionRecent=new Float32Array(5), sectionReference=new Float32Array(5);
  const sectionMinAudioMs=9000, sectionHoldMs=1600;
  let blendElapsed=0, blendDuration=0;
  let spectrumLift=0;
  let energyRms=0, lastEnergyRender=0;
  let outputEnergy=0, outputPresence=0;
  const motionPulse=new Float32Array(3);
  const motionRelease=[145,105,72];
  let inputGain=1, gainChangedAt=-Infinity;
  let deviceVolume, rebaseSection=false;
  const bandRms=new Float32Array(3), bandAverage=new Float32Array(3);
  const previousBandRms=new Float32Array(3);
  const bandRelease=new Float32Array(3);
  const previousMagnitude=new Float32Array(512), flux=new Float32Array(3);
  const bandMagnitude=new Float32Array(3), impulses=new Float32Array(3);
  const impulseAt=new Float64Array(3).fill(-Infinity);
  let options = {mode:'spectrum', spectrum:'line', palette:'prism',
    fps:30, cycle:true, cycleSeconds:30, preset:'', active:false, mobile:false,
    songMotion:true,song:''};
  const frameLimits=[20,23,29,30,60,90,100,120,144];
  const spectrumStyles={
    line:{mode:10,reflexRatio:.15}, bars:{mode:2}, radial:{mode:2,radial:true},
    fine:{mode:1}, wide:{mode:5,barSpace:.22},
    led:{mode:4,ledBars:true}, outline:{mode:3,outlineBars:true,lineWidth:2},
    glow:{mode:4,alphaBars:true}, mirror:{mode:3,mirror:1},
    wave:{mode:10,fillAlpha:0,showPeaks:false,lineWidth:2.5},
    ridge:{mode:10,peakLine:true,fillAlpha:.08},
    halo:{mode:10,radial:true,fillAlpha:.25,lineWidth:2},
    inward:{mode:3,radial:true,radialInvert:true},
  };
  const palettes={
    aurora:['#7c54f6','#53f9ac','#09c5cb'],
    sunset:['#554bd2','#f15d91','#ffbd64'],
    ember:['#a3343e','#ff6c37','#ffe283'],
    glacier:['#386ce4','#54d8ee','#ebfcff'],
    orchid:['#6132bf','#b971f7','#f7b3ee'],
    mint:['#147a66','#47dcb1','#d0ffe7'],
    neon:['#d0ff00','#00ffb7','#4b79ff'],
    sakura:['#d84a85','#ffa3c9','#fff0f6'],
    marine:['#374ac6','#008b96','#44ffd6'],
    sand:['#b46b43','#eda961','#fff1b1'],
  };
  const analysisRate=44100;
  let spectrumRate=analysisRate;
  const waveform = new Uint8Array(1024).fill(128);
  const renderInput={elapsedTime:0,audioLevels:{
    timeByteArray:waveform,timeByteArrayL:waveform,timeByteArrayR:waveform,
  }};
  const signal = new Float32Array(1024);
  const captureBytes = new Uint8Array(16384);
  const captureView = new DataView(captureBytes.buffer);
  const real = new Float64Array(1024), imag = new Float64Array(1024);
  const smooth = new Float32Array(512).fill(-100);
  const spectrumDb = new Float32Array(512);
  const hann=new Float64Array(1024), cosine=new Float64Array(512), sine=new Float64Array(512);
  const reversed=new Uint16Array(1024);
  for (let i=0;i<1024;i++) {
    hann[i]=.5-.5*Math.cos(2*Math.PI*i/1023);
    let value=i,index=0;
    for (let bit=0;bit<10;bit++) { index=(index<<1)|(value&1);value>>=1; }
    reversed[i]=index;
  }
  for (let i=0;i<512;i++) {
    cosine[i]=Math.cos(-2*Math.PI*i/1024);
    sine[i]=Math.sin(-2*Math.PI*i/1024);
  }
  const fractalDrop='Rovastar + Loadus + Geiss - FractalDrop (Triple Mix)';
  let presets, builtInNames=[], names=[];
  function library(name) {
    const script=document.getElementById('library-'+name);
    if (!script || !script.textContent) throw Error('Missing offline renderer: '+name);
    // Only bundled, CSP-contained application assets enter this path.
    (0,eval)(script.textContent);
    script.textContent='';
  }
  function ensurePresets() {
    if (presets) return;
    if (typeof butterchurnPresets==='undefined') library('presets');
    presets=butterchurnPresets.getPresets();
    // Keep presets that visibly respond to repeated beats through their own equations.
    builtInNames=[
      "Martin - charisma",
      "Martin - acid wiring",
      "Eo.S. + Phat - cubetrace - v2",
      "Eo.S. + Zylot - skylight (Stained Glass Majesty mix)",
      "martin - reflections on black tiles",
      fractalDrop,
      "suksma - Rovastar - Sunflower Passion (Enlightment Mix)_Phat_edit + flexi und martin shaders - circumflex in character classes in regular expression",
    ].filter(name => Object.prototype.hasOwnProperty.call(presets,name));
    names=[...builtInNames,...projectmIndexes.keys()];
    send({type:'presets',presets:builtInNames});
  }
  function send(message) {
    const value = JSON.stringify(message);
    if (window.AuralisVisuals) window.AuralisVisuals.postMessage(value);
    else if (window.chrome && window.chrome.webview) window.chrome.webview.postMessage(value);
  }
  function fail(error) {
    options.active = false;
    stop();
    status.style.display = 'grid';
    status.textContent = 'This visualizer is unavailable. Return to Lyrics or try another mode.';
    send({type:'error', message:String(error && error.message || error).slice(0,300)});
  }
  function fft(mean,elapsed,quantized) {
    // Bit reversal is its own inverse. The first butterfly has a unit
    // twiddle and zero imaginary inputs, so write it straight from the signal.
    imag.fill(0);
    for (let i=0;i<1024;i+=2) {
      const left=reversed[i], right=reversed[i+1];
      const a=(signal[left]-mean)*hann[left];
      const b=(signal[right]-mean)*hann[right];
      real[i]=a+b;
      real[i+1]=a-b;
    }
    for (let size=4;size<=1024;size*=2) {
      const half=size/2, stride=1024/size;
      for (let j=0;j<half;j++) {
        const twiddle=j*stride, c=cosine[twiddle], s=sine[twiddle];
        for (let k=j;k<1024;k+=size) {
          const l=k+half;
          const r=real[l]*c-imag[l]*s, v=real[l]*s+imag[l]*c;
          real[l]=real[k]-r;imag[l]=imag[k]-v;real[k]+=r;imag[k]+=v;
        }
      }
    }
    if (options.mode==='spectrum') {
      smoothSpectrum(elapsed,quantized);
      return;
    }
    bandRms.fill(0);
    flux.fill(0);bandMagnitude.fill(0);
    for (let i=0;i<512;i++) {
      const power=real[i]*real[i]+imag[i]*imag[i], hz=i*analysisRate/1024;
      const magnitude=Math.sqrt(power)/256;
      if (hz>=20 && hz<11025) {
        const band=hz<320?0:hz<2800?1:2;
        // One-sided Hann-window energy, corrected for its squared window sum.
        bandRms[band]+=power/196416;
        flux[band]+=Math.max(0,magnitude-previousMagnitude[i]);
        bandMagnitude[band]+=magnitude;
      }
      previousMagnitude[i]=magnitude;
    }
    for (let i=0;i<3;i++) {
      bandRms[i]=Math.sqrt(bandRms[i]);
      flux[i]/=bandMagnitude[i]+.02;
    }
  }
  function smoothSpectrum(elapsed,quantized,prepared=false) {
    // A missed renderer frame cannot make the reaction slower or hold a
    // previous frequency. Attack and fall use elapsed capture time.
    const attack=1-Math.exp(-elapsed/6), release=1-Math.exp(-elapsed/42);
    const lastVisibleBin=Math.min(511,Math.floor(16000*1024/spectrumRate));
    let strongest=-100, bandPower=0;
    for (let i=0;i<512;i++) {
      const power=prepared ? captureView.getFloat32(i*4,true) : real[i]*real[i]+imag[i]*imag[i];
      spectrumDb[i]=power<=.0000065536?-100:10*Math.log10(power/65536);
      if (i>0 && i<=lastVisibleBin) {
        strongest=Math.max(strongest,spectrumDb[i]);
        bandPower+=power;
      }
    }
    // Keep headroom for loud music. Lift quiet material gradually, and
    // taper bins around the floor so that quantization noise cannot fill the ring.
    const noise=quantized && strongest<-54 && bandPower/196416<.00010;
    const lift=!noise && strongest>-68?Math.min(12,Math.max(0,(-36-strongest)*.55)):0;
    spectrumLift+=(lift-spectrumLift)*(1-Math.exp(-elapsed/180));
    const floor=noise?0:Math.max(-78,strongest-56);
    for (let i=0;i<512;i++) {
      const visible=Math.min(1,Math.max(0,(spectrumDb[i]-floor)/12));
      const db=-100+visible*(100+spectrumDb[i]+spectrumLift);
      smooth[i]+=(db>smooth[i]?attack:release)*(db-smooth[i]);
    }
  }
  function react(time,mean,elapsed,captureGap) {
    let energy=0;
    for (let i=0;i<1024;i++) {
      const sample=signal[i]-mean;
      energy+=sample*sample;
    }
    const previousEnergy=energyRms;
    energyRms=energy=Math.sqrt(energy/1024);
    const bass=bandRms[0], high=Math.hypot(bandRms[1],bandRms[2]);
    // A native output buffer may straddle a listening-volume update. Allow it
    // to settle without interpreting the gain adjustment as a musical attack.
    const gainSettling=time-gainChangedAt<(deviceVolume===undefined?100:180) || captureGap;
    let strongOnset=false;
    for (let i=0;i<3;i++) {
      impulses[i]*=Math.exp(-Math.min(elapsed,250)/110);
      // Positive spectral change catches drum attacks even under compressed
      // music with nearly constant overall RMS. No oscillator/BPM clock.
      // Compare adjacent captures so a held note above its slow average does
      // not retrigger every 100 ms while that average is catching up.
      const rise=(bandRms[i]-previousBandRms[i])/Math.max(.004,bandAverage[i]);
      const novelty=Math.max((flux[i]-.16)*1.7,(rise-.15)*.72);
      previousBandRms[i]=bandRms[i];
      if (!gainSettling && energy>.005 && bandRms[i]>.003 && novelty>0 &&
          time-impulseAt[i]>100) {
        impulses[i]=Math.max(impulses[i],Math.min(1,novelty));
        impulseAt[i]=time;
        if (novelty>.2) strongOnset=true;
      }
    }
    const attack=Math.max(energy/(energyAverage+.008),bass/(bassAverage+.004),
      high/(highAverage+.008));
    const onset=!gainSettling && (strongOnset ||
      (energy>.012 && energy>previousEnergy*1.12 && attack>1.35)) && time-lastBeat>=120;
    if (onset) lastBeat=time;
    if (options.songMotion && options.cycle && !gainSettling) updateSection(elapsed,onset);
    const weight=1-Math.exp(-Math.min(elapsed,100)/300);
    const established=energyAverage>0;
    energyAverage=established?energyAverage+weight*(energy-energyAverage):energy;
    bassAverage=established?bassAverage+weight*(bass-bassAverage):bass;
    highAverage=established?highAverage+weight*(high-highAverage):high;
    for (let i=0;i<3;i++) {
      // A quiet verse must quickly establish its own reference after a chorus.
      const slow=1-Math.exp(-Math.min(elapsed,100)/(bandRms[i]<bandAverage[i]?350:800));
      bandAverage[i]=bandAverage[i]>0
        ?bandAverage[i]+slow*(bandRms[i]-bandAverage[i]):bandRms[i];
    }
  }
  function updateSection(elapsed,onset) {
    if (elapsed>250 || energyRms<.012) {
      sectionShiftMs=0;
      return;
    }
    const dt=Math.min(elapsed,100);
    if (dt<=0) return;
    const power=bandRms[0]**2+bandRms[1]**2+bandRms[2]**2+.000001;
    // Loudness in dB, relative bass/mid/treble power, and attacks per second.
    sectionSample[0]=20*Math.log10(energyRms);
    for (let i=0;i<3;i++) sectionSample[i+1]=bandRms[i]**2/power;
    sectionSample[4]=onset && sectionAudioMs>0?1000/dt:0;
    if (sectionAudioMs===0 || rebaseSection) {
      if (rebaseSection && sectionAudioMs>0) sectionSample[4]=sectionRecent[4];
      sectionRecent.set(sectionSample);
      sectionReference.set(sectionSample);
      rebaseSection=false;
    } else {
      const recentWeight=1-Math.exp(-dt/1000);
      for (let i=0;i<5;i++) {
        sectionRecent[i]+=recentWeight*(sectionSample[i]-sectionRecent[i]);
      }
    }
    sectionAudioMs+=dt;
    const levelDelta=Math.abs(sectionRecent[0]-sectionReference[0]);
    let toneDelta=0;
    for (let i=1;i<4;i++) toneDelta+=Math.abs(sectionRecent[i]-sectionReference[i]);
    const rhythmDelta=Math.abs(sectionRecent[4]-sectionReference[4]);
    const changed=levelDelta>=4.5 || toneDelta>=.38 ||
      rhythmDelta>=Math.max(1.65,.38*sectionReference[4]);
    if (sectionAudioMs>=3200 && changed) {
      // Keep the previous section as a reference until the new one persists.
      sectionShiftMs+=dt;
    } else {
      sectionShiftMs=0;
      const referenceWeight=1-Math.exp(-dt/(sectionAudioMs<3200?750:8000));
      for (let i=0;i<5;i++) {
        sectionReference[i]+=referenceWeight*(sectionRecent[i]-sectionReference[i]);
      }
    }
  }
  function installEnergyResponse() {
    // Pinned 2.6.7 adapter: its stock long-average ratios flatten sustained
    // loud/quiet sections and eventually return 1 in silence. Keep its complete
    // waveform/spectrum pipeline, but give preset equations measured dynamics.
    const levels=visualizer.renderer?.audioLevels;
    if (!levels || typeof levels.updateAudioLevels!=='function' ||
        levels.val?.length!==3 || levels.att?.length!==3)
      throw Error('Unsupported offline energy adapter');
    // The 2.6.7 renderer otherwise recomputes three FFTs on every draw,
    // including high-refresh frames reusing the same native capture.
    const audio=visualizer.audio;
    if (typeof audio?.updateAudio==='function') {
      const updateAudio=audio.updateAudio.bind(audio);
      const fft=audio.fft, transform=fft?.timeToFrequencyDomain;
      let mono=false;
      if (typeof transform==='function') {
        // The pinned processor prepares each waveform channel as usual. Its
        // three spectra have identical input for our mono capture and its
        // waveform and equation consumers only read the resulting bins.
        fft.timeToFrequencyDomain=function(samples) {
          if (mono && (samples===audio.timeByteArraySignedL ||
              samples===audio.timeByteArraySignedR)) return audio.freqArray;
          return transform.call(this,samples);
        };
      }
      let lastRevision=-1;
      audio.updateAudio=(center,left,right)=>{
        if (lastRevision===audioRevision) return;
        mono=center===left && center===right;
        try { updateAudio(center,left,right); }
        finally { mono=false; }
        lastRevision=audioRevision;
      };
    }
    const nativeUpdate=levels.updateAudioLevels.bind(levels);
    levels.updateAudioLevels=(fps,frame)=>{
      nativeUpdate(fps,frame);
      const now=performance.now(), age=now-lastAudio;
      const elapsed=lastEnergyRender?Math.min(100,Math.max(0,now-lastEnergyRender)):1000/options.fps;
      lastEnergyRender=now;
      const fresh=age<=100?1:age<250?Math.exp(-(age-100)/70):0;
      // MilkDrop equations expect normal programme levels near one. The old
      // linear 4*RMS mapping left the supplied music around 0.2, making many
      // beat equations effectively idle. A bounded perceptual curve preserves
      // dynamics without auto-normalizing quiet passages to loud ones.
      const loudness=energyRms>=.006?Math.min(1.8,3*Math.sqrt(energyRms))*fresh:0;
      for (let i=0;i<3;i++) {
        // Reject quantization noise and absent bands, rather than making a
        // bass-only tone look like simultaneous bass, mid and treble energy.
        const presence=bandRms[i]>.003
          ?Math.min(1,bandRms[i]/Math.max(.008,energyRms*.15)):0;
        const contrast=Math.min(2,bandRms[i]/(bandAverage[i]+.008));
        const pulse=impulses[i]*Math.exp(-Math.max(0,age)/110);
        // An onset is relative to its own band history. Multiplying that
        // contrast by output loudness again suppresses quiet drums below the
        // imported presets' beat thresholds, especially with Android's
        // as-played 8-bit capture. Keep sustained energy tied to the waveform,
        // while a measured attack retains its strength in quiet passages.
        const value=Math.min(4,presence*(loudness*contrast+pulse*1.6*fresh));
        const weight=1-Math.exp(-elapsed/(value>bandRelease[i]?45:140));
        bandRelease[i]+=weight*(value-bandRelease[i]);
        levels.val[i]=value;
        levels.att[i]=bandRelease[i];
      }
      updateSongMotion(elapsed,fresh,age);
    };
  }
  function updateSongMotion(elapsed,fresh,age) {
    if (!options.songMotion) {
      milk.style.opacity='1';milk.style.transform='none';
      return;
    }
    // One compositor transform/opacity, no extra canvas, shader pass or FFT.
    // Preset feedback can keep moving on its own; this response remains tied
    // to the actual audio regardless of which preset is selected.
    // Maintain visible differences across loud tracks. The previous curve
    // became a constant 1 once RMS reached about 0.11.
    const target=energyRms>=.006?Math.log1p(12*energyRms)/Math.log(13)*fresh:0;
    const weight=1-Math.exp(-elapsed/(target>outputEnergy?30:160));
    outputEnergy+=weight*(target-outputEnergy);
    // Keep quiet music visible. Only real silence or missing capture fades the
    // canvas; its opacity must not act as another listening-volume control.
    const presence=energyRms>.001?fresh:0;
    const presenceWeight=1-Math.exp(-elapsed/(presence>outputPresence?30:160));
    outputPresence+=presenceWeight*(presence-outputPresence);
    // Low hits bloom, mids snap back faster, and high percussion gives a
    // shorter accent. All three envelopes follow measured audio attacks.
    const ageWeight=Math.exp(-Math.max(0,age)/110)*fresh;
    for (let i=0;i<3;i++) {
      const attack=impulses[i]*ageWeight;
      const weight=1-Math.exp(-elapsed/(attack>motionPulse[i]?12:motionRelease[i]));
      motionPulse[i]+=weight*(attack-motionPulse[i]);
    }
    const bass=motionPulse[0], mid=motionPulse[1], treble=motionPulse[2];
    const pulse=Math.min(.08,Math.max(.074*bass,.054*mid,.038*treble)
      +.010*Math.min(bass,mid));
    // Dim the middle of the native crossfade without a readback or extra pass.
    const progress=blendDuration>0?blendElapsed/blendDuration:1;
    blendElapsed=Math.min(blendDuration,blendElapsed+elapsed);
    const shade=1-.40*progress*(1-progress);
    const opacity=outputPresence*(.94+.045*outputEnergy+
      .015*Math.max(bass,mid,treble))*shade;
    // Keep the compositor's scale at or above one to cover the full panel.
    const nextOpacity=opacity.toFixed(3);
    const nextTransform=`scale(${(1+pulse).toFixed(4)})`;
    if (nextOpacity!==lastOpacity) milk.style.opacity=lastOpacity=nextOpacity;
    if (nextTransform!==lastTransform) milk.style.transform=lastTransform=nextTransform;
  }
  function ensureSpectrum() {
    if (analyzer) return;
    if (typeof AudioMotionAnalyzer==='undefined') library('audiomotion');
    audioContext = new (window.AudioContext || window.webkitAudioContext)({sampleRate:analysisRate});
    // The analyser labels its bins with the context's actual rate.
    if (audioContext.sampleRate>=8000 && audioContext.sampleRate<=192000)
      spectrumRate=audioContext.sampleRate;
    analyzer = new AudioMotionAnalyzer(spectrum, {
      audioCtx:audioContext, connectSpeakers:false, start:false, fftSize:1024,
      overlay:true, showBgColor:false, bgAlpha:0, maxFPS:options.fps,
      minFreq:30, maxFreq:16000, minDecibels:-68, maxDecibels:-3,
      showScaleX:true, showPeaks:true, smoothing:.5, loRes:options.mobile,
    });
    // Samples come from native output capture, not a Web Audio graph.
    audioContext.suspend().catch(()=>{});
    send({type:'spectrumRate',rate:spectrumRate});
    // Pinned library adapter. The graph remains disconnected from speakers.
    for (const [name, colors] of Object.entries(palettes)) {
      analyzer.registerGradient(name, {dir:'h',colorStops:[...colors]});
    }
    for (const node of analyzer._analyzer) {
      node.getFloatFrequencyData = target => {
        const now=performance.now(), age=now-lastAudio;
        spectrumBinsAt=now;
        const fade=age<=90?1:Math.max(0,1-(age-90)/150);
        if (fade===1) { target.set(smooth); return; }
        if (fade===0) { target.fill(-100); return; }
        for (let i=0;i<target.length;i++) target[i]=-100+(smooth[i]+100)*fade;
      };
    }
  }
  function measureSpectrum(_, {timestamp}) {
    // This callback runs after audioMotion draws. Defer any canvas resize
    // until its drawing context has unwound.
    adapt('spectrum',timestamp,performance.now()-spectrumBinsAt,
      spectrumDraw?timestamp-spectrumDraw:0);
    spectrumDraw=timestamp;
  }
  function hash(text) {
    let value=2166136261;
    for (let i=0;i<text.length;i++) value=Math.imul(value^text.charCodeAt(i),16777619);
    return value>>>0;
  }
  function shuffle(round) {
    const shuffled=names.slice();
    let seed=hash(`${rotationSeed || options.variation || 1}:${round}`);
    for (let i=shuffled.length-1;i>0;i--) {
      seed=(Math.imul(seed,1664525)+1013904223)>>>0;
      const j=seed%(i+1);
      [shuffled[i],shuffled[j]]=[shuffled[j],shuffled[i]];
    }
    return shuffled;
  }
  function rotationOrder(round) {
    order=shuffle(names.length===2?0:round);
    // A deterministic swap across round boundaries survives a WebView restart.
    // The last entry is unaffected by the swap in packs with at least 3 entries.
    if (round>0 && order.length>2) {
      const previous=shuffle(round-1);
      if (order[0]===previous[previous.length-1])
        [order[0],order[1]]=[order[1],order[0]];
    }
    orderRound=round;
  }
  function nextPreset(blend,retry=0) {
    const count=names.length;
    for (let i=0;i<count;i++) {
      const round=Math.floor(rotationPosition/count);
      if (orderRound!==round) rotationOrder(round);
      const name=order[rotationPosition++%count];
      if (unavailablePresets.has(name) || (count>1 && name===activePreset)) continue;
      selectPreset(name,blend,true,retry);
      return;
    }
  }
  function cancelPresetRequest() {
    if (pendingPreset) clearTimeout(pendingPreset.timeout);
    pendingPreset=null;
  }
  function selectPreset(name,blend,automatic=false,retry=0) {
    cancelPresetRequest();
    if (name===activePreset && activeSource) {
      loadPreset(name,activeSource,blend,automatic);
    } else if (builtInNames.includes(name)) {
      loadPreset(name,presets[name],blend,automatic);
    } else if (projectmIndexes.has(name)) {
      const ticket=++presetTicket;
      const timeout=setTimeout(() => window.auralisVisuals.deliverPreset(ticket,null),5000);
      pendingPreset={ticket,name,blend,automatic,retry,timeout};
      send({type:'requestPreset',ticket,index:projectmIndexes.get(name)});
    }
  }
  function startSong() {
    song=options.song;
    songInitialized=true;
    cancelPresetRequest();
    if (names.includes(options.preset)) {
      selectPreset(options.preset,0);
    } else if (song && (options.cycle || !options.preset)) {
      nextPreset(0);
    } else {
      selectPreset(builtInNames[0],0);
    }
  }
  function displayRatio() {
    const ratio=window.devicePixelRatio;
    return Number.isFinite(ratio) && ratio>0 ? ratio : 1;
  }
  function milkSize() {
    const ratio=displayRatio();
    const width=Math.max(1,milk.clientWidth)*ratio;
    const height=Math.max(1,milk.clientHeight)*ratio;
    const edge=options.mobile?960:4096, pixels=options.mobile?400000:8388608;
    const scale=Math.min(1,edge/Math.max(width,height),Math.sqrt(pixels/(width*height)))*qualityScale.visualizer;
    return [Math.max(1,Math.round(width*scale)),Math.max(1,Math.round(height*scale))];
  }
  function milkMesh() {
    if (!options.mobile) return {meshWidth:48,meshHeight:36};
    const step=Math.max(6,Math.round(9*qualityScale.visualizer));
    return {meshWidth:step*4,meshHeight:step*3};
  }
  let milkMeshWidth=0;
  function ensureMilk() {
    if (visualizer) return;
    if (typeof butterchurn==='undefined') library('butterchurn');
    ensurePresets();
    const [width,height]=milkSize();
    milk.width=width;milk.height=height;
    const mesh=milkMesh();
    milkMeshWidth=mesh.meshWidth;
    visualizer = butterchurn.default.createVisualizer(null, milk, {
      width,height,...mesh,
      pixelRatio:1, textureRatio:options.mobile?.8:1,
    });
    installEnergyResponse();
    startSong();
  }
  function loadPreset(name,source,blend,automatic=false) {
    if (!source) throw Error('No visualizer presets are installed.');
    const variation=hash(`${song}:${options.variation}:${take++}:${name}`)/0x100000000;
    if (visualizer) {
      // Add the optional feedback kick and waveform response to a copy so
      // disabling song motion restores the original preset.
      const preset={
        ...source,baseVals:{...source.baseVals},
        shapes:(source.shapes||[]).map(item=>({...item,baseVals:{...item.baseVals}})),
        waves:(source.waves||[]).map(item=>({...item,baseVals:{...item.baseVals}})),
      };
      if (name===fractalDrop) {
        // Large additive shapes sample the previous frame. Reduce highlights
        // before the warp re-enters that loop so they do not accumulate into
        // a solid field. The normal output filter sees only the final pixels.
        preset.warp=preset.warp.replace(/}\s*$/, `
          float auralisFeedbackPeak = max(ret.r, max(ret.g, ret.b));
          ret *= mix(1.0, 0.48, smoothstep(0.32, 0.82, auralisFeedbackPeak));
        }`);
      }
      if (options.songMotion && typeof source.frame_eqs_str==='string') {
        preset.frame_eqs_str=`
          const __auralisBass=Math.min(1,Math.max(0,a.bass-a.bass_att));
          const __auralisMid=Math.min(1,Math.max(0,a.mid-a.mid_att));
          const __auralisHigh=Math.min(1,Math.max(0,a.treb-a.treb_att));
          const __auralisEnergy=Math.min(1.5,Math.max(0,(a.bass_att+a.mid_att+a.treb_att)/3));
          ${source.frame_eqs_str}
          if (Number.isFinite(a.zoom)) a.zoom*=1+${.023+variation*.030}*__auralisBass
            +.014*__auralisMid+.008*__auralisHigh;
          if (Number.isFinite(a.wave_scale)) a.wave_scale*=.92+${.12+variation*.12}*__auralisEnergy
            +.18*__auralisBass+.38*__auralisMid+.46*__auralisHigh;
          if (Number.isFinite(a.warp)) a.warp+=${.055+variation*.085}*__auralisBass
            +.030*__auralisMid+.014*__auralisHigh;
          if (Number.isFinite(a.rot)) a.rot+=${(variation-.5)}
            *(.025*__auralisBass+.105*__auralisMid+.042*__auralisHigh);
        `;
      }
      visualizer.loadPreset(preset,blend);
      if (projectmIndexes.has(name) && (preset.warp || preset.comp)) {
        const renderer=visualizer.renderer;
        for (const shader of [renderer.warpShader,renderer.compShader]) {
          if (!renderer.gl.getProgramParameter(shader.shaderProgram,renderer.gl.LINK_STATUS))
            throw Error('The preset shader could not be linked');
        }
      }
    }
    activePreset=name;
    activeSource=source;
    lastCycle=performance.now();
    blendElapsed=0;
    blendDuration=blend*1000;
    sectionAudioMs=sectionShiftMs=sectionSwitchDeadline=0;
    send(automatic?{type:'preset',name,rotationPosition}:{type:'preset',name});
  }
  function resize() {
    if (analyzer && options.mode==='spectrum') {
      // CSS size is independent of the low-resolution drawing buffer. Refresh
      // immediately when switching modes or expanding, not only on debounce.
      const width=Math.max(1,spectrum.clientWidth), height=Math.max(1,spectrum.clientHeight);
      // audioMotion's low-res mode halves DPR, which can still leave a large
      // canvas on dense displays. Limit its backing pixels while retaining
      // the full CSS surface and every style, including the reflected trace.
      const ratio=displayRatio()/2;
      const scale=options.mobile
        ? Math.min(1,1.25/ratio,Math.sqrt(320000/(width*height*ratio*ratio)))*qualityScale.spectrum
        : 1;
      analyzer.setCanvasSize(
        Math.max(1,Math.round(width*scale)),Math.max(1,Math.round(height*scale)),
      );
    }
    if (visualizer && options.mode==='visualizer') {
      const [renderWidth,renderHeight]=milkSize();
      // Butterchurn sizes its render targets, not the supplied canvas element.
      // Keep the visible drawing buffer in the same aspect as the CSS panel.
      const mesh=milkMesh();
      if (milk.width===renderWidth && milk.height===renderHeight &&
          milkMeshWidth===mesh.meshWidth) return;
      if (milk.width!==renderWidth) milk.width=renderWidth;
      if (milk.height!==renderHeight) milk.height=renderHeight;
      milkMeshWidth=mesh.meshWidth;
      visualizer.setRendererSize(renderWidth,renderHeight,mesh);
    }
  }
  function resizeDisplay() {
    // Display changes can move this view to a different refresh rate. Quality
    // changes call resize() directly so they retain the measured cadence.
    refreshInterval=1000/60;
    lastRaf=0;cadenceTotal=0;cadenceSamples=0;
    resize();
  }
  function clearWaveform() {
    if (silent) return;
    waveform.fill(128);
    signal.fill(0);
    silent=true;
    audioRevision++;
  }
  function clearSpectrum() {
    smooth.fill(-100);
    spectrumLift=0;
    // audioMotion stores peak markers outside its analyser buffers.
    // Clear those markers too when the playback position changes.
    for (const bar of analyzer?._bars ?? []) {
      bar.peak.fill(0);
      bar.hold.fill(0);
      bar.alpha.fill(0);
      bar.value.fill(0);
    }
  }
  function stop() {
    cancelAnimationFrame(request);request=0;
    if (analyzer) analyzer.stop();
    clearWaveform();clearSpectrum();lastAudio=-Infinity;
    gainChangedAt=-Infinity;
    deviceVolume=undefined;
    rebaseSection=false;
    energyRms=0;lastEnergyRender=0;bandRms.fill(0);bandAverage.fill(0);bandRelease.fill(0);
    previousMagnitude.fill(0);previousBandRms.fill(0);
    flux.fill(0);impulses.fill(0);impulseAt.fill(-Infinity);
    outputEnergy=0;outputPresence=0;motionPulse.fill(0);
    sectionAudioMs=sectionShiftMs=sectionSwitchDeadline=0;
    // Keep the last displayed frame when paused; histories reset so it cannot
    // produce a stale beat on resume.
    if (!options.songMotion) {
      milk.style.opacity=lastOpacity='1';milk.style.transform=lastTransform='none';
    }
    lastBeat=-Infinity;energyAverage=0;bassAverage=0;highAverage=0;
    qualityAt=performance.now();qualityFrames=0;slowFrames=0;lastDraw=0;
    spectrumDraw=0;
    lastRaf=0;cadenceTotal=0;cadenceSamples=0;
  }
  function adapt(mode,time,cost,elapsed) {
    // A high frame limit on a slower display cannot outrun its refresh rate.
    const budget=Math.max(1000/options.fps,refreshInterval);
    qualityFrames++;
    const mobile=options.mobile;
    if (cost>budget*(mobile?.55:.75) || elapsed>budget*(mobile?1.45:1.7)) slowFrames++;
    if (time-qualityAt<(mobile?1200:2500) || qualityFrames<20) return;
    const current=qualityScale[mode];
    let next=current;
    if (slowFrames/qualityFrames>.25) next=Math.max(.5,current*.85);
    else if (slowFrames/qualityFrames<.05) next=Math.min(1,current+.05);
    qualityAt=time;qualityFrames=0;slowFrames=0;
    if (Math.abs(next-current)<=.001) return;
    qualityScale[mode]=next;
    if (mode==='visualizer') resize();
    else queueMicrotask(()=>{
      if (!destroyed && options.mode===mode) resize();
    });
  }
  function loop(time) {
    if (!options.active || destroyed) return;
    request=requestAnimationFrame(loop);
    const cadence=time-lastRaf;
    if (lastRaf && cadence>=4) {
      cadenceTotal+=cadence;
      if (++cadenceSamples===8) {
        refreshInterval=Math.min(refreshInterval,cadenceTotal/cadenceSamples);
        cadenceTotal=0;cadenceSamples=0;
      }
    }
    lastRaf=time;
    const interval=1000/options.fps, elapsed=time-lastFrame;
    if (elapsed+.5<interval) return;
    // Preserve the pacing phase instead of dropping to ~20 FPS when a 30 FPS
    // frame arrives a fraction of a millisecond before its nominal deadline.
    lastFrame+=Math.max(1,Math.floor((elapsed+.5)/interval))*interval;
    try {
      if (!activePreset) return;
      if (time-lastAudio>250) clearWaveform();
      const onBeat=time-lastBeat<120;
      if (options.cycle && !pendingPreset) {
        if (options.songMotion) {
          const sectionChanged=sectionAudioMs>=sectionMinAudioMs &&
            sectionShiftMs>=sectionHoldMs && time-lastAudio<=120 && energyRms>=.012;
          if (sectionChanged) {
            // Give the change a nearby rhythmic entry point. Sustained sections
            // still advance when they have no distinct beat.
            if (!sectionSwitchDeadline) sectionSwitchDeadline=time+900;
            if (onBeat || time>=sectionSwitchDeadline) {
              nextPreset(options.mobile?1:1.35);
              sectionSwitchDeadline=0;
            }
          } else {
            sectionSwitchDeadline=0;
          }
        } else {
          const due=options.cycleSeconds*1000;
          if (time-lastCycle>due && (onBeat || time-lastCycle>due+1500)) {
            nextPreset(onBeat?(options.mobile?.2:.35):options.mobile?.42:1.2);
          }
        }
      }
      const started=performance.now();
      const elapsedTime=Math.min(.1,Math.max(.001,
        (lastDraw?time-lastDraw:interval)/1000));
      // Explicit positive frame time also avoids Butterchurn's zero-delta
      // FPS singularity when a first frame shares its creation timestamp.
      renderInput.elapsedTime=elapsedTime;
      visualizer.render(renderInput);
      adapt('visualizer',time,performance.now()-started,lastDraw?time-lastDraw:0);
      lastDraw=time;
    } catch (error) {
      if (projectmIndexes.has(activePreset)) {
        unavailablePresets.add(activePreset);
        cancelPresetRequest();
        try { selectPreset(builtInNames[0],0); }
        catch (_) { fail(error); }
      } else fail(error);
    }
  }
  window.auralisVisuals = {
    addPresetNames(chunk) {
      for (const name of chunk) projectmIndexes.set(name,projectmIndexes.size);
      names=[...builtInNames,...projectmIndexes.keys()];
      orderRound=-1;
    },
    clearPresetNames() {
      projectmIndexes.clear();
      names=builtInNames.slice();
      orderRound=-1;
    },
    usePresetRotation(seed,position) {
      rotationSeed=seed;
      rotationPosition=position;
      orderRound=-1;
    },
    deliverPreset(ticket,source) {
      if (destroyed || pendingPreset?.ticket!==ticket) return;
      const {name,blend,automatic,retry}=pendingPreset;
      cancelPresetRequest();
      try {
        if (!source || typeof source!=='object') throw Error('Preset data unavailable');
        loadPreset(name,source,blend,automatic);
      } catch (_) {
        unavailablePresets.add(name);
        // Recover the previous renderer state if a shader failed during load.
        try {
          if (activeSource) loadPreset(activePreset,activeSource,0);
        } catch (error) {
          fail(error);
          return;
        }
        if (automatic && retry<3) nextPreset(blend,retry+1);
        else if (!activeSource) selectPreset(builtInNames[0],0);
      }
    },
    configure(next) {
      try {
        const previous=options;
        options={...options,...next};
        if (!['spectrum','visualizer'].includes(options.mode)) throw Error('Invalid mode');
        options.fps=frameLimits.includes(options.fps)?options.fps:30;
        options.cycleSeconds=[15,30,60].includes(options.cycleSeconds)?options.cycleSeconds:30;
        const modeChanged=options.mode!==previous.mode;
        const activityChanged=options.active!==previous.active;
        const songChanged=options.song!==previous.song;
        if (options.cycle!==previous.cycle) {
          sectionAudioMs=sectionShiftMs=sectionSwitchDeadline=0;
          lastCycle=performance.now();
        }
        if (songChanged && !Object.prototype.hasOwnProperty.call(next,'preset')) options.preset='';
        if (modeChanged || activityChanged || songChanged) stop();
        if (!options.songMotion && previous.songMotion)
          updateSongMotion(0,0,0);
        milk.style.display=options.mode==='visualizer'?'block':'none';
        spectrum.style.display=options.mode==='spectrum'?'block':'none';
        if (options.mode==='visualizer') {
          ensureMilk();
          if (!songInitialized || song!==options.song) {
            startSong();
          } else if (next.preset!==activePreset && names.includes(next.preset)) {
            selectPreset(next.preset,0);
          } else if (options.songMotion!==previous.songMotion && activeSource && !pendingPreset) {
            selectPreset(activePreset,0);
          }
        } else {
          cancelPresetRequest();
          songInitialized=false;
          const firstSpectrum=!analyzer;
          ensureSpectrum();
          if (firstSpectrum || modeChanged || options.spectrum!==previous.spectrum) {
            analyzer.setOptions({
              mode:2,radial:false,radialInvert:false,mirror:0,ledBars:false,barSpace:.1,
              outlineBars:false,alphaBars:false,peakLine:false,showPeaks:true,
              reflexRatio:0,fillAlpha:.2,lineWidth:1.5,roundBars:true,
              ...spectrumStyles[options.spectrum],
            });
          }
          if (firstSpectrum || modeChanged || options.palette!==previous.palette ||
              options.fps!==previous.fps || options.mobile!==previous.mobile) {
            analyzer.setOptions({
              gradient:options.palette,maxFPS:options.fps,loRes:options.mobile,
              onCanvasDraw:options.mobile?measureSpectrum:undefined,
            });
          }
        }
        resize();
        status.style.display='none';
        if (options.active) {
          if (options.fps!==previous.fps) lastFrame=performance.now()-1000/options.fps;
          if (modeChanged || activityChanged || songChanged) {
            lastCycle=performance.now();
            lastFrame=lastCycle-1000/options.fps;
          }
          if (options.mode==='spectrum') analyzer.start();
          else if (!request) request=requestAnimationFrame(loop);
        }
      } catch (error) { fail(error); }
    },
    feed(encoded,rate,input={}) {
      if (!options.active || destroyed || !Number.isFinite(rate) || rate<8000 || rate>192000) return;
      if (!input || typeof input!=='object') return;
      const format=input.format ?? 'uint8';
      const prepared=format==='power32le';
      if (!prepared && format!=='uint8' && format!=='float32le') return;
      if (prepared && (options.mode!=='spectrum' || input.targetRate!==spectrumRate)) return;
      const gain=input.gain ?? 1;
      if (!Number.isFinite(gain) || gain<0 || gain>1) return;
      const bytes=atob(encoded);
      const stride=format==='float32le' || prepared ? 4 : 1;
      const count=bytes.length/stride;
      if (!Number.isInteger(count) || count<128 || count>4096 ||
          (prepared && count!==512)) return;
      if (stride===4) {
        for (let i=0;i<bytes.length;i++) captureBytes[i]=bytes.charCodeAt(i);
      }
      const time=performance.now();
      const gainChanged=Math.abs(gain-inputGain)>Math.max(gain,inputGain,1e-9)*1e-6;
      const nextVolume=input.deviceVolume;
      if (Number.isInteger(nextVolume) && nextVolume>=0) {
        if (deviceVolume!==undefined && (deviceVolume!==nextVolume || gainChanged)) {
          // The capture position relative to hardware gain can vary by device.
          // Drop pending section changes and establish a fresh reference
          // after the volume ramp while preserving elapsed listening time.
          gainChangedAt=time;
          sectionShiftMs=sectionSwitchDeadline=0;
          rebaseSection=true;
        }
        deviceVolume=nextVolume;
      }
      if (gainChanged && Number.isFinite(lastAudio)) gainChangedAt=time;
      inputGain=gain;
      // Preserve full native precision through gain compensation and FFT.
      // Only Butterchurn's pinned waveform API needs unsigned 8-bit samples.
      const animated=options.mode==='visualizer';
      const targetRate=animated?analysisRate:spectrumRate;
      const sampleStep=rate/targetRate;
      const captureInterval=Number.isFinite(lastAudio)?time-lastAudio:33;
      const captureGap=captureInterval>180;
      const elapsed=Math.min(100,Math.max(1,captureInterval));
      if (captureGap) {
        clearSpectrum();
        lastBeat=-Infinity;
        impulses.fill(0);impulseAt.fill(-Infinity);
        previousMagnitude.fill(0);previousBandRms.fill(0);
        energyAverage=bassAverage=highAverage=0;
        bandAverage.fill(0);
        sectionShiftMs=sectionSwitchDeadline=0;
      }
      if (prepared) {
        audioRevision++;
        silent=false;
        smoothSpectrum(elapsed,input.quantized===true,true);
        lastAudio=time;
        return;
      }
      let sum=0;
      if (stride===1 && rate===targetRate && gain===1 && count>=1024) {
        // Android commonly provides an as-played 8-bit 44.1 kHz waveform.
        // Byte samples are already bounded, and need no resampling or gain.
        const start=count-1024;
        for (let i=0;i<1024;i++) {
          const byte=bytes.charCodeAt(start+i);
          const value=(byte-128)/128;
          signal[i]=value;
          sum+=value;
          if (animated) waveform[i]=byte;
        }
      } else {
        const readSample=stride===4 ? index=>captureView.getFloat32(index*4,true)
          : index=>(bytes.charCodeAt(index)-128)/128;
        for (let i=0;i<1024;i++) {
          const source=count-1-(1023-i)*sampleStep;
          let sample=0;
          if (source>=0) {
            const index=Math.floor(source);
            sample=readSample(index);
            if (source!==index && index+1<count)
              sample+=(readSample(index+1)-sample)*(source-index);
          }
          const value=gain>0 && Number.isFinite(sample)?sample/gain:0;
          signal[i]=Math.max(-1,Math.min(1,value));
          sum+=signal[i];
          if (animated) waveform[i]=Math.min(255,Math.round(128+signal[i]*128));
        }
      }
      audioRevision++;
      silent=false;
      const mean=sum/1024;
      fft(mean,elapsed,stride===1);
      if (animated) react(time,mean,elapsed,captureGap);
      lastAudio=time;
    },
    step(direction) {
      try {
        ensureMilk();
        if (direction===0) nextPreset(options.mobile?.42:1.2);
        else {
          const current=names.indexOf(pendingPreset?.name || activePreset);
          const next=(current+direction+names.length)%names.length;
          selectPreset(names[next],options.mobile?.42:1.2);
        }
      } catch (error) { fail(error); }
    },
    destroy() {
      destroyed=true;options.active=false;stop();
      cancelPresetRequest();
      if (analyzer) analyzer.destroy();
      if (audioContext) audioContext.close().catch(()=>{});
      const gl=milk.getContext('webgl2') || milk.getContext('webgl');
      if (gl) gl.getExtension('WEBGL_lose_context')?.loseContext();
      visualizer=null;analyzer=null;resizeObserver.disconnect();
      window.removeEventListener('resize',resizeDisplay);
    },
  };
  const resizeObserver=new ResizeObserver(resizeDisplay);
  resizeObserver.observe(document.getElementById('surface'));
  window.addEventListener('resize',resizeDisplay);
  document.addEventListener('visibilitychange',()=>{
    // Desktop occlusion/focus loss is not a user-requested stop. Flutter/native
    // window lifecycle still stops desktop capture/rendering on minimization.
    if (document.hidden && options.mobile) stop();
  });
  milk.addEventListener('webglcontextlost',event=>{
    event.preventDefault();fail(Error('The GPU context was lost. Please retry.'));
  });
  window.addEventListener('pagehide',()=>window.auralisVisuals.destroy());
  send({type:'ready',presets:names});
})();
