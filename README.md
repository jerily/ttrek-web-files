# ttrek-web-files

A file library stores original uploads in a private S3 bucket and keeps owner, display name, validated media type, object key, processing state, attachment references and variant metadata in tpersist. Give each library its own stable scope even when two mounts share a bucket or account store.

```tcl
package require ttrek-web-files 0.3.0
::ttrek::web::files::initdb $db
set store [::ttrek::web::files::create -storage-id site-files -connection $db -scope project-wiki -bucket $bucket \
    -key-prefix media -data-directory $dataDirectory -s3-options $awsConfig -on-upload ::app::queue_file]
set library [dict get [::ttrek::web::files::mount $router [dict create prefix /wiki/files options [dict create -store $store -user $accounts]]] service]
$widgetRegistry register ttrek-web-files $library
```

Supply `-storage-id` in trusted application configuration. Use a lowercase letter followed by up to 62 lowercase letters, digits or hyphens. Keep the ID fixed when moving objects to another bucket, endpoint, adapter or disk directory. Each scope belongs to one store. Reuse an ID across scopes only when all of them can read and delete the same objects. Give independent stores distinct IDs even if they share a bucket.

**Upgrading to 0.3.0** requires a manual migration before opening existing libraries. Pause uploads and workers, finish outstanding writes and deletions, and back up the database and objects. Map the existing `web_file_blobs.storage_id` values to explicit IDs in one transaction. Reject ambiguous mappings or duplicate (storage ID, SHA-256) pairs. Verify each ready file has a digest, a matching object key and a blob whose reference count matches all files using it. Verify the bytes in the destination before resuming. No object keys, file IDs or attachment links need to change. The library never infers an ID or repairs missing records.

The host owns the S3 client, account mount and database connection. All path and publication callbacks are trusted launcher configuration. The mount requires a signed-in session for the library, picker, uploads, and removal. The account package checks origin and CSRF on writes. `-read-authorize` optionally accepts a command invoked with `file request context`. It must verify a live published attachment before permitting another visitor to read a file. Return false by default. Register nested mounts before parent catch-all routes.

In `app.json`, set `master_template` to a filename under `templates/` to select a project layout. Omitting it inherits the application layout when available. Set it to `""` to use the package layout. The selected filename also determines the `layoutContexts` provider.

In the native `options` dictionary, pass `-master-template $layout` to wrap the file library in a trusted host layout with a Jinja `body` block. The layout receives `title`, `signed_in`, and the library `prefix`.

## Import a directory

Set `content_dir` on a named files mount to preload a private library. Omit it or set it to an empty string to disable imports.

```json
{"package":"ttrek-web-files","id":"media","prefix":"/files","settings":{"content_dir":"content/files"}}
```

Hosted provisioning uses the active, verified administrator as the owner. It waits for that account if necessary. Each mount retains its own scope, including libraries nested below an editor. The owner can select these files in the usual picker. Standalone libraries keep imports private.

When linked to a wiki or blog, the library serves **every current import** by path with the parent’s read access. For example, with `content/guide` on `/guide` and `content/guide/images` on `/guide/files`, `images/maps/park.png` is available at `/guide/files/images/maps/park.png`. For a directory outside the parent tree, use its last directory name as the URL prefix. Use literal URL segments made of letters, digits or `-._~`.

Set `public=false` on the parent to require a signed-in reader. The library then redirects authorized reads to five-minute S3 URLs or serves local bytes directly. Public paths work without a session and may be revalidated by a shared cache. Personal uploads have no source path and keep their usual access rules. SVGs remain downloads.

A standalone launcher can call the same importer after initializing the store and resolving a trusted owner. To expose those paths, pass `-source-prefix images/` and the parent’s `-public` boolean as trusted Files mount options. Leave the prefix empty for a personal library.

```tcl
set directory [::ttrek::web::files::source_directory $root content/files]
if {$directory ne {}} {
    set counts [::ttrek::web::files::sync $store $owner $directory]
}
```

The default library accepts JPEG, PNG, GIF, static WebP, static SVG and PDF files. SVG files must be UTF-8 XML with an SVG root. Use local fragment references for symbols, markers and gradients. Scripts, event handlers, document type declarations and external resources are rejected. SVG originals download as attachments and skip the raster preview and resize steps.

The importer walks regular files recursively in sorted order and uses each basename as the display name. It rejects links and checks the same names, file sizes, types, signatures, image dimensions and configured extension mappings as uploads. Keep unsupported files outside the selected directory. Removing a directory retires its source URLs on the next import. Invalid files abort the import and report the relative path. When wrapping a sync in a larger transaction, wrap the entire transaction in `::ttrek::web::adapters::with_request` so storage cleanup and notifications run after it closes.

The result contains `created` and `reused` counts. Identical uploads follow the usual deduplication rules. Changed files create new originals. Removing a source leaves existing originals and attachments intact. Pending notifications are delivered in batches of up to 16.

## Browser and application APIs

`files/picker` defaults to `visibility private`. Set `visibility public` to select public files. It accepts `mode` (upload, existing, both), `name`, and `accept` (comma-separated MIME types or image/*). Use `multiple true` for up to 16 distinct selections and `show_selected false` to hide the selected-file list. The native equivalent is `picker_html $mount $props $request $context`.

```tcl
widget collect {files/picker {visibility public multiple true accept image/* name photos} product_photos}
```

`files/image_picker` selects one image through a thumbnail gallery with uploads. It takes `name` (default `image_id`) and `visibility` (default `private`). The gallery loads from the member's library when opened and uses the smallest ready preview or the original. The stored form value is the resolved file ID. Change image reopens the selection, and Clear selection disables the form field again.

```tcl
widget collect {files/image_picker {name cover visibility public} cover_image}
```

Both pickers accept `visibility group` with a required account `group_name`. The mounted account store checks current group membership on upload, selection and delivery. A group picker browses the signed-in uploader’s own library. Uploads keep a personal original and selection returns a separate group reference to the same bytes. A display handler can use `files has_permission $instance read $fileId` to decide whether to show the shared URL. The original, preview and download endpoints enforce the same permission on every request. Only the uploader sees the image in their library.

```tcl
set props [list visibility group group_name editorial name cover]
set widgets [widget collect [list files/image_picker $props cover_image]]
```

A successful `files get` includes the boolean `owned`. When saving a selection from a group picker, pass the destination group to `get` and check `owned` if the selection must belong to the caller.

For a standalone record, authorize its edit and call `files attach $instance $id $target $group` with the group configured for that record. The final group argument also applies to `get`, `detach`, `list-attachments`, and `resize_images`. Use `files list $instance $mime $before $group` to list the caller’s shares for one group. Each item in a `put` batch may carry a `group_name`. A group reference is readable as soon as it exists, and downloads and thumbnails recheck current membership.

Use `image_picker_html $mount {editor true visibility public} $request $context` to render the same overlay inside a native editor. Call `openImagePicker({items, excludeIds, currentUrl, alt, stage})` on its `[data-files-image-picker]` element. Pass existing attachment records with `id`, `url`, `filename`, and optional `preview_url`. Pass any attachments marked for removal in `excludeIds`. On confirmation, `stage(item)` can add a new image to the form's general picker with `stageFile(item)`. That picker exposes its pending records via `getSelectedFiles()`. The promise resolves to `{action: 'apply', item, alt}`, `{action: 'remove'}`, or `null` on cancellation. Uploading adds an image to the member's library. Inserting it stages its attachment for the host's usual save transaction.

In a visible multi-file selection, drag the grips or use the arrow buttons to put the files in submission order. Selected images use their available previews. Reordering updates both `getSelectedFiles()` and the form field and emits one change event. The host can store that order when it saves the form.

The picker submits a single ID by default, or comma-separated IDs in multiple mode. The input is disabled while empty and emits a bubbling change event. Save all selected IDs in the host’s transaction after checking edit permission and ownership. The library dialog also works with files uploaded under another visibility. Selecting one makes a separate reference to the same original bytes. Selection alone does not publish a file.

Attachment URLs stay stable. Public originals and variants are served through the app. An attached private file on an AWS-enabled store normally redirects authorized readers to a five-minute presigned S3 GET. With `-text-uploads true`, the app serves text originals up to 64 KiB directly so each download can supply its own UTF-8 filename. Keep the bucket private. Layouts embedding private S3 images must permit their S3 origin in `img-src`. A configured publication callback governs non-owner reads of personal and public references. Group references use the account group stored with the file ID. With no callback, only attached public references allow non-owner reads.

SHA-256 identifies original bytes within a database and logical storage ID. By default, identical uploads by the same owner in one scope, visibility and media type return the existing ID and filename. With `-text-uploads true`, the built-in text types also match on filename. For example, `before.md` and `after.md` with identical contents have independent IDs and share one stored object. Uploading `before.md` again with the same contents reuses its ID. Other owners and scopes keep independent IDs and permissions while sharing the object. The final reference owns deletion.

A mounted safe handler command provides `files list instance ?mime? ?beforeId?` and `files get instance fileId`. It reports `id filename mime size url` for the bound account and configured library. The host binds `safe_interp_files prefix owner instances` where each value of `instances` is `[list ::ttrek::web::files::member_files $mount]`. For a mount with a publication callback, bind the read service as `request_service [list ::ttrek::web::files::request_files $mount]` so the file permission check receives the visitor’s request and context. Each page contains at most 100 files. Pass the last ID for the next page.

On a writable member route, `files put instance $items` accepts one to sixteen dictionaries with `filename`, `mime` and binary `bytes`, up to 8 MiB in total. It returns one dictionary per input in order. Success has `ok 1` and the public metadata including `id`. Failure has `ok 0`, `status` and `error`. Bind the writable service with `[list ::ttrek::web::files::member_write $mount]`.

On a writable standalone mount, call `files attach instance $fileId $target` after authorizing the target edit. Use `files detach instance $fileId $target` when removing that reference. The file must belong to the bound member. A public original and its ready variants are readable while any attachment remains.

In a standalone post-upload callback, bind the committed file to the host’s registered patch queue and request its widths.

```tcl
set files [::ttrek::web::files::upload_binding $store $id $queue]
{*}$files resize_images upload $id {128 640 1920}
```

The binding submits `patch invoke images.resize Event` for that file. For a worker registered with an items field, pass the same field after `$queue`. Inside the worker, omit the queue when creating the binding to generate the renditions.

A protected save handler can call `files resize_images instance $fileId {320 640}` for an owned image. Bind the writable service with a request-scoped `-resize-command` in its mount dictionary. The command receives the file ID and list of requested widths and queues work after commit. Any handler, including a public GET, can use `files get_image_url instance $fileId 320` to build the mount-local read URL. That URL serves the WebP once ready and enforces the original’s read permissions.

Set `-aws-enabled true` to use S3. When omitted or explicitly `false`, the package stores originals and variants under `<data-directory>/s3_files/<bucket>/` in every environment. The same backend serves uploads, reads, resizing and deletion.

`accept store owner filename mime bytes` writes an immutable original. `lookup store owner id` checks ownership. `attach store owner id target`, `attach_selected mount request context id target` and `detach store id target` participate in the caller's transaction. `attachments store target` returns file metadata and `targets store id` returns target IDs for a publication check. Only a trusted caller may choose a target after verifying the user's access. `remove store owner id` rejects files in use. `content store id ?width?` returns a dictionary containing `bytes mime filename` and requires the caller to have authorized the read.

## Private composer attachments

Use `files/composer_picker` inside a signed-in editor to upload several files or choose from the member's library. The plus button opens both actions. Dropping desktop files on the nearest `[data-files-drop-zone]`, `.composer`, or form also uploads them. Drag the grips to reorder attachments or use the remove button on an individual file. Removing a selection leaves its original in the library.

```tcl
set store [::ttrek::web::files::create -storage-id site-files -connection $db -scope editor -bucket $bucket \
    -private-only true -text-uploads true -allowed-types [::ttrek::web::files::text_types] \
    -max-bytes 65536 -data-directory $dataDirectory]
set library [dict get [::ttrek::web::files::mount $router [dict create prefix /editor-files options [dict create -store $store -user $accounts]]] service]
set picker [::ttrek::web::files::composer_picker_html $library {max_total_bytes 131072} $request $context]
```

For a registered widget use `widget collect {files/composer_picker {max_total_bytes 131072} attachments}`. The hidden field defaults to `name attachment_ids`. An optional `accept` MIME filter narrows the available files. The picker enforces the store's per-file limit and accepts `max_files` from 1 through 16 (default 16) and `max_total_bytes` (default 0, unlimited). Recheck ownership, type, count, and combined size on the server when saving. Save the ordered IDs with the host record since `attachments` sorts by ID.

The `[data-files-composer]` element emits bubbling `files:ready`, `files:change`, and `files:busy` events. Use `getSelectedFiles()` for the ordered records and `isBusy()` to block asynchronous submission during uploads, selection, and draft restoration. Call `setDisabled(true)` while sending and `clearFiles()` after success. To start an edit, call `setSelectedFiles(items)` with server-supplied records containing `id`, `filename`, `mime`, and `size`. To restore a draft, store only the ordered IDs and await `restoreFiles(ids)`. It rechecks each selection, keeps accessible files, and rejects if any are unavailable so the host can pause automatic submission.

`-private-only` and `-text-uploads` default to false. With `-private-only true`, public and group uploads and selections are rejected and HTTP reads require ownership. With `-text-uploads true`, the store recognizes `.txt`, `.md`, `.markdown`, `.json`, `.yaml`, and `.yml` case-insensitively. It uses the extension instead of the browser's MIME label, checks binary signatures and strict UTF-8, and rejects NUL and other control characters except tab, carriage return, and newline. It preserves the exact bytes, including incomplete JSON or YAML. `text_mime $filename $bytes` repeats these checks and returns the canonical MIME type. Set `-allowed-types [::ttrek::web::files::text_types]` to limit the library to these text types. The original image and PDF types remain available when this filter is omitted.

Add `-upload-extensions {* text/plain}` to the text store above to accept validated UTF-8 files with any other extension or no extension. Both pickers let the user choose any file when the wildcard type is allowed. The server still validates the bytes. Explicit extension mappings take precedence over `*`, and built-in text extensions keep their original types. For a host with an `application/zip` validator, include that MIME type in `-allowed-types` and use `-upload-extensions {* text/plain .zip application/zip}`. All mapped types require a registered validator, use filename-aware deduplication and receive named downloads up to 64 KiB.

## Processing

`-on-upload-batch` receives the store and all accepted rows from one upload. A failed delivery stays pending for maintenance. Alternatively, `-on-upload` receives `store file` after the original and its metadata are ready. The app can perform lightweight synchronous work or enqueue an SQS message containing stable IDs and requested widths. The callback is delivered at least once. Schedule `retry_callbacks store ?batchSize?` to recover pending notifications, including failures between enqueue and acknowledgement. This maintenance pass also completes interrupted deletions and clears abandoned uploads after one hour. Deleting an original with variant jobs hides it and deletes its S3 objects immediately. The maintenance sweep retains the keys for an hour and repeats the deletion to catch a PUT that was still in flight when the file was removed. A custom recovery grace period must exceed the longest possible uploader or worker lifetime. Queued messages should carry immutable references and stay small.

The patch worker calls `resize store id widths`. It reads the original into memory, checks dimensions, decodes it with tclgd, scales proportionally without enlarging, and emits WebP bytes directly to S3. New originals get an independent storage ID under `key-prefix/originals/scope/blob_id`; derivatives use `key-prefix/variants/scope/id/width.webp`. A CDN can be restricted to the derivatives tree. Widths requested after the first job can be backfilled. `variants store id` lists each ready rendition's requested and actual dimensions. PDFs and SVGs are downloadable as originals. JPEG, PNG, GIF and static WebP support resizing. Animated GIF produces a still thumbnail. The default file cap is 4 MiB and the default decoded image cap is 16 million pixels. Set `-max-bytes` and `-max-pixels` per store.

Trusted hosts can extend a library with `-mime-validators [dict create text/plain ::app::valid_text]`. Each callback takes the byte array and returns a boolean. Set `-allowed-types {application/pdf text/plain}` to enable a subset of the built-in and additional validators. Additional types are served as downloads and skip image processing. MIME policy belongs to the store; the picker’s `accept` property selects a subset for that placement.

An object adapter implements `put bucket key bytes mime`, `get bucket key`, and `delete bucket key`. An AWS-enabled adapter also implements `presign bucket key` for private attachment delivery. The standard adapter sends a single signed binary PUT using the pure Tcl S3 transport. It also works with mock-s3-app. The HTTP upload route accepts a raw octet stream with X-File-Name (percent-encoded), X-File-Mime, X-File-Visibility and X-CSRF-Token headers. Group uploads also send the account group name in X-File-Group. Direct uploads that omit visibility stay private. Preserve binary request bodies or their base64 envelope when forwarding. Tests use real SQLite and an in-memory object adapter.

Run `make test` with all runtime packages, tpersist-sqlite and a WebP-enabled tclgd installed. With a local mock-s3-app service, set `WEB_FILES_MOCK_S3=http://127.0.0.1:3015` to run the signed S3 integration test.

### List the files attached to a record

`files list-attachments instance target` returns the caller’s attached files ordered by ID. Each row has `id`, `filename`, `mime`, and `variants`. Each ready variant has its requested `width` and its `actual_width`. A standalone host may authorize a published target and its owner for the current route, allowing guests to list that record’s attachments. `files get instance fileId` also returns the owner-visible `visibility` and `callback_state` fields.

```tcl
foreach file [files list-attachments photos $recordId] {
    set widths [lmap variant [dict get $file variants] {dict get $variant actual_width}]
}
```

## Browser assets

The `cdn.files` list in [app.json](app.json) registers the browser files under `assets/`. The host supplies the package URLs in `ttrek_cdn`. Standalone templates retain the original local routes. Register new imports and stylesheets with their sibling files and release a new package version when the bytes change.
