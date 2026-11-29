# Read a fixed-width unsigned integer from a binary image header.
proc ::ttrek::web::files::unsigned {bytes offset count {little false}} {
    if {$offset + $count > [string length $bytes]} {fail 415 "Incomplete image header."}
    binary scan $bytes @${offset}cu$count octets
    if {$little} {set octets [lreverse $octets]}
    set result 0
    foreach byte $octets {set result [expr {($result << 8) | $byte}]}
    return $result
}

# Locate the JPEG frame dimensions before allocating a native image.
proc ::ttrek::web::files::jpeg_size {bytes} {
    if {[string range $bytes 0 1] ne [binary decode hex ffd8]} {fail 415 "Invalid JPEG."}
    set offset 2
    set end [string length $bytes]
    while {$offset < $end} {
        if {[unsigned $bytes $offset 1] != 255} break
        while {$offset < $end && [unsigned $bytes $offset 1] == 255} {incr offset}
        set marker [unsigned $bytes $offset 1]
        incr offset
        if {$marker in {217 218}} break
        if {$marker == 1 || ($marker >= 208 && $marker <= 215)} continue
        set size [unsigned $bytes $offset 2]
        if {$size < 2 || $offset + $size > $end} break
        if {$marker in {192 193 194 195 197 198 199 201 202 203 205 206 207}} {
            if {$size < 8} break
            return [list [unsigned $bytes [expr {$offset+5}] 2] [unsigned $bytes [expr {$offset+3}] 2]]
        }
        incr offset $size
    }
    fail 415 "Invalid JPEG frame."
}

# Check the actual VP8 frame dimensions as well as the optional WebP canvas.
proc ::ttrek::web::files::webp_size {store bytes} {
    if {[string range $bytes 0 3] ne "RIFF" || [string range $bytes 8 11] ne "WEBP"} {fail 415 "Invalid WebP."}
    set offset 12
    set end [string length $bytes]
    while {$offset+8 <= $end} {
        set tag [string range $bytes $offset [expr {$offset+3}]]
        set size [unsigned $bytes [expr {$offset+4}] 4 true]
        incr offset 8
        if {$offset+$size > $end} break
        switch -- $tag {
            VP8X {
                if {$size != 10} break
                set width [expr {1+[unsigned $bytes [expr {$offset+4}] 3 true]}]
                set height [expr {1+[unsigned $bytes [expr {$offset+7}] 3 true]}]
                check_size $store $width $height
            }
            ANIM - ANMF {fail 415 "Animated WebP is unsupported."}
            VP8L {
                if {$size < 5 || [unsigned $bytes $offset 1] != 47} break
                set packed [unsigned $bytes [expr {$offset+1}] 4 true]
                return [list [expr {1+($packed & 16383)}] [expr {1+(($packed >> 14) & 16383)}]]
            }
            {VP8 } {
                if {$size < 10 || [unsigned $bytes [expr {$offset+3}] 3] != 0x9d012a} break
                return [list [expr {[unsigned $bytes [expr {$offset+6}] 2 true] & 16383}] \
                    [expr {[unsigned $bytes [expr {$offset+8}] 2 true] & 16383}]]
            }
        }
        incr offset [expr {$size+($size % 2)}]
    }
    fail 415 "Invalid WebP frame."
}

# Validate canvas and first frame sizes in a GIF before GD decodes the image.
proc ::ttrek::web::files::gif_size {store bytes} {
    if {[string range $bytes 0 5] ni {GIF87a GIF89a}} {fail 415 "Invalid GIF."}
    check_size $store [unsigned $bytes 6 2 true] [unsigned $bytes 8 2 true]
    set palette [unsigned $bytes 10 1]
    set offset [expr {13 + (($palette & 128) ? 3 * (2 << ($palette & 7)) : 0)}]
    set end [string length $bytes]
    while {$offset < $end} {
        set marker [unsigned $bytes $offset 1]
        if {$marker == 44} {return [list [unsigned $bytes [expr {$offset+5}] 2 true] [unsigned $bytes [expr {$offset+7}] 2 true]]}
        if {$marker != 33} break
        incr offset 2
        while {1} {
            set size [unsigned $bytes $offset 1]
            incr offset [expr {$size+1}]
            if {$size == 0} break
        }
    }
    fail 415 "Invalid GIF frame."
}

# Reject oversized image dimensions before handing the buffer to libgd.
proc ::ttrek::web::files::check_size {store width height} {
    if {$width < 1 || $height < 1 || $width * $height > [dict get $store -max-pixels]} {
        fail 413 "Image dimensions exceed the library limit."
    }
}

# Identify the four raster image formats supported for inline display and native resizing.
proc ::ttrek::web::files::resizable {mime} {
    expr {$mime in {image/png image/jpeg image/webp image/gif}}
}

# Verify the declared format and dimensions using the original buffer.
proc ::ttrek::web::files::inspect {store mime bytes} {
    if {$mime ni [dict get $store -allowed-types]} {fail 415 "File type is disabled for this library."}
    switch -- $mime {
        application/pdf {
            if {[string range $bytes 0 4] ne "%PDF-"} {fail 415 "Invalid PDF."}
            return
        }
        image/jpeg {set size [jpeg_size $bytes]}
        image/webp {set size [webp_size $store $bytes]}
        image/gif {set size [gif_size $store $bytes]}
        image/png {
            if {[string range $bytes 0 7] ne [binary decode hex 89504e470d0a1a0a] ||
                [unsigned $bytes 8 4] != 13 || [string range $bytes 12 15] ne "IHDR"} {fail 415 "Invalid PNG."}
            set size [list [unsigned $bytes 16 4] [unsigned $bytes 20 4]]
        }
        default {
            set validator [dict get $store -mime-validators $mime]
            if {![{*}$validator $bytes]} {fail 415 "File content does not match its type."}
            return
        }
    }
    check_size $store {*}$size
    return $size
}

# List published metadata for the currently available WebP variants.
proc ::ttrek::web::files::variants {store id} {
    rows $store [db_order_by [where $store [db_select web_file_variants] id $id state ready] -expr {width ASC}]
}

# Reserve one variant under the file lock, release the transaction, then upload its bytes.
proc ::ttrek::web::files::save_variant {store id width actualWidth actualHeight bytes} {
    set db [dict get $store -connection]
    set key [object_key $store variants $id $width.webp]
    set fields [dict create scope [dict get $store -scope] id $id width $width actual_width $actualWidth \
        actual_height $actualHeight size [string length $bytes] object_key $key state writing]
    db_transaction $db {
        lock_file $store $id state ready
        set prior [lindex [rows $store [where $store [db_select web_file_variants] id $id width $width]] 0]
        if {$prior eq {}} {
            db_execute $db [db_values [db_insert web_file_variants] $fields]
        } elseif {[dict get $prior state] eq "ready"} {return}
    }
    object $store put $key $bytes image/webp
    try {
        db_transaction $db {
            lock_file $store $id state ready
            db_execute $db [where $store [db_values [db_update web_file_variants] {state ready}] id $id width $width]
        }
    } trap {WEB FILES 404} {message options} {
        # Deletion can race the upload after the reservation commits.
        object $store delete $key
        return -options $options $message
    }
}

# Decode the durable original in memory and create any missing requested WebP widths.
proc ::ttrek::web::files::resize {store id widths} {
    set row [record $store $id]
    set mime [dict get $row mime]
    if {![resizable $mime]} {return {}}
    set pending {}
    set existing [lmap v [variants $store $id] {dict get $v width}]
    foreach width $widths {
        if {![regexp {^[1-9][0-9]{0,4}$} $width] || $width > 16384} {error "Invalid variant width"}
        if {$width ni $existing && $width ni $pending} {lappend pending $width}
    }
    if {[llength $pending]} {
        package require tclgd 1.4.0
        set bytes [object $store get [dict get $row object_key]]
        inspect $store $mime $bytes
        set format [lindex [split $mime /] 1]
        set source [GD create_from_${format}_data #auto $bytes]
        try {
            set sw [$source width]
            set sh [$source height]
            check_size $store $sw $sh
            foreach width $pending {
                set w [expr {min($width,$sw)}]
                set h [expr {max(1,round(double($sh)*$w/$sw))}]
                set dest [GD create_truecolor #auto $w $h]
                try {
                    $dest alpha_blending 0
                    $dest save_alpha 1
                    $dest copy_resampled $source 0 0 0 0 $w $h $sw $sh
                    save_variant $store $id $width $w $h [$dest webp_data 82]
                } finally {rename $dest {}}
            }
        } finally {rename $source {}}
    }
    return [variants $store $id]
}

# Bind a committed upload to the file command used by its resize worker.
proc ::ttrek::web::files::upload_binding {store id} {
    set owner [dict get [record $store $id] owner]
    return [list ::ttrek::web::files::safe_interp_files {} $owner [dict create upload [list ::ttrek::web::files::resize_upload $store $id]]]
}

proc ::ttrek::web::files::resize_upload {store expected operation owner args} {
    lassign $args id widths
    if {$operation ne "resize_images" || $id ne $expected} {throw {TTREK DATA 403} "Operation outside this upload."}
    lookup $store $owner $id
    resize $store $id $widths
}
