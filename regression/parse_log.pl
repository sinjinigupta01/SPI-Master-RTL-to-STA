#!/usr/bin/env perl
# Parse simulator transcripts.
use strict;
use warnings;
use JSON::PP;
use Digest::SHA qw(sha256_hex);

# Validate the requested format.
my ($path, $format) = @ARGV;
die "usage: perl parse_log.pl LOG spi|uvm\n" unless @ARGV == 2 && $format =~ /^(spi|uvm)$/;
open my $fh, '<', $path or die "$path: $!";

# Track counts and evidence.
my (%counts, %summary, %bins, %issues);
my ($pass, $fail, $transfers, $frames, $observed_seed) = (0, 0, undef, undef, undef);
my ($in_coverage, $terminal, $trace_count) = (0, undef, 0);
my $trace = Digest::SHA->new(256);

sub record_issue {
    my ($level, $id, $msg, $line) = @_;
    $line //= $msg;

    # Classify diagnostic text.
    my $category = $msg =~ /timeout|watchdog|timed?\s*out/i ? 'timeout'
        : $msg =~ /cover(?:age|group)|unhit bin/i ? 'coverage'
        : $msg =~ /assert|checker:|protocol|SCLK|CS_N|handshake|rx_valid/i ? 'protocol'
        : $msg =~ /scoreboard|mismatch|\b(?:master|slave) got\b|expected.*actual|actual.*expected/i ? 'data_mismatch'
        : $msg =~ /parameter|must be|configuration|config_db|factory/i ? 'configuration'
        : $msg =~ /license|elaborat|compil|cannot open|not found/i ? 'infrastructure'
        : 'other';

    # Normalize volatile numeric values.
    my $normalized = lc $msg;
    $normalized =~ s/\b0x[0-9a-f]+\b/<n>/g;
    $normalized =~ s/\b\d+(?:\.\d+)?\b/<n>/g;
    $normalized =~ s/\s+/ /g;
    my $key = join '|', $category, $level, $id, $normalized;

    # Group repeated signatures.
    if (exists $issues{$key}) { $issues{$key}{count}++; }
    else { $issues{$key} = {category=>$category, severity=>$level, id=>$id,
        signature=>$key, sample=>$msg, line=>$line, count=>1}; }
}

sub malformed {
    my ($msg) = @_;
    $fail = 1;
    record_issue('ERROR', 'LOG_FORMAT', $msg);
}

while (my $line = <$fh>) {
    chomp $line;
    $line =~ s/\r$//;

    # Strip transcript prefixes.
    $line =~ s/^\s*#\s?//;
    $line =~ s/\e\[[0-9;]*[A-Za-z]//g;

    # Separate UVM summary counts.
    if ($line =~ /^\s*UVM_(INFO|WARNING|ERROR|FATAL)\s*:\s*(\d+)\s*$/) {
        my ($severity, $count) = ($1, 0+$2);
        malformed("Conflicting UVM $severity summaries")
            if exists $summary{$severity} && $summary{$severity} != $count;
        $summary{$severity} = $count;
        next;
    }
    if ($line =~ /^\s*UVM_(INFO|WARNING|ERROR|FATAL)\b(.*)$/) {
        my ($severity, $body) = ($1, $2);
        $counts{$severity}++;
        if ($severity ne 'INFO') {
            my ($id,$msg) = $body =~ /\[([^\]]+)\]\s*(.*)$/ ? ($1,$2) : ('UVM',$body);
            record_issue($severity, $id, $msg, $line);
        }
    }

    # Catch simulator-native errors.
    if ($line =~ /^\s*(?:\*\*\s*|%)?(ERROR|FATAL)\s*:?\s+(.*)$/i ||
        $line =~ /^\s*(ERROR|FATAL):\s*(.*)$/i) {
        my ($level, $message) = (uc($1), $2);
        record_issue($level, 'SIM', $message, $line);
        $fail = 1;
        $terminal = $line if $level eq 'FATAL';
    }

    # Capture native completion evidence.
    if ($line =~ /^\s*FAIL(?:ED)?(?=\s|:|$)/) {
        $fail = 1;
        if ($line =~ /^FAILED:\s*[1-9]\d* errors in (\d+) transfers\s*$/) {
            $transfers = 0+$1;
            $terminal = $line;
        } else {
            record_issue('ERROR','SPI',$line,$line);
        }
    }
    if ($line =~ /^PASS:\s*(\d+) transfers,\s*0 errors\s*$/) {
        $transfers = 0+$1;
        $pass = 1 if $transfers > 0;
        malformed('Zero completed SPI transfers') unless $transfers > 0;
        $terminal = $line;
    }
    if ($line =~ /^Protocol checker:\s*(\d+) frames checked,\s*(\d+) errors/) {
        $frames = 0+$1;
        if ($2 > 0) {
            $fail = 1;
            record_issue('ERROR','SPI_CHECKER',$line,$line);
        }
    }

    # Verify recorded seed.
    if ($line =~ /(?:Slave clock:.*\bseed|Regression seed:)\s+(\d+)\s*$/) {
        my $seed = 0+$1;
        malformed('Conflicting observed seeds')
            if defined $observed_seed && $observed_seed != $seed;
        $observed_seed = $seed;
    }

    # Hash actual stimulus order.
    if ($line =~ /^STIMULUS:\s*(.+)$/) {
        $trace->add($1, "\n");
        $trace_count++;
    }

    # Read native coverage bins.
    if ($line =~ /^Coverage \(transfers per mode x MOSI pattern\):/) {
        $in_coverage = 1;
        next;
    }
    if ($in_coverage && $line =~ /^\s*([0-3])\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)\s*$/) {
        my ($mode,@hits) = ($1,$2,$3,$4,$5);
        my @patterns = qw(all0 all1 alternating other);
        for my $i (0..3) {
            $bins{"mode${mode}.$patterns[$i]"} = $hits[$i]+0;
        }
    }
    if ($line =~ /start ignored while busy:\s*(\d+), reset mid-transfer recovered:\s*(\d+)/) {
        $bins{'busy_start_ignored'} = 0+$1;
        $bins{'reset_recovered'} = 0+$2;
        $in_coverage = 0;
    }

    # Read explicit UVM bins.
    if ($line =~ /(?:^|\s)COVERAGE:\s*bin=([A-Za-z0-9_.:-]+)\s+hits=(\d+)\s*$/) {
        my ($bin, $hits) = ($1, 0+$2);
        malformed("Conflicting coverage bin: $bin")
            if exists $bins{$bin} && $bins{$bin} != $hits;
        $bins{$bin} = $hits;
    }
}
close $fh;

# Require complete UVM summaries.
my $uvm_summary = exists $summary{ERROR} && exists $summary{FATAL};
for my $severity (qw(ERROR FATAL)) {
    if (($summary{$severity}//0) || ($counts{$severity}//0)) {
        $fail = 1;
        if (($summary{$severity}//0) != ($counts{$severity}//0)) {
            record_issue('ERROR','UVM_SUMMARY',"UVM $severity count differs from diagnostics");
            # Missing diagnostics cannot pass.
        }
    }
}

# Fail closed on incomplete runs.
my $complete = $format eq 'uvm' ? $uvm_summary : defined $terminal;
my $positive = $format eq 'uvm' ? $uvm_summary : $pass;
my $outcome = $fail ? 'FAIL' : $positive ? 'PASS' : 'INCOMPLETE';

# Write machine-readable results.
print JSON::PP->new->canonical->encode({
    outcome=>$outcome, complete=>$complete ? JSON::PP::true : JSON::PP::false,
    terminal_line=>$terminal, uvm_summary=>\%summary, uvm_messages=>\%counts,
    issues=>[map {$issues{$_}} sort keys %issues], coverage=>\%bins,
    transfers=>$transfers, checker_frames=>$frames, observed_seed=>$observed_seed,
    stimulus_count=>$trace_count, stimulus_sha256=>$trace_count ? $trace->hexdigest : undef
}), "\n";
