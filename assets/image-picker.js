import {pickerCopy, selectedIcon, request, selectFile, uploadFile} from './picker.js';

function setupImagePicker(picker) {
  const copy = pickerCopy(picker);
  const dialog = picker.querySelector('dialog');
  const find = selector => dialog.querySelector(selector);
  const library = find('[data-image-library]');
  const attached = find('[data-image-attachments]');
  const more = find('[data-image-more]');
  const libraryStatus = find('[data-image-library-status]');
  const status = find('[data-image-status]');
  const details = find('[data-image-details]');
  const preview = find('[data-image-preview]');
  const alt = find('[data-image-alt]');
  const upload = find('[data-image-upload]');
  const drop = find('[data-image-drop]');
  const apply = find('[data-image-apply]');
  const remove = find('[data-image-remove]');
  let active;

  function showPreview(image, item) {
    // Already-attached rows from the editor may only contain the stable read URL.
    const prefix = picker.dataset.prefix;
    image.src = item.preview_url || (item.url === prefix + '/read/' + item.id
      ? prefix + '/preview/' + item.id : item.url);
  }

  function choose(item) {
    active.selected = item;
    for (const card of dialog.querySelectorAll('button[data-id]')) {
      card.setAttribute('aria-pressed', String(card.dataset.id === item.id));
    }
    if (alt && !active.altEdited) alt.value = item.filename;
    apply.disabled = false;
    showPreview(preview, item);
    find('[data-image-filename]').textContent = item.filename;
    details.hidden = false;
    status.textContent = '';
  }

  function addCard(grid, item) {
    if (active.excluded.has(item.id) || active.items.has(item.id)) return;
    active.items.set(item.id, item);
    const card = document.createElement('button');
    card.type = 'button';
    card.dataset.id = item.id;
    card.title = item.filename;
    card.setAttribute('aria-pressed', 'false');
    const image = document.createElement('img');
    image.alt = '';
    image.loading = 'lazy';
    image.decoding = 'async';
    showPreview(image, item);
    const caption = document.createElement('span');
    caption.textContent = item.filename;
    card.append(image, caption, selectedIcon(picker));
    const row = document.createElement('li');
    row.append(card);
    grid.append(row);
  }

  function setBusy(busy) {
    active.busy = busy;
    apply.disabled = busy || !active.selected;
    remove.disabled = busy;
    if (upload) upload.disabled = busy;
  }

  async function loadPage() {
    const state = active;
    if (state.loading) return;
    state.loading = true;
    more.disabled = true;
    libraryStatus.textContent = copy.loading_images;
    try {
      const url = new URL(picker.dataset.prefix + '/items', location.origin);
      if (picker.dataset.groupName) url.searchParams.set('group_name', picker.dataset.groupName);
      url.searchParams.set('accept', picker.dataset.accept);
      if (state.before) url.searchParams.set('before', state.before);
      const page = await request(picker, url, {signal: state.controller.signal});
      if (active !== state) return;
      for (const item of page.items) addCard(library, item);
      state.before = page.before;
      more.hidden = !page.before;
      more.textContent = copy.load_more_images;
      const empty = find('[data-image-empty]');
      empty.hidden = !!library.childElementCount || !!page.before;
      empty.textContent = state.attachedIds.size ? copy.no_additional_images_in_your_library : copy.no_images_in_your_library_yet;
      libraryStatus.textContent = '';
    } catch (error) {
      if (active !== state) return;
      libraryStatus.textContent = error.message;
      more.textContent = copy.try_again;
      more.hidden = false;
    } finally {
      state.loading = false;
      if (active === state) more.disabled = false;
    }
  }

  async function uploadImage(files) {
    const state = active;
    if (!state || state.busy || !files.length) return;
    if (files.length !== 1) { status.textContent = copy.choose_one_image_at_a_time; return; }
    const file = files[0];
    setBusy(true);
    status.textContent = copy.uploading_name.replace('%name%', () => file.name);
    try {
      const item = await uploadFile(picker, file, state.controller.signal);
      if (active !== state) return;
      if (state.excluded.has(item.id)) throw new Error(copy.this_image_is_marked_for_removal_from_the_item);
      state.resolved.add(item.id);
      addCard(library, item);
      choose(state.items.get(item.id));
      find('[data-image-empty]').hidden = !!library.childElementCount;
    } catch (error) {
      if (active === state) status.textContent = error.message;
    } finally {
      if (active === state) { upload.value = ''; setBusy(false); }
    }
  }

  function finish(result) {
    const state = active;
    if (!state) return;
    active = null;
    state.controller.abort();
    dialog.close();
    preview.removeAttribute('src');
    details.hidden = true;
    attached.replaceChildren();
    library.replaceChildren();
    state.resolve(result);
  }

  async function confirm() {
    const state = active;
    if (!state?.selected || state.busy) return;
    setBusy(true);
    let item = state.selected;
    try {
      if (!state.resolved.has(item.id)) {
        status.textContent = copy.selecting_image;
        // Visibility conversion can produce a different file ID and read URL.
        item = await selectFile(picker, item.id, state.controller.signal);
      }
      if (active !== state) return;
      if (state.excluded.has(item.id)) throw new Error(copy.this_image_is_marked_for_removal_from_the_item);
      if (!state.attachedIds.has(item.id)) state.stage?.(item);
      finish({action: 'apply', item, alt: alt?.value || ''});
    } catch (error) {
      if (active === state) { status.textContent = error.message; setBusy(false); }
    }
  }

  picker.openImagePicker = ({items = [], excludeIds = [], currentUrl = '', alt: label = '', stage} = {}) => {
    if (active) return active.promise;
    let resolve;
    const promise = new Promise(done => { resolve = done; });
    const attachedIds = new Set(items.map(item => item.id));
    active = {items: new Map(), attachedIds, resolved: new Set(attachedIds), excluded: new Set(excludeIds),
      stage, selected: null, before: '', busy: false, loading: false, altEdited: !!currentUrl,
      controller: new AbortController(), promise, resolve};
    status.textContent = '';
    libraryStatus.textContent = '';
    more.hidden = true;
    more.disabled = false;
    remove.hidden = !currentUrl;
    const editing = !!alt;
    const heading = find('[data-image-heading]');
    heading.textContent = editing ? (currentUrl ? copy.edit_image : copy.insert_image) : copy.choose_an_image;
    dialog.setAttribute('aria-label', heading.textContent);
    find('[data-image-attached] h3').textContent = editing ? copy.attached_to_this_item : copy.selected_image;
    remove.textContent = editing ? copy.remove_from_text : copy.clear_selection;
    apply.textContent = editing ? (currentUrl ? copy.update_image : copy.insert_image) : copy.choose_image;
    if (alt) alt.value = label;
    if (drop) delete drop.dataset.dragging;
    if (upload) upload.value = '';
    for (const item of items) addCard(attached, item);
    find('[data-image-attached]').hidden = !attached.childElementCount;
    const current = Array.from(active.items.values()).find(item => item.url === currentUrl);
    if (current) choose(current);
    setBusy(false);
    find('[data-image-empty]').hidden = !!picker.dataset.accept;
    dialog.showModal();
    if (picker.dataset.accept) loadPage();
    return promise;
  };

  dialog.addEventListener('click', event => {
    const card = event.target.closest('button[data-id]');
    if (card && active && !active.busy) choose(active.items.get(card.dataset.id));
  });
  more.addEventListener('click', loadPage);
  find('[data-image-close]').addEventListener('click', () => finish(null));
  find('[data-image-cancel]').addEventListener('click', () => finish(null));
  dialog.addEventListener('cancel', event => { event.preventDefault(); finish(null); });
  let pressedBackdrop = false;
  dialog.addEventListener('pointerdown', event => { pressedBackdrop = event.target === dialog; });
  dialog.addEventListener('click', event => {
    if (pressedBackdrop && event.target === dialog) finish(null);
    pressedBackdrop = false;
  });
  apply.addEventListener('click', confirm);
  remove.addEventListener('click', () => finish({action: 'remove'}));
  alt?.addEventListener('input', () => { active.altEdited = true; });
  alt?.addEventListener('keydown', event => {
    if (event.key === 'Enter' && !event.isComposing) { event.preventDefault(); confirm(); }
  });
  upload?.addEventListener('change', () => uploadImage(upload.files));
  drop?.addEventListener('dragover', event => {
    if (!event.dataTransfer.types.includes('Files')) return;
    event.preventDefault();
    drop.dataset.dragging = '';
  });
  drop?.addEventListener('dragleave', event => {
    if (!drop.contains(event.relatedTarget)) delete drop.dataset.dragging;
  });
  drop?.addEventListener('drop', event => {
    event.preventDefault();
    delete drop.dataset.dragging;
    uploadImage(event.dataTransfer.files);
  });

  const open = picker.querySelector('[data-image-open]');
  const value = picker.querySelector('[data-image-value]');
  let chosen;
  open?.addEventListener('click', async () => {
    const result = await picker.openImagePicker(chosen ? {items: [chosen], currentUrl: chosen.url} : {});
    if (!result) return;
    chosen = result.item;
    value.value = chosen?.id || '';
    value.disabled = !chosen;
    for (const key of ['url', 'filename', 'mime']) {
      if (chosen) value.dataset[key] = chosen[key];
      else delete value.dataset[key];
    }
    open.textContent = chosen ? copy.change_image : copy.choose_image;
    picker.querySelector('[data-image-value-label]').textContent = chosen?.filename || '';
    value.dispatchEvent(new Event('change', {bubbles: true}));
  });
}

for (const picker of document.querySelectorAll('[data-files-image-picker]')) {
  if (!picker.openImagePicker) setupImagePicker(picker);
}
