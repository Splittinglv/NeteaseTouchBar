#!/usr/bin/perl
use strict;
use warnings;
require DynaLoader;

my ($dylib_path, $entry_name) = @ARGV;
die "Missing dylib path\n" unless defined $dylib_path;
$entry_name ||= 'stream_now_playing';

my $lib_ref = DynaLoader::dl_load_file($dylib_path, 0)
    or die DynaLoader::dl_error() . "\n";
my $fn_ptr = DynaLoader::dl_find_symbol($lib_ref, $entry_name)
    or die "Symbol not found: $entry_name\n";
DynaLoader::dl_install_xsub('NTB::entry', $fn_ptr)->();
