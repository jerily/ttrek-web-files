# ttrek-web-files

Private package for Tcl 9.1. A library stores original uploads in a private S3 bucket and keeps owner, display name, validated media type, object key, processing state, attachment references and variant metadata in tpersist. Give each library its own stable scope even when two mounts share a bucket or account store.

```tcl
package require ttrek-web-files
package require pure-tcl-aws-s3
::ttrek::web::files::initdb $db
set client [::aws::s3::create $awsConfig]
set store [::ttrek::web::files::create -connection $db -scope project-wiki -bucket $bucket \
    -key-prefix media -storage [list ::ttrek::web::files::s3 $client] -on-upload ::app::queue_file]
set library [::ttrek::web::files::mount $router -prefix /wiki/files -store $store -user $accounts]
$widgetRegistry register ttrek-web-files $library
```

The host owns the S3 client, account mount and database connection. All path and publication callbacks are trusted launcher configuration. The mount requires a signed-in session for the library, picker, uploads, and removal. The account package checks origin and CSRF on writes. `-read-authorize` optionally accepts a command invoked with `file request context`. It must verify a live published attachment before permitting another visitor to read a file. Return false by default. Register nested mounts before parent catch-all routes.

## Browser and application APIs

Use `files/picker` with string properties `mode` (upload, existing, both), `name` and `accept` (comma-separated MIME types or image/*). The native equivalent is `picker_html $mount $props $request $context`. A selection enables the named hidden input, sets the file ID and its `data-url`, `data-mime`, `data-filename` attributes and triggers a bubbling change event. Each widget is single-select; use separate placements for independent attachment roles. In an editor, persist the selection after validating the target's write permission. Stable read URLs use the mount prefix and file ID. Scope IDs are independent of route prefixes.

A mounted safe handler command provides `files list instance ?mime? ?beforeId?` and `files get instance fileId`. It reports `id filename mime size url` for the bound account and configured library. The host binds `safe_interp_files prefix owner instances` where each value of `instances` is `[list ::ttrek::web::files::member_files $mount]`. Each page contains at most 100 files; pass the last ID for the next page.

`accept store owner filename mime bytes` writes an immutable original. `lookup store owner id` checks ownership. `attach store owner id target`, `attach_selected mount request context id target` and `detach store id target` participate in the caller's transaction. `attachments store target` returns file metadata and `targets store id` returns target IDs for a publication check. Only a trusted caller may choose a target after verifying the user's access. `remove store owner id` rejects files in use. `content store id ?width?` returns a dictionary containing `bytes mime filename` and requires the caller to have authorized the read.

## Processing

`-on-upload` receives `store file` after the original and its metadata are ready. The app can perform lightweight synchronous work or enqueue an SQS message containing stable IDs and requested widths. The callback is delivered at least once. Schedule `retry_callbacks store ?batchSize?` to recover pending notifications, including failures between enqueue and acknowledgement. This maintenance pass also completes interrupted deletions and clears abandoned uploads after one hour. Deleting an original with variant jobs hides it and deletes its S3 objects immediately. The maintenance sweep retains the keys for an hour and repeats the deletion to catch a PUT that was still in flight when the file was removed. A custom recovery grace period must exceed the longest possible uploader or worker lifetime. Queued messages should carry immutable references and stay small.

The patch worker calls `resize store id widths`. It reads the original into memory, checks dimensions, decodes it with tclgd, scales proportionally without enlarging, and emits WebP bytes directly to S3. Originals use `key-prefix/originals/scope/id`; derivatives use `key-prefix/variants/scope/id/width.webp`. A CDN can be restricted to the derivatives tree. Widths requested after the first job can be backfilled. `variants store id` lists each ready rendition's requested and actual dimensions. PDFs are downloadable as originals. JPEG, PNG, GIF and static WebP are supported image types. Animated GIF produces a still thumbnail. The default file cap is 4 MiB and the default decoded image cap is 16 million pixels. Set `-max-bytes` and `-max-pixels` per store.

Trusted hosts can extend a library with `-mime-validators [dict create text/plain ::app::valid_text]`. Each callback takes the byte array and returns a boolean. Set `-allowed-types {application/pdf text/plain}` to enable a subset of the built-in and additional validators. Additional types are served as downloads and skip image processing. MIME policy belongs to the store; the picker’s `accept` property selects a subset for that placement.

An S3 provider prefix implements `put bucket key bytes mime`, `get bucket key`, and `delete bucket key`. The standard adapter sends a single signed binary PUT using the pure Tcl S3 transport. It also works with mock-s3-app. The HTTP upload route accepts a raw octet stream with X-File-Name (percent-encoded), X-File-Mime and X-CSRF-Token headers. Preserve binary request bodies or their base64 envelope when forwarding. Tests use real SQLite and an in-memory object adapter.

Run `make test TCLSH=/path/to/tclsh9.1` with all runtime packages, tpersist-sqlite and a WebP-enabled tclgd installed. With a local mock-s3-app service, set `WEB_FILES_MOCK_S3=http://127.0.0.1:3015` to run the signed S3 integration test.
