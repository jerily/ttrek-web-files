namespace eval ::ttrek::web::files {}

# Validate safe command arguments and delegate only to a host-bound file instance.
proc ::ttrek::web::files::safe_interp_files {prefix owner instances operation instance args} {
    if {$owner eq {}} {return -code error -errorcode {TTREK DATA 403} "Sign in to access files."}
    if {![dict exists $instances $instance]} {return -code error -errorcode {TTREK DATA 404} "Unknown file library."}
    if {$operation eq "put" && [llength $args] == 1} {
        set items [lindex $args 0]
        if {[llength $items] < 1 || [llength $items] > 16} {
            return -code error -errorcode {TTREK DATA 422} "Expected one to sixteen files."
        }
        set size 0
        foreach item $items {
            if {![catch {dict get $item bytes} bytes] && [incr size [string length $bytes]] > 8388608} {
                return -code error -errorcode {TTREK DATA 413} "Upload batch exceeds 8 MiB."
            }
        }
        return [{*}[dict get $instances $instance] put $owner $items]
    }
    if {$operation eq "get" && [llength $args] == 1 && [regexp {^file_[A-Za-z0-9]{27}$} [lindex $args 0]]} {
        return [{*}[dict get $instances $instance] get $owner {*}$args]
    }
    if {$operation eq "list" && [llength $args] <= 2} {
        lassign $args mime before
        if {[string length $mime] <= 180 && ($before eq {} || [regexp {^file_[A-Za-z0-9]{27}$} $before])} {
            return [{*}[dict get $instances $instance] list $owner $mime $before]
        }
    }
    return -code error -errorcode {TTREK DATA 422} "Expected files list, get or put with valid arguments."
}
# Return representative upload results during a signed-in generator route check.
proc ::ttrek::web::files::safe_interp_files_sample {prefix writable operation owner args} {
    if {$operation ne "put"} {return {}}
    if {!$writable} {return -code error -errorcode {TTREK DATA 403} "A writable member route is required."}
    set results {}
    set n 0
    foreach item [lindex $args 0] {
        if {[catch {dict keys $item} keys] || [lsort $keys] ne {bytes filename mime}} {
            lappend results {ok 0 status 422 error {Expected filename, mime and bytes.}}
            continue
        }
        set id [format "file_%027d" [incr n]]
        lappend results [dict create ok 1 id $id filename [dict get $item filename] mime [dict get $item mime] \
            size [string length [dict get $item bytes]] url $prefix/read/$id]
    }
    return $results
}

package provide ttrek-web-files::handler 1.0
