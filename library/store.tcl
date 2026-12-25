# Report an HTTP-compatible domain error without carrying provider credentials.
proc ::ttrek::web::files::fail {status message} {
    return -code error -errorcode [list WEB FILES $status] $message
}

# Apply the file, variant, and attachment schemas on a caller-owned connection.
proc ::ttrek::web::files::initdb {connection} {
    variable root
    db_apply_schema $connection [file join $root sql schema.json] -additive true
}

# The hosted validator can check sources without opening a store or writing objects.
namespace eval ::ttrek::web::files {
    variable uploadTypes {
        .jpg image/jpeg .jpeg image/jpeg .png image/png .gif image/gif
        .webp image/webp .svg image/svg+xml .pdf application/pdf
    }
}

proc ::ttrek::web::files::upload_defaults {} {
    variable uploadTypes
    dict create -max-bytes 4194304 -max-pixels 16000000 -mime-validators {} \
        -allowed-types [lsort -unique [dict values $uploadTypes]] -upload-extensions {}
}

# Bind a tenant/library namespace to a database, private bucket, and object adapter.
proc ::ttrek::web::files::create {args} {
    variable text_extensions
    set defaults [dict merge [upload_defaults] {-connection {} -scope {} -storage-id {} -bucket {} -key-prefix {} -storage {} -data-directory data -s3-options {} -aws-enabled false -on-upload {} -on-upload-batch {} -allowed-types {} -private-only false -text-uploads false}]
    set store [::ttrek::web::core::options $defaults {*}$args]
    foreach key {-connection -scope -storage-id -bucket} {
        if {[dict get $store $key] eq {}} {error "$key is required"}
    }
    if {![regexp {^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$} [dict get $store -scope]]} {error "Invalid file library scope"}
    if {![regexp {^[a-z][a-z0-9-]{0,62}$} [dict get $store -storage-id]]} {error "Invalid file storage ID"}
    set prefix [string trim [dict get $store -key-prefix] /]
    foreach part [split $prefix /] {
        if {![regexp {^[A-Za-z0-9_-][A-Za-z0-9._-]*$} $part]} {error "Invalid S3 key prefix"}
    }
    dict set store -key-prefix $prefix
    foreach key {-max-bytes -max-pixels} {
        if {![string is entier -strict [dict get $store $key]] || [dict get $store $key] < 1} {error "Invalid $key"}
    }
    foreach key {-private-only -text-uploads} {
        if {![string is boolean -strict [dict get $store $key]]} {error "Invalid $key"}
    }
    if {[dict get $store -text-uploads]} {
        foreach mime [text_types] {
            if {[dict exists $store -mime-validators $mime]} {error "A text validator is already registered for $mime"}
            dict set store -mime-validators $mime ::ttrek::web::files::valid_text
        }
        dict set store -upload-extensions [dict merge [dict get $store -upload-extensions] $text_extensions]
    }
    dict for {ext mime} [dict get $store -upload-extensions] {
        if {($ext ne "*" && ![regexp {^\.[a-z0-9_+-]+$} $ext]) || ![dict exists $store -mime-validators $mime]} {
            error "Invalid upload extension or missing validator for $ext"
        }
    }
    set types [dict get [upload_defaults] -allowed-types]
    dict for {mime command} [dict get $store -mime-validators] {
        # Existing SVG validators may further restrict the built-in checks.
        if {($mime in $types && $mime ne "image/svg+xml") || [string length $mime] > 80 || ![llength $command] ||
            ![regexp {^[a-z0-9][a-z0-9!#$&^_.+-]*/[a-z0-9][a-z0-9!#$&^_.+-]*$} $mime]} {
            error "Invalid additional MIME validator"
        }
        lappend types $mime
    }
    set allowed [dict get $store -allowed-types]
    if {$allowed eq {}} {set allowed $types}
    foreach mime $allowed {
        if {$mime ni $types} {error "Missing validator for $mime"}
    }
    dict set store -allowed-types [lsort -unique $allowed]
    dict set store -storage [storage $store]
    return $store
}

# Send one signed binary S3 PUT using the same transport as the SDK’s filename-based put.
proc ::ttrek::web::files::s3 {client operation bucket key args} {
    switch -- $operation {
        get - delete {return [$client $operation $bucket $key]}
        presign {return [$client generate_presigned_url -expire 300 $bucket $key]}
        put {
            lassign $args bytes mime
            set headers [dict create Content-Type $mime]
            if {![resizable $mime]} {dict set headers Content-Disposition attachment}
            ::aws::s3::call $client PUT $bucket $key {} $bytes $headers 1
            return
        }
        default {error "Unknown storage operation"}
    }
}

# Invoke only the trusted object adapter configured for this store.
proc ::ttrek::web::files::object {store operation key args} {
    {*}[dict get $store -storage] $operation [dict get $store -bucket] $key {*}$args
}

# Build S3 keys from trusted scope and generated IDs, keeping derivatives in a separate tree.
proc ::ttrek::web::files::object_key {store tree id {leaf {}}} {
    set parts [list $tree [dict get $store -scope] $id]
    if {$leaf ne {}} {lappend parts $leaf}
    if {[dict get $store -key-prefix] ne {}} {set parts [linsert $parts 0 [dict get $store -key-prefix]]}
    join $parts /
}

# Bind all selectors, including scope, as database values.
proc ::ttrek::web::files::where {store query args} {
    foreach {column value} [list scope [dict get $store -scope] {*}$args] {
        set query [db_where $query [db_eq [db_col $column] [db_value $value]]]
    }
    return $query
}

# Return rows for a prepared statement on this mount's connection.
proc ::ttrek::web::files::rows {store query} {
    dict get [db_execute [dict get $store -connection] $query] rows
}

# Return one active file and apply an optional account restriction.
proc ::ttrek::web::files::record {store id args} {
    set row [lindex [rows $store [where $store [db_select web_files] id $id state ready {*}$args]] 0]
    if {$row eq {}} {fail 404 "File not found."}
    check_blob $store $row
    return $row
}

# Resolve a file only when it belongs to this library and owner.
proc ::ttrek::web::files::lookup {store owner id} {
    record $store $id owner $owner group_name {}
}

# Keep shared group files in a separate storage namespace from personal libraries.
proc ::ttrek::web::files::group_store {store} {
    if {[dict exists $store -group-library]} {return $store}
    dict set store -group-library true
    dict set store -scope "_group_[::thashlib::sha256 -hex [dict get $store -scope]]"
    if {[dict exists $store -committed-store]} {
        dict set store -committed-store [group_store [dict get $store -committed-store]]
    }
    return $store
}

# Direct download URLs identify a file across both namespaces of this mount.
proc ::ttrek::web::files::locate {store id} {
    set shared [group_store $store]
    set scopes [list [db_value [dict get $store -scope]] [db_value [dict get $shared -scope]]]
    set q [db_where [db_select web_files] [db_and [db_in [db_col scope] $scopes] \
        [db_eq [db_col id] [db_value $id]] [db_eq [db_col state] [db_value ready]]]]
    set row [lindex [rows $store $q] 0]
    if {$row eq {}} {fail 404 "File not found."}
    check_blob $store $row
    if {[dict get $row visibility] eq "group"} {set store $shared}
    return [list $store $row]
}

# Translate supported exact MIME types and the image wildcard into list filters.
proc ::ttrek::web::files::mime_filter {store pattern} {
    set allowed [dict get $store -allowed-types]
    if {$pattern eq {}} {return $allowed}
    set result {}
    foreach token [split $pattern ,] {
        set token [string tolower [string trim $token]]
        if {$token eq "image/*"} {
            lappend result {*}[lsearch -all -inline -glob $allowed image/*]
        } elseif {$token in $allowed} {lappend result $token} else {fail 400 "Unsupported file type filter."}
    }
    return [lsort -unique $result]
}

# Page through the authenticated account's files in descending ID order.
proc ::ttrek::web::files::list_owned {store owner {mime {}} {before {}} {limit 100} {group {}}} {
    if {![string is integer -strict $limit] || $limit < 1 || $limit > 101} {fail 400 "Invalid page size."}
    if {$group ne {}} {set store [group_store $store]}
    set q [where $store [db_select web_files] owner $owner group_name $group state ready]
    set types [mime_filter $store $mime]
    if {$mime ne {}} {set q [db_where $q [db_in [db_col mime] [lmap type $types {db_value $type}]]]}
    if {$before ne {}} {set q [db_where $q [db_lt [db_col id] [db_value $before]]]}
    rows $store [db_limit [db_order_by $q -expr {id DESC}] $limit]
}

# Normalize a display name independently from the object key and download headers.
proc ::ttrek::web::files::filename {value} {
    if {$value eq {} || [string length $value] > 255 || [regexp {[\\/\x00-\x1f\x7f]} $value] || $value in {. ..}} {
        fail 400 "Invalid file name."
    }
    return $value
}

# Validate visibility before storing any metadata.
proc ::ttrek::web::files::file_visibility {value {group {}} {store {}}} {
    if {[dict getdef $store -private-only false] && $value ne "private"} {fail 403 "Only private files are allowed."}
    if {$value ni {public private group} || ($value eq "group") != ($group ne {}) ||
        ($group ne {} && ![regexp {^[a-z][a-z0-9_-]{0,63}$} $group])} {fail 400 "Invalid file visibility or group name."}
    return $value
}

proc ::ttrek::web::files::accept {store owner name mime bytes {visibility private} {group {}}} {
    set rows [upload_rows $store $owner $name $mime $bytes $visibility $group]
    foreach row $rows {
        set destination $store
        if {[dict get $row visibility] eq "group"} {set destination [group_store $store]}
        if {[dict get $row callback_state] eq "pending"} {notify_batch $destination [list $row]}
    }
    return [record $destination [dict get $row id]]
}

# A group upload creates one personal library entry and a scoped reference
# to the same bytes. Commit both before either becomes selectable.
proc ::ttrek::web::files::upload_rows {store owner name mime bytes visibility group} {
    file_visibility $visibility $group $store
    if {$group eq {}} {return [list [store_original $store $owner $name $mime $bytes $visibility]]}
    db_transaction [dict get $store -connection] {
        set personal [store_original $store $owner $name $mime $bytes private]
        set shared [share_row [group_store $store] $personal group $group]
    }
    return [list $personal $shared]
}

proc ::ttrek::web::files::share_row {destination row visibility group} {
    persist_original $destination [dict get $row owner] [dict get $row filename] [dict get $row mime] \
        [dict get $row size] [dict get $row sha256] $visibility {} $group
}

# Both the UI and directory imports validate the same name, bytes and detected type.
proc ::ttrek::web::files::validate_original {store name mime bytes} {
    filename $name
    set size [string length $bytes]
    if {$size < 1 || $size > [dict get $store -max-bytes]} {fail 413 "File exceeds the configured size or is empty."}
    set detected [extension_mime [dict get $store -upload-extensions] $name]
    if {$detected ne {}} {
        set mime $detected
    } elseif {$mime in [dict values [dict get $store -upload-extensions]]} {
        fail 415 "Unsupported text file extension."
    }
    inspect $store $mime $bytes
    return $mime
}

# Persist a validated original and its recoverable metadata before delivering callbacks.
proc ::ttrek::web::files::store_original {store owner name mime bytes {visibility private} {createdVar {}}} {
    if {$owner eq {} || [string length $owner] > 128} {fail 403 "An owner is required."}
    if {$createdVar ne {}} {upvar 1 $createdVar created}
    set mime [validate_original $store $name $mime $bytes]
    persist_original $store $owner $name $mime [string length $bytes] [::thashlib::sha256 -hex $bytes] $visibility $bytes {} created
}

# Both uploads and library selections can reference the same validated bytes.
proc ::ttrek::web::files::persist_original {store owner name mime size digest visibility bytes {group {}} {createdVar {}}} {
    if {$createdVar ne {}} {upvar 1 $createdVar created}
    set created 0
    # A scope has one backing store. Check its binding before staging even
    # when the incoming bytes have never been seen in this library.
    set library [where $store [db_select web_files -columns {sha256 object_key retired_key}] state ready]
    set current [lindex [rows $store [db_limit $library 1]] 0]
    if {$current ne {}} {check_blob $store $current}
    set id file_[::ksuid::generate_ksuid]
    set key [object_key $store originals blob_[::ksuid::generate_ksuid]]
    set row [dict create scope [dict get $store -scope] id $id owner $owner filename $name mime $mime size $size object_key $key group_name $group visibility [file_visibility $visibility $group $store] \
        state staging callback_state none callback_at [clock seconds] serial 0]
    set db [dict get $store -connection]
    db_execute $db [db_values [db_insert web_files] $row]
    set blob [dict create storage_id [dict get $store -storage-id] sha256 $digest]
    set pending [expr {([dict get $store -on-upload] ne {} || [dict get $store -on-upload-batch] ne {}) ? "pending" : "done"}]
    db_transaction $db {
        lock_file $store $id state staging
        # The counter serializes uploads and removal across all owners and mounts
        # sharing these bytes. Only the first writer creates the physical object.
        set count [db_increment $db web_file_blobs $blob refs -initial [dict create object_key $key]]
        if {$count == 1} {
            if {$bytes eq {}} {fail 409 "The original file is unavailable."}
            if {[namespace which ::ttrek::web::adapters::after_request] ne {}} {
                ::ttrek::web::adapters::after_request [list ::ttrek::web::files::cleanup_rollback [dict getdef $store -committed-store $store] $id $key]
            }
            object $store put $key $bytes $mime
        } else {
            set identity [list state ready owner $owner sha256 $digest visibility $visibility group_name $group mime $mime]
            # Two files can have identical contents but distinct names in
            # a single prompt. Only the logical reference needs the filename.
            if {$mime in [dict values [dict get $store -upload-extensions]]} {lappend identity filename $name}
            set existing [rows $store [db_limit [where $store [db_select web_files] {*}$identity] 1]]
            if {[llength $existing]} {
                check_blob $store [lindex $existing 0]
                db_execute $db [blob_query $blob [db_values [db_update web_file_blobs] [dict create refs [expr {$count-1}]]]]
                db_execute $db [where $store [db_delete web_files] id $id]
                return [lindex $existing 0]
            }
            set key [dict get [lindex [rows $store [blob_query $blob [db_select web_file_blobs]]] 0] object_key]
        }
        set changes [dict create state ready callback_state $pending object_key $key sha256 $digest]
        db_execute $db [where $store [db_values [db_update web_files] $changes] id $id]
    }
    set created 1
    return [dict merge $row $changes]
}

proc ::ttrek::web::files::blob_query {blob query} {
    dict for {column value} $blob {set query [db_where $query [db_eq [db_col $column] [db_value $value]]]}
    return $query
}

# A ready file belongs to exactly one configured store. Never infer that
# store from a physical key or use the digest alone to find a replacement.
proc ::ttrek::web::files::check_blob {store row} {
    set digest [dict getdef $row sha256 {}]
    set key [dict get $row object_key]
    set blob [dict create storage_id [dict get $store -storage-id] sha256 $digest object_key $key]
    if {$key eq {} || [dict exists $row retired_key] || ![regexp {^[a-f0-9]{64}$} $digest] ||
        [dict getdef [lindex [rows $store [blob_query $blob [db_select web_file_blobs -columns refs]]] 0] refs 0] < 1} {
        fail 500 "File metadata does not match the configured storage ID."
    }
}

# Keep the original selection private when an editor needs a public attachment (or vice versa).
proc ::ttrek::web::files::select_owned {store owner id visibility {group {}}} {
    file_visibility $visibility $group $store
    set destination $store
    if {$group ne {}} {
        set destination [group_store $store]
        try {return [record $destination $id owner $owner group_name $group]} trap {WEB FILES 404} {} {}
    }
    set db [dict get $store -connection]
    db_transaction $db {
        lock_file $store $id owner $owner group_name {} state ready
        set row [lookup $store $owner $id]
        if {[dict get $row visibility] eq $visibility} {return $row}
        set selected [share_row $destination $row $visibility $group]
    }
    if {[dict get $selected callback_state] eq "pending"} {notify_batch $destination [list $selected]}
    return $selected
}

# Remove an original whose owning request rolled back its metadata.
proc ::ttrek::web::files::cleanup_rollback {store id key} {
    if {![llength [rows $store [where $store [db_select web_files -columns {id}] id $id]]] &&
        ![llength [rows $store [blob_query [dict create storage_id [dict get $store -storage-id] object_key $key] [db_select web_file_blobs]]]]} {
        object $store delete $key
    }
}

# Deliver one application callback for the committed files in this upload.
proc ::ttrek::web::files::notify_batch {store candidates} {
    set ready {}
    foreach row $candidates {
        set pending [where $store [db_select web_files] id [dict get $row id] state ready callback_state pending]
        lappend ready {*}[rows $store $pending]
    }
    if {![llength $ready]} {return 0}
    set callback [dict get $store -on-upload-batch]
    if {$callback eq {}} {
        set count 0
        foreach row $ready {incr count [notify_upload $store $row]}
        return $count
    }
    set failed [catch {{*}$callback $store $ready}]
    set changes [expr {$failed ? [dict create callback_at [expr {[clock seconds]+30}]] : {callback_state done}}]
    foreach row $ready {
        set q [where $store [db_values [db_update web_files] $changes] id [dict get $row id] callback_state pending]
        db_execute [dict get $store -connection] $q
    }
    expr {$failed ? 0 : [llength $ready]}
}

# Deliver a durable notification after the original is ready, retrying failed callbacks later.
proc ::ttrek::web::files::notify_upload {store row} {
    set callback [dict get $store -on-upload]
    if {$callback eq {}} {return 0}
    set db [dict get $store -connection]
    set id [dict get $row id]
    if {[catch {{*}$callback $store $row}]} {
        # Move failed callbacks behind other eligible records; the periodic drain will retry.
        set changes [dict create callback_at [expr {[clock seconds] + 30}]]
        db_execute $db [where $store [db_values [db_update web_files] $changes] id $id callback_state pending]
        return 0
    }
    db_execute $db [where $store [db_values [db_update web_files] {callback_state done}] id $id callback_state pending]
    return 1
}

# Retry a bounded page of unacknowledged application callbacks.
proc ::ttrek::web::files::retry_callbacks {store {limit 50}} {
    if {![string is integer -strict $limit] || $limit < 1 || $limit > 1000} {error "Invalid callback batch size"}
    set groupCount 0
    if {![dict exists $store -group-library]} {
        set groupCount [retry_callbacks [group_store $store] $limit]
    }
    recover $store $limit
    set q [where $store [db_select web_files] state ready callback_state pending]
    set q [db_where $q [db_le [db_col callback_at] [db_value [clock seconds]]]]
    set count 0
    foreach row [rows $store [db_limit [db_order_by $q -expr {callback_at ASC, id ASC}] $limit]] {
        incr count [notify_batch $store [list $row]]
    }
    return [expr {$count + $groupCount}]
}

# Take a transactional row lock shared by attachment, variant and deletion operations.
proc ::ttrek::web::files::lock_file {store id args} {
    set q [db_values [db_update web_files] [dict create serial [db_add [db_col serial] [db_value 1]]] -expressions]
    if {[dict get [db_execute [dict get $store -connection] [where $store $q id $id {*}$args]] rowcount] != 1} {
        fail 404 "File not found."
    }
}

# Link a file owned by this user to a host-authorized target, idempotently.
proc ::ttrek::web::files::attach {store owner id target {group {}}} {
    if {$target eq {} || [string length $target] > 512} {fail 400 "Invalid attachment target."}
    set db [dict get $store -connection]
    db_transaction $db {
        lock_file $store $id owner $owner group_name $group state ready
        set existing [where $store [db_select web_file_attachments] id $id target $target]
        if {![llength [rows $store $existing]]} {
            db_execute $db [db_values [db_insert web_file_attachments] [dict create scope [dict get $store -scope] id $id target $target]]
        }
    }
    return $id
}

proc ::ttrek::web::files::attached {store id} {
    set query [where $store [db_select web_file_attachments -columns {id}] id $id]
    expr {[llength [rows $store [db_limit $query 1]]] != 0}
}

# List the references to a file so the host can verify publication on reads.
proc ::ttrek::web::files::targets {store id} {
    set q [where $store [db_select web_file_attachments -columns {target}] id $id]
    lmap row [rows $store [db_order_by $q -expr {target ASC}]] {dict get $row target}
}

# List ready file metadata linked to one host-authorized target.
proc ::ttrek::web::files::attachments {store target {owner {}} {group {}}} {
    set q [db_join [db_select [db_table web_files -as f] -expr {f.*}] [db_table web_file_attachments -as a] \
        -expr {f.scope=a.scope AND f.id=a.id}]
    set q [db_where $q [db_and [db_eq [db_col scope -table f] [db_value [dict get $store -scope]]] \
        [db_eq [db_col target -table a] [db_value $target]] [db_eq [db_col state -table f] [db_value ready]]]]
    set q [db_where $q [db_eq [db_col group_name -table f] [db_value $group]]]
    if {$owner ne {}} {set q [db_where $q [db_eq [db_col owner -table f] [db_value $owner]]]}
    rows $store [db_order_by $q -expr {f.id ASC}]
}

# Remove one relationship after the host authorizes the target edit.
proc ::ttrek::web::files::detach {store id target} {
    db_execute [dict get $store -connection] [where $store [db_delete web_file_attachments] id $id target $target]
    return
}

# Return raw bytes, a verified MIME type and the original display name after caller authorization.
proc ::ttrek::web::files::content {store id {width {}}} {
    set row [record $store $id]
    lassign [content_object $store $row $width] key mime
    dict create bytes [object $store get $key] mime $mime filename [dict get $row filename]
}

proc ::ttrek::web::files::content_object {store row width} {
    set id [dict get $row id]
    set key [dict get $row object_key]
    set mime [dict get $row mime]
    if {$width ne {}} {
        set v [lindex [rows $store [where $store [db_select web_file_variants] id $id width $width state ready]] 0]
        if {$v eq {}} {fail 404 "Variant not available."}
        set key [dict get $v object_key]
        set mime image/webp
    }
    list $key $mime
}

# Delete all durable object keys; repeating a DELETE is safe after a provider timeout.
proc ::ttrek::web::files::delete_objects {store row} {
    set id [dict get $row id]
    if {[dict exists $row sha256] && [dict get $row object_key] ne {}} {check_blob $store $row}
    foreach variant [rows $store [where $store [db_select web_file_variants] id $id]] {
        object $store delete [dict get $variant object_key]
    }
    if {[dict exists $row retired_key]} {object $store delete [dict get $row retired_key]}
    if {![dict exists $row sha256]} {
        # Only an interrupted staging write can lack a digest.
        object $store delete [dict get $row object_key]
        return
    }
    set db [dict get $store -connection]
    db_transaction $db {
        # Clear this reference exactly once. A draining tombstone may still
        # need another sweep for late variant writes after its original is gone.
        set clear [db_values [db_update web_files] [dict create object_key {}]]
        set key [dict get $row object_key]
        if {$key eq {}} {return}
        set cleared [db_execute $db [where $store $clear id $id object_key $key]]
        if {![dict get $cleared rowcount]} {return}
        set blob [dict create storage_id [dict get $store -storage-id] sha256 [dict get $row sha256] object_key $key]
        set subtract [db_values [db_update web_file_blobs] [dict create refs [db_sub [db_col refs] [db_value 1]]] -expressions]
        set subtract [db_where $subtract [db_gt [db_col refs] [db_value 0]]]
        if {[dict get [db_execute $db [blob_query $blob $subtract]] rowcount] != 1} {
            fail 500 "File metadata does not match the configured storage ID."
        }
        set last [db_execute $db [blob_query [dict merge $blob {refs 0}] [db_delete web_file_blobs]]]
        if {[dict get $last rowcount] == 1} {
            set retire [db_values [db_update web_files] [dict create retired_key $key]]
            db_execute $db [where $store $retire id $id]
        } else {return}
    }
    # A new upload can now allocate its own physical key even if this DELETE
    # times out. The tombstone remembers the retired key until cleanup succeeds.
    object $store delete $key
}

# Drop metadata only when the corresponding tombstone is still present.
proc ::ttrek::web::files::forget {store id state} {
    set db [dict get $store -connection]
    db_transaction $db {
        db_execute $db [where $store [db_delete web_file_variants] id $id]
        db_execute $db [where $store [db_delete web_files] id $id state $state]
    }
}

# Hide an unattached file immediately and remove its original and renditions.
proc ::ttrek::web::files::remove {store owner id {group {}}} {
    if {$group ne {}} {set store [group_store $store]}
    set db [dict get $store -connection]
    db_transaction $db {
        lock_file $store $id owner $owner group_name $group
        set row [lindex [rows $store [where $store [db_select web_files] id $id owner $owner]] 0]
        if {[attached $store $id]} {fail 409 "Detach this file before deleting it."}
        set state [dict get $row state]
        if {$state eq "ready"} {check_blob $store $row}
        if {$state ni {deleting draining}} {
            set jobs [db_limit [where $store [db_select web_file_variants -columns {width}] id $id] 1]
            # A worker may finish a PUT after the first DELETE, even if a duplicate job already marked its width ready.
            set state [expr {$state eq "staging" || [llength [rows $store $jobs]] ? "draining" : "deleting"}]
            set changes [dict create state $state callback_at [clock seconds]]
            db_execute $db [where $store [db_values [db_update web_files] $changes] id $id]
        }
    }
    set finish [list ::ttrek::web::files::finish_removal [dict getdef $store -committed-store $store] $id]
    if {[namespace which ::ttrek::web::adapters::after_request] eq {} ||
        ![::ttrek::web::adapters::after_request $finish]} {{*}$finish}
}

proc ::ttrek::web::files::finish_removal {store id} {
    set row [lindex [rows $store [where $store [db_select web_files] id $id]] 0]
    set state [dict getdef $row state {}]
    if {$state ni {deleting draining}} {return}
    delete_objects $store $row
    if {$state eq "deleting"} {forget $store $id deleting}
}

# Reclaim stalled uploads and sweep retained keys after in-flight Lambda writes expire.
proc ::ttrek::web::files::recover {store {limit 50} {grace 3600}} {
    if {![string is integer -strict $limit] || $limit < 1 || $limit > 1000 ||
        ![string is integer -strict $grace] || $grace < 0} {error "Invalid recovery bounds"}
    set db [dict get $store -connection]
    set now [clock seconds]
    set due [db_le [db_col callback_at] [db_value $now]]
    set expired [db_le [db_col callback_at] [db_value [expr {$now - $grace}]]]
    set eligible [db_or [db_and [db_eq [db_col state] [db_value deleting]] $due] [db_and \
        [db_in [db_col state] [list [db_value staging] [db_value draining]]] $expired]]
    set q [db_where [where $store [db_select web_files]] $eligible]
    set processed 0
    foreach row [rows $store [db_limit [db_order_by $q -expr {callback_at ASC, id ASC}] $limit]] {
        set id [dict get $row id]
        set state [dict get $row state]
        if {$state eq "staging"} {
            set mark [where $store [db_values [db_update web_files] [dict create state draining callback_at $now]] id $id state staging]
            if {[dict get [db_execute $db $mark] rowcount] != 1} continue
            set state draining
            set final false
        } else {set final true}
        try {
            delete_objects $store $row
            if {$final} {forget $store $id $state}
            incr processed
        } on error {} {
            # Move the failed write behind other due work and preserve the keys for a future attempt.
            set retryAt [expr {$now+30-($state eq "draining" && $final ? $grace : 0)}]
            set delay [db_values [db_update web_files] [dict create callback_at $retryAt]]
            db_execute $db [where $store $delay id $id state $state]
        }
    }
    return $processed
}
