/* The same gesture logic works with touch, pen, and a mouse for desktop previews. */
(function (root) {
  const clamp = value => Math.max(-200, Math.min(200, Math.round(value * 100) / 100));
  const center = points => ({
    x: points.reduce((total, point) => total + point.x, 0) / points.length,
    y: points.reduce((total, point) => total + point.y, 0) / points.length,
  });

  const separation = ([a, b]) => Math.hypot(a.x - b.x, a.y - b.y);

  class GestureEngine {
    constructor(emit) {
      this.emit = emit;
      this.reset();
    }
    reset() {
      this.points = [];
      this.maxFingers = 0;
      this.distance = 0;
      this.started = 0;
      this.dragging = false;
      this.anchor = null;
      this.initialSpan = null;
      this.pinched = false;
    }
    start(points, time) {
      if (!this.points.length) {
        this.reset();
        this.started = time;
      }
      if (this.dragging && points.length > 1) {
        this.emit({type: 'drag_end'});
        this.dragging = false;
      }
      this.points = points;
      if (points.length === 2 && this.initialSpan === null) this.initialSpan = separation(points);
      this.maxFingers = Math.max(this.maxFingers, points.length);
      this.anchor = center(points);
    }
    move(points) {
      if (!this.points.length || !points.length) return;
      // A symmetric pinch can leave the centroid perfectly still.
      if (points.length === 2 && this.initialSpan !== null &&
          Math.abs(separation(points) - this.initialSpan) >= 8) this.pinched = true;
      const next = center(points);
      if (points.length !== this.points.length) {
        this.points = points;
        this.anchor = next;
        return;
      }
      const x = clamp(next.x - this.anchor.x);
      const y = clamp(next.y - this.anchor.y);
      this.distance += Math.hypot(x, y);
      this.anchor = next;
      this.points = points;
      if (!x && !y) return;
      if (points.length === 1 && this.maxFingers === 1) {
        this.emit({type: 'move', x, y});
      } else if (points.length === 2) {
        this.emit({type: 'scroll', x, y});
      }
    }
    hold(time) {
      if (this.points.length === 1 && this.maxFingers === 1 && this.distance < 8 && time - this.started >= 400 && !this.dragging) {
        this.dragging = true;
        this.emit({type: 'drag_start'});
      }
    }
    end(points, time) {
      if (!this.points.length) return;
      this.points = points;
      if (points.length) {
        this.anchor = center(points);
        return;
      }
      if (this.dragging) {
        this.emit({type: 'drag_end'});
      } else if (!this.pinched && this.distance < 8 && time - this.started < 400) {
        if (this.maxFingers === 1) this.emit({type: 'click', button: 'left'});
        if (this.maxFingers === 2) this.emit({type: 'click', button: 'right'});
      }
      this.reset();
    }
    cancel() {
      if (this.dragging) this.emit({type: 'drag_end'});
      this.reset();
    }
  }
  if (typeof module !== 'undefined' && module.exports) module.exports = {GestureEngine};
  root.GestureEngine = GestureEngine;
})(typeof window === 'undefined' ? globalThis : window);
