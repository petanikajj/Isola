# Loaded by /usr/bin/perl (an Apple-signed binary, so MediaRemote still answers). Usage: perl mediaremote.pl <dylib>
use DynaLoader;
$| = 1;
my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
my $sym = DynaLoader::dl_find_symbol($lib, "isola_run") or die DynaLoader::dl_error();
DynaLoader::dl_install_xsub("main::run", $sym);
run();
