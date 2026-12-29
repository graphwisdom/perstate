// Install before navigation so the first Sigma render is observable too.
export async function installLabelProbe(page) {
  await page.addInitScript(() => {
    const layers = new WeakMap();
    function layer(canvas) {
      let state = layers.get(canvas);
      if (!state) {
        state = { boxes: [], resize: new MutationObserver(() => { state.boxes = []; }) };
        state.resize.observe(canvas, { attributeFilter: ['width', 'height'] });
        layers.set(canvas, state);
      }
      // A dimension assignment clears the bitmap even if the value is unchanged.
      // Drain synchronous resets before recording the first draw of the new frame.
      if (state.resize.takeRecords().length) state.boxes = [];
      return state;
    }
    window.__labelInk = (canvas) => layer(canvas).boxes;

    const proto = CanvasRenderingContext2D.prototype;
    const { fillText, clearRect } = proto;
    // Observe only fills: the white outline is not a second label.
    proto.fillText = function (text, x, y, ...args) {
      fillText.call(this, text, x, y, ...args);
      if (!this.globalAlpha) return;
      const m = this.measureText(text);
      const { a, d, e, f } = this.getTransform(); // Sigma scales by DPR, without rotation.
      const left = e + a * (x - m.actualBoundingBoxLeft);
      const right = e + a * (x + m.actualBoundingBoxRight);
      const top = f + d * (y - m.actualBoundingBoxAscent);
      const bottom = f + d * (y + m.actualBoundingBoxDescent);
      if (Math.max(left, 0) >= Math.min(right, this.canvas.width) ||
          Math.max(top, 0) >= Math.min(bottom, this.canvas.height)) return;
      layer(this.canvas).boxes.push({ text: String(text), left, right, top, bottom });
    };
    proto.clearRect = function (x, y, w, h) {
      clearRect.call(this, x, y, w, h);
      if (!layers.has(this.canvas) || !w || !h) return;
      const state = layer(this.canvas);
      const { a, d, e, f } = this.getTransform();
      const left = e + a * Math.min(x, x + w), right = left + a * Math.abs(w);
      const top = f + d * Math.min(y, y + h), bottom = top + d * Math.abs(h);
      state.boxes = state.boxes.filter((b) =>
        b.right <= left || b.left >= right || b.bottom <= top || b.top >= bottom);
    };
  });
}

export async function measureLabels(page) {
  return page.evaluate(() => {
    const viewport = document.querySelector('#graph').getBoundingClientRect();
    const visible = (el) => el.checkVisibility({ opacityProperty: true, visibilityProperty: true });
    const overlays = [...document.querySelectorAll('#preview, #legend, #layout-status, #header, #tools')]
      .filter(visible).map((el) => el.getBoundingClientRect()).filter((r) => r.width && r.height);
    const intersects = (a, b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
    const boxes = [];
    let overlaps = 0, clipped = 0, covered = 0;
    for (const canvas of document.querySelectorAll('#graph canvas:is(.sigma-labels, .sigma-hovers)')) {
      if (!visible(canvas) || !canvas.width || !canvas.height) continue;
      const rect = canvas.getBoundingClientRect();
      const sx = rect.width / canvas.width, sy = rect.height / canvas.height;
      for (const ink of window.__labelInk(canvas)) {
        const left = rect.left + ink.left * sx, right = rect.left + ink.right * sx;
        const top = rect.top + ink.top * sy, bottom = rect.top + ink.bottom * sy;
        // Only the visible portion can overlap another label or an overlay.
        const box = {
          text: ink.text,
          left: Math.max(left, viewport.left, rect.left), right: Math.min(right, viewport.right, rect.right),
          top: Math.max(top, viewport.top, rect.top), bottom: Math.min(bottom, viewport.bottom, rect.bottom),
        };
        if (box.left >= box.right || box.top >= box.bottom) continue;
        if (left < viewport.left || right > viewport.right || top < viewport.top || bottom > viewport.bottom) clipped++;
        if (overlays.some((overlay) => intersects(box, overlay))) covered++;
        for (const other of boxes) if (intersects(box, other)) overlaps++;
        boxes.push(box);
      }
    }
    return { texts: boxes.map((box) => box.text), overlaps, clipped, covered };
  });
}
