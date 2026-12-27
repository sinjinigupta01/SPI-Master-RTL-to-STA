use strict;
use warnings;
use Test::More;
use FindBin;
use File::Temp qw(tempdir);
use File::Copy qw(copy);
use File::Path qw(make_path);

chdir "$FindBin::Bin/.." or die $!;
my $tmp = tempdir(CLEANUP => 1);
make_path(map { "$tmp/$_" } qw(sta/reports sta/constraints syn/reports build/gls));
for my $f (glob('sta/reports/*summary.txt sta/reports/*check_setup.rpt sta/reports/sweep.md syn/reports/*cells.txt sta/constraints/*.waivers')) {
    copy($f, "$tmp/$f") or die "$f $!";
}
sub write_fixture {
    my ($file, $text) = @_;
    open my $out, '>', "$tmp/$file" or die $!;
    print $out $text;
    close $out or die $!;
}
sub contents {
    open my $f, '<', "$tmp/$_[0]" or die $!;
    local $/;
    return scalar <$f>;
}
sub report {
    open my $pipe, '-|', $^X, 'scripts/spi_report.pl', '--root', $tmp, @_ or die $!;
    my $output = join '', <$pipe>;
    close $pipe;
    return ($? == 0 ? 'OK' : 'FAILED')." $output";
}
like(report(), qr/^OK [\s\S]*PASS: 11 configurations/, 'tracked reports work without build logs');
like(contents('build/perl/designs.csv'), qr/"spi_slave","124","39"/, 'slave cell and flop counts');
like(contents('build/perl/sweep.csv'), qr/"div2_5".*"-7.637".*"FAIL","FAIL"/, 'expected timing failure retained');
like(report('--warn-ns', '0.10'), qr/warn spi_slave OCV hold 0\.097/, 'small but positive margin');
like(report('--warn-ns', '0'), qr/^OK PASS:/, 'margin warning is configurable');
my $sta = 'sta/reports/spi_master_summary.txt';
my $clean = contents($sta);
write_fixture($sta, $clean =~ s/worst slack min .*/worst slack min -0.002/r);
like(report(), qr/^FAILED error spi_master nominal hold -0\.002/, 'negative hold');
write_fixture($sta, $clean);
my $check = 'sta/reports/spi_slave_check_setup.rpt';
my $pins = contents($check);
write_fixture($check, $pins."  unexpected_pin/D\n");
like(report(), qr/^FAILED .*unwaived finding/, 'unwaived endpoint');
write_fixture($check, $pins);
my $sweep = 'sta/reports/sweep.md';
my $rows = contents($sweep);
write_fixture($sweep, $rows =~ s/\| PASS \| 433/| FAIL | 433/r);
like(report(), qr/^FAILED error base unexpected STA/, 'new sweep failure');
write_fixture($sweep, $rows);
like(report('--gls'), qr/^FAILED error Missing build\/gls/, 'missing logs');
my $master = 'build/gls/master.log';
my $pass = "PASS: 128 transfers, 0 errors\n";
write_fixture($master, $pass);
write_fixture("build/gls/loopback_$_.log", "PASS: 280 transfers, 0 errors\n") for 0..2;
write_fixture('build/gls/slave.log', "PASS: 400 transfers, 0 errors\n");
like(report('--gls'), qr/^OK [\s\S]*PASS: 11 configurations, 5 logs/, 'synthetic gate logs');
write_fixture($master, "ERROR: x < y & z\n".$pass);
like(report('--gls'), qr/^FAILED error .*master.log UNEXPECTED/, 'error before misleading pass');
like(contents('build/perl/index.html'), qr/x &lt; y &amp; z/, 'HTML escapes log content');
write_fixture($master, "PASS: 1 transfers, 0 errors\n");
like(report('--gls'), qr/^FAILED error .*master.log UNEXPECTED/, 'short run');
done_testing();
