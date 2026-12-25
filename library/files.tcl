package require -exact ttrek-web-files::manifest 0.3.0
package require ttrek-web-files::handler 1.2
package require ttrek-web-i18n 0.2.0
package require tpersist
package require thashlib
package require ksuid
package require jinja2
package require tjson
namespace eval ::ttrek::web::files {
    variable root [file dirname [file dirname [info script]]]
    namespace import ::tpersist::db_*
}
foreach name {storage text store image content http} {source [file join $::ttrek::web::files::root library $name.tcl]}
package provide ttrek-web-files 0.3.0
