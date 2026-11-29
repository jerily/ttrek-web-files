# ttrek-web-files

Private package for Tcl 9.1. A library stores original uploads in a private S3 bucket and keeps owner, display name, validated media type, object key, processing state, attachment references and variant metadata in tpersist. Give each library its own stable scope even when two mounts share a bucket or account store.

```tcl
package require ttrek-web-files
::ttrek::web::files::initdb $db
set store [::ttrek::web::files::create -connection $db -scope project-wiki -bucket $bucket \
    -key-prefix media -data-directory $dataDirectory -s3-options $awsConfig -on-upload ::app::queue_file]
set library [::ttrek::web::files::mount $router -prefix /wiki/files -store $store -user $accounts]
$widgetRegistry register ttrek-web-files $library
```

The host owns the S3 client, account mount and database connection. All path and publication callbacks are trusted launcher configuration. The mount requires a signed-in session for the library, picker, uploads, and removal. The account package checks origin and CSRF on writes. `-read-authorize` optionally accepts a command invoked with `file request context`. It must verify a live published attachment before permitting another visitor to read a file. Return false by default. Register nested mounts before parent catch-all routes.

Pass `-master-template $layout` to wrap the file library in a trusted host layout with a Jinja `body` block. The layout receives `title`, `signed_in`, and the library `prefix`.

## Browser and application APIs

`files/picker` defaults to `visibility private`. Set `visibility public` to select public files. It accepts `mode` (upload, existing, both), `name`, and `accept` (comma-separated MIME types or image/*). Use `multiple true` for up to 16 distinct selections and `show_selected false` to hide the selected-file list. The native equivalent is `picker_html $mount $props $request $context`.

```tcl
widget collect {files/picker {visibility public multiple true accept image/* name photos} product_photos}
```

`files/image_picker` selects one image through a thumbnail gallery with uploads. It takes `name` (default `image_id`) and `visibility` (default `private`). The gallery loads from the member's library when opened and uses the smallest ready preview or the original. The stored form value is the resolved file ID. Change image reopens the selection, and Clear selection disables the form field again.

```tcl
widget collect {files/image_picker {name cover visibility public} cover_image}
```

Use `image_picker_html $mount {editor true visibility public} $request $context` to render the same overlay inside a native editor. Call `openImagePicker({items, excludeIds, currentUrl, alt, stage})` on its `[data-files-image-picker]` element. Pass existing attachment records with `id`, `url`, `filename`, and optional `preview_url`. Pass any attachments marked for removal in `excludeIds`. On confirmation, `stage(item)` can add a new image to the form's general picker with `stageFile(item)`. That picker exposes its pending records via `getSelectedFiles()`. The promise resolves to `{action: 'apply', item, alt}`, `{action: 'remove'}`, or `null` on cancellation. Uploading adds an image to the member's library. Inserting it stages its attachment for the host's usual save transaction.

The picker submits a single ID by default, or comma-separated IDs in multiple mode. The input is disabled while empty and emits a bubbling change event. Save all selected IDs in the host’s transaction after checking edit permission and ownership. The library dialog also works with files uploaded under another visibility. Selecting one makes a separate reference to the same original bytes. Selection alone does not publish a file.

Attachment URLs stay stable. Public originals and variants are served through the app. An attached private file on an AWS-enabled store redirects authorized readers to a five-minute presigned S3 GET. Keep the bucket private. Layouts embedding private S3 images must permit their S3 origin in `img-src`. A configured publication callback continues to govern non-owner reads for both visibility settings. With no callback, only attached public references allow non-owner reads.

SHA-256 identifies original bytes within a database and object backend/bucket. Identical uploads by the same owner in one scope, visibility and media type return the existing ID and filename. Other owners and scopes keep independent IDs and permissions while sharing the object. The final reference owns deletion. Run `initdb` to add the columns and blob table to an existing store. Earlier uploads default to private. Maintenance indexes them in bounded batches while preserving IDs and attachments, and reclaims redundant original objects. Hosts without a maintenance worker can call `migrate_originals $store $limit` until it returns zero during an upgrade.

A mounted safe handler command provides `files list instance ?mime? ?beforeId?` and `files get instance fileId`. It reports `id filename mime size url` for the bound account and configured library. The host binds `safe_interp_files prefix owner instances` where each value of `instances` is `[list ::ttrek::web::files::member_files $mount]`. Each page contains at most 100 files; pass the last ID for the next page.

On a writable member route, `files put instance $items` accepts one to sixteen dictionaries with `filename`, `mime` and binary `bytes`, up to 8 MiB in total. It returns one dictionary per input in order. Success has `ok 1` and the public metadata including `id`. Failure has `ok 0`, `status` and `error`. Bind the writable service with `[list ::ttrek::web::files::member_write $mount]`.

On a writable standalone mount, call `files attach instance $fileId $target` after authorizing the target edit. Use `files detach instance $fileId $target` when removing that reference. The file must belong to the bound member. A public original and its ready variants are readable while any attachment remains.

A protected save handler can call `files resize_images instance $fileId {320 640}` for an owned image. Bind the writable service with a request-scoped `-resize-command` in its mount dictionary. The command receives the file ID and list of requested widths and queues work after commit. Any handler, including a public GET, can use `files get_image_url instance $fileId 320` to build the mount-local read URL. That URL serves the WebP once ready and enforces the original’s read permissions.

Set `-aws-enabled true` to use S3. When omitted or explicitly `false`, the package stores originals and variants under `<data-directory>/s3_files/<bucket>/` in every environment. The same backend serves uploads, reads, resizing and deletion.

`accept store owner filename mime bytes` writes an immutable original. `lookup store owner id` checks ownership. `attach store owner id target`, `attach_selected mount request context id target` and `detach store id target` participate in the caller's transaction. `attachments store target` returns file metadata and `targets store id` returns target IDs for a publication check. Only a trusted caller may choose a target after verifying the user's access. `remove store owner id` rejects files in use. `content store id ?width?` returns a dictionary containing `bytes mime filename` and requires the caller to have authorized the read.

## Processing

`-on-upload-batch` receives the store and all accepted rows from one upload. A failed delivery stays pending for maintenance. Alternatively, `-on-upload` receives `store file` after the original and its metadata are ready. The app can perform lightweight synchronous work or enqueue an SQS message containing stable IDs and requested widths. The callback is delivered at least once. Schedule `retry_callbacks store ?batchSize?` to recover pending notifications, including failures between enqueue and acknowledgement. This maintenance pass also completes interrupted deletions and clears abandoned uploads after one hour. Deleting an original with variant jobs hides it and deletes its S3 objects immediately. The maintenance sweep retains the keys for an hour and repeats the deletion to catch a PUT that was still in flight when the file was removed. A custom recovery grace period must exceed the longest possible uploader or worker lifetime. Queued messages should carry immutable references and stay small.

The patch worker calls `resize store id widths`. It reads the original into memory, checks dimensions, decodes it with tclgd, scales proportionally without enlarging, and emits WebP bytes directly to S3. New originals get an independent storage ID under `key-prefix/originals/scope/blob_id`; derivatives use `key-prefix/variants/scope/id/width.webp`. A CDN can be restricted to the derivatives tree. Widths requested after the first job can be backfilled. `variants store id` lists each ready rendition's requested and actual dimensions. PDFs are downloadable as originals. JPEG, PNG, GIF and static WebP are supported image types. Animated GIF produces a still thumbnail. The default file cap is 4 MiB and the default decoded image cap is 16 million pixels. Set `-max-bytes` and `-max-pixels` per store.

Trusted hosts can extend a library with `-mime-validators [dict create text/plain ::app::valid_text]`. Each callback takes the byte array and returns a boolean. Set `-allowed-types {application/pdf text/plain}` to enable a subset of the built-in and additional validators. Additional types are served as downloads and skip image processing. MIME policy belongs to the store; the picker’s `accept` property selects a subset for that placement.

An object adapter implements `put bucket key bytes mime`, `get bucket key`, and `delete bucket key`. An AWS-enabled adapter also implements `presign bucket key` for private attachment delivery. The standard adapter sends a single signed binary PUT using the pure Tcl S3 transport. It also works with mock-s3-app. The HTTP upload route accepts a raw octet stream with X-File-Name (percent-encoded), X-File-Mime, X-File-Visibility and X-CSRF-Token headers. Direct uploads that omit visibility stay private. Preserve binary request bodies or their base64 envelope when forwarding. Tests use real SQLite and an in-memory object adapter.

Run `make test TCLSH=/path/to/tclsh9.1` with all runtime packages, tpersist-sqlite and a WebP-enabled tclgd installed. With a local mock-s3-app service, set `WEB_FILES_MOCK_S3=http://127.0.0.1:3015` to run the signed S3 integration test.

### List the files attached to a record

`files list-attachments instance target` returns the caller’s attached files ordered by ID. Each row has `id`, `filename`, `mime`, and `variants`. Each ready variant has its requested `width` and its `actual_width`. A standalone host may authorize a published target and its owner for the current route, allowing guests to list that record’s attachments. `files get instance fileId` also returns the owner-visible `visibility` and `callback_state` fields.

```tcl
foreach file [files list-attachments photos $recordId] {
    set widths [lmap variant [dict get $file variants] {dict get $variant actual_width}]
}
```
