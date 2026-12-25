export function selectedIcon(picker) {
  const icon = document.createElement('img');
  icon.className = 'files-check';
  icon.src = picker.dataset.checkIcon;
  icon.width = icon.height = 16;
  icon.alt = '';
  return icon;
}

export function pickerCopy(picker) {
  return picker.querySelector("[data-picker-copy]").dataset;
}

export async function request(picker, url, options) {
  const response = await fetch(url, {credentials: 'same-origin', ...options});
  if (!response.ok) throw new Error(await response.text() || pickerCopy(picker).could_not_access_your_files);
  return response.json();
}

export function selectFile(picker, id, signal) {
  const body = new URLSearchParams({csrf: picker.dataset.csrf, visibility: picker.dataset.visibility});
  if (picker.dataset.groupName) body.set('group_name', picker.dataset.groupName);
  return request(picker, picker.dataset.prefix + '/select/' + id, {
    method: 'POST', signal,
    body
  });
}

export function uploadFile(picker, file, signal) {
  const textTypes = JSON.parse(picker.dataset.textTypes || '{}');
  const ext = file.name.match(/\.[^.]+$/)?.[0].toLowerCase();
  const mapped = textTypes[ext] || textTypes['*'];
  const mime = mapped || file.type;
  if (!picker.dataset.accept.split(',').includes(mime) || (!mapped && Object.values(textTypes).includes(mime))) {
    throw new Error(pickerCopy(picker).unsupported_file_type);
  }
  return request(picker, picker.dataset.prefix + '/upload', {
    method: 'POST', signal, body: file, headers: {'Content-Type': 'application/octet-stream',
      'X-File-Name': encodeURIComponent(file.name), 'X-File-Mime': mime,
      ...(picker.dataset.groupName ? {'X-File-Group': encodeURIComponent(picker.dataset.groupName)} : {}),
      'X-File-Visibility': picker.dataset.visibility, 'X-CSRF-Token': picker.dataset.csrf}
  });
}

for (const picker of document.querySelectorAll('[data-files-picker]')) {
  if (picker.dataset.filesReady) continue;
  picker.dataset.filesReady = 'true';
  const copy = pickerCopy(picker);
  const field = picker.querySelector('[data-file-selection]');
  const input = picker.querySelector('[data-file-upload]');
  const drop = picker.querySelector('[data-file-drop]');
  const dialog = picker.querySelector('dialog');
  const choices = picker.querySelector('[data-file-choices]');
  const more = picker.querySelector('[data-file-more]');
  const selectedList = picker.querySelector('[data-file-selected]');
  const status = picker.querySelector('[data-file-status]');
  const multiple = picker.hasAttribute('data-multiple');
  const composer = picker.hasAttribute('data-files-composer');
  const trigger = picker.querySelector('.files-attach');
  const menu = picker.querySelector('.files-attach-menu');
  const open = picker.querySelector('[data-file-open]');
  const maxFiles = Number(picker.dataset.maxFiles || 16);
  const maxBytes = Number(picker.dataset.maxBytes || 0);
  const maxTotal = Number(picker.dataset.maxTotalBytes || 0);
  const countError = composer ? copy.attachment_limit.replace('%count%', maxFiles) : copy.select_up_to_16_files;
  let selected = new Map();
  let busy = false;
  let disabled = false;
  let dragReady = false;

  function updateControls() {
    for (const control of [input, trigger, open]) if (control) control.disabled = disabled || busy;
    if (composer) {
      selectedList.inert = disabled || busy;
      choices.inert = disabled || busy;
    }
  }

  function setBusy(value) {
    busy = value;
    updateControls();
    picker.dispatchEvent(new Event('files:busy', {bubbles: true}));
  }

  function sizeLabel(bytes) {
    return bytes % 1024 ? bytes + ' B' : (bytes / 1024) + ' KiB';
  }

  function checkSize(size, items, id) {
    if (maxBytes && (!Number.isSafeInteger(size) || size <= 0 || size > maxBytes)) {
      throw new Error(copy.attachment_size.replace('%size%', sizeLabel(maxBytes)));
    }
    if (maxTotal) {
      for (const item of items.values()) if (item.id !== id) size += item.size;
      if (size > maxTotal) throw new Error(copy.attachment_total.replace('%size%', sizeLabel(maxTotal)));
    }
  }

  function thumbnail(preview) {
    const image = new Image();
    image.alt = '';
    image.loading = 'lazy';
    image.className = preview ? 'files-photo' : 'files-type-icon';
    if (preview) image.addEventListener('error', () => {
      image.className = 'files-type-icon';
      image.src = picker.dataset.fileIcon;
    }, {once: true});
    image.src = preview || picker.dataset.fileIcon;
    return image;
  }

  function createRow(item) {
    const row = picker.querySelector('[data-file-row]').content.firstElementChild.cloneNode(true);
    row.dataset.dragKey = item.id;
    row.querySelector('a').href = item.url;
    if (composer) row.querySelector('a').title = item.filename;
    row.querySelector('.files-row-name').textContent = item.filename;
    row.querySelector('.files-thumb').append(thumbnail(item.preview_url));
    const labels = {earlier: copy.move_earlier, later: copy.move_later, remove: copy.remove_name};
    for (const button of row.querySelectorAll('button')) {
      const label = labels[button.dataset.fileAction].replace('%name%', () => item.filename);
      button.title = label;
      button.setAttribute('aria-label', label);
    }
    return row;
  }

  function renderSelection() {
    picker.querySelector('[data-file-summary]').hidden = !selected.size;
    if (multiple && !composer) {
      picker.querySelector('[data-file-count]').textContent = copy.count_selected.replace('%count%', selected.size);
      picker.querySelector('[data-file-reorder-hint]').hidden = selected.size < 2 || !dragReady;
    }
    const rows = new Map(Array.from(selectedList.children, row => [row.dataset.dragKey, row]));
    for (const [id, row] of rows) if (!selected.has(id)) row.remove();
    let index = 0;
    for (const item of selected.values()) {
      const row = rows.get(item.id) || createRow(item);
      const next = selectedList.children[index] || null;
      if (row !== next) selectedList.insertBefore(row, next);
      if (multiple) {
        row.querySelector('[data-drag-handle]').hidden = !dragReady || selected.size < 2;
        for (const button of row.querySelectorAll('[data-file-action="earlier"], [data-file-action="later"]')) {
          button.hidden = selected.size < 2;
          button.disabled = button.dataset.fileAction === 'earlier' ? index === 0 : index === selected.size - 1;
        }
      }
      index++;
    }
  }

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
    if (selectedList) renderSelection();
    field.dispatchEvent(new Event('change', {bubbles: true}));
    picker.dispatchEvent(new Event('files:change', {bubbles: true}));
  }

  function reorder(order, id) {
    selected = new Map(order.map(key => [key, selected.get(key)]));
    sync();
    status.textContent = copy.moved_to_position.replace('%position%', order.indexOf(id) + 1)
      .replace('%count%', order.length).replace('%name%', () => selected.get(id).filename);
  }

  selectedList?.addEventListener('click', event => {
    const button = event.target.closest('[data-file-action]');
    if (!button || button.disabled || (composer && (busy || disabled))) return;
    const row = button.closest('[data-drag-key]');
    const id = row.dataset.dragKey;
    const order = Array.from(selected.keys());
    const index = order.indexOf(id);
    if (button.dataset.fileAction === 'remove') {
      selected.delete(id);
      sync();
      status.textContent = composer || (selected.size && multiple) ? '' : copy.count_selected.replace('%count%', selected.size);
      const neighbor = selectedList.children[Math.min(index, selected.size - 1)];
      (neighbor?.querySelector('[data-file-action="remove"]') || trigger || input || open)?.focus();
    } else {
      order.splice(index, 1);
      order.splice(index + (button.dataset.fileAction === 'earlier' ? -1 : 1), 0, id);
      reorder(order, id);
      (button.disabled ? row.querySelector('[data-file-action]:enabled') : button).focus();
    }
  });

  if (selectedList && picker.dataset.dragModule) {
    import(picker.dataset.dragModule).then(({setupDropLists}) => {
      setupDropLists([selectedList], ({item, order}) => reorder(order, item.dataset.dragKey));
      dragReady = true;
      renderSelection();
    });
  }

  function select(item) {
    if (multiple && !selected.has(item.id) && selected.size >= maxFiles) throw new Error(countError);
    checkSize(item.size, selected, item.id);
    if (!multiple) selected.clear();
    selected.set(item.id, item);
    sync();
  }

  picker.getSelectedFiles = () => Array.from(selected.values());
  picker.stageFile = item => {
    if (busy) throw new Error(copy.wait_for_the_other_file_selection_to_finish);
    select(item);
  };

  if (composer) {
    picker.isBusy = () => busy;
    picker.setDisabled = value => {
      disabled = Boolean(value);
      if (disabled) {
        if (menu.matches(':popover-open')) menu.hidePopover();
        if (dialog.open) dialog.close();
      }
      updateControls();
    };

    // Hosts may supply server-resolved records for edits. Never use a URL
    // from session storage. Drafts only need IDs and recheck ownership.
    function replace(items) {
      const next = new Map();
      if (items.length > maxFiles) throw new Error(countError);
      for (const {id, filename, mime, size} of items) {
        if (!/^file_[A-Za-z0-9]{27}$/.test(id) || !filename || !picker.dataset.accept.split(',').includes(mime)) {
          throw new Error(copy.could_not_access_your_files);
        }
        checkSize(size, next, id);
        next.set(id, {id, filename, mime, size, url: picker.dataset.prefix + '/read/' + id});
      }
      selected = next;
      status.textContent = '';
      sync();
    }

    picker.setSelectedFiles = items => {
      if (busy) throw new Error(copy.wait_for_the_other_file_selection_to_finish);
      replace(items);
    };
    picker.clearFiles = () => picker.setSelectedFiles([]);
    picker.restoreFiles = async ids => {
      if (busy) throw new Error(copy.wait_for_the_other_file_selection_to_finish);
      setBusy(true);
      let replaced = false;
      try {
        if (ids.length > maxFiles) throw new Error(countError);
        const rows = [];
        for (const id of ids) {
          if (!/^file_[A-Za-z0-9]{27}$/.test(id)) continue;
          try { rows.push(await selectFile(picker, id)); }
          catch { /* Keep remaining files and report unavailable ones below. */ }
        }
        replace(rows);
        replaced = true;
        if (rows.length !== ids.length) throw new Error(copy.could_not_access_your_files);
      } catch (error) {
        // Never carry files from another draft across a failed restore.
        if (!replaced) replace([]);
        status.textContent = error.message;
        throw error;
      } finally { setBusy(false); }
    };

    trigger.popoverTargetElement = menu;
    menu.addEventListener('toggle', event => {
      const shown = event.newState === 'open';
      trigger.setAttribute('aria-expanded', String(shown));
      if (!shown) return;
      const rect = trigger.getBoundingClientRect();
      menu.style.left = Math.max(8, Math.min(rect.left, innerWidth - menu.offsetWidth - 8)) + 'px';
      const top = rect.top >= menu.offsetHeight + 16 ? rect.top - menu.offsetHeight - 8 : rect.bottom + 8;
      menu.style.top = Math.max(8, Math.min(top, innerHeight - menu.offsetHeight - 8)) + 'px';
      menu.querySelector('button').focus({preventScroll: true});
    });
    menu.querySelector('[data-file-choose]').addEventListener('click', () => {
      menu.hidePopover();
      trigger.focus();
      input.click();
    });
  }

  function showThumbnail(choice) {
    if (!multiple || choice.querySelector('.files-thumb')) return;
    const frame = document.createElement('span');
    frame.className = 'files-thumb';
    frame.append(thumbnail(choice.dataset.preview));
    choice.prepend(frame);
  }

  function addChoice(item) {
    if (!choices || Array.from(choices.querySelectorAll('[data-id]')).some(button => button.dataset.id === item.id)) return;
    const row = document.createElement('li');
    const button = document.createElement('button');
    button.type = 'button';
    const name = document.createElement('span');
    name.textContent = item.filename;
    button.append(selectedIcon(picker), name);
    if (item.preview_url) button.dataset.preview = item.preview_url;
    if (dialog.open) showThumbnail(button);
    Object.assign(button.dataset, {id: item.id, url: item.url, filename: item.filename, mime: item.mime});
    button.setAttribute('aria-pressed', String(selected.has(item.id)));
    row.append(button);
    choices.append(row);
    dialog.querySelector('[data-file-empty]').hidden = true;
  }

  open?.addEventListener('click', () => {
    if (menu) {
      menu.hidePopover();
      trigger.focus();
    }
    choices.querySelectorAll('button[data-id]').forEach(showThumbnail);
    dialog.querySelector('[data-library-status]').textContent = multiple ? copy.count_selected.replace('%count%', selected.size) : '';
    dialog.showModal();
    if (composer && !more.hidden && !more.dataset.fileMore) more.click();
  });
  dialog?.addEventListener('click', async event => {
    if (event.target.closest('[data-file-close]')) return dialog.close();
    const choice = event.target.closest('button[data-id]');
    if (!choice || busy || disabled) return;
    const message = dialog.querySelector('[data-library-status]');
    message.textContent = '';
    try {
      setBusy(true);
      if (multiple && selected.delete(choice.dataset.id)) sync();
      else {
        const item = await selectFile(picker, choice.dataset.id);
        // A choice from a different visibility can resolve to another logical ID.
        choice.dataset.id = item.id;
        select(item);
      }
      if (multiple) {
        message.textContent = copy.count_selected.replace('%count%', selected.size);
        status.textContent = selectedList ? '' : message.textContent;
      } else {
        status.textContent = choice.dataset.filename;
        dialog.close();
      }
    } catch (error) { message.textContent = error.message; }
    finally { setBusy(false); }
  });
  more?.addEventListener('click', async () => {
    more.disabled = true;
    try {
      const url = new URL(picker.dataset.prefix + '/items', location.origin);
      if (picker.dataset.groupName) url.searchParams.set('group_name', picker.dataset.groupName);
      if (more.dataset.fileMore) url.searchParams.set('before', more.dataset.fileMore);
      if (picker.dataset.filter) url.searchParams.set('accept', picker.dataset.filter);
      const page = await request(picker, url);
      page.items.forEach(addChoice);
      dialog.querySelector('[data-file-empty]').hidden = Boolean(choices.childElementCount);
      more.dataset.fileMore = page.before;
      more.hidden = !page.before;
    } catch (error) { dialog.querySelector('[data-library-status]').textContent = error.message; }
    finally { more.disabled = false; }
  });

  async function upload(files) {
    if (busy || disabled || !files.length) return;
    if ((!multiple && files.length > 1) || (multiple && selected.size + files.length > maxFiles)) {
      status.textContent = multiple ? countError : copy.choose_one_file_at_a_time;
      input.value = '';
      return;
    }
    setBusy(true);
    const errors = [];
    for (const file of files) {
      try {
        checkSize(file.size, selected);
        status.textContent = copy.uploading_name.replace('%name%', () => file.name);
        const item = await uploadFile(picker, file);
        addChoice(item);
        select(item);
      } catch (error) { errors.push(file.name + ' — ' + error.message); }
    }
    input.value = '';
    setBusy(false);
    status.textContent = errors.length ? errors.join(' · ') : (multiple && selectedList ? '' : copy.count_selected.replace('%count%', selected.size));
    if (!errors.length && document.querySelector('[data-files-library]')) location.reload();
  }

  picker.closest('form')?.addEventListener('submit', event => {
    if (busy) { event.preventDefault(); status.textContent = copy.wait_for_your_files_before_saving; }
  });
  input?.addEventListener('change', () => upload(Array.from(input.files)));
  let depth = 0;
  const dropTarget = composer ? picker.closest('[data-files-drop-zone], .composer, form') || picker : drop && picker;
  function dragging(active) {
    if (composer) dropTarget.toggleAttribute('data-files-dropping', active && !busy && !disabled);
    else drop.toggleAttribute('data-dragging', active);
  }
  dropTarget?.addEventListener('dragenter', event => {
    if (!event.dataTransfer.types.includes('Files')) return;
    event.preventDefault();
    depth++;
    dragging(true);
  });
  dropTarget?.addEventListener('dragleave', event => {
    if (event.dataTransfer.types.includes('Files') && --depth <= 0) { depth = 0; dragging(false); }
  });
  dropTarget?.addEventListener('dragover', event => {
    if (event.dataTransfer.types.includes('Files')) event.preventDefault();
  });
  dropTarget?.addEventListener('drop', event => {
    if (!event.dataTransfer.types.includes('Files')) return;
    event.preventDefault();
    depth = 0;
    dragging(false);
    upload(Array.from(event.dataTransfer.files));
  });
  picker.dispatchEvent(new Event('files:ready', {bubbles: true}));
}
