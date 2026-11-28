// Each widget keeps its result in an ordinary form field for the enclosing editor.
function choose(picker, item) {
  const field = picker.querySelector("[data-file-selection]");
  field.value = item.id;
  field.disabled = false;
  Object.assign(field.dataset, { url: item.url, filename: item.filename, mime: item.mime });
  picker.querySelector("[data-file-status]").textContent = item.filename;
  field.dispatchEvent(new Event("change", { bubbles: true }));
}

function addOption(select, item) {
  const option = new Option(item.filename, item.id);
  Object.assign(option.dataset, { url: item.url, mime: item.mime, filename: item.filename });
  select.add(option);
  return option;
}

async function upload(picker, file) {
  const status = picker.querySelector("[data-file-status]");
  const types = picker.dataset.accept.split(",");
  if (!types.includes(file.type)) throw new Error("Choose a supported file type.");
  status.textContent = "Uploading…";
  const response = await fetch(picker.dataset.prefix + "/upload", {
    method: "POST", credentials: "same-origin", body: file,
    headers: { "Content-Type": "application/octet-stream", "X-File-Name": encodeURIComponent(file.name),
      "X-File-Mime": file.type, "X-CSRF-Token": picker.dataset.csrf }
  });
  if (!response.ok) throw new Error(await response.text());
  const item = await response.json();
  const select = picker.querySelector("[data-file-choices]");
  if (select) addOption(select, item).selected = true;
  choose(picker, item);
  if (document.querySelector("[data-files-library]")) window.location.reload();
}

for (const picker of document.querySelectorAll("[data-files-picker]")) {
  if (picker.dataset.filesReady) continue;
  picker.dataset.filesReady = "true";
  const status = picker.querySelector("[data-file-status]");
  const select = picker.querySelector("[data-file-choices]");
  const input = picker.querySelector("[data-file-upload]");
  const drop = picker.querySelector("[data-file-drop]");
  const more = picker.querySelector("[data-file-more]");
  select?.addEventListener("change", () => {
    const choice = select.selectedOptions[0];
    if (choice.value) choose(picker, { id: choice.value, ...choice.dataset });
    else {
      const field = picker.querySelector("[data-file-selection]");
      field.value = ""; field.disabled = true;
      delete field.dataset.url; delete field.dataset.mime; delete field.dataset.filename;
      status.textContent = "";
      field.dispatchEvent(new Event("change", { bubbles: true }));
    }
  });
  let uploading = false;
  const form = picker.closest("form");
  form?.addEventListener("submit", event => {
    if (!uploading) return;
    event.preventDefault();
    status.textContent = "Wait for the file upload to finish, then save.";
  });
  async function submit(file) {
    if (!file || uploading) return;
    uploading = true;
    input.disabled = true;
    if (select) select.disabled = true;
    try { await upload(picker, file); }
    catch (error) { status.textContent = error.message; }
    finally {
      uploading = false;
      input.value = "";
      input.disabled = false;
      if (select) select.disabled = false;
    }
  }
  input?.addEventListener("change", () => submit(input.files[0]));
  drop?.addEventListener("dragover", event => event.preventDefault());
  drop?.addEventListener("drop", event => { event.preventDefault(); submit(event.dataTransfer.files[0]); });
  more?.addEventListener("click", async () => {
    more.disabled = true;
    try {
      const url = new URL(picker.dataset.prefix + "/items", window.location.origin);
      url.searchParams.set("before", more.dataset.fileMore);
      if (picker.dataset.filter) url.searchParams.set("accept", picker.dataset.filter);
      const response = await fetch(url, { credentials: "same-origin" });
      if (!response.ok) throw new Error(await response.text());
      const page = await response.json();
      for (const item of page.items) addOption(select, item);
      more.dataset.fileMore = page.before;
      more.hidden = !page.before;
    } catch (error) { status.textContent = error.message; }
    finally { more.disabled = false; }
  });
}
