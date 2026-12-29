// Injected at document end by the macOS WKWebView host so index.html remains
// completely unchanged for the web app while behaving like a native Mac editor.
(function () {
  if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.nomd) {
    return;
  }

  const post = (payload) => {
    try {
      window.webkit.messageHandlers.nomd.postMessage(payload);
    } catch (_) {}
  };

  const editor = document.getElementById('editor');
  const preview = document.getElementById('preview');
  const filenameInput = document.getElementById('filename');
  const origStatus = document.getElementById('status');
  const viewToggleBtn = document.getElementById('viewToggleBtn');
  const openBtn = document.getElementById('openBtn');
  const newBtn = document.getElementById('newBtn');
  const exampleBtn = document.getElementById('exampleBtn');
  const downloadBtn = document.getElementById('downloadBtn');
  const footerBtns = document.querySelector('.footer-btns');
  const footerNote = document.querySelector('.footer-info .meta .note');

  // Hide the original #status so index.html's 400ms localStorage timer never
  // overwrites our real native file-save status.
  const desktopStatus = document.createElement('span');
  desktopStatus.id = 'desktop-status';
  if (origStatus && origStatus.parentNode) {
    origStatus.style.display = 'none';
    origStatus.parentNode.insertBefore(desktopStatus, origStatus.nextSibling);
  }

  // Hide the "Download app as .html" button in the native desktop app.
  if (footerBtns) {
    footerBtns.style.display = 'none';
  }

  // Subtle styling tweaks for desktop status & read-only filename display.
  const style = document.createElement('style');
  style.textContent = `
    #desktop-status {
      font-size: 12px;
      color: var(--muted);
      text-align: right;
      white-space: nowrap;
    }
    @media (max-width: 880px) {
      #desktop-status {
        display: none;
      }
    }
    #filename[readonly] {
      background: transparent;
      border-color: transparent;
      color: var(--muted);
      cursor: default;
      padding-left: 4px;
    }
    #filename[readonly]:focus {
      border-color: transparent;
    }
    header .logo {
      user-select: none;
      -webkit-user-select: none;
    }
    footer {
      user-select: none;
      -webkit-user-select: none;
    }
  `;
  document.head.appendChild(style);

  // Replace web-only button handlers cleanly by cloning the nodes.
  function replaceButton(btn, handler) {
    if (!btn || !btn.parentNode) return null;
    const clone = btn.cloneNode(true);
    btn.parentNode.replaceChild(clone, btn);
    clone.addEventListener('click', handler);
    return clone;
  }

  let isProgrammaticUpdate = false;
  let isSavedFile = false;
  let lastSentContent = null;

  function syncContentToHost() {
    if (isProgrammaticUpdate || !editor) return;
    if (editor.value === lastSentContent) return;
    lastSentContent = editor.value;
    post({ type: 'contentChanged', content: editor.value });
  }

  function updateBaseHref(baseURL) {
    let baseEl = document.getElementById('nomd-base');
    if (baseURL) {
      if (!baseEl) {
        baseEl = document.createElement('base');
        baseEl.id = 'nomd-base';
        document.head.insertBefore(baseEl, document.head.firstChild);
      }
      baseEl.setAttribute('href', baseURL);
    } else if (baseEl) {
      baseEl.remove();
    }
  }

  replaceButton(openBtn, () => {
    post({ type: 'openFile' });
  });

  const saveBtn = replaceButton(downloadBtn, () => {
    syncContentToHost();
    post({ type: 'saveFile' });
  });
  if (saveBtn) {
    saveBtn.textContent = 'Save';
    saveBtn.title = 'Save document (⌘S)';
  }

  replaceButton(newBtn, () => {
    if (editor.value.trim() && !confirm('Clear the editor? Your current text will be cleared.')) {
      return;
    }
    editor.value = '';
    editor.dispatchEvent(new Event('input', { bubbles: true }));
    syncContentToHost();
    editor.focus();
  });

  // Keep index.html's built-in Example button handler, then sync the new
  // document contents back to Swift immediately afterward.
  if (exampleBtn) {
    exampleBtn.addEventListener('click', () => {
      syncContentToHost();
    });
  }

  // Intercept Cmd+S / Ctrl+S in capture phase so index.html's blob download
  // never runs in the desktop app.
  window.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && !e.altKey && e.key.toLowerCase() === 's') {
      e.preventDefault();
      e.stopImmediatePropagation();
      syncContentToHost();
      post({ type: e.shiftKey ? 'saveFileAs' : 'saveFile' });
    }
  }, true);

  if (editor) {
    editor.addEventListener('input', syncContentToHost);
    // index.html handles Tab/Shift+Tab via setRangeText without dispatching
    // an input event, so sync right after its bubble listener runs.
    editor.addEventListener('keydown', (e) => {
      if (e.key === 'Tab') {
        syncContentToHost();
      }
    });
    editor.addEventListener('change', syncContentToHost);
  }

  if (filenameInput) {
    filenameInput.addEventListener('input', () => {
      if (!isSavedFile) {
        post({ type: 'suggestedFilenameChanged', filename: filenameInput.value });
      }
    });
  }

  function getViewMode() {
    if (document.body.classList.contains('view-edit')) return 'edit';
    if (document.body.classList.contains('view-read')) return 'read';
    return 'both';
  }

  let lastSentViewMode = null;
  function notifyViewMode() {
    const mode = getViewMode();
    if (mode === lastSentViewMode) return;
    lastSentViewMode = mode;
    post({ type: 'viewModeChanged', mode });
  }

  new MutationObserver(notifyViewMode).observe(document.body, {
    attributes: true,
    attributeFilter: ['class']
  });

  // Expose host -> web bridge API.
  window.__nomdBridge = {
    loadDocument(payload) {
      isProgrammaticUpdate = true;
      try {
        updateBaseHref(payload.baseURL || '');
        if (editor) {
          editor.value = payload.content || '';
          lastSentContent = editor.value;
          editor.dispatchEvent(new Event('input', { bubbles: true }));
          editor.scrollTop = 0;
        }
        if (preview) {
          preview.scrollTop = 0;
        }
        this.setMetadata(payload);
      } finally {
        isProgrammaticUpdate = false;
      }
    },

    setMetadata(meta) {
      isSavedFile = Boolean(meta.isSaved);
      if (meta.baseURL !== undefined) {
        updateBaseHref(meta.baseURL || '');
      }
      if (filenameInput) {
        if (meta.filename !== undefined) {
          filenameInput.value = meta.filename;
        }
        filenameInput.readOnly = isSavedFile;
        filenameInput.title = isSavedFile
          ? (meta.displayPath || meta.filename || '')
          : 'Filename used when saving';
      }
      if (footerNote) {
        footerNote.textContent = meta.displayPath
          ? meta.displayPath
          : 'Unsaved document — press ⌘S to save';
      }
      if (meta.status !== undefined) {
        desktopStatus.textContent = meta.status;
      }
    },

    setStatus(text) {
      desktopStatus.textContent = text || '';
    },

    setViewMode(targetMode) {
      if (!viewToggleBtn) return;
      if (targetMode !== 'edit' && targetMode !== 'read' && targetMode !== 'both') return;
      for (let i = 0; i < 3 && getViewMode() !== targetMode; i++) {
        viewToggleBtn.click();
      }
      notifyViewMode();
    },

    focusEditor() {
      if (editor) editor.focus();
    }
  };

  lastSentViewMode = getViewMode();
  post({ type: 'ready', viewMode: lastSentViewMode });
})();
