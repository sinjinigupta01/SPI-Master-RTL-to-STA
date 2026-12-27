#!/usr/bin/env perl
use strict;
use warnings;
use FindBin;
use Getopt::Long qw(GetOptions);
use File::Path qw(make_path);
use List::Util qw(min sum);

my ($rtl, $gls, $limit, $root) = (0, 0, 0.10, "$FindBin::Bin/..");
GetOptions('rtl'=>\$rtl, 'gls'=>\$gls, 'warn-ns=f'=>\$limit, 'root=s'=>\$root)
    or die "Usage: perl scripts/spi_report.pl [--rtl] [--gls] [--warn-ns 0.10]\n";
die "Negative warning margin\n" if $limit < 0;
chdir $root or die "$root: $!";
my $dir = 'build/perl';
make_path($dir);
my (@errors, @warnings, @designs, @sweep, @runs);
my $number = qr/-?\d+(?:\.\d+)?/;

sub read_file {
    my ($file) = @_;
    open my $in, '<', $file or die "$file: $!\n";
    local $/;
    return scalar(<$in>) // '';
}

sub metric {
    my ($file, $text, $key) = @_;
    my @matches = $text =~ /^\s*\Q$key\E\s+($number)\s*$/mg;
    die "$file: expected one numeric '$key'\n" unless @matches == 1;
    return $matches[0];
}

for my $top (qw(spi_master spi_slave)) {
    my $prefix = "sta/reports/${top}_";
    my $file = "syn/reports/${top}_cells.txt";
    my $stat = read_file($file);
    my $cells = metric($file, $stat, 'Number of cells:');
    my ($area) = $stat =~ /Chip area for module .*?:\s*($number)/;
    my $flops = sum($stat =~ /^\s*sky130_fd_sc_hd__(?:df|sdf|edf)\S+\s+(\d+)\s*$/mg);
    die "$file: invalid synthesis counts\n" unless $area && $flops && $cells >= $flops;

    my @waivers = map { qr/$_/ } grep { /\S/ && !/^#/ }
        split /\n/, read_file("sta/constraints/$top.waivers");
    my $waived = 0;
    for my $line (split /\n/, read_file($prefix.'check_setup.rpt')) {
        next if $line =~ /^(Warning:|\s*$)/;
        if (grep { $line =~ $_ } @waivers) { ++$waived }
        else { push @errors, "$top unwaived finding $line" }
    }
    my @slacks;
    my $tns;
    for my $corner ('', 'ocv_') {
        my $path = $prefix.$corner.'summary.txt';
        my $summary = read_file($path);
        for my $type (qw(max min)) {
            my $value = metric($path, $summary, "worst slack $type");
            push @slacks, $value;
            my $msg = "$top ".($corner ? 'OCV' : 'nominal').
                      ($type eq 'max' ? ' setup' : ' hold')." $value ns";
            if ($value < 0) { push @errors, $msg }
            elsif ($value < $limit) { push @warnings, $msg }
        }
        $tns = metric($path, $summary, 'tns max') unless $corner;
    }
    push @errors, "$top setup TNS $tns ns" if $tns < 0;
    push @designs, [$top, $cells, $flops, sprintf('%.2f',$area), @slacks, $tns, $waived];
}

# The sweep includes deliberately stressed settings. Keep their STA status visible.
my %expected = map { $_ => 1 } qw(w16 w32 div2_5);
my %required = map { $_ => 1 } qw(base div2 div8 w16 w32 w16b w32b cs1 cs32 base5 div2_5);
my @rows = grep { /^\|/ } split /\n/, read_file('sta/reports/sweep.md');
my $header = shift @rows // '';
die "Unexpected sweep format\n" unless $header =~ /^\| Name .*Flop-flop setup slack .*SPI pin setup slack .*Hold slack .*STA /;
shift @rows;
my @base;
for my $row (@rows) {
    my @v = split /\s*\|\s*/, $row;
    shift @v;
    my $id = $v[0];
    die "Unknown, duplicate or malformed row $id\n" unless @v == 18 && delete $required{$id};
    for my $i (9..14) { die "$id invalid column $i\n" unless $v[$i] =~ /^$number$/ }
    @base = @v if $id eq 'base';
    die "Expected base first\n" unless @base;
    my $want = $expected{$id} ? 'FAIL' : 'PASS';
    push @errors, "$id unexpected STA $v[15] (expected $want)" if $v[15] ne $want;
    push @errors, "$id negative slack reported as PASS" if $v[15] eq 'PASS' && min(@v[12..14]) < 0;
    push @errors, "$id simulation failed" if $v[7] ne 'PASS' || $v[8] ne 'PASS';
    my @delta = map { sprintf('%+.3f', $v[$_] - $base[$_]) } (12..14);
    push @sweep, [$id, @v[7,8,11..15], $want, @delta];
}
die "Missing sweep rows: ".join(', ',sort keys %required)."\n" if %required;

sub log_result {
    my ($file, $negative, $count) = @_;
    unless (-f $file) {
        push @errors, "Missing $file";
        push @runs, [$file, 'MISSING', ''];
        return;
    }
    my $s = read_file($file);
    my @summaries = $s =~ /^(?:PASS|FAILED):.*$/mg;
    my ($first) = $s =~ /^((?:FAIL\b|FATAL:|ERROR:).*)$/m;
    my $ok = @summaries == 1 && !$first && $summaries[0] eq "PASS: $count transfers, 0 errors";
    my $xfail = @summaries == 1 && $summaries[0] =~ /^FAILED: [1-9]\d* errors in $count transfers$/
        && $s =~ /^FAIL .*got .*sent /m && $s !~ /^(?:ERROR:|FATAL:|FAIL: timeout)/m;
    my $status = $negative ? ($xfail ? 'XFAIL' : 'UNEXPECTED') : ($ok ? 'PASS' : 'UNEXPECTED');
    push @errors, "$file $status" if $status eq 'UNEXPECTED';
    push @runs, [$file, $status, $first // ($summaries[0] // 'No summary')];
}

if ($rtl) {
    for (qw(4_w8_s4_h4_i4 4_w8_s4_h4_i4_x1 3_w12_s2_h5_i1_x1 2_w8_s1_h1_i1 3_w8_s2_h5_i1 5_w8_s7_h3_i9
            8_w16_s1_h8_i2 7_w12_s3_h1_i6 2_w2_s4_h4_i4)) {
        log_result("build/sim_div$_.log", 0, 128);
    }
    for my $w (8, 2, 13) {
        log_result("build/slave_w$w.seed$_.log", 0, 400) for 1..5;
    }
    for my $cfg (qw(4_ts8_s4_h4_w8_i4 3_ts8_s3_h1_w8_i4 7_ts20_s7_h1_w8_i4
                    2_ts4_s3_h1_w16_i4 17_ts50_s17_h4_w8_i4)) {
        for my $seed ('', map { ".seed$_" } 1..5) {
            log_result("build/loopback_div$cfg$seed.log", 0, 280);
        }
    }
    for (qw(2_ts8_s4_h4_w8_i4 4_ts8_s2_h4_w8_i4 17_ts50_s17_h4_w8_i1)) {
        log_result("build/loopback_div$_.log", 1, 280);
    }
}
if ($gls) {
    log_result('build/gls/master.log', 0, 128);
    log_result('build/gls/slave.log', 0, 400);
    log_result("build/gls/loopback_$_.log", 0, 280) for 0..2;
}

sub escape_html {
    my ($s) = @_;
    $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g;
    return $s;
}
sub csv {
    my ($s) = @_;
    $s =~ s/"/""/g;
    return qq{"$s"};
}
open my $html, '>', "$dir/index.html" or die $!;
print $html <<'HTML';
<!doctype html><html lang="en"><meta charset="utf-8"><title>SPI verification report</title>
<style>body{font:16px system-ui;margin:4%;color:#17304a}table{border-collapse:collapse;font-size:14px}
td,th{padding:9px;text-align:right}td:first-child{text-align:left}tr:nth-child(odd){background:#edf4f6}
th{background:#15344c;color:white}h2{margin-top:2em}a{color:#006963}.warn{color:#945600}.error{color:#aa1a26}</style>
<h1>SPI verification report</h1>
HTML
my $status = @errors ? 'FAIL' : 'PASS';
print $html "<p>$status &middot; ".scalar(@sweep)." configurations &middot; ".scalar(@runs)." logs checked. Timing in ns, area in &micro;m&sup2;.</p>";
for my $group (['error', @errors], ['warn', @warnings]) {
    my ($kind, @items) = @$group;
    for (@items) {
        print "$kind $_\n";
        print $html "<p class='$kind'>".escape_html(uc($kind)." $_")."</p>";
    }
}
sub table {
    my ($name, $title, $labels, $rows) = @_;
    open my $fh, '>', "$dir/$name.csv" or die $!;
    print $html "<h2>$title</h2><p><a href='$name.csv'>CSV</a></p><table>";
    for my $r ($labels, @$rows) {
        my $tag = $r == $labels ? 'th' : 'td';
        print $fh join(',',map { csv($_) } @$r),"\n";
        print $html '<tr>', (map { "<$tag>".escape_html($_)."</$tag>" } @$r), '</tr>';
    }
    print $html '</table>';
    close $fh or die $!;
}
table('designs','Designs',[qw(Design Cells Flops Area Setup Hold),'OCV setup','OCV hold','Setup TNS','Waived findings'],\@designs);
print $html "<p>Margins below $limit ns are flagged. Sweep deltas use base as reference. Expected FAIL rows are intentional stress tests.</p>";
table('sweep','Master sweep',[qw(Name RTL GLS Area),'FF setup','SPI setup','Hold','STA','Expected STA','FF delta','SPI delta','Hold delta'],\@sweep);
table('runs','Simulation logs',['File','Outcome','First diagnostic or summary'],\@runs);
print $html "</html>\n";
close $html or die $!;
print "$status: ".scalar(@sweep)." configurations, ".scalar(@runs)." logs, ".scalar(@errors)." errors, ".scalar(@warnings)." warning(s). $dir/index.html\n";
exit(@errors ? 1 : 0);
