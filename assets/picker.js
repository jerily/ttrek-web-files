export async function request(url, options) {
  const response = await fetch(url, {credentials: 'same-origin', ...options});
  if (!response.ok) throw new Error(await response.text() || 'Could not access your files.');
  return response.json();
}

export function selectFile(picker, id, signal) {
  return request(picker.dataset.prefix + '/select/' + id, {
    method: 'POST', signal,
    body: new URLSearchParams({csrf: picker.dataset.csrf, visibility: picker.dataset.visibility})
  });
}

export function uploadFile(picker, file, signal) {
  if (!picker.dataset.accept.split(',').includes(file.type)) throw new Error('Unsupported file type.');
  return request(picker.dataset.prefix + '/upload', {
    method: 'POST', signal, body: file, headers: {'Content-Type': 'application/octet-stream',
      'X-File-Name': encodeURIComponent(file.name), 'X-File-Mime': file.type,
      'X-File-Visibility': picker.dataset.visibility, 'X-CSRF-Token': picker.dataset.csrf}
  });
}

for (const picker of document.querySelectorAll('[data-files-picker]')) {
  if (picker.dataset.filesReady) continue;
  picker.dataset.filesReady = 'true';
  const field = picker.querySelector('[data-file-selection]');
  const input = picker.querySelector('[data-file-upload]');
  const drop = picker.querySelector('[data-file-drop]');
  const dialog = picker.querySelector('dialog');
  const choices = picker.querySelector('[data-file-choices]');
  const more = picker.querySelector('[data-file-more]');
  const selectedList = picker.querySelector('[data-file-selected]');
  const status = picker.querySelector('[data-file-status]');
  const multiple = picker.hasAttribute('data-multiple');
  const selected = new Map();
  let uploading = false;
  let choosing = false;

  function sync() {
    field.value = Array.from(selected.keys()).join(',');
    field.disabled = !selected.size;
    const last = Array.from(selected.values()).pop();
    for (const key of ['url', 'filename', 'mime']) {
      if (last) field.dataset[key] = last[key];
      else delete field.dataset[key];
    }
    for (const choice of choices?.querySelectorAll('button[data-id]') || []) {
      choice.setAttribute('aria-pressed', String(selected.has(choice.dataset.id)));
    }
    if (selectedList) {
      selectedList.replaceChildren();
      for (const item of selected.values()) {
        const row = document.createElement('li');
        const link = document.createElement('a');
        link.href = item.url;
        link.textContent = item.filename;
        const remove = document.createElement('button');
        remove.type = 'button';
        remove.textContent = 'Remove';
        remove.setAttribute('aria-label', 'Remove ' + item.filename);
        remove.addEventListener('click', () => {
          selected.delete(item.id);
          sync();
          (selectedList.querySelector('button') || input || picker.querySelector('[data-file-open]')).focus();
        });
        row.append(link, remove);
        selectedList.append(row);
      }
    }
    field.dispatchEvent(new Event('change', {bubbles: true}));
  }

  function select(item) {
    if (multiple && !selected.has(item.id) && selected.size >= 16) throw new Error('Select up to 16 files.');
    if (!multiple) selected.clear();
    selected.set(item.id, item);
    sync();
  }

  picker.getSelectedFiles = () => Array.from(selected.values());
  picker.stageFile = item => {
    if (uploading || choosing) throw new Error('Wait for the other file selection to finish.');
    select(item);
  };

  function addChoice(item) {
    if (!choices || Array.from(choices.querySelectorAll('[data-id]')).some(button => button.dataset.id === item.id)) return;
    const row = document.createElement('li');
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = item.filename;
    Object.assign(button.dataset, {id: item.id, url: item.url, filename: item.filename, mime: item.mime});
    button.setAttribute('aria-pressed', String(selected.has(item.id)));
    row.append(button);
    choices.append(row);
    dialog.querySelector('[data-file-empty]').hidden = true;
  }

  picker.querySelector('[data-file-open]')?.addEventListener('click', () => dialog.showModal());
  dialog?.addEventListener('click', async event => {
    if (event.target.closest('[data-file-close]')) return dialog.close();
    const choice = event.target.closest('button[data-id]');
    if (!choice || choosing) return;
    const message = dialog.querySelector('[data-library-status]');
    message.textContent = '';
    try {
      choosing = true;
      if (multiple && selected.delete(choice.dataset.id)) sync();
      else {
        const item = await selectFile(picker, choice.dataset.id);
        // A choice from a different visibility can resolve to another logical ID.
        choice.dataset.id = item.id;
        select(item);
      }
      status.textContent = multiple ? selected.size + ' selected' : choice.dataset.filename;
      if (!multiple) dialog.close();
    } catch (error) { message.textContent = error.message; }
    finally { choosing = false; }
  });
  more?.addEventListener('click', async () => {
    more.disabled = true;
    try {
      const url = new URL(picker.dataset.prefix + '/items', location.origin);
      url.searchParams.set('before', more.dataset.fileMore);
      if (picker.dataset.filter) url.searchParams.set('accept', picker.dataset.filter);
      const page = await request(url);
      page.items.forEach(addChoice);
      more.dataset.fileMore = page.before;
      more.hidden = !page.before;
    } catch (error) { dialog.querySelector('[data-library-status]').textContent = error.message; }
    finally { more.disabled = false; }
  });

  async function upload(files) {
    if (uploading || !files.length) return;
    if ((!multiple && files.length > 1) || (multiple && selected.size + files.length > 16)) {
      status.textContent = multiple ? 'Select up to 16 files.' : 'Choose one file at a time.';
      return;
    }
    uploading = true;
    input.disabled = true;
    const open = picker.querySelector('[data-file-open]');
    if (open) open.disabled = true;
    const errors = [];
    for (const file of files) {
      try {
        status.textContent = 'Uploading ' + file.name + '…';
        const item = await uploadFile(picker, file);
        addChoice(item);
        select(item);
      } catch (error) { errors.push(file.name + ' — ' + error.message); }
    }
    uploading = false;
    input.disabled = false;
    input.value = '';
    if (open) open.disabled = false;
    status.textContent = errors.length ? errors.join(' · ') : selected.size + ' selected';
    if (!errors.length && document.querySelector('[data-files-library]')) location.reload();
  }

  picker.closest('form')?.addEventListener('submit', event => {
    if (uploading || choosing) { event.preventDefault(); status.textContent = 'Wait for your files before saving.'; }
  });
  input?.addEventListener('change', () => upload(Array.from(input.files)));
  let depth = 0;
  const dropTarget = drop && picker;
  dropTarget?.addEventListener('dragenter', event => {
    if (!event.dataTransfer.types.includes('Files')) return;
    event.preventDefault();
    depth++;
    drop.dataset.dragging = '';
  });
  dropTarget?.addEventListener('dragleave', () => { if (--depth <= 0) { depth = 0; delete drop.dataset.dragging; } });
  dropTarget?.addEventListener('dragover', event => { event.preventDefault(); });
  dropTarget?.addEventListener('drop', event => {
    event.preventDefault();
    depth = 0;
    delete drop.dataset.dragging;
    upload(Array.from(event.dataTransfer.files));
  });
}
