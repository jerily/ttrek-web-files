if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-files::manifest 0.3.0 [list apply {{dir} {
    package require ttrek-web-core 0.3.3
    ::ttrek::web::core::register ttrek-web-files $dir
    package provide ttrek-web-files::manifest 0.3.0
}} $dir]
package ifneeded ttrek-web-files 0.3.0 [list source [file join $dir library files.tcl]]
package ifneeded ttrek-web-files::handler 1.2 [list source [file join $dir library handler.tcl]]
