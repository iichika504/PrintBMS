window.psDownload = (filename, content) => {
  const blob = new Blob([content], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

window.psDownloadStream = async (filename, streamRef) => {
  const buffer = await streamRef.arrayBuffer();
  const blob = new Blob([buffer], { type: 'application/octet-stream' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

// browser "Save as": lets the user pick the folder (Chrome/Edge on https or localhost); otherwise a normal download
window.psSaveAs = async (filename, streamRef) => {
  const buffer = await streamRef.arrayBuffer();
  const blob = new Blob([buffer], { type: 'application/octet-stream' });
  if (window.showSaveFilePicker) {
    try {
      const handle = await window.showSaveFilePicker({ suggestedName: filename });
      const writable = await handle.createWritable();
      await writable.write(blob);
      await writable.close();
      return true;
    } catch (e) {
      if (e && e.name === 'AbortError') return false;
    }
  }
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  return true;
};

// crop to a square and shrink, returns a small JPEG data URL for the profile photo
window.psImageToDataUrl = async (streamRef, max) => {
  const buffer = await streamRef.arrayBuffer();
  const bitmap = await createImageBitmap(new Blob([buffer]));
  const side = Math.min(bitmap.width, bitmap.height);
  const sx = (bitmap.width - side) / 2;
  const sy = (bitmap.height - side) / 2;
  const out = Math.min(max, side);
  const canvas = document.createElement('canvas');
  canvas.width = out; canvas.height = out;
  canvas.getContext('2d').drawImage(bitmap, sx, sy, side, side, 0, 0, out, out);
  return canvas.toDataURL('image/jpeg', 0.85);
};

window.psPrint = () => window.print();
window.psPrintFrame = (id) => {
  const f = document.getElementById(id);
  if (f && f.contentWindow) { f.contentWindow.focus(); f.contentWindow.print(); }
};
window.psBack = () => history.back();
window.psScrollTop = () => window.scrollTo({ top: 0, behavior: 'instant' });

// hide the bottom bar / quick-add button while the on-screen keyboard is up
(() => {
  let t;
  const field = 'input:not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]):not([type=file]),textarea,select';
  addEventListener('focusin', e => {
    if (e.target && e.target.matches && e.target.matches(field)) {
      clearTimeout(t);
      document.body.classList.add('ps-kb');
    }
  });
  addEventListener('focusout', () => {
    t = setTimeout(() => document.body.classList.remove('ps-kb'), 150);
  });
})();

// quick-add button: slides away when scrolling down, comes back when scrolling up
(() => {
  let last = window.scrollY, ticking = false;
  addEventListener('scroll', () => {
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(() => {
      const y = window.scrollY;
      const d = y - last;
      if (Math.abs(d) > 8) {
        document.body.classList.toggle('ps-hide-fab', d > 0 && y > 80);
        last = y;
      }
      ticking = false;
    });
  }, { passive: true });
})();

// motion level + remember the gradient so the next startup screen uses it
window.psSetTheme = (c1, c2, motion) => {
  const b = document.body;
  b.classList.remove('ps-motion-reduced', 'ps-motion-off');
  if (motion === 'reduced') b.classList.add('ps-motion-reduced');
  if (motion === 'off') b.classList.add('ps-motion-off');
  try { localStorage.setItem('ps-g', c1 + ',' + c2); } catch (e) {}
};