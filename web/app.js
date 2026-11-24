(() => {
  const $ = id => document.getElementById(id);
  const pairView = $('pairView');
  const remoteView = $('remoteView');
  const pairForm = $('pairForm');
  const pairCode = $('pairCode');
  const pairError = $('pairError');
  const pairButton = $('pairButton');
  const touchpad = $('touchpad');
  const input = $('keyboardInput');
  const permissionNotice = $('permissionNotice');
  const connectionStatus = $('connectionStatus');
  const statusText = $('statusText');
  const toast = $('toast');
  let token = sessionStorage.getItem('touchlink-token') || '';
  let pending = [];
  let sending = false;
  let dragging = false;
  let toastTimer;

  function showToast(message) {
    toast.textContent = message;
    toast.hidden = false;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => { toast.hidden = true; }, 3500);
  }

  function setView(connected) {
    pairView.hidden = connected;
    remoteView.hidden = !connected;
    connectionStatus.classList.toggle('online', connected);
    statusText.textContent = connected ? '已连接' : '等待连接';
  }

  async function request(path, data, authorization = token) {
    const headers = {};
    if (authorization) headers.Authorization = `Bearer ${authorization}`;
    if (data) headers['Content-Type'] = 'application/json';
    const response = await fetch(path, {
      method: data ? 'POST' : 'GET',
      headers,
      body: data ? JSON.stringify(data) : undefined,
      cache: 'no-store',
      keepalive: Boolean(data),
    });
    const result = await response.json();
    if (!response.ok) {
      const error = new Error(result.error || '连接失败，请重试。');
      error.status = response.status;
      throw error;
    }
    return result;
  }

  function unpair(revoke = true) {
    const previousToken = token;
    gesture.cancel();
    pending = [];
    token = '';
    if (revoke && previousToken) request('/api/disconnect', {}, previousToken).catch(() => {});
    sessionStorage.removeItem('touchlink-token');
    permissionNotice.hidden = true;
    setView(false);
  }

  async function checkStatus() {
    const currentToken = token;
    if (!currentToken) return;
    try {
      const result = await request('/api/status', undefined, currentToken);
      if (token !== currentToken) return;
      permissionNotice.hidden = result.accessibility === true;
      connectionStatus.classList.add('online');
      statusText.textContent = '已连接';
    } catch (error) {
      if (token !== currentToken) return;
      if (error.status === 401) {
        unpair(false);
        pairError.textContent = '连接已失效，请重新输入 Mac 上的配对码。';
      } else {
        connectionStatus.classList.remove('online');
        statusText.textContent = '连接中断';
      }
    }
  }

  pairForm.addEventListener('submit', async event => {
    event.preventDefault();
    pairError.textContent = '';
    pairButton.disabled = true;
    try {
      const result = await request('/api/pair', {code: pairCode.value.replace(/\s/g, '')}, '');
      token = result.token;
      sessionStorage.setItem('touchlink-token', token);
      pairCode.value = '';
      setView(true);
      await checkStatus();
    } catch (error) {
      pairError.textContent = error.message === 'Failed to fetch' ? '无法连接 Mac，请确认设备在同一 Wi-Fi。' : error.message;
    } finally {
      pairButton.disabled = false;
    }
  });

  $('disconnect').addEventListener('click', () => {
    unpair();
    pairError.textContent = '';
  });

  function enqueue(event) {
    if (!token) return;
    const last = pending[pending.length - 1];
    if ((event.type === 'move' || event.type === 'scroll') && last && last.type === event.type &&
        Math.abs(last.x + event.x) <= 200 && Math.abs(last.y + event.y) <= 200) {
      last.x += event.x;
      last.y += event.y;
    } else {
      pending.push(event);
    }
    if (!sending) pump();
  }

  async function pump() {
    sending = true;
    while (token && pending.length) {
      const events = pending.splice(0, 64);
      const currentToken = token;
      try {
        await request('/api/events', {events}, currentToken);
      } catch (error) {
        if (token !== currentToken) continue;
        pending = [];
        if (error.status === 401) {
          unpair(false);
          pairError.textContent = '连接已失效，请重新配对。';
        } else {
          showToast(error.message === 'Failed to fetch' ? '连接中断，请检查 Mac 和 Wi-Fi。' : error.message);
          checkStatus();
        }
      }
    }
    sending = false;
  }

  const gesture = new GestureEngine(event => {
    if (event.type === 'drag_start') dragging = true;
    if (event.type === 'drag_end') dragging = false;
    enqueue(event);
  });
  const pointers = new Map();
  let holdTimer;
  const points = () => Array.from(pointers, ([id, point]) => ({id, x: point.x, y: point.y}));
  touchpad.addEventListener('pointerdown', event => {
    if (event.pointerType === 'mouse' && event.button !== 0) return;
    event.preventDefault();
    touchpad.setPointerCapture(event.pointerId);
    pointers.set(event.pointerId, {x: event.clientX, y: event.clientY});
    gesture.start(points(), performance.now());
    touchpad.classList.add('is-active');
    clearTimeout(holdTimer);
    if (pointers.size === 1) holdTimer = setTimeout(() => gesture.hold(performance.now()), 440);
  });
  touchpad.addEventListener('pointermove', event => {
    if (!pointers.has(event.pointerId)) return;
    event.preventDefault();
    pointers.set(event.pointerId, {x: event.clientX, y: event.clientY});
    gesture.move(points(), performance.now());
  });
  touchpad.addEventListener('pointerup', event => {
    if (!pointers.has(event.pointerId)) return;
    event.preventDefault();
    clearTimeout(holdTimer);
    pointers.delete(event.pointerId);
    gesture.end(points(), performance.now());
    if (!pointers.size) touchpad.classList.remove('is-active');
  });
  function cancelGesture() {
    clearTimeout(holdTimer);
    gesture.cancel();
    pointers.clear();
    touchpad.classList.remove('is-active');
  }
  touchpad.addEventListener('pointercancel', cancelGesture);
  touchpad.addEventListener('lostpointercapture', event => {
    if (pointers.has(event.pointerId)) cancelGesture();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) cancelGesture();
  });
  window.addEventListener('pagehide', cancelGesture);
  setInterval(() => { if (dragging) enqueue({type: 'drag_keepalive'}); }, 1000);

  $('leftClick').addEventListener('click', () => enqueue({type: 'click', button: 'left'}));
  $('rightClick').addEventListener('click', () => enqueue({type: 'click', button: 'right'}));
  new KeyboardController(input, enqueue);
  setInterval(checkStatus, 5000);
  setView(Boolean(token));
  if (token) checkStatus();
})();
