#!/usr/bin/env perl
# Stream simulator logs and emit a simulator-neutral JSON record.
use strict;
use warnings;
use JSON::PP;
my ($path, $format) = @ARGV;
die "usage: perl parse_log.pl LOG spi|uvm\n" unless defined $format && $format =~ /^(spi|uvm)$/;
open my $fh, '<', $path or die "$path: $!";
my (%counts, %summary, %bins, %issues);
my ($pass, $fail, $transfers, $frames, $observed_seed) = (0, 0, undef, undef, undef);
my $in_coverage = 0;
sub record_issue {
    my ($level, $id, $msg) = @_;
    my $category = $msg =~ /timeout|watchdog|timed?\s*out/i ? 'timeout'
        : $msg =~ /cover(?:age|group)|unhit bin/i ? 'coverage'
        : $msg =~ /assert|checker:|protocol|SCLK|CS_N|handshake|rx_valid/i ? 'protocol'
        : $msg =~ /scoreboard|mismatch|\b(?:master|slave) got\b|expected.*actual|actual.*expected/i ? 'data_mismatch'
        : $msg =~ /parameter|must be|configuration|config_db|factory/i ? 'configuration'
        : $msg =~ /license|elaborat|compil|cannot open|not found/i ? 'infrastructure'
        : 'other';
    my $normalized = lc $msg;
    $normalized =~ s/\b(?:0x[0-9a-f]+|[0-9a-f]*[0-9][0-9a-f]+)\b/<n>/g;
    $normalized =~ s/\b\d+(?:\.\d+)?\b/<n>/g;
    $normalized =~ s/\s+/ /g;
    my $key = join '|', $category, $level, $id, $normalized;
    if (exists $issues{$key}) { $issues{$key}{count}++; }
    else { $issues{$key} = {category=>$category, severity=>$level, id=>$id,
        signature=>$key, sample=>$msg, count=>1}; }
}
while (my $line = <$fh>) {
    chomp $line;
    $line =~ s/\r$//;
    # Questa prefixes transcript lines with "# ".
    $line =~ s/^\s*#\s?//;
    if ($line =~ /^\s*UVM_(INFO|WARNING|ERROR|FATAL)\s*:\s*(\d+)\s*$/) {
        $summary{$1} = 0+$2;
        next;
    }
    if ($line =~ /^(?:\s*)UVM_(INFO|WARNING|ERROR|FATAL)\b(.*)$/) {
        my ($severity, $body) = ($1,$2);
        $counts{$severity}++;
        if ($severity eq 'ERROR' || $severity eq 'FATAL' || $severity eq 'WARNING') {
            my ($id,$msg) = $body =~ /\[([^\]]+)\]\s*(.*)$/ ? ($1,$2) : ('UVM',$body);
            record_issue($severity, $id, $msg);
        }
    }
    if ($line =~ /^\s*(ERROR|FATAL):\s*(.*)$/) {
        my ($level, $message) = ($1, $2);
        record_issue($level, 'SIM', $message);
        $fail = 1;
    }
    if ($line =~ /^\s*FAIL(?:ED)?(?=\s|:|$)/) {
        $fail = 1;
        record_issue('ERROR','SPI',$line) unless $line =~ /^FAILED:\s*\d+ errors in/;
    }
    if ($line =~ /^PASS:\s*(\d+) transfers,\s*0 errors\s*$/) {
        $pass = 1; $transfers = 0+$1;
    }
    if ($line =~ /^FAILED:\s*\d+ errors in (\d+) transfers/) { $transfers=0+$1; }
    if ($line =~ /^Protocol checker:\s*(\d+) frames checked,\s*(\d+) errors/) {
        $frames=0+$1; $fail=1 if $2>0;
    }
    if ($line =~ /(?:Slave clock:.*\bseed|Regression seed:)\s+(\d+)\s*$/) { $observed_seed=0+$1; }
    if ($line =~ /^Coverage \(transfers per mode x MOSI pattern\):/) { $in_coverage=1; next; }
    if ($in_coverage && $line =~ /^\s*([0-3])\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*$/) {
        my ($mode,@hits)=($1,$2,$3,$4,$5);
        my @patterns=qw(all0 all1 alternating other);
        for my $i (0..3) { $bins{"mode${mode}.$patterns[$i]"}=$hits[$i]+0; }
    }
    if ($line =~ /start ignored while busy:\s*(\d+), reset mid-transfer recovered:\s*(\d+)/) {
        $bins{'busy_start_ignored'}=0+$1; $bins{'reset_recovered'}=0+$2; $in_coverage=0;
    }
    # A portable opt-in coverage export contract for UVM subscribers.
    if ($line =~ /(?:^|\s)COVERAGE:\s*bin=([A-Za-z0-9_.:-]+)\s+hits=(\d+)\s*$/) {
        $bins{$1}=0+$2;  # final absolute hit count, not an increment
    }
}
close $fh;
my $uvm_summary = exists $summary{ERROR} && exists $summary{FATAL};
my $uvm_bad = ($summary{ERROR}//0) || ($summary{FATAL}//0) || ($counts{ERROR}//0) || ($counts{FATAL}//0);
if ($uvm_bad) {
    $fail=1;
    record_issue('ERROR','UVM_SUMMARY','Nonzero UVM error/fatal summary without detailed diagnostics')
        unless grep { $_->{severity} eq 'ERROR' || $_->{severity} eq 'FATAL' } values %issues;
}
my $complete = $format eq 'uvm' ? $uvm_summary : $pass;
my $outcome = $fail ? 'FAIL' : $complete ? 'PASS' : 'INCOMPLETE';
print JSON::PP->new->canonical->encode({
    outcome=>$outcome, uvm_summary=>\%summary, uvm_messages=>\%counts,
    issues=>[map {$issues{$_}} sort keys %issues], coverage=>\%bins,
    transfers=>$transfers, checker_frames=>$frames, observed_seed=>$observed_seed
}), "\n";
