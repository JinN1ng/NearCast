import Foundation

enum WebPlayerHTML {
    static let manifestJSON = ##"""
{
  "name": "NearCast",
  "short_name": "NearCast",
  "start_url": "/",
  "display": "standalone",
  "background_color": "#000000",
  "theme_color": "#000000",
  "icons": [
    {
      "src": "/icon.svg",
      "sizes": "any",
      "type": "image/svg+xml"
    }
  ]
}
"""##

    static let iconSVG = ##"""
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512">
  <defs>
    <linearGradient id="bg" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#0A84FF"/>
      <stop offset="100%" stop-color="#5E5CE6"/>
    </linearGradient>
  </defs>
  <rect width="512" height="512" rx="112" fill="url(#bg)"/>
  <rect x="86" y="132" width="340" height="224" rx="28" fill="none" stroke="#FFFFFF" stroke-width="26"/>
  <path d="M188 400 L324 400" stroke="#FFFFFF" stroke-width="26" stroke-linecap="round"/>
  <circle cx="256" cy="244" r="22" fill="#FFFFFF"/>
  <path d="M210 244 A46 46 0 0 1 302 244" fill="none" stroke="#FFFFFF" stroke-width="18" stroke-linecap="round"/>
  <path d="M172 244 A84 84 0 0 1 340 244" fill="none" stroke="#FFFFFF" stroke-width="18" stroke-linecap="round" opacity="0.72"/>
</svg>
"""##

    static let indexHTML = ##"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover" />
  <meta name="apple-mobile-web-app-capable" content="yes" />
  <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent" />
  <meta name="apple-mobile-web-app-title" content="NearCast" />
  <link rel="manifest" href="/manifest.json" />
  <link rel="apple-touch-icon" href="/icon.svg" />
  <link rel="icon" type="image/svg+xml" href="/icon.svg" />
  <title>NearCast</title>
  <style>
    :root {
      --glass: rgba(24, 24, 28, 0.72);
      --glass-border: rgba(255, 255, 255, 0.14);
      --accent: #0A84FF;
      --accent-green: #30D158;
      --text: #F5F5F7;
      --muted: rgba(245, 245, 247, 0.68);
    }
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; user-select: none; -webkit-user-select: none; }
    html, body {
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      overflow: hidden;
      background: #000;
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", sans-serif;
    }
    #stage {
      position: fixed;
      inset: 0;
      background: #000;
      overflow: hidden;
    }
    .media-el {
      position: absolute;
      top: 50%;
      left: 50%;
      width: 100vw;
      height: 100vh;
      transform: translate(-50%, -50%) rotate(0deg);
      object-fit: contain;
      background: #000;
      display: none;
    }
    .media-el.active {
      display: block;
    }
    .media-el.cover {
      object-fit: cover;
    }

    #overlay-status {
      position: fixed;
      inset: 0;
      display: flex;
      flex-direction: column;
      align-items: center;
      justify-content: center;
      gap: 14px;
      padding: 28px;
      text-align: center;
      background: radial-gradient(circle at 50% 30%, rgba(10, 132, 255, 0.14), rgba(0,0,0,0.92) 65%);
      transition: opacity 0.25s ease;
      z-index: 10;
    }
    #overlay-status.hidden {
      opacity: 0;
      pointer-events: none;
    }
    .pulse-ring {
      width: 58px;
      height: 58px;
      border-radius: 50%;
      border: 3px solid rgba(10, 132, 255, 0.35);
      border-top-color: var(--accent);
      animation: spin 1s linear infinite;
    }
    @keyframes spin { to { transform: rotate(360deg); } }
    .status-title { font-size: 20px; font-weight: 600; letter-spacing: -0.01em; }
    .status-sub { font-size: 14px; color: var(--muted); max-width: 340px; line-height: 1.5; }

    #hud-top {
      position: fixed;
      top: max(14px, env(safe-area-inset-top));
      left: 50%;
      transform: translateX(-50%);
      display: flex;
      align-items: center;
      gap: 8px;
      padding: 7px 14px;
      border-radius: 999px;
      background: var(--glass);
      border: 1px solid var(--glass-border);
      backdrop-filter: blur(20px);
      -webkit-backdrop-filter: blur(20px);
      font-size: 12px;
      font-variant-numeric: tabular-nums;
      color: var(--text);
      transition: opacity 0.28s ease, transform 0.28s ease;
      z-index: 20;
      white-space: nowrap;
    }
    #hud-top.hidden {
      opacity: 0;
      transform: translate(-50%, -14px);
      pointer-events: none;
    }
    .dot {
      width: 8px;
      height: 8px;
      border-radius: 50%;
      background: #FF9F0A;
    }
    .dot.live { background: var(--accent-green); box-shadow: 0 0 8px var(--accent-green); }

    #hud-bottom {
      position: fixed;
      bottom: max(18px, env(safe-area-inset-bottom));
      left: 50%;
      transform: translateX(-50%);
      display: flex;
      flex-wrap: wrap;
      justify-content: center;
      align-items: center;
      gap: 8px;
      max-width: calc(100vw - 24px);
      padding: 8px 10px;
      border-radius: 20px;
      background: var(--glass);
      border: 1px solid var(--glass-border);
      backdrop-filter: blur(22px);
      -webkit-backdrop-filter: blur(22px);
      transition: opacity 0.28s ease, transform 0.28s ease;
      z-index: 20;
    }
    #hud-bottom.hidden {
      opacity: 0;
      transform: translate(-50%, 18px);
      pointer-events: none;
    }
    .btn {
      appearance: none;
      border: 1px solid rgba(255,255,255,0.12);
      background: rgba(255,255,255,0.08);
      color: var(--text);
      font-size: 13px;
      font-weight: 500;
      padding: 8px 13px;
      border-radius: 12px;
      cursor: pointer;
      display: inline-flex;
      align-items: center;
      gap: 5px;
      transition: background 0.15s ease, border-color 0.15s ease;
    }
    .btn:active { transform: scale(0.96); }
    .btn.on {
      background: rgba(10, 132, 255, 0.32);
      border-color: rgba(10, 132, 255, 0.85);
      color: #fff;
    }
    .btn.green {
      background: rgba(48, 209, 88, 0.26);
      border-color: rgba(48, 209, 88, 0.8);
    }
    .sep {
      width: 1px;
      height: 20px;
      background: rgba(255,255,255,0.14);
      margin: 0 2px;
    }
  </style>
</head>
<body>
  <div id="stage">
    <video id="video" class="media-el active" playsinline autoplay muted></video>
    <img id="mjpeg" class="media-el" alt="NearCast MJPEG" />
  </div>

  <div id="overlay-status">
    <div class="pulse-ring"></div>
    <div class="status-title" id="status-title">正在连接 iPhone 投屏...</div>
    <div class="status-sub" id="status-sub">
      请确保 iPhone 已开启 NearCast 屏幕投屏，并与 iPad 处于同一 Wi-Fi 或个人热点下。断线会自动重连。
    </div>
  </div>

  <div id="hud-top">
    <span class="dot" id="live-dot"></span>
    <span id="telemetry">连接中...</span>
  </div>

  <div id="hud-bottom">
    <button class="btn on" id="btn-h264">H.264 高清</button>
    <button class="btn" id="btn-mjpeg">MJPEG 极速</button>
    <div class="sep"></div>
    <button class="btn" id="btn-quality">1080p 60fps</button>
    <button class="btn" id="btn-audio">🔇 声音</button>
    <button class="btn" id="btn-rotate">↻ 旋转</button>
    <button class="btn" id="btn-fit">适应</button>
    <button class="btn" id="btn-fs">全屏</button>
  </div>

  <script>
  (() => {
    const video = document.getElementById('video');
    const mjpeg = document.getElementById('mjpeg');
    const stage = document.getElementById('stage');
    const overlay = document.getElementById('overlay-status');
    const statusTitle = document.getElementById('status-title');
    const statusSub = document.getElementById('status-sub');
    const hudTop = document.getElementById('hud-top');
    const hudBottom = document.getElementById('hud-bottom');
    const liveDot = document.getElementById('live-dot');
    const telemetry = document.getElementById('telemetry');

    const btnH264 = document.getElementById('btn-h264');
    const btnMJPEG = document.getElementById('btn-mjpeg');
    const btnQuality = document.getElementById('btn-quality');
    const btnAudio = document.getElementById('btn-audio');
    const btnRotate = document.getElementById('btn-rotate');
    const btnFit = document.getElementById('btn-fit');
    const btnFS = document.getElementById('btn-fs');

    const MSEClass = window.ManagedMediaSource || window.MediaSource;

    const qualityPresets = [
      { label: '720p 30fps', maxDimension: 1280, fps: 30, bitrateMbps: 5, jpegQuality: 0.55 },
      { label: '1080p 30fps', maxDimension: 1920, fps: 30, bitrateMbps: 8, jpegQuality: 0.65 },
      { label: '1080p 60fps', maxDimension: 1920, fps: 60, bitrateMbps: 12, jpegQuality: 0.62 }
    ];
    let qualityIndex = 2;

    let mode = MSEClass ? 'h264' : 'mjpeg';
    let ws = null;
    let reconnectTimer = null;
    let streamOrientation = 0;
    let manualRotation = 0;
    let coverMode = false;
    let audioEnabled = false;
    let audioCtx = null;
    let nextAudioTime = 0;

    // MSE state
    let mediaSource = null;
    let sourceBuffer = null;
    let mediaObjectURL = null;
    let appendQueue = [];
    let currentMime = '';
    let streamW = 0;
    let streamH = 0;
    let frameCountWindow = 0;
    let lastFPSCalc = performance.now();
    let measuredFPS = 0;
    let hasReceivedFrame = false;

    // HUD auto-hide
    let hudVisible = true;
    let hudTimer = null;
    let wakeLock = null;

    function showHUD(autoHide = true) {
      hudVisible = true;
      hudTop.classList.remove('hidden');
      hudBottom.classList.remove('hidden');
      clearTimeout(hudTimer);
      if (autoHide && hasReceivedFrame) {
        hudTimer = setTimeout(() => {
          hudVisible = false;
          hudTop.classList.add('hidden');
          hudBottom.classList.add('hidden');
        }, 3600);
      }
    }

    stage.addEventListener('click', () => {
      if (hudVisible && hasReceivedFrame) {
        clearTimeout(hudTimer);
        hudVisible = false;
        hudTop.classList.add('hidden');
        hudBottom.classList.add('hidden');
      } else {
        showHUD(true);
      }
    });

    async function requestWakeLock() {
      try {
        if ('wakeLock' in navigator && !wakeLock) {
          wakeLock = await navigator.wakeLock.request('screen');
          wakeLock.addEventListener('release', () => { wakeLock = null; });
        }
      } catch (_) {}
    }

    function applyTransform() {
      const deg = (streamOrientation + manualRotation) % 360;
      const swapped = (deg === 90 || deg === 270);
      const vw = window.innerWidth;
      const vh = window.innerHeight;
      const w = swapped ? vh : vw;
      const h = swapped ? vw : vh;

      for (const el of [video, mjpeg]) {
        el.style.width = w + 'px';
        el.style.height = h + 'px';
        el.style.transform = `translate(-50%, -50%) rotate(${deg}deg)`;
        el.classList.toggle('cover', coverMode);
      }
    }
    window.addEventListener('resize', applyTransform);
    window.addEventListener('orientationchange', () => setTimeout(applyTransform, 150));
    applyTransform();

    function setOverlay(show, title, sub) {
      if (title) statusTitle.textContent = title;
      if (sub) statusSub.textContent = sub;
      overlay.classList.toggle('hidden', !show);
    }

    function updateModeButtons() {
      btnH264.classList.toggle('on', mode === 'h264');
      btnMJPEG.classList.toggle('on', mode === 'mjpeg');
      video.classList.toggle('active', mode === 'h264');
      mjpeg.classList.toggle('active', mode === 'mjpeg');
    }

    function cleanupMSE() {
      appendQueue = [];
      sourceBuffer = null;
      if (mediaSource) {
        try {
          if (mediaSource.readyState === 'open') mediaSource.endOfStream();
        } catch (_) {}
        mediaSource = null;
      }
      if (mediaObjectURL) {
        URL.revokeObjectURL(mediaObjectURL);
        mediaObjectURL = null;
      }
      video.removeAttribute('src');
      video.load();
    }

    function initMSE(mime) {
      if (!MSEClass) {
        switchMode('mjpeg');
        return;
      }
      cleanupMSE();
      currentMime = mime;
      // Crucial for iOS/iPadOS 17+ ManagedMediaSource activation without AirPlay source
      video.disableRemotePlayback = true;
      video.muted = true;
      video.playsInline = true;
      video.autoplay = true;

      mediaSource = new MSEClass();
      mediaObjectURL = URL.createObjectURL(mediaSource);
      video.src = mediaObjectURL;

      mediaSource.addEventListener('sourceopen', () => {
        if (!mediaSource || mediaSource.readyState !== 'open') return;
        try {
          sourceBuffer = mediaSource.addSourceBuffer(mime);
          sourceBuffer.mode = 'segments';
          sourceBuffer.addEventListener('updateend', onSourceBufferUpdateEnd);
          sourceBuffer.addEventListener('error', () => {
            if (ws && ws.readyState === WebSocket.OPEN) {
              ws.send(JSON.stringify({ type: 'keyframe' }));
            }
          });
          flushAppendQueue();
        } catch (err) {
          console.error('addSourceBuffer failed:', err);
          switchMode('mjpeg');
        }
      }, { once: true });
    }

    function flushAppendQueue() {
      if (!sourceBuffer || sourceBuffer.updating || appendQueue.length === 0) return;
      if (!mediaSource || mediaSource.readyState !== 'open') return;

      // Prevent unbounded lag if browser paused briefly
      if (appendQueue.length > 20) {
        appendQueue = appendQueue.slice(-1);
        if (ws && ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify({ type: 'keyframe' }));
        }
      }

      const chunk = appendQueue.shift();
      try {
        sourceBuffer.appendBuffer(chunk);
      } catch (err) {
        if (err && err.name === 'QuotaExceededError') {
          try {
            if (video.buffered.length > 0 && video.currentTime > 1.0) {
              sourceBuffer.remove(0, video.currentTime - 0.5);
              appendQueue.unshift(chunk);
              return;
            }
          } catch (_) {}
        }
        initMSE(currentMime);
        if (ws && ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify({ type: 'keyframe' }));
        }
      }
    }

    function onSourceBufferUpdateEnd() {
      if (!sourceBuffer || sourceBuffer.updating) return;

      if (video.buffered.length > 0) {
        const start = video.buffered.start(0);
        const end = video.buffered.end(video.buffered.length - 1);

        // Trim old buffer to avoid Safari memory cap on long sessions
        if (video.currentTime - start > 3.0) {
          try {
            sourceBuffer.remove(start, video.currentTime - 1.2);
            return;
          } catch (_) {}
        }

        // Low-latency live-edge chase
        const lag = end - video.currentTime;
        if (lag > 0.35) {
          video.currentTime = Math.max(start, end - 0.04);
          video.playbackRate = 1.0;
        } else if (lag > 0.13) {
          video.playbackRate = 1.08;
        } else {
          video.playbackRate = 1.0;
        }

        if (video.paused && end > 0.01) {
          video.play().catch(() => {});
        }
      }

      flushAppendQueue();
    }

    function playPCMAudio(buffer) {
      if (!audioEnabled || !audioCtx || buffer.byteLength <= 6) return;
      if (audioCtx.state === 'suspended') {
        audioCtx.resume().catch(() => {});
      }
      const view = new DataView(buffer);
      const sampleRate = view.getUint32(1, true);
      const channels = view.getUint8(5);
      if (sampleRate < 8000 || (channels !== 1 && channels !== 2)) return;

      const sampleCount = (buffer.byteLength - 6) / 2;
      const frameCount = Math.floor(sampleCount / channels);
      if (frameCount <= 0) return;

      const audioBuffer = audioCtx.createBuffer(channels, frameCount, sampleRate);
      if (channels === 1) {
        const ch0 = audioBuffer.getChannelData(0);
        for (let i = 0; i < frameCount; i++) {
          ch0[i] = view.getInt16(6 + i * 2, true) / 32768.0;
        }
      } else {
        const ch0 = audioBuffer.getChannelData(0);
        const ch1 = audioBuffer.getChannelData(1);
        for (let i = 0; i < frameCount; i++) {
          const off = 6 + i * 4;
          ch0[i] = view.getInt16(off, true) / 32768.0;
          ch1[i] = view.getInt16(off + 2, true) / 32768.0;
        }
      }

      const src = audioCtx.createBufferSource();
      src.buffer = audioBuffer;
      src.connect(audioCtx.destination);

      const now = audioCtx.currentTime;
      if (nextAudioTime < now + 0.01 || nextAudioTime > now + 0.22) {
        nextAudioTime = now + 0.03;
      }
      src.start(nextAudioTime);
      nextAudioTime += audioBuffer.duration;
    }

    function startMJPEGStream() {
      mjpeg.src = '/mjpeg?t=' + Date.now();
      mjpeg.onload = () => {
        if (!hasReceivedFrame) {
          hasReceivedFrame = true;
          setOverlay(false);
          liveDot.classList.add('live');
          showHUD(true);
        }
      };
    }

    function stopMJPEGStream() {
      mjpeg.removeAttribute('src');
    }

    function switchMode(newMode) {
      if (newMode === 'h264' && !MSEClass) {
        alert('当前浏览器不支持 H.264 MSE，将保持 MJPEG 极速模式');
        return;
      }
      mode = newMode;
      updateModeButtons();
      if (mode === 'mjpeg') {
        cleanupMSE();
        startMJPEGStream();
      } else {
        stopMJPEGStream();
      }
      if (ws && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ type: 'mode', mode }));
      }
      showHUD(true);
    }

    function connectWS() {
      clearTimeout(reconnectTimer);
      if (ws) {
        try { ws.close(); } catch (_) {}
        ws = null;
      }

      const proto = location.protocol === 'https:' ? 'wss:' : 'ws:';
      const url = `${proto}//${location.host}/ws`;
      ws = new WebSocket(url);
      ws.binaryType = 'arraybuffer';

      ws.onopen = () => {
        liveDot.classList.add('live');
        requestWakeLock();
        ws.send(JSON.stringify({ type: 'mode', mode }));
        if (audioEnabled) {
          ws.send(JSON.stringify({ type: 'audio', enabled: true }));
        }
        if (mode === 'mjpeg') {
          startMJPEGStream();
        }
      };

      ws.onmessage = (event) => {
        if (typeof event.data === 'string') {
          try {
            const msg = JSON.parse(event.data);
            if (msg.type === 'init') {
              streamW = msg.width || 0;
              streamH = msg.height || 0;
              if (typeof msg.orientation === 'number') {
                streamOrientation = msg.orientation;
                applyTransform();
              }
              if (mode === 'h264' && msg.mime) {
                initMSE(msg.mime);
              }
            } else if (msg.type === 'orientation') {
              streamOrientation = msg.deg || 0;
              applyTransform();
            }
          } catch (_) {}
          return;
        }

        const buf = event.data;
        if (!(buf instanceof ArrayBuffer) || buf.byteLength < 2) return;
        const type = new Uint8Array(buf, 0, 1)[0];

        if (type === 0x01 || type === 0x02) {
          if (mode !== 'h264') return;
          const payload = buf.slice(1);
          appendQueue.push(payload);
          flushAppendQueue();

          if (type === 0x02) {
            frameCountWindow++;
            if (!hasReceivedFrame) {
              hasReceivedFrame = true;
              setOverlay(false);
              showHUD(true);
            }
          }
        } else if (type === 0x03) {
          playPCMAudio(buf);
        }
      };

      ws.onclose = () => {
        liveDot.classList.remove('live');
        hasReceivedFrame = false;
        stopMJPEGStream();
        cleanupMSE();
        setOverlay(true, '等待 iPhone 投屏...', '投屏已暂停或尚未开启，正在自动重连...');
        showHUD(false);
        reconnectTimer = setTimeout(connectWS, 1200);
      };

      ws.onerror = () => {
        try { ws.close(); } catch (_) {}
      };
    }

    // Telemetry ticker
    setInterval(() => {
      const now = performance.now();
      const dt = (now - lastFPSCalc) / 1000;
      if (dt >= 0.8) {
        measuredFPS = Math.round(frameCountWindow / dt);
        frameCountWindow = 0;
        lastFPSCalc = now;
      }

      if (!ws || ws.readyState !== WebSocket.OPEN) {
        telemetry.textContent = '等待连接...';
        return;
      }
      if (mode === 'mjpeg') {
        telemetry.textContent = `MJPEG 极速模式 · ${audioEnabled ? '声音开' : '静音'}`;
      } else {
        let lagMs = 0;
        if (video.buffered.length > 0) {
          const end = video.buffered.end(video.buffered.length - 1);
          lagMs = Math.max(0, Math.round((end - video.currentTime) * 1000));
        }
        const dim = streamW && streamH ? `${streamW}×${streamH}` : '准备中';
        telemetry.textContent = `H.264 · ${dim} · ${measuredFPS} fps · 缓冲 ${lagMs}ms`;
      }
    }, 500);

    // Button handlers
    btnH264.addEventListener('click', (e) => { e.stopPropagation(); switchMode('h264'); });
    btnMJPEG.addEventListener('click', (e) => { e.stopPropagation(); switchMode('mjpeg'); });

    btnQuality.addEventListener('click', (e) => {
      e.stopPropagation();
      qualityIndex = (qualityIndex + 1) % qualityPresets.length;
      const p = qualityPresets[qualityIndex];
      btnQuality.textContent = p.label;
      if (ws && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({
          type: 'config',
          maxDimension: p.maxDimension,
          fps: p.fps,
          bitrateMbps: p.bitrateMbps,
          jpegQuality: p.jpegQuality
        }));
      }
      showHUD(true);
    });

    btnAudio.addEventListener('click', (e) => {
      e.stopPropagation();
      audioEnabled = !audioEnabled;
      if (audioEnabled) {
        const AudioCtx = window.AudioContext || window.webkitAudioContext;
        if (!audioCtx && AudioCtx) {
          audioCtx = new AudioCtx();
        }
        if (audioCtx && audioCtx.state === 'suspended') {
          audioCtx.resume().catch(() => {});
        }
        nextAudioTime = 0;
      }
      btnAudio.textContent = audioEnabled ? '🔊 声音开' : '🔇 声音';
      btnAudio.classList.toggle('green', audioEnabled);
      if (ws && ws.readyState === WebSocket.OPEN) {
        ws.send(JSON.stringify({ type: 'audio', enabled: audioEnabled }));
      }
      showHUD(true);
    });

    btnRotate.addEventListener('click', (e) => {
      e.stopPropagation();
      manualRotation = (manualRotation + 90) % 360;
      applyTransform();
      showHUD(true);
    });

    btnFit.addEventListener('click', (e) => {
      e.stopPropagation();
      coverMode = !coverMode;
      btnFit.textContent = coverMode ? '铺满' : '适应';
      btnFit.classList.toggle('on', coverMode);
      applyTransform();
      showHUD(true);
    });

    btnFS.addEventListener('click', (e) => {
      e.stopPropagation();
      const docEl = document.documentElement;
      if (!document.fullscreenElement && !document.webkitFullscreenElement) {
        if (docEl.requestFullscreen) docEl.requestFullscreen().catch(() => {});
        else if (docEl.webkitRequestFullscreen) docEl.webkitRequestFullscreen();
        else if (video.webkitEnterFullscreen) video.webkitEnterFullscreen();
      } else {
        if (document.exitFullscreen) document.exitFullscreen().catch(() => {});
        else if (document.webkitExitFullscreen) document.webkitExitFullscreen();
      }
      showHUD(true);
    });

    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'visible') {
        requestWakeLock();
        if (!ws || ws.readyState !== WebSocket.OPEN) {
          connectWS();
        } else if (mode === 'h264') {
          ws.send(JSON.stringify({ type: 'keyframe' }));
          if (video.buffered.length > 0) {
            video.currentTime = Math.max(0, video.buffered.end(video.buffered.length - 1) - 0.04);
            video.play().catch(() => {});
          }
        }
      }
    });

    updateModeButtons();
    connectWS();
  })();
  </script>
</body>
</html>
"""##
}
