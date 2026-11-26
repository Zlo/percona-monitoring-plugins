#!/usr/bin/env perl
# Tests for cacti/bin/pmp-cacti-template.  Run from the repository root:
#    prove t/cacti/pmp-cacti-template.t
#
# Cacti >= 1.2 treats a template whose hashes carry a version code older than
# 1.2.3 ('0102') as "legacy" and on import rewrites every DERIVE data source
# with rrd_minimum or rrd_maximum '0' to min U / max U (lib/import.php). Without
# a minimum, a counter reset (reboot, mysqld restart) is stored as a huge
# negative rate. So by default the templates must carry a non-legacy code, and
# every DERIVE data source must keep its lower limit of 0.
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);

my $gen  = 'cacti/bin/pmp-cacti-template';
my @defs = sort glob('cacti/definitions/*.def');
ok(scalar @defs, 'found definition files') or BAIL_OUT('run from the repository root');

sub script_for {
   my ($def) = @_;
   open my $fh, '<', $def or die "$def: $!";
   while (<$fh>) {
      return "cacti/scripts/$1" if /Autobuild.*\s(\S+)\s*$/;
   }
   die "$def: no Autobuild line";
}

# make.sh substitutes $VERSION$ in the definitions and scripts before
# generating; the generator refuses files without a version. Do the same in a
# temporary copy.
my $tmp = tempdir(CLEANUP => 1);

sub versioned {
   my ($file) = @_;
   (my $base = $file) =~ s{.*/}{};
   my $out = "$tmp/$base";
   return $out if -e $out;
   open my $in, '<', $file or die "$file: $!";
   open my $fh, '>', $out or die "$out: $!";
   while (<$in>) { s/\$VERSION\$/9.9.9/g; print $fh $_; }
   close $fh or die "$out: $!";
   return $out;
}

sub generate {
   my ($def, @opts) = @_;
   my $script = versioned(script_for($def));
   my $vdef   = versioned($def);
   my $xml = qx{perl $gen --script $script @opts $vdef 2>&1};
   die "$gen failed for $def:\n$xml" if $?;
   return $xml;
}

# The data source items of a template (<hash_08…> elements): type and limits,
# which the generator writes in the order min, max, type.
sub ds_items {
   my ($xml) = @_;
   my @items;
   while ($xml =~ m{<rrd_minimum>([^<]*)</rrd_minimum>\s*<t_rrd_maximum>[^<]*</t_rrd_maximum>
                    \s*<rrd_maximum>([^<]*)</rrd_maximum>\s*<t_data_source_type_id>[^<]*</t_data_source_type_id>
                    \s*<data_source_type_id>(\d+)</data_source_type_id>}gx) {
      push @items, { min => $1, max => $2, type => $3 };
   }
   return @items;
}

for my $def (@defs) {
   my $xml = generate($def);
   my %codes = map { $_ => 1 } $xml =~ m{hash_[0-9a-f]{2}([0-9a-f]{4})[0-9a-f]{32}}g;
   is_deeply([sort keys %codes], ['0102'], "$def: default hashes are Cacti 1.2.3 (0102)");

   my @items  = ds_items($xml);
   my $n_ds   = () = $xml =~ m{<data_source_type_id>}g;
   is(scalar @items, $n_ds, "$def: parsed all $n_ds data source items");
   my @derive = grep { $_->{type} == 3 } @items;
   my @bad    = grep { !defined $_->{min} || $_->{min} ne '0' } @derive;
   is(scalar @bad, 0, "$def: all " . scalar(@derive) . " DERIVE data sources have rrd_minimum 0");
}

# Older Cacti can still ask for the old code.
my ($mysql) = grep { m{/mysql\.def$} } @defs;
my $old = generate($mysql, '--cactiver', '0.8.6j');
like($old, qr{hash_[0-9a-f]{2}0013[0-9a-f]{32}}, '--cactiver 0.8.6j still gives code 0013');
unlike($old, qr{hash_[0-9a-f]{2}0102[0-9a-f]{32}}, '--cactiver 0.8.6j has no 0102 hashes');

my $err = qx{perl $gen --script $tmp/ss_get_mysql_stats.php --cactiver 9.9 $tmp/mysql.def 2>&1};
like($err, qr{No such version '9\.9'.*1\.2\.3}s, 'unknown --cactiver lists 1.2.3');

done_testing();
