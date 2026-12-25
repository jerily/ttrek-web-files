# Choose the object backend once for this library.
proc ::ttrek::web::files::storage {store} {
    set enabled [dict get $store -aws-enabled]
    if {$enabled ni {true false}} {error "Expected true or false for -aws-enabled"}
    if {[dict get $store -storage] ne {}} {return [dict get $store -storage]}
    if {!$enabled} {
        return [list ::ttrek::web::files::disk [file normalize [file join [dict get $store -data-directory] s3_files]]]
    }
    return [list ::ttrek::web::files::remote [dict get $store -s3-options]]
}

# Open an S3 client only for the lifetime of a remote operation.
proc ::ttrek::web::files::remote {options operation bucket key args} {
    package require pure-tcl-aws-s3
    set client [::aws::s3::create $options]
    try {s3 $client $operation $bucket $key {*}$args} finally {$client destroy}
}

# Store binary objects under trusted bucket and key components using atomic replacement.
proc ::ttrek::web::files::disk {root operation bucket key args} {
    set path $root
    foreach component [list $bucket {*}[split $key /]] {
        if {![regexp {^[A-Za-z0-9_-][A-Za-z0-9._-]*$} $component]} {error "Invalid object key"}
        set path [file join $path $component]
        if {![catch {file type $path} type] && $type eq "link"} {error "Invalid object path"}
    }
    switch -- $operation {
        get {
            set channel [open $path rb]
            try {read $channel} finally {close $channel}
        }
        delete {file delete -- $path}
        put {
            file mkdir [file dirname $path]
            set channel [file tempfile temp [file join [file dirname $path] upload-XXXXXX]]
            try {
                try {
                    chan configure $channel -translation binary
                    puts -nonewline $channel [lindex $args 0]
                } finally {close $channel}
                file rename -force -- $temp $path
            } finally {file delete -- $temp}
        }
        default {error "Unknown object operation"}
    }
}
