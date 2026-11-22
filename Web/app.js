'use strict';
const $ = id => document.getElementById(id);

function preventPageZoom() {
  const tapInterval = 350;
  const tapRadius = 24;
  const tapSlop = 12;
  let start = null;
  let previous = null;
  const distance = (a, b) => Math.hypot(a.clientX - b.clientX, a.clientY - b.clientY);
  const reset = () => { start = null; previous = null; };
  const cancelZoom = event => {
    if (event.cancelable) event.preventDefault();
  };
  const cancelMultiTouch = event => {
    if (event.touches.length < 2) return false;
    reset();
    cancelZoom(event);
    return true;
  };

  // Some browsers ignore the viewport scale limit. Also cancel their pinch events.
  document.addEventListener('gesturestart', cancelZoom, { passive: false });
  document.addEventListener('gesturechange', cancelZoom, { passive: false });
  document.addEventListener('wheel', event => {
    if (event.ctrlKey) cancelZoom(event);
  }, { passive: false });

  document.addEventListener('touchstart', event => {
    if (cancelMultiTouch(event)) return;
    start = { touch: event.touches[0], time: event.timeStamp };
  }, { passive: false });
  document.addEventListener('touchmove', event => {
    if (cancelMultiTouch(event)) return;
    if (start && (event.touches.length !== 1 || distance(start.touch, event.touches[0]) > tapSlop)) reset();
  }, { passive: false });
  document.addEventListener('touchcancel', reset, { passive: true });
  document.addEventListener('touchend', event => {
    const touch = event.changedTouches[0];
    if (!start || event.touches.length || event.changedTouches.length !== 1 ||
        start.touch.identifier !== touch.identifier || distance(start.touch, touch) > tapSlop ||
        event.timeStamp - start.time > tapInterval) {
      reset();
      return;
    }
    start = null;

    // Fallback for browsers that still zoom on two single-finger taps.
    const doubleTap = previous && event.timeStamp - previous.time <= tapInterval && distance(previous.touch, touch) <= tapRadius;
    previous = { touch, time: event.timeStamp };
    if (doubleTap && event.cancelable && !event.defaultPrevented) {
      event.preventDefault();
      // Cancelling touchend also suppresses its synthetic click. Activate the control once.
      if (event.target instanceof Element) event.target.closest('button, a[href], summary')?.click();
    }
  }, { passive: false });
}

preventPageZoom();

const store = {
  get(key) { try { return localStorage.getItem(key); } catch { return null; } },
  set(key, value) { try { localStorage.setItem(key, value); } catch {} }
};
const fragmentToken = new URLSearchParams(location.hash.slice(1)).get('token');
let token = fragmentToken || store.get('remote-token');
// Keep the fragment in the launch URL: a Home Screen web app may have its own storage.
// URL fragments are never sent in HTTP requests; the token is also kept locally for normal Safari visits.
if (fragmentToken) store.set('remote-token', fragmentToken);
let service = store.get('remote-service') || 'auto';
if (!['auto', 'youtube', 'vlc'].includes(service)) service = 'auto';
let connected = false, busy = false, pollRunning = false, generation = 0, lastApplied = 0;
let resolvedService = null;

function id() {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  bytes[6] = bytes[6] & 15 | 64; bytes[8] = bytes[8] & 63 | 128;
  const s = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
  return `${s.slice(0,8)}-${s.slice(8,12)}-${s.slice(12,16)}-${s.slice(16,20)}-${s.slice(20)}`;
}
function time(seconds) {
  const n = Math.max(0, Math.floor(Number(seconds) || 0));
  const h = Math.floor(n / 3600), m = Math.floor(n % 3600 / 60), s = String(n % 60).padStart(2, '0');
  return h ? `${h}:${String(m).padStart(2,'0')}:${s}` : `${m}:${s}`;
}
function updateButtons() {
  document.querySelectorAll('.control').forEach(button => {
    const seek = ['seekBack', 'seekForward'].includes(button.dataset.action);
    button.disabled = busy || !connected || (seek && resolvedService === 'system');
  });
  $('play-button').setAttribute('aria-busy', String(busy));
}
function setConnection(online, text) {
  connected = online;
  $('connection').className = `connection ${online ? 'online' : 'offline'}`;
  $('connection-text').textContent = text;
  updateButtons();
}
function showError(message) { $('error').textContent = message; $('error').hidden = !message; }
function render(state) {
  if (state.service) {
    resolvedService = state.service;
    $('source').textContent = ({vlc:'VLC', youtube:'YOUTUBE · GOOGLE CHROME', system:'МЕДИАКНОПКА MAC'})[state.service] || 'ВАШ MAC';
    $('title').textContent = state.title || 'Откройте видео на Mac';
    const playing = state.playing;
    $('play-icon').toggleAttribute('hidden', playing === true);
    $('pause-icon').toggleAttribute('hidden', playing !== true);
    $('play-label').textContent = playing === true ? 'Пауза' : playing === false ? 'Продолжить' : 'Play / pause';
    $('playback-status').textContent = playing === true ? 'Воспроизводится' : playing === false ? 'На паузе' : 'Управление текущим медиаплеером';
    $('timeline').hidden = !(state.duration > 0);
    $('position').textContent = time(state.position);
    $('duration').textContent = time(state.duration);
    $('progress-fill').style.width = `${state.duration > 0 ? Math.max(0,Math.min(100,state.position / state.duration * 100)) : 0}%`;
    $('notice').textContent = state.service === 'system' ? 'Для перемотки выберите YouTube или VLC' : 'Перемотка — ровно на 15 секунд';
  }
  if (typeof state.volume === 'number') $('volume-value').textContent = `${state.volume}%`;
  if (typeof state.muted === 'boolean') {
    $('mute-button').setAttribute('aria-pressed', String(state.muted));
    $('mute-button').setAttribute('aria-label', state.muted ? 'Включить звук' : 'Выключить звук');
    $('mute-label').textContent = state.muted ? 'Без звука' : 'Звук включён';
  }
  updateButtons();
}
async function request(path, payload) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const response = await fetch(path, {method:'POST', cache:'no-store', headers:{'Content-Type':'application/json','Authorization':`Bearer ${token}`}, body:JSON.stringify(payload), signal:controller.signal});
    const data = await response.json();
    if (response.status === 401) { $('pairing').hidden = false; connected = false; }
    if (!response.ok) { const error = new Error(data.error || 'Команда не выполнена'); error.server = true; error.unauthorized = response.status === 401; throw error; }
    return data.state;
  } finally { clearTimeout(timer); }
}
async function poll() {
  if (!token || busy || pollRunning || document.hidden) return;
  pollRunning = true;
  const seq = ++generation, selected = service;
  try {
    const state = await request('/api/status', {service:selected});
    if (selected !== service || seq < lastApplied) return;
    lastApplied = seq; render(state); setConnection(true, 'Подключено'); showError('');
  } catch (error) {
    if (selected !== service || seq < lastApplied) return;
    lastApplied = seq;
    if (error.unauthorized) {
      setConnection(false, 'Не подключён'); showError(error.message);
    } else if (error.server) {
      // The Mac is reachable; enable actions such as system volume, even if a player is unavailable.
      resolvedService = null; setConnection(true, 'Mac на связи'); showError(error.message);
    } else {
      setConnection(false, 'Нет связи'); showError('Mac не отвечает. Проверьте Wi-Fi и запущен ли Remote Control.');
    }
  } finally { pollRunning = false; }
}
async function command(action) {
  if (busy || !connected) return;
  busy = true; updateButtons(); showError('');
  const seq = ++generation, selected = service;
  try {
    const state = await request('/api/command', {service:selected, action, id:id()});
    if (selected !== service) return;
    lastApplied = seq; render(state); setConnection(true, 'Подключено');
  } catch (error) {
    if (selected !== service) return;
    lastApplied = seq;
    if (error.unauthorized) { setConnection(false, 'Не подключён'); showError(error.message); }
    else if (error.server) showError(error.message);
    else {
      setConnection(false, 'Нет ответа');
      showError('Нет ответа от Mac. Команда могла выполниться — дождитесь восстановления связи перед повтором.');
    }
  } finally { busy = false; updateButtons(); }
}
function selectService(value) {
  service = value; store.set('remote-service', value); resolvedService = null;
  document.querySelectorAll('[data-service]').forEach(button => button.setAttribute('aria-pressed', String(button.dataset.service === value)));
  connected = false; updateButtons(); showError('');
  $('connection-text').textContent = 'Подключение';
  $('connection').className = 'connection';
  $('source').textContent = ({auto:'ВАШ КОМПЬЮТЕР',youtube:'YOUTUBE · GOOGLE CHROME',vlc:'VLC'})[value];
  $('title').textContent = 'Подключаемся к плееру';
  $('playback-status').textContent = 'Проверяем состояние на Mac';
  $('timeline').hidden = true;
  // A previous in-flight poll may belong to another service; its completion is ignored.
  if (pollRunning) setTimeout(poll, 150); else poll();
}
document.querySelectorAll('[data-service]').forEach(button => button.addEventListener('click', () => { if (!busy) selectService(button.dataset.service); }));
document.querySelectorAll('[data-action]').forEach(button => button.addEventListener('click', () => command(button.dataset.action)));
$('reconnect').addEventListener('click', poll);
document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(); });
window.addEventListener('pageshow', poll);
window.addEventListener('online', poll);
if (!token) { $('pairing').hidden = false; setConnection(false,'Не подключён'); }
else selectService(service);
setInterval(poll, 3000);

