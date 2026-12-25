# Browser MIME labels for Markdown and YAML are inconsistent. Use the same
# extension table for the native file chooser and the store's canonical types.
namespace eval ::ttrek::web::files {
    variable text_extensions {
        .txt text/plain .md text/markdown .markdown text/markdown
        .json application/json .yaml application/yaml .yml application/yaml
    }
}

proc ::ttrek::web::files::text_types {} {
    variable text_extensions
    lsort -unique [dict values $text_extensions]
}

# A wildcard delegates files with any other name to the designated validator.
proc ::ttrek::web::files::extension_mime {extensions name} {
    dict getdef $extensions [string tolower [file extension $name]] [dict getdef $extensions * {}]
}

proc ::ttrek::web::files::text_extension {name} {
    variable text_extensions
    extension_mime $text_extensions $name
}

# Reject known binary headers, including ASCII-only signatures, then check
# the entire buffer. JSON and YAML are source text and may be incomplete.
proc ::ttrek::web::files::valid_text {bytes} {
    if {[string length $bytes] == 0} {return 0}
    set header [string range $bytes 0 14]
    if {[string range $header 0 2] eq "\xef\xbb\xbf"} {set header [string range $header 3 end]}
    foreach magic [list %PDF- GIF87a GIF89a "\x89PNG\r\n\x1a\n" "\xff\xd8\xff" \
            "PK\x03\x04" "PK\x05\x06" "PK\x07\x08" "\xd0\xcf\x11\xe0\xa1\xb1\x1a\xe1"] {
        if {[string first $magic $header] == 0} {return 0}
    }
    if {[string match RIFF????WEBP* $header]} {return 0}
    if {[catch {encoding convertfrom -profile strict utf-8 $bytes} text]} {return 0}
    expr {![regexp {[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]} $text]}
}

# Hosts can repeat the store checks when reading an original for processing.
proc ::ttrek::web::files::text_mime {name bytes} {
    set mime [text_extension [filename $name]]
    if {$mime eq {} || ![valid_text $bytes]} {fail 415 "File content does not match its type."}
    return $mime
}
