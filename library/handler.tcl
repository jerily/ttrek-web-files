namespace eval ::ttrek::web::files {}

# Validate safe command arguments and delegate only to a host-bound file instance.
proc ::ttrek::web::files::safe_interp_files {prefix owner instances operation instance args} {
    if {$owner eq {}} {return -code error -errorcode {TTREK DATA 403} "Sign in to access files."}
    if {![dict exists $instances $instance]} {return -code error -errorcode {TTREK DATA 404} "Unknown file library."}
    if {$operation eq "get" && [llength $args] == 1 && [regexp {^file_[A-Za-z0-9]{27}$} [lindex $args 0]]} {
        return [{*}[dict get $instances $instance] get $owner {*}$args]
    }
    if {$operation eq "list" && [llength $args] <= 2} {
        lassign $args mime before
        if {[string length $mime] <= 180 && ($before eq {} || [regexp {^file_[A-Za-z0-9]{27}$} $before])} {
            return [{*}[dict get $instances $instance] list $owner $mime $before]
        }
    }
    return -code error -errorcode {TTREK DATA 422} "Expected files list or get with valid arguments."
}
package provide ttrek-web-files::handler 1.0
