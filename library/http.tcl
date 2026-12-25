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
        set definitions [::ttrek::web::core::read_operations [file join $root api operations.json] {}]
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
proc ::ttrek::web::files::mount {router context} {
    set options [::ttrek::web::core::mount_options $context]
    # Bind only the library chosen by an editor. The URL prefix is relative
    # to the editor's content root and never used to open a local file.
    set provider [dict getdef $context provider {}]
    set parent [dict getdef $context app manifest fileParents $provider {}]
    set settings [dict getdef $context app manifest mountSettings $parent {}]
    set linked [expr {[lindex [split $parent @] 0] in {ttrek-web-wiki ttrek-web-blog}}]
    if {$linked} {dict set options -public [dict getdef $settings public true]}
    if {[dict exists $options -config]} {
        set inputs [::ttrek::web::core::options {content_dir {}} {*}[dict get $options -config]]
        set source [string trimright [dict get $inputs content_dir] /]
        if {$linked && $source ne {}} {
            set base "[string trimright [dict getdef $settings content_dir content] /]/"
            if {[string first $base $source] == 0} {
                set relative [string range $source [string length $base] end]
            } else {
                set relative [file tail $source]
            }
            dict set options -source-prefix "$relative/"
        }
        dict unset options -config
    }
    if {[dict exists $context dependencies ttrek-web-user]} {
        dict set options -user [dict get $context dependencies ttrek-web-user]
    }
    if {![dict exists $options -store] && [dict exists $context platform fileStore]} {
        set project [dict get $context project]
        set store [{*}[dict get $context platform fileStore] $project $provider $parent]
        dict set options -store $store
        if {$parent ne {}} {
            dict set options -read-authorize [{*}[dict get $context platform filePolicy] $parent $project [dict get $options -user] $store]
        }
    }
    package require ttrek-web-user 3.0.4
    set mount [::ttrek::web::core::options {-prefix /files -store {} -user {} -read-authorize {} -public true -source-prefix {} -master-template {} -templates {} -layout-context {}} {*}$options]
    foreach key {-user -store} {if {[dict get $mount $key] eq {}} {error "$key is required"}}
    set prefix [::ttrek::web::core::normalize_prefix [dict get $mount -prefix] false]
    dict set mount -prefix $prefix
    dict set mount -public [expr {!![dict get $mount -public]}]
    set layout [dict get $mount -master-template]
    if {$layout eq {}} {set layout [resource templates layout-page.jinja]}
    set templates [dict merge [::ttrek::web::core::widget_templates] [dict get $mount -templates] [dict create layout-page.jinja $layout picker.jinja [resource templates picker.jinja]]]
    dict set mount -templates $templates
    ::jinja2::validate [resource templates library.jinja] -templates $templates -path library.jinja
    validators
    set manifest [::ttrek::web::core::manifest ttrek-web-files]
    ::ttrek::web::core::install_component_routes $router
    if {[dict get $mount -source-prefix] eq {}} {
        dict set manifest routes [lmap route [dict get $manifest routes] {
            if {[dict get $route id] eq "source"} continue
            set route
        }]
    }
    ::ttrek::web::core::install $router [::ttrek::web::core::route_plan $manifest $prefix $mount]
    set result [dict create service $mount connection [dict get $mount -store -connection] \
        member [dict create prefix $prefix request_service [list ::ttrek::web::files::request_files $mount]]]
    if {[dict exists $context platform writeFiles]} {
        dict set result memberWriteCommand [list {*}[dict get $context platform writeFiles] $mount]
    }
    return $result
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

# Resolve live membership from the tenant account store on every group operation.
proc ::ttrek::web::files::require_group {mount account group} {
    file_visibility group $group [dict get $mount -store]
    if {$group ni [::ttrek::web::user::groups [dict get $mount -user -store] $account]} {
        fail 403 "Group access required."
    }
}

# Both pickers submit the same kind of file ID and use this library's write credentials.
proc ::ttrek::web::files::picker_settings {mount name visibility group owner request context} {
    if {![regexp {^[A-Za-z][A-Za-z0-9_]{0,63}$} $name]} {fail 400 "Invalid file field name."}
    file_visibility $visibility $group [dict get $mount -store]
    if {$group ne {}} {require_group $mount $owner $group}
    dict merge [::ttrek::web::i18n::package_fields ttrek-web-files files_ui $context] [dict create prefix [list S [dict get $mount -prefix]] name [list S $name] \
        visibility [list S $visibility] group_name [list S $group] \
        csrf [list S [::ttrek::web::user::csrf [dict get $mount -user] issue $request $context {}]]]
}

# Collect the picker configuration and first page of owned choices.
proc ::ttrek::web::files::picker_fields {mount properties request context} {
    set p [::ttrek::web::core::options {mode both accept {} name file_id visibility private group_name {} multiple false show_selected true} {*}$properties]
    foreach flag {multiple show_selected} {
        if {![string is boolean -strict [dict get $p $flag]]} {fail 400 "Invalid file picker $flag."}
    }
    set mode [dict get $p mode]
    if {$mode ni {both upload existing}} {fail 400 "Invalid file picker mode."}
    set accept [dict get $p accept]
    set types [mime_filter [dict get $mount -store] $accept]
    set owner [current_owner $mount $request $context]
    if {$owner eq {}} {fail 403 "Sign in to select files."}
    set data [picker_settings $mount [dict get $p name] [dict get $p visibility] [dict get $p group_name] $owner $request $context]
    dict set data filter [list S $accept]
    dict set data accept [list S [join $types ,]]
    set extensions {}
    set mappings [dict get $mount -store -upload-extensions]
    set wildcard [expr {[dict getdef $mappings * {}] in $types}]
    dict for {ext mime} $mappings {
        # Keep explicit mappings ahead of the wildcard even for excluded types.
        if {$wildcard || $mime in $types} {dict set extensions $ext [list S $mime]}
    }
    dict set data input_accept [list S [expr {$wildcard ? "" : [join [concat $types [dict keys $extensions]] ,]}]]
    if {[dict size $extensions]} {dict set data text_types [list S [::tjson::typed_to_json [list M $extensions]]]}
    dict set data composer {BOOL 0}
    dict set data upload [list BOOL [expr {$mode ne "existing"}]]
    dict set data existing [list BOOL [expr {$mode ne "upload"}]]
    foreach flag {multiple show_selected} {dict set data $flag [list BOOL [expr {!![dict get $p $flag]}]]}
    if {[dict get $p multiple] && [dict get $p show_selected]} {
        dict set data drag_module [list S [dict get [::ttrek::web::components::resolve drag-and-drop] module]]
    }
    set rows {}
    if {$mode ne "upload"} {set rows [list_owned [dict get $mount -store] $owner $accept {} 51]}
    dict set data items [list L [lmap row [lrange $rows 0 49] {list M [item_fields $mount $row [dict get $p multiple]]}]]
    dict set data before [list S [expr {[llength $rows] > 50 ? [dict get [lindex $rows 49] id] : ""}]]
    return $data
}

# A composer always stages private files. Load the library on first open so
# the host can render the prompt without enumerating the account's uploads.
proc ::ttrek::web::files::composer_picker_fields {mount properties request context} {
    set p [::ttrek::web::core::options {name attachment_ids accept {} max_files 16 max_total_bytes 0} {*}$properties]
    set count [dict get $p max_files]
    set total [dict get $p max_total_bytes]
    if {![string is integer -strict $count] || $count < 1 || $count > 16 ||
            ![string is entier -strict $total] || $total < 0} {fail 400 "Invalid file picker limits."}
    set data [picker_fields $mount [list mode upload multiple true name [dict get $p name] accept [dict get $p accept]] $request $context]
    dict set data composer {BOOL 1}
    dict set data existing {BOOL 1}
    dict set data max_files [list N $count]
    dict set data max_bytes [list N [dict get $mount -store -max-bytes]]
    dict set data max_total_bytes [list N $total]
    return $data
}

proc ::ttrek::web::files::composer_picker_html {mount props request context} {
    set fields [composer_picker_fields $mount $props $request $context]
    ::jinja2::render [resource templates picker.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $fields]]] -templates [::ttrek::web::core::widget_templates]
}

# The image library is fetched on first open. Only inline raster types enabled on this store qualify.
proc ::ttrek::web::files::image_picker_fields {mount properties request context} {
    set p [::ttrek::web::core::options {name image_id visibility private group_name {} editor false} {*}$properties]
    set owner [current_owner $mount $request $context]
    if {$owner eq {}} {fail 403 "Sign in to select images."}
    set editor [dict get $p editor]
    if {![string is boolean -strict $editor]} {fail 400 "Invalid image picker editor setting."}
    set data [picker_settings $mount [dict get $p name] [dict get $p visibility] [dict get $p group_name] $owner $request $context]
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
    ::jinja2::render [resource templates image_picker.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $fields]]] -templates [::ttrek::web::core::widget_templates]
}

# Render a picker within a native content editor without nesting HTML forms.
proc ::ttrek::web::files::picker_html {mount props request context} {
    set fields [picker_fields $mount $props $request $context]
    ::jinja2::render [resource templates picker.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $fields]]] -templates [::ttrek::web::core::widget_templates]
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
        if {[dict exists $values $key] || $key ni {before accept group_name}} {fail 400 "Invalid file query."}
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

# Resolve the file ID and authorize its stored audience before reading any bytes.
proc ::ttrek::web::files::readable_file {mount id account request context} {
    lassign [locate [dict get $mount -store] $id] store row
    if {![dict get $mount -public] && $account eq {}} {fail 404 "File not found."}
    if {[dict get $store -private-only] && ($account ne [dict get $row owner] || [dict get $row visibility] ne "private")} {
        fail 404 "File not found."
    }
    if {[dict get $row visibility] eq "group"} {
        require_group $mount $account [dict get $row group_name]
    } elseif {$account ne [dict get $row owner]} {
        set authorize [dict get $mount -read-authorize]
        if {$authorize ne {}} {
            if {$request eq {} || ![{*}$authorize $row $request $context]} {fail 404 "File not found."}
        } elseif {[dict get $row visibility] ne "public" || ![attached $store $id]} {
            fail 404 "File not found."
        }
    }
    return [list $store $row]
}

proc ::ttrek::web::files::read_response {mount request context params owner {preview false}} {
    lassign [readable_file $mount [dict get $params id] $owner $request $context] store row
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
    return [delivery_response $store $row [dict getdef $params width {}] [expr {[dict get $mount -public] ? "auto" : "signed"}]]
}

# Encode the logical filename per download. Several names can share one S3
# object, so the object metadata cannot identify the selected filename.
proc ::ttrek::web::files::text_disposition {name} {
    binary scan [encoding convertto utf-8 [filename $name]] cu* octets
    set disposition {attachment; filename*=UTF-8''}
    foreach byte $octets {
        set char [format %c $byte]
        if {[regexp {^[a-zA-Z0-9._~-]$} $char]} {
            append disposition $char
        } else {
            append disposition [format %%%02X $byte]
        }
    }
    return $disposition
}

# Called only after the mount or host has authorized this attachment.
proc ::ttrek::web::files::delivery_response {store row {width {}} {delivery auto}} {
    lassign [content_object $store $row $width] key mime
    set named [expr {$width eq {} && $mime in [dict values [dict get $store -upload-extensions]]}]
    if {[dict get $store -aws-enabled] && ($delivery eq "signed" || ($delivery eq "auto" && [dict get $row visibility] eq "private" &&
            (!$named || [dict get $row size] > 65536) && [attached $store [dict get $row id]]))} {
        set result [response 302 text/plain {}]
        dict set result headers location [object $store presign $key]
        return $result
    }
    set result [response 200 $mime [object $store get $key] true]
    if {![resizable $mime]} {
        dict set result headers content-disposition [expr {$named ? [text_disposition [dict get $row filename]] : "attachment"}]
        dict set result headers content-security-policy sandbox
    }
    return $result
}

# Public URLs identify only the active import. Never fall back to a
# filename lookup, the filesystem or a user-supplied storage key.
proc ::ttrek::web::files::source_response {mount path request context} {
    set store [dict get $mount -store]
    set prefix [dict get $mount -source-prefix]
    set public [dict get $mount -public]
    if {$prefix eq {} || [dict get $store -private-only] || [string first $prefix $path] != 0 ||
            (!$public && [current_owner $mount $request $context] eq {})} {
        fail 404 "File not found."
    }
    set source [string range $path [string length $prefix] end]
    foreach part [split $source /] {
        if {$part in {{} . ..} || ![regexp {^[A-Za-z0-9._~-]+$} $part]} {fail 404 "File not found."}
    }
    set query [where $store [db_select web_file_sources] source_hash [source_hash $source]]
    set match [lindex [rows $store $query] 0]
    if {$match eq {} || [dict get $match source_path] ne $source} {fail 404 "File not found."}
    set row [record $store [dict get $match id] visibility private group_name {}]
    set result [delivery_response $store $row {} [expr {$public ? "direct" : "signed"}]]
    if {$public} {
        dict set result headers cache-control {public, no-cache}
        dict set result publicFile true
    }
    return $result
}

# Process one library operation with request-time authorization and typed inputs.
proc ::ttrek::web::files::handle {mount action request context params} {
    set store [dict get $mount -store]
    set query {}
    if {$action eq "source"} {
        validate $action $request $params {} {}
        return [source_response $mount [dict get $params source] $request $context]
    }
    if {$action in {library items}} {set query [query $request]}
    set owner {}
    if {$action ni {asset image_asset stylesheet}} {set owner [current_owner $mount $request $context]}
    if {$owner eq {} && $action ni {asset image_asset stylesheet original variant}} {fail 401 "Sign in to access your files."}
    set form {}
    if {$action in {remove select}} {set form [::ttrek::web::core::form $request 2048]}
    if {$action eq "upload" && [dict size [dict get $store -upload-extensions]] && [::ttrek::web::core::header $request x-file-mime] eq {}} {
        # An extension-aware store does not need a browser MIME label.
        dict set request headers x-file-mime application/octet-stream
    }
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
            set group [dict getdef $form group_name {}]
            if {$group ne {}} {require_group $mount $owner $group}
            remove $store $owner [dict get $params id] $group
            set result [response 303 text/plain {}]
            dict set result headers location [dict get $mount -prefix]/
            return $result
        }
        select {
            set group [dict getdef $form group_name {}]
            if {$group ne {}} {require_group $mount $owner $group}
            set row [select_owned $store $owner [dict get $params id] [dict get $form visibility] $group]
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
            set group [::ttrek::web::core::decode [::ttrek::web::core::header $request x-file-group]]
            file_visibility $visibility $group $store
            if {$group ne {}} {require_group $mount $owner $group}
            set fields [item_fields $mount [accept $store $owner $name $mime $bytes $visibility $group] true]
            return [response 201 application/json [::tjson::typed_to_json [list M $fields]]]
        }
        items - library {
            set group [dict getdef $query group_name {}]
            if {$group ne {}} {require_group $mount $owner $group}
            set rows [list_owned $store $owner [dict getdef $query accept {}] [dict getdef $query before {}] 51]
            set next [expr {[llength $rows] > 50 ? [dict get [lindex $rows 49] id] : ""}]
            set items [lmap row [lrange $rows 0 49] {list M [item_fields $mount $row [expr {$action eq "items"}]]}]
            set fields [dict create items [list L $items] before [list S $next]]
            if {$action eq "items"} {return [response 200 application/json [::tjson::typed_to_json [list M $fields]]]}
            set picker [picker_fields $mount {mode upload visibility private multiple true} $request $context]
            set html [::jinja2::render [dict get $mount -templates picker.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $picker]]] -templates [dict get $mount -templates]]
            dict set fields package_widgets [dict get $picker package_widgets]
            ::ttrek::web::core::place_widget fields files:picker $html
            dict set fields csrf [dict get $picker csrf]
            dict set fields prefix [list S [dict get $mount -prefix]]
            dict set fields locale [dict get $picker locale]
            dict set fields title [dict get [::ttrek::web::i18n::labels ttrek-web-files files_ui $context] my_files]
            dict set fields signed_in {BOOL 1}
            set fields [::ttrek::web::core::layout_fields $fields [dict getdef $mount -layout-context {}] $request $context]
            set fields [::ttrek::web::core::page_layout $fields $context]
            set body [::jinja2::render [resource templates library.jinja] [::tjson::typed_to_json [list M [::ttrek::web::core::browser_fields $fields]]] -templates [dict get $mount -templates]]
            return [response 200 {text/html; charset=utf-8} $body]
        }
    }
}

# Translate known library and account validation failures into HTTP responses.
proc ::ttrek::web::files::dispatch {mount action request context params} {
    try {handle $mount $action $request $context $params} trap {WEB FILES} {message options} {
        return [response [lindex [dict get $options -errorcode] 2] text/plain [::ttrek::web::i18n::error_text ttrek-web-files $context $message $options]]
    } trap {WEB CORE} {message options} - trap {WEB USER} {message options} {
        return [response [lindex [dict get $options -errorcode] 2] text/plain [::ttrek::web::i18n::error_text ttrek-web-files $context $message $options]]
    }
}

# Carry the real HTTP context for content mounts with a publication callback.
proc ::ttrek::web::files::request_files {mount request context write operation owner args} {
    dict set mount -read-request $request
    dict set mount -read-context $context
    tailcall member_files $mount $operation $owner {*}$args
}

# Expose only member metadata and the mount-local URL through the trusted safe-command backend.
proc ::ttrek::web::files::member_files {mount operation owner args} {
    set store [dict get $mount -store]
    try {
        switch -- $operation {
            has_permission {
                try {
                    readable_file $mount [lindex $args 0] $owner [dict getdef $mount -read-request {}] [dict getdef $mount -read-context {}]
                } trap {WEB FILES 403} {} {return 0} trap {WEB FILES 404} {} {return 0}
                return 1
            }
            get_image_url {return [read_url [dict get $mount -prefix] {*}$args]}
            resize_images {
                lassign $args id widths group
                if {![dict exists $mount -resize-command]} {
                    fail 403 "A protected writable member route is required to resize images."
                }
                if {$group ne {}} {
                    require_group $mount $owner $group
                    set row [record [group_store $store] $id owner $owner group_name $group]
                } else {
                    set row [lookup $store $owner $id]
                }
                if {![resizable [dict get $row mime]]} {fail 422 "Choose a supported image."}
                return [{*}[dict get $mount -resize-command] $id $widths]
            }
            list-attachments {
                lassign $args target group
                if {$group ne {}} {
                    require_group $mount $owner $group
                    set store [group_store $store]
                    set owner {}
                } elseif {[dict exists $mount -published-attachments] && $target eq [dict get $mount -published-attachments target]} {
                    set owner [dict get $mount -published-attachments owner]
                }
                if {$group eq {} && $owner eq {}} {fail 403 "Sign in to list your attachments."}
                set result {}
                foreach row [attachments $store $target $owner $group] {
                    set id [dict get $row id]
                    set sizes {}
                    foreach variant [variants $store $id] {
                        lappend sizes [dict create width [dict get $variant width] actual_width [dict get $variant actual_width]]
                    }
                    lappend result [dict create id $id filename [dict get $row filename] mime [dict get $row mime] variants $sizes]
                }
                return $result
            }
            get {
                lassign $args id group
                if {$group ne {}} {
                    require_group $mount $owner $group
                    set records [list [record [group_store $store] $id group_name $group]]
                } else {
                    set records [list [lookup $store $owner $id]]
                }
            }
            list {
                lassign $args mime before group
                if {$group ne {}} {require_group $mount $owner $group}
                set records [list_owned $store $owner $mime $before 100 $group]
            }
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
            dict set fields owned [expr {$owner eq [dict get $row owner]}]
            dict set fields visibility [dict get $row visibility]
            if {[dict get $row group_name] ne {}} {dict set fields group_name [dict get $row group_name]}
            if {$owner eq [dict get $row owner]} {dict set fields callback_state [dict get $row callback_state]}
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
        lassign $args id target group
        try {
            if {[dict get $mount -read-authorize] ne {}} {fail 403 "Use the content editor to change attachments."}
            if {$group ne {}} {
                require_group $mount $owner $group
                set store [group_store $store]
                record $store $id owner $owner group_name $group
            } else {
                lookup $store $owner $id
            }
            if {$operation eq "attach"} {return [attach $store $owner $id $target $group]}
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
            if {[catch {dict keys $item} keys] || [lsort $keys] ni {{bytes filename mime} {bytes filename group_name mime}}} {
                fail 422 "Expected filename, mime and bytes."
            }
            set group [dict getdef $item group_name {}]
            set visibility private
            if {[dict exists $item group_name]} {
                require_group $mount $owner $group
                set visibility group
            }
            set uploaded [upload_rows $store $owner [dict get $item filename] [dict get $item mime] [dict get $item bytes] $visibility $group]
            set row [lindex $uploaded end]
            set fields {ok 1}
            dict for {key value} [item_fields $mount $row] {dict set fields $key [lindex $value 1]}
            lappend results $fields
            foreach row $uploaded {
                if {[dict get $row callback_state] ne "pending"} continue
                set destination [dict getdef $store -committed-store $store]
                if {[dict get $row visibility] eq "group"} {set destination [group_store $destination]}
                dict set pending $destination [dict get $row id] $row
            }
        } trap {WEB FILES} {message opts} {
            lappend results [dict create ok 0 status [lindex [dict get $opts -errorcode] 2] error $message]
        } on error {} {
            lappend results [dict create ok 0 status 503 error "Could not store file."]
        }
    }
    dict for {destination batch} $pending {
        set notify [list ::ttrek::web::files::notify_batch $destination [dict values $batch]]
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
