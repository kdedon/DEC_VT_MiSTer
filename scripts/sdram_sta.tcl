# SDRAM I/O timing in every operating corner, from the last fit.
#   quartus_sta -t scripts/sdram_sta.tcl scripts/sdram_io.sdc
# Writes output_files/sdram_sta.txt: worst setup and hold slack per corner
# for the command/address/DQ outputs and the DQ inputs, plus the worst paths.
set extra [lindex $quartus(args) 0]
project_open DEC_VT -revision DEC_VT
set out [open output_files/sdram_sta.txt w]
create_timing_netlist
read_sdc
if {$extra ne ""} { read_sdc $extra }
update_timing_netlist
foreach oc [get_available_operating_conditions] {
	set_operating_conditions $oc
	update_timing_netlist
	puts $out "== $oc"
	foreach {name from to} {
		out  {*}                   {SDRAM_A* SDRAM_BA* SDRAM_DQ* SDRAM_n* SDRAM_DQM*}
		in   {SDRAM_DQ*}           {*}
	} {
		foreach kind {setup hold} {
			if {$name eq "out"} {
				set r [report_timing -$kind -to [get_ports $to] -npaths 1 -panel_name "sdram $name $kind" -detail full_path]
			} else {
				set r [report_timing -$kind -from [get_ports $from] -npaths 1 -panel_name "sdram $name $kind" -detail full_path]
			}
			puts $out [format "%-4s %-5s paths %4d  worst slack %7.3f ns" $name $kind [lindex $r 0] [lindex $r 1]]
		}
	}
	report_timing -setup -from [get_ports {SDRAM_DQ*}] -npaths 1 -detail full_path -file output_files/sdram_in_setup_$oc.rpt
	report_timing -hold  -from [get_ports {SDRAM_DQ*}] -npaths 1 -detail full_path -file output_files/sdram_in_hold_$oc.rpt
	report_timing -setup -to [get_ports {SDRAM_A* SDRAM_BA* SDRAM_DQ* SDRAM_n* SDRAM_DQM*}] -npaths 1 -detail full_path -file output_files/sdram_out_setup_$oc.rpt
	report_timing -hold  -to [get_ports {SDRAM_A* SDRAM_BA* SDRAM_DQ* SDRAM_n* SDRAM_DQM*}] -npaths 1 -detail full_path -file output_files/sdram_out_hold_$oc.rpt
}
delete_timing_netlist
close $out
project_close
