namespace eval ::ttrek::web::files {}

# Use the mounted browser path for originals and requested widths.
proc ::ttrek::web::files::read_url {prefix id {width {}}} {
    set url "$prefix/read/$id"
    if {$width ne {}} {append url / $width}
    return $url
}

# Validate safe command arguments and delegate only to a host-bound file instance.
proc ::ttrek::web::files::safe_interp_files {prefix owner instances operation instance args} {
    if {$owner eq {} && $operation ni {get_image_url list-attachments has_permission}} {return -code error -errorcode {TTREK DATA 403} "Sign in to access files."}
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
    if {$operation eq "has_permission"} {
        lassign $args action id
        if {[llength $args] != 2 || $action ne "read" || ![regexp {^file_[A-Za-z0-9]{27}$} $id]} {
            throw {TTREK DATA 422} "Expected files has_permission instance read file_id."
        }
        return [{*}[dict get $instances $instance] has_permission $owner $id]
    }
    # A trailing group name binds the operation to the destination group.
    set groupArgs {}
    set arities {get 1 list 2 list-attachments 1 attach 2 detach 2 resize_images 2}
    if {[dict exists $arities $operation] && [llength $args] == [dict get $arities $operation] + 1} {
        set group [lindex $args end]
        if {![regexp {^[a-z][a-z0-9_-]{0,63}$} $group]} {
            throw {TTREK DATA 422} "Invalid group name."
        }
        set groupArgs [list $group]
        set args [lrange $args 0 end-1]
    }
    if {$operation eq "get" && [llength $args] == 1 && [regexp {^file_[A-Za-z0-9]{27}$} [lindex $args 0]]} {
        return [{*}[dict get $instances $instance] get $owner {*}$args {*}$groupArgs]
    }
    if {$operation eq "list-attachments" && [llength $args] == 1 && [lindex $args 0] ne {} && [string length [lindex $args 0]] <= 512} {
        return [{*}[dict get $instances $instance] $operation $owner {*}$args {*}$groupArgs]
    }
    if {$operation in {attach detach} && [llength $args] == 2} {
        lassign $args id target
        if {![regexp {^file_[A-Za-z0-9]{27}$} $id] || $target eq {} || [string length $target] > 512} {
            return -code error -errorcode {TTREK DATA 422} "Expected a file ID and a target of 1 to 512 characters."
        }
        return [{*}[dict get $instances $instance] $operation $owner $id $target {*}$groupArgs]
    }
    if {$operation in {resize_images get_image_url} && [llength $args] == 2} {
        lassign $args id value
        set widths $value
        if {$operation eq "get_image_url"} {set widths [list $value]}
        if {![regexp {^file_[A-Za-z0-9]{27}$} $id] || [catch {llength $widths} count] || $count < 1 || $count > 8} {
            return -code error -errorcode {TTREK DATA 422} "Expected a file ID and one to eight image widths."
        }
        foreach width $widths {
            if {![regexp {^[1-9][0-9]{0,4}$} $width] || $width > 16384} {
                return -code error -errorcode {TTREK DATA 422} "Expected an integer image width from 1 to 16384."
            }
        }
        return [{*}[dict get $instances $instance] $operation $owner $id $value {*}$groupArgs]
    }
    if {$operation eq "list" && [llength $args] <= 2} {
        lassign $args mime before
        if {[string length $mime] <= 180 && ($before eq {} || [regexp {^file_[A-Za-z0-9]{27}$} $before])} {
            return [{*}[dict get $instances $instance] list $owner $mime $before {*}$groupArgs]
        }
    }
    return -code error -errorcode {TTREK DATA 422} "Expected files has_permission, list, get, put, list-attachments, attach, detach, resize_images or get_image_url with valid arguments."
}
# Return representative upload results during a signed-in generator route check.
proc ::ttrek::web::files::safe_interp_files_sample {prefix writable operation owner args} {
    if {$operation eq "get_image_url"} {
        lassign $args id width
        return [read_url $prefix $id $width]
    }
    if {$operation eq "has_permission"} {return false}
    if {$operation eq "list-attachments" && $owner eq {}} {throw {TTREK DATA 403} "Sign in to list your attachments."}
    if {$operation ni {put attach detach resize_images}} {return {}}
    if {!$writable} {return -code error -errorcode {TTREK DATA 403} "A writable member route is required."}
    if {$operation eq "attach"} {return [lindex $args 0]}
    if {$operation ne "put"} {return {}}
    set results {}
    set n 0
    foreach item [lindex $args 0] {
        if {[catch {dict keys $item} keys] || [lsort $keys] ni {{bytes filename mime} {bytes filename group_name mime}}} {
            lappend results {ok 0 status 422 error {Expected filename, mime and bytes.}}
            continue
        }
        set id [format "file_%027d" [incr n]]
        lappend results [dict create ok 1 id $id filename [dict get $item filename] mime [dict get $item mime] \
            size [string length [dict get $item bytes]] url $prefix/read/$id]
    }
    return $results
}

package provide ttrek-web-files::handler 1.2
