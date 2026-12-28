const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const file = path.join(__dirname, '..', 'web', 'gesture.js');
const GestureEngine = fs.existsSync(file) ? require(file).GestureEngine : null;
const p = (id, x, y) => ({id, x, y});

test('touchpad gesture engine is available', () => {
  assert.ok(GestureEngine, 'Implement touchpad gestures');
});

test('one-finger movement and tap control the pointer', {skip: !GestureEngine}, () => {
  const events = [];
  const gesture = new GestureEngine(event => events.push(event));
  gesture.start([p(1, 0, 0)], 0);
  gesture.move([p(1, 14, -6)], 30);
  gesture.end([], 100);
  assert.deepEqual(events, [{type: 'move', x: 14, y: -6}]);
  gesture.start([p(2, 10, 10)], 200);
  gesture.end([], 250);
  assert.deepEqual(events[1], {type: 'click', button: 'left'});
});

test('a two-finger tap right-clicks and two-finger movement scrolls', {skip: !GestureEngine}, () => {
  const events = [];
  const gesture = new GestureEngine(event => events.push(event));
  gesture.start([p(1, 0, 0)], 0);
  gesture.start([p(1, 0, 0), p(2, 10, 0)], 20);
  gesture.end([p(2, 10, 0)], 80);
  gesture.end([], 100);
  assert.deepEqual(events, [{type: 'click', button: 'right'}]);
  gesture.start([p(3, 0, 0)], 200);
  gesture.start([p(3, 0, 0), p(4, 10, 0)], 210);
  gesture.move([p(3, 0, 20), p(4, 10, 20)], 240);
  gesture.end([], 300);
  assert.deepEqual(events[1], {type: 'scroll', x: 0, y: 20});
  assert.equal(events.length, 2);
});

test('long press starts dragging and cancellation releases the button', {skip: !GestureEngine}, () => {
  const events = [];
  const gesture = new GestureEngine(event => events.push(event));
  gesture.start([p(1, 0, 0)], 0);
  gesture.hold(450);
  gesture.move([p(1, 30, 10)], 500);
  gesture.cancel();
  assert.deepEqual(events, [
    {type: 'drag_start'},
    {type: 'move', x: 30, y: 10},
    {type: 'drag_end'},
  ]);
});

test('a pinch with stationary midpoint must not right-click', () => {
  const events = [];
  const gesture = new GestureEngine(event => events.push(event));
  gesture.start([p(1, 10, 0), p(2, 50, 0)], 0);
  gesture.move([p(1, -8, 0), p(2, 68, 0)]);
  gesture.end([], 140);
  assert.deepEqual(events, []);
  gesture.start([p(1, 10, 0), p(2, 50, 0)], 200);
  gesture.move([p(2, 51, 0), p(1, 11, 0)]);
  gesture.end([], 300);
  assert.deepEqual(events.at(-1), {type: 'click', button: 'right'});
});

test('a narrow two-finger tap ignores small opposing jitter', () => {
  const events = [];
  const gesture = new GestureEngine(e => events.push(e));
  gesture.start([p(1, 10, 0), p(2, 50, 0)], 0);
  gesture.move([p(1, 11, 0), p(2, 49, 0)]);
  gesture.end([], 120);
  assert.deepEqual(events, [{type:'click',button:'right'}]);
});

test('the live preview uses the same engine as the browser client', () => {
  assert.equal(fs.readFileSync(path.join(__dirname,'../docs/gesture.js'),'utf8'),fs.readFileSync(file,'utf8'));
});
