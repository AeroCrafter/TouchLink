(function (root) {
  const special = new Set(['Backspace', 'Delete', 'Enter', 'Tab', 'Escape', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'ArrowDown', 'Home', 'End', 'PageUp', 'PageDown']);
  const validCode = code => /^(Key[A-Z]|Digit[0-9]|F([1-9]|1[0-2]))$/.test(code || '') ||
    new Set([...special, 'NumpadEnter', 'Space', 'Minus', 'Equal', 'BracketLeft', 'BracketRight', 'Backslash', 'Semicolon', 'Quote', 'Backquote', 'Comma', 'Period', 'Slash']).has(code);

  class KeyboardController {
    constructor(input, emit, defer = callback => setTimeout(callback, 0)) {
      this.input = input;
      this.emit = emit;
      this.composing = false;
      input.addEventListener('compositionstart', () => { this.composing = true; });
      input.addEventListener('compositionend', () => {
        this.composing = false;
        defer(() => this.flush());
      });
      input.addEventListener('input', event => {
        if (!this.composing && !event.isComposing) this.flush();
      });
      input.addEventListener('beforeinput', event => {
        if (!this.composing && !event.isComposing && event.inputType === 'deleteContentBackward' && !input.value) {
          event.preventDefault();
          this.emit({type: 'key', code: 'Backspace', modifiers: []});
        }
      });
      input.addEventListener('keydown', event => this.keydown(event));
    }
    keydown(event) {
      if (this.composing || event.isComposing || event.key === 'Process') return;
      let code = event.code;
      if (!validCode(code) && special.has(event.key)) code = event.key;
      if (!validCode(code) && /^[a-z]$/i.test(event.key)) code = 'Key' + event.key.toUpperCase();
      if (!validCode(code)) return;
      if (!special.has(event.key) && !/^F([1-9]|1[0-2])$/.test(event.key) && !event.metaKey && !event.ctrlKey) return;
      event.preventDefault();
      const modifiers = [];
      if (event.shiftKey) modifiers.push('shift');
      if (event.ctrlKey) modifiers.push('control');
      if (event.altKey) modifiers.push('alt');
      if (event.metaKey) modifiers.push('meta');
      this.emit({type: 'key', code, modifiers});
    }
    flush() {
      if (this.composing || !this.input.value) return;
      const value = this.input.value.replace(/\r\n?/g, '\n');
      this.input.value = '';
      const lines = value.split('\n');
      lines.forEach((line, index) => {
        if (index) this.emit({type: 'key', code: 'Enter', modifiers: []});
        const characters = Array.from(line);
        while (characters.length) this.emit({type: 'text', text: characters.splice(0, 500).join('')});
      });
    }
  }
  if (typeof module !== 'undefined' && module.exports) module.exports = {KeyboardController};
  root.KeyboardController = KeyboardController;
})(typeof window === 'undefined' ? globalThis : window);
