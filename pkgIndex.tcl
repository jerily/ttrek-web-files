if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-files::manifest 0.1.0 [list apply {{dir} {
    package require ttrek-web-core 0.2.2
    ::ttrek::web::core::register ttrek-web-files $dir
    package provide ttrek-web-files::manifest 0.1.0
}} $dir]
package ifneeded ttrek-web-files 0.1.0 [list source [file join $dir library files.tcl]]
package ifneeded ttrek-web-files::handler 1.0 [list source [file join $dir library handler.tcl]]
