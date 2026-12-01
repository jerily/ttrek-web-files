if {![package vsatisfies [package provide Tcl] 9.1]} {return}
package ifneeded ttrek-web-files::manifest 0.1.4 [list apply {{dir} {
    package require ttrek-web-core 0.2.10
    ::ttrek::web::core::register ttrek-web-files $dir
    package provide ttrek-web-files::manifest 0.1.4
}} $dir]
package ifneeded ttrek-web-files 0.1.4 [list source [file join $dir library files.tcl]]
package ifneeded ttrek-web-files::handler 1.1 [list source [file join $dir library handler.tcl]]
