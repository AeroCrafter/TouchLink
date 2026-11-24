const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const file = path.join(__dirname, '..', 'web', 'keyboard.js');
const KeyboardController = fs.existsSync(file) ? require(file).KeyboardController : null;

class Input {
  constructor() { this.value = ''; this.listeners = {}; }
  addEventListener(name, callback) { this.listeners[name] = callback; }
  fire(name, options = {}) {
    const event = {key: '', code: '', isComposing: false, preventDefault() { this.prevented = true; }, ...options};
    this.listeners[name](event);
    return event;
  }
}

test('keyboard controller is available', () => assert.ok(KeyboardController, 'Implement keyboard input'));

test('commits Chinese IME text only once', {skip: !KeyboardController}, () => {
  const input = new Input();
  const events = [];
  const deferred = [];
  new KeyboardController(input, event => events.push(event), callback => deferred.push(callback));
  input.fire('compositionstart');
  input.value = '你好';
  input.fire('input', {isComposing: true});
  assert.deepEqual(events, []);
  input.fire('compositionend');
  input.fire('input');
  deferred.forEach(callback => callback());
  assert.deepEqual(events, [{type: 'text', text: '你好'}]);
  assert.equal(input.value, '');
});

test('sends shortcuts and special keys without duplicating ordinary text', {skip: !KeyboardController}, () => {
  const input = new Input();
  const events = [];
  new KeyboardController(input, event => events.push(event));
  const shortcut = input.fire('keydown', {key: 'c', code: 'KeyC', metaKey: true});
  const backspace = input.fire('keydown', {key: 'Backspace', code: 'Backspace'});
  const letter = input.fire('keydown', {key: 'a', code: 'KeyA'});
  input.value = 'a';
  input.fire('input');
  assert.equal(shortcut.prevented, true);
  assert.equal(backspace.prevented, true);
  assert.equal(letter.prevented, undefined);
  assert.deepEqual(events, [
    {type: 'key', code: 'KeyC', modifiers: ['meta']},
    {type: 'key', code: 'Backspace', modifiers: []},
    {type: 'text', text: 'a'},
  ]);
});

test('handles software keyboard deletion and line breaks', {skip: !KeyboardController}, () => {
  const input = new Input();
  const events = [];
  new KeyboardController(input, event => events.push(event));
  input.fire('beforeinput', {inputType: 'deleteContentBackward'});
  input.value = 'one\ntwo';
  input.fire('input');
  assert.deepEqual(events, [
    {type: 'key', code: 'Backspace', modifiers: []},
    {type: 'text', text: 'one'},
    {type: 'key', code: 'Enter', modifiers: []},
    {type: 'text', text: 'two'},
  ]);
});

test('forwards function keys from a hardware keyboard', {skip: !KeyboardController}, () => {
  const input = new Input();
  const events = [];
  new KeyboardController(input, event => events.push(event));
  const key = input.fire('keydown', {key: 'F5', code: 'F5'});
  assert.equal(key.prevented, true);
  assert.deepEqual(events, [{type: 'key', code: 'F5', modifiers: []}]);
});
