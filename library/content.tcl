# A disk source has no browser MIME label. The store can override the built-in
# mapping through -upload-extensions, exactly as it does for a browser upload.
proc ::ttrek::web::files::source_mime {name} {
    variable uploadTypes
    extension_mime $uploadTypes $name
}

# Resolve only a project-relative source. Check each component before descent,
# including the ones above the configured directory and links to missing paths.
proc ::ttrek::web::files::source_directory {root relative} {
    set parts [split [string trimright $relative /] /]
    if {![llength $parts]} {fail 400 "Expected a relative content directory."}
    foreach part $parts {
        if {$part in {{} . ..} || [file pathtype $part] ne "relative" || [regexp {[:\\]} $part]} {
            fail 400 "Invalid content directory: $relative"
        }
    }
    set path $root
    foreach part $parts {
        set path [file join $path $part]
        try {set type [file type $path]} trap {POSIX ENOENT} {} {return {}}
        if {$type ne "directory"} {fail 400 "Expected a regular directory: $relative"}
    }
    return $path
}

proc ::ttrek::web::files::source_paths {directory {relative {}}} {
    set paths {}
    foreach name [lsort -unique [glob -nocomplain -tails -directory $directory -- * .*]] {
        if {$name in {. ..}} continue
        set path [file join $directory $name]
        set source [file join $relative $name]
        switch -- [file type $path] {
            directory {lappend paths {*}[source_paths $path $source]}
            file {lappend paths $source}
            default {fail 400 "Expected a regular file or directory: $source"}
        }
    }
    return $paths
}

# Keep the current source names separate from personal file names. Two paths
# may point to a single deduplicated original. Hash exact UTF-8 bytes so that
# case-insensitive database collations do not merge distinct paths.
proc ::ttrek::web::files::source_hash {source} {
    ::thashlib::sha256 -hex [encoding convertto utf-8 $source]
}

proc ::ttrek::web::files::clear_sources {store} {
    db_execute [dict get $store -connection] [where $store [db_delete web_file_sources]]
}

# Validate one bounded binary buffer at a time. A validation pass has no
# owner, database, storage adapter or notification side effects.
proc ::ttrek::web::files::import_directory {store directory {owner {}}} {
    if {[file type $directory] ne "directory"} {fail 400 "Expected a regular content directory."}
    set counts {created 0 reused 0}
    set pending {}
    if {$owner ne {}} {clear_sources $store}
    set limit [dict get $store -max-bytes]
    foreach source [source_paths $directory] {
        try {
            set path [file join $directory $source]
            set name [file tail $source]
            if {[file size $path] > $limit} {fail 413 "File exceeds the configured size or is empty."}
            set channel [open $path rb]
            try {set bytes [read $channel [expr {$limit+1}]]} finally {close $channel}
            set mime [source_mime $name]
            if {$owner eq {}} {
                validate_original $store $name $mime $bytes
                continue
            }
            set row [store_original $store $owner $name $mime $bytes private created]
            set link [dict create scope [dict get $store -scope] id [dict get $row id] \
                source_path $source source_hash [source_hash $source]]
            db_execute [dict get $store -connection] [db_values [db_insert web_file_sources] $link]
            dict incr counts [expr {$created ? "created" : "reused"}]
            if {[dict get $row callback_state] eq "pending"} {
                dict set pending [dict get $row id] $row
            }
        } on error {message options} {
            return -options $options "$source: $message"
        }
    }
    # Recheck pending rows after the outermost transaction commits or rolls back.
    set rows [dict values $pending]
    for {set i 0} {$i < [llength $rows]} {incr i 16} {
        ::ttrek::web::adapters::after_request [list ::ttrek::web::files::notify_batch $store [lrange $rows $i [expr {$i+15}]]]
    }
    return $counts
}

proc ::ttrek::web::files::sync {store owner directory} {
    if {$owner eq {}} {fail 403 "An owner is required."}
    package require ttrek-web-adapters 0.2.0
    ::ttrek::web::adapters::with_request {
        db_transaction [dict get $store -connection] {
            import_directory $store $directory $owner
        }
    }
}

# Return a deferred import so the host can check revision and ownership under
# its writer lock. Use the same parent and scope as the HTTP library.
proc ::ttrek::web::files::provision {openStore getOwner app project provider} {
    set relative [dict getdef $app manifest mountSettings $provider content_dir {}]
    if {$relative eq {}} {return {}}
    set directory [source_directory [dict get $app root] $relative]
    set parent [dict getdef $app manifest fileParents $provider {}]
    return [list ::ttrek::web::files::import_owned $openStore $getOwner $project $provider $parent $directory]
}

proc ::ttrek::web::files::import_owned {openStore getOwner project provider parent directory} {
    set owner [{*}$getOwner $project]
    set store [{*}$openStore $project $provider $parent]
    if {$directory eq {} || $owner eq {}} {
        clear_sources $store
        if {$directory eq {}} {return {created 0 reused 0}}
        return {}
    }
    sync $store $owner $directory
}
