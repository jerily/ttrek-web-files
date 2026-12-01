# Read a package-owned UTF-8 resource.
proc ::ttrek::web::files::resource {dir name} {
    variable root
    set channel [open [file join $root $dir $name] r]
    try {chan configure $channel -encoding utf-8; read $channel} finally {close $channel}
}

# Compile static operations once per interpreter for use by every mounted instance.
proc ::ttrek::web::files::validators {} {
    variable operations
    variable root
    if {![info exists operations]} {
        package require topenapi
        set definitions [::ttrek::web::core::read_operations [file join $root schemas operations.json] {}]
        set compiled {}
        try {
            dict for {key schema} $definitions {dict set compiled $key [::topenapi::compile $schema]}
        } on error {message options} {
            foreach parser [dict values $compiled] {$parser destroy}
            return -options $options $message
        }
        set operations $compiled
    }
    return $operations
}

# Install native library routes and retain the account mount and publication callback.
proc ::ttrek::web::files::mount {router args} {
    package require ttrek-web-user 2.0.3
    set mount [::ttrek::web::core::options {-prefix /files -store {} -user {} -read-authorize {} -master-template {} -templates {} -layout-context {}} {*}$args]
    foreach key {-user -store} {if {[dict get $mount $key] eq {}} {error "$key is required"}}
    set prefix [::ttrek::web::core::normalize_prefix [dict get $mount -prefix] false]
    dict set mount -prefix $prefix
    set layout [dict get $mount -master-template]
    if {$layout eq {}} {set layout [resource templates page.jinja]}
    set templates [dict merge [dict get $mount -templates] [dict create page.jinja $layout picker.jinja [resource templates picker.jinja]]]
    dict set mount -templates $templates
    ::jinja2::validate [resource templates library.jinja] -templates $templates -path library.jinja
    validators
    set manifest [::ttrek::web::core::manifest ttrek-web-files]
    ::ttrek::web::core::install $router [::ttrek::web::core::route_plan $manifest $prefix $mount]
    return $mount
}

# Register the picker against this particular file library and account mount.
proc ::ttrek::web::files::register_widgets {registry store prefix auth} {
    $registry register ttrek-web-files [dict create -prefix $prefix -store $store -user $auth]
}

# Resolve the current owner from the authenticated session.
proc ::ttrek::web::files::current_owner {mount request context} {
    dict getdef [::ttrek::web::user::current_user [dict get $mount -user] $request $context] id {}
}

# Attach a selected file on behalf of the authenticated editor in the caller's transaction.
proc ::ttrek::web::files::attach_selected {mount request context id target} {
    set owner [current_owner $mount $request $context]
    if {$owner eq {}} {fail 403 "Sign in to attach a file."}
    attach [dict get $mount -store] $owner $id $target
}

# Return typed template fields for a client-visible file, without storage coordinates.
proc ::ttrek::web::files::item_fields {mount row {preview false}} {
    set id [dict get $row id]
    set prefix [dict get $mount -prefix]
    set item [dict create id [list S $id] filename [list S [dict get $row filename]] mime [list S [dict get $row mime]] \
        size [list N [dict get $row size]] url [list S [read_url $prefix $id]]]
    if {$preview && [resizable [dict get $row mime]]} {dict set item preview_url [list S "$prefix/preview/$id"]}
    return $item
}

# Both pickers submit the same kind of file ID and use this library's write credentials.
proc ::ttrek::web::files::picker_settings {mount name visibility request context} {
    if {![regexp {^[A-Za-z][A-Za-z0-9_]{0,63}$} $name]} {fail 400 "Invalid file field name."}
    dict create prefix [list S [dict get $mount -prefix]] name [list S $name] \
        visibility [list S [file_visibility $visibility]] \
        csrf [list S [::ttrek::web::user::csrf [dict get $mount -user] issue $request $context {}]]
}

# Collect the picker configuration and first page of owned choices.
proc ::ttrek::web::files::picker_fields {mount properties request context} {
    set p [::ttrek::web::core::options {mode both accept {} name file_id visibility private multiple false show_selected true} {*}$properties]
    foreach flag {multiple show_selected} {
        if {![string is boolean -strict [dict get $p $flag]]} {fail 400 "Invalid file picker $flag."}
    }
    set mode [dict get $p mode]
    if {$mode ni {both upload existing}} {fail 400 "Invalid file picker mode."}
    set accept [dict get $p accept]
    set types [mime_filter [dict get $mount -store] $accept]
    set owner [current_owner $mount $request $context]
    if {$owner eq {}} {fail 403 "Sign in to select files."}
    set data [picker_settings $mount [dict get $p name] [dict get $p visibility] $request $context]
    dict set data filter [list S $accept]
    dict set data accept [list S [join $types ,]]
    dict set data upload [list BOOL [expr {$mode ne "existing"}]]
    dict set data existing [list BOOL [expr {$mode ne "upload"}]]
    foreach flag {multiple show_selected} {dict set data $flag [list BOOL [expr {!![dict get $p $flag]}]]}
    set rows {}
    if {$mode ne "upload"} {set rows [list_owned [dict get $mount -store] $owner $accept {} 51]}
    dict set data items [list L [lmap row [lrange $rows 0 49] {list M [item_fields $mount $row]}]]
    dict set data before [list S [expr {[llength $rows] > 50 ? [dict get [lindex $rows 49] id] : ""}]]
    return $data
}

# The image library is fetched on first open. Only inline raster types enabled on this store qualify.
proc ::ttrek::web::files::image_picker_fields {mount properties request context} {
    set p [::ttrek::web::core::options {name image_id visibility private editor false} {*}$properties]
    if {[current_owner $mount $request $context] eq {}} {fail 403 "Sign in to select images."}
    set editor [dict get $p editor]
    if {![string is boolean -strict $editor]} {fail 400 "Invalid image picker editor setting."}
    set data [picker_settings $mount [dict get $p name] [dict get $p visibility] $request $context]
    set types [lmap mime [dict get $mount -store -allowed-types] {
        if {![resizable $mime]} continue
        set mime
    }]
    dict set data accept [list S [join $types ,]]
    dict set data editor [list BOOL [expr {!!$editor}]]
    return $data
}

proc ::ttrek::web::files::image_picker_html {mount props request context} {
    set fields [image_picker_fields $mount $props $request $context]
    ::jinja2::render [resource templates image_picker.jinja] [::tjson::typed_to_json [list M [dict create widget_data [list M $fields]]]]
}

# Render a picker within a native content editor without nesting HTML forms.
proc ::ttrek::web::files::picker_html {mount props request context} {
    set fields [picker_fields $mount $props $request $context]
    ::jinja2::render [resource templates picker.jinja] [::tjson::typed_to_json [list M [dict create widget_data [list M $fields]]]]
}

# Decode the bounded query string into the same fields used for validation and lookup.
proc ::ttrek::web::files::query {request} {
    set raw [dict getdef $request queryString {}]
    if {$raw eq {}} {return [dict getdef $request queryStringParameters {}]}
    if {[string length $raw] > 2048} {fail 400 "Invalid file query."}
    set values {}
    foreach pair [split $raw &] {
        set at [string first = $pair]
        if {$at < 1} {fail 400 "Invalid file query."}
        set key [::ttrek::web::core::decode [string range $pair 0 [expr {$at-1}]]]
        if {[dict exists $values $key] || $key ni {before accept}} {fail 400 "Invalid file query."}
        dict set values $key [::ttrek::web::core::decode [string range $pair [expr {$at+1}] end]]
    }
    return $values
}

# Validate the OpenAPI operation; binary buffers are checked separately in accept.
proc ::ttrek::web::files::validate {action request params query form} {
    dict set request httpMethod [dict get $request method]
    dict set request pathParameters $params
    dict set request queryStringParameters $query
    set arguments {}
    if {$action in {remove select}} {lappend arguments [dict create fields $form]} else {
        # The OpenAPI adapter accepts text and form bodies; upload bytes stay native.
        dict unset request body
        dict set request isBase64Encoded false
    }
    set normalized [::topenapi::from_twebserver $request {*}$arguments]
    if {![dict get [[dict get [validators] $action] validate $normalized] valid]} {fail 400 "Invalid request fields."}
}

# Construct a private HTTP response and explicitly identify any binary representation.
proc ::ttrek::web::files::response {status mime body {binary false}} {
    set headers [dict create content-type $mime cache-control {private, no-store} x-content-type-options nosniff]
    if {$binary} {set body [binary encode base64 -maxlen 0 $body]}
    dict create statusCode $status headers $headers body $body isBase64Encoded $binary
}

# Serve originals and derivatives after verifying the owner or host publication policy.
proc ::ttrek::web::files::read_response {mount request context params owner {preview false}} {
    set store [dict get $mount -store]
    set row [record $store [dict get $params id]]
    if {$owner ne [dict get $row owner]} {
        set authorize [dict get $mount -read-authorize]
        if {$authorize ne {}} {
            if {![{*}$authorize $row $request $context]} {fail 404 "File not found."}
        } elseif {[dict get $row visibility] ne "public" || ![attached $store [dict get $row id]]} {
            fail 404 "File not found."
        }
    }
    if {$preview} {
        set mime [dict get $row mime]
        if {![resizable $mime]} {fail 404 "Image not found."}
        set key [dict get $row object_key]
        set q [where $store [db_select web_file_variants -columns object_key] id [dict get $row id] state ready]
        set variant [lindex [rows $store [db_limit [db_order_by $q -expr {width ASC}] 1]] 0]
        if {$variant ne {}} {
            set key [dict get $variant object_key]
            set mime image/webp
        }
        return [response 200 $mime [object $store get $key] true]
    }
    return [delivery_response $store $row [dict getdef $params width {}]]
}

# Called only after the mount or host has authorized this attachment.
proc ::ttrek::web::files::delivery_response {store row {width {}}} {
    lassign [content_object $store $row $width] key mime
    if {[dict get $store -aws-enabled] && [dict get $row visibility] eq "private" && [attached $store [dict get $row id]]} {
        set result [response 302 text/plain {}]
        dict set result headers location [object $store presign $key]
        return $result
    }
    set result [response 200 $mime [object $store get $key] true]
    if {![resizable $mime]} {
        dict set result headers content-disposition attachment
        dict set result headers content-security-policy sandbox
    }
    return $result
}

# Process one library operation with request-time authorization and typed inputs.
proc ::ttrek::web::files::handle {mount action request context params} {
    set store [dict get $mount -store]
    set query {}
    if {$action in {library items}} {set query [query $request]}
    set owner {}
    if {$action ni {asset image_asset stylesheet}} {set owner [current_owner $mount $request $context]}
    if {$owner eq {} && $action ni {asset image_asset stylesheet original variant}} {fail 401 "Sign in to access your files."}
    set form {}
    if {$action in {remove select}} {set form [::ttrek::web::core::form $request 2048]}
    validate $action $request $params $query $form
    if {$action in {upload remove select}} {
        set token [expr {$action ne "upload" ? [dict get $form csrf] : [::ttrek::web::core::header $request x-csrf-token]}]
        if {![::ttrek::web::user::csrf [dict get $mount -user] verify $request $context $token]} {fail 403 "Invalid form token."}
    }
    switch -- $action {
        stylesheet {return [response 200 text/css [resource assets picker.css]]}
        asset {return [response 200 text/javascript [resource assets picker.js]]}
        image_asset {return [response 200 text/javascript [resource assets image-picker.js]]}
        original - variant - preview {return [read_response $mount $request $context $params $owner [expr {$action eq "preview"}]]}
        remove {
            remove $store $owner [dict get $params id]
            set result [response 303 text/plain {}]
            dict set result headers location [dict get $mount -prefix]/
            return $result
        }
        select {
            set row [select_owned $store $owner [dict get $params id] [dict get $form visibility]]
            return [response 200 application/json [::tjson::typed_to_json [list M [item_fields $mount $row true]]]]
        }
        upload {
            set name [::ttrek::web::core::decode [::ttrek::web::core::header $request x-file-name]]
            set mime [string tolower [::ttrek::web::core::header $request x-file-mime]]
            set bytes [dict getdef $request body {}]
            if {[dict getdef $request isBase64Encoded false]} {
                if {[string length $bytes] > 4 * (([dict get $store -max-bytes] + 2) / 3)} {fail 413 "File is too large."}
                if {[catch {binary decode base64 -strict $bytes} bytes]} {fail 400 "Invalid binary upload."}
            }
            set visibility [::ttrek::web::core::header $request x-file-visibility]
            if {$visibility eq {}} {set visibility private}
            set fields [item_fields $mount [accept $store $owner $name $mime $bytes $visibility] true]
            return [response 201 application/json [::tjson::typed_to_json [list M $fields]]]
        }
        items - library {
            set rows [list_owned $store $owner [dict getdef $query accept {}] [dict getdef $query before {}] 51]
            set next [expr {[llength $rows] > 50 ? [dict get [lindex $rows 49] id] : ""}]
            set items [lmap row [lrange $rows 0 49] {list M [item_fields $mount $row [expr {$action eq "items"}]]}]
            set fields [dict create items [list L $items] before [list S $next]]
            if {$action eq "items"} {return [response 200 application/json [::tjson::typed_to_json [list M $fields]]]}
            set picker [picker_fields $mount {mode upload visibility private multiple true} $request $context]
            dict set fields widget_data [list M $picker]
            dict set fields prefix [list S [dict get $mount -prefix]]
            dict set fields title [list S {My files}]
            dict set fields signed_in {BOOL 1}
            set fields [::ttrek::web::core::layout_fields $fields [dict getdef $mount -layout-context {}] $request $context]
            set body [::jinja2::render [resource templates library.jinja] [::tjson::typed_to_json [list M $fields]] -templates [dict get $mount -templates]]
            return [response 200 {text/html; charset=utf-8} $body]
        }
    }
}

# Translate known library and account validation failures into HTTP responses.
proc ::ttrek::web::files::dispatch {mount action request context params} {
    try {handle $mount $action $request $context $params} trap {WEB FILES} {message options} {
        return [response [lindex [dict get $options -errorcode] 2] text/plain $message]
    } trap {WEB CORE} {message options} - trap {WEB USER} {message options} {
        return [response [lindex [dict get $options -errorcode] 2] text/plain $message]
    }
}

# Expose only member metadata and the mount-local URL through the trusted safe-command backend.
proc ::ttrek::web::files::member_files {mount operation owner args} {
    set store [dict get $mount -store]
    try {
        switch -- $operation {
            get_image_url {return [read_url [dict get $mount -prefix] {*}$args]}
            resize_images {
                lassign $args id widths
                if {![dict exists $mount -resize-command]} {
                    fail 403 "A protected writable member route is required to resize images."
                }
                set row [lookup $store $owner $id]
                if {![resizable [dict get $row mime]]} {fail 422 "Choose a supported image."}
                return [{*}[dict get $mount -resize-command] $id $widths]
            }
            list-attachments {
                set target [lindex $args 0]
                if {[dict exists $mount -published-attachments] && $target eq [dict get $mount -published-attachments target]} {
                    set owner [dict get $mount -published-attachments owner]
                }
                if {$owner eq {}} {fail 403 "Sign in to list your attachments."}
                set result {}
                foreach row [attachments $store $target $owner] {
                    set id [dict get $row id]
                    set sizes {}
                    foreach variant [variants $store $id] {
                        lappend sizes [dict create width [dict get $variant width] actual_width [dict get $variant actual_width]]
                    }
                    lappend result [dict create id $id filename [dict get $row filename] mime [dict get $row mime] variants $sizes]
                }
                return $result
            }
            get {set records [list [lookup $store $owner [lindex $args 0]]]}
            list {set records [list_owned $store $owner {*}$args]}
            attach - detach - put {fail 403 "A writable member route is required."}
            default {fail 400 "Unknown file operation."}
        }
    } trap {WEB FILES} {message options} {
        return -code error -errorcode [list TTREK DATA [lindex [dict get $options -errorcode] 2]] $message
    }
    set result {}
    foreach row $records {
        set fields {}
        dict for {name typed} [item_fields $mount $row] {dict set fields $name [lindex $typed 1]}
        if {$operation eq "get"} {
            dict set fields visibility [dict get $row visibility]
            dict set fields callback_state [dict get $row callback_state]
        }
        lappend result $fields
    }
    if {$operation eq "get"} {return [lindex $result 0]}
    return $result
}

# Accept a batch for the bound member and return one public result per input.
proc ::ttrek::web::files::member_write {mount operation owner args} {
    if {$operation in {attach detach}} {
        set store [dict get $mount -store]
        lassign $args id target
        try {
            if {[dict get $mount -read-authorize] ne {}} {fail 403 "Use the content editor to change attachments."}
            if {$operation eq "attach"} {return [attach $store $owner $id $target]}
            lookup $store $owner $id
            return [detach $store $id $target]
        } trap {WEB FILES} {message options} {
            return -code error -errorcode [list TTREK DATA [lindex [dict get $options -errorcode] 2]] $message
        }
    }
    if {$operation ne "put"} {tailcall member_files $mount $operation $owner {*}$args}
    set store [dict get $mount -store]
    set results {}
    set pending {}
    foreach item [lindex $args 0] {
        try {
            if {[catch {dict keys $item} keys] || [lsort $keys] ne {bytes filename mime}} {
                fail 422 "Expected filename, mime and bytes."
            }
            set row [store_original $store $owner [dict get $item filename] [dict get $item mime] [dict get $item bytes]]
            set fields {ok 1}
            dict for {key value} [item_fields $mount $row] {dict set fields $key [lindex $value 1]}
            lappend results $fields
            if {[dict get $row callback_state] eq "pending"} {dict set pending [dict get $row id] $row}
        } trap {WEB FILES} {message opts} {
            lappend results [dict create ok 0 status [lindex [dict get $opts -errorcode] 2] error $message]
        } on error {} {
            lappend results [dict create ok 0 status 503 error "Could not store file."]
        }
    }
    if {[llength $pending]} {
        set notify [list ::ttrek::web::files::notify_batch [dict getdef $store -committed-store $store] [dict values $pending]]
        if {[namespace which ::ttrek::web::adapters::after_request] eq {} ||
            ![::ttrek::web::adapters::after_request $notify]} {{*}$notify}
    }
    return $results
}

# Serve one file attached by the selected owner to an application-authorized target.
proc ::ttrek::web::files::attached_response {store owner target id width} {
    set file [lookup $store $owner $id]
    if {$target ni [targets $store $id]} {fail 404 "File not found."}
    delivery_response $store $file $width
}
