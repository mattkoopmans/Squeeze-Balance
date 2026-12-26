package Plugins::SqueezeBalance::Balance;

# Squeeze-Balance - Left/Right stereo balance plugin for Lyrion Music Server.
# Copyright (c) 2026 mattkoopmans.
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License,
# version 2.

use strict;
use warnings;

use Exporter qw(import);
use Scalar::Util qw(looks_like_number);

use constant {
	MIN_BALANCE    => -100,
	MAX_BALANCE    => 100,
	DEFAULT_CURVE  => 'logarithmic',
	DEFAULT_MAX_DB => 36,
	DEFAULT_STEP   => 5,
	MIN_MAX_DB     => 6,
	MAX_MAX_DB     => 96,
	FIXED_ONE      => 65536,
	OLD_GAIN_MAX   => 128,
	PI             => 3.14159265358979323846,
};

our @EXPORT_OK = qw(
	MIN_BALANCE
	MAX_BALANCE
	DEFAULT_CURVE
	DEFAULT_MAX_DB
	DEFAULT_STEP
	MIN_MAX_DB
	MAX_MAX_DB
	FIXED_ONE
	OLD_GAIN_MAX
	PI
	clamp_balance
	parse_balance_value
	normalize_curve
	normalize_max_db
	normalize_mute_channel
	compute_channel_multipliers
	multiplier_to_db
	format_db
	format_balance_label
	rewrite_audg_frame
);

my %VALID_CURVES = (
	logarithmic    => 1,
	constant_power => 1,
	linear         => 1,
);

my %VALID_MUTE_CHANNELS = (
	none  => 1,
	left  => 1,
	right => 1,
);

sub _round {
	my ($n) = @_;
	return 0 if !$n;
	return $n >= 0 ? int($n + 0.5) : int($n - 0.5);
}

sub clamp_balance {
	my ($val) = @_;
	return 0 unless defined $val && looks_like_number($val);

	my $n = _round($val + 0);
	$n = MIN_BALANCE if $n < MIN_BALANCE;
	$n = MAX_BALANCE if $n > MAX_BALANCE;
	return 0 if $n == 0; # avoid -0
	return $n;
}

sub parse_balance_value {
	my ($raw, $current) = @_;
	return undef unless defined $raw;

	my $s = "$raw";
	$s =~ s/^\s+|\s+$//g;
	return undef if $s eq '';

	# Strip optional Jive/CLI parameter prefixes (e.g. "valtag:-25", "value:25")
	$s =~ s/^(?:valtag|value)://i;
	$s =~ s/^\s+|\s+$//g;
	return undef if $s eq '';

	my $cur = clamp_balance($current);
	my $lc  = lc($s);

	if ($lc eq 'center' || $lc eq 'centre' || $lc eq 'reset') {
		return 0;
	}

	if ($s =~ /^\+=\s*(\d+(?:\.\d+)?)$/) {
		return clamp_balance($cur + $1);
	}

	if ($s =~ /^-=\s*(\d+(?:\.\d+)?)$/) {
		return clamp_balance($cur - $1);
	}

	if ($lc =~ /^left:\s*(-?\d+(?:\.\d+)?)$/) {
		return clamp_balance($cur - abs($1));
	}

	if ($lc =~ /^right:\s*(-?\d+(?:\.\d+)?)$/) {
		return clamp_balance($cur + abs($1));
	}

	# Bare signed or unsigned numbers (including +20 and -20) are absolute positions.
	if ($s =~ /^[+-]?\d+(?:\.\d+)?$/) {
		return clamp_balance($s + 0);
	}

	return undef;
}

sub normalize_curve {
	my ($curve) = @_;
	return DEFAULT_CURVE unless defined $curve;

	my $c = lc("$curve");
	$c =~ s/^\s+|\s+$//g;
	return $VALID_CURVES{$c} ? $c : DEFAULT_CURVE;
}

sub normalize_max_db {
	my ($db) = @_;
	return DEFAULT_MAX_DB unless defined $db && looks_like_number($db);

	my $n = $db + 0;
	$n = MIN_MAX_DB if $n < MIN_MAX_DB;
	$n = MAX_MAX_DB if $n > MAX_MAX_DB;
	return $n;
}

sub normalize_mute_channel {
	my ($ch) = @_;
	return 'none' unless defined $ch;

	my $c = lc("$ch");
	$c =~ s/^\s+|\s+$//g;
	return $VALID_MUTE_CHANNELS{$c} ? $c : 'none';
}

sub compute_channel_multipliers {
	my (%opts) = @_;

	my $balance      = clamp_balance($opts{balance});
	my $curve        = normalize_curve($opts{curve});
	my $max_db       = normalize_max_db($opts{max_db});
	my $mute_channel = normalize_mute_channel($opts{mute_channel});

	my $t = abs($balance) / MAX_BALANCE;
	my $atten;

	if ($t <= 0.0) {
		$atten = 1.0;
	}
	elsif ($t >= 1.0) {
		$atten = 0.0;
	}
	elsif ($curve eq 'linear') {
		$atten = 1.0 - $t;
	}
	elsif ($curve eq 'constant_power') {
		$atten = cos((PI / 2.0) * $t);
		$atten = 0.0 if $atten < 0.0;
	}
	else {
		# logarithmic (dB-linear)
		$atten = 10.0 ** ((-$max_db * $t) / 20.0);
	}

	my ($mult_l, $mult_r);
	if ($balance < 0) {
		# Shift Left: attenuate Right, keep Left at unity
		($mult_l, $mult_r) = (1.0, $atten);
	}
	elsif ($balance > 0) {
		# Shift Right: attenuate Left, keep Right at unity
		($mult_l, $mult_r) = ($atten, 1.0);
	}
	else {
		($mult_l, $mult_r) = (1.0, 1.0);
	}

	if ($mute_channel eq 'left') {
		$mult_l = 0.0;
	}
	elsif ($mute_channel eq 'right') {
		$mult_r = 0.0;
	}

	return ($mult_l, $mult_r);
}

sub multiplier_to_db {
	my ($mult) = @_;
	return undef unless defined $mult && looks_like_number($mult);

	$mult = $mult + 0;
	return 0.0   if $mult >= 1.0;
	return undef if $mult <= 0.0;
	return 20.0 * log($mult) / log(10.0);
}

sub format_db {
	my ($mult) = @_;
	return '-inf dB' unless defined $mult && looks_like_number($mult);

	my $m = $mult + 0;
	return '0.0 dB'  if $m >= 1.0;
	return '-inf dB' if $m <= 0.0;

	my $db = multiplier_to_db($m);
	return '-inf dB' unless defined $db;

	my $formatted = sprintf('%.1f dB', $db);
	$formatted = '0.0 dB' if $formatted eq '-0.0 dB';
	return $formatted;
}

sub format_balance_label {
	my ($balance, $mute_channel) = @_;

	my $b    = clamp_balance($balance);
	my $mute = normalize_mute_channel($mute_channel);

	my $label;
	if ($b == 0) {
		$label = 'Center (0)';
	}
	elsif ($b == MIN_BALANCE) {
		$label = 'Full Left (-100)';
	}
	elsif ($b == MAX_BALANCE) {
		$label = 'Full Right (+100)';
	}
	elsif ($b < 0) {
		$label = sprintf('L %d', abs($b));
	}
	else {
		$label = sprintf('R %d', $b);
	}

	if ($mute eq 'left') {
		$label .= ' [Left Muted]';
	}
	elsif ($mute eq 'right') {
		$label .= ' [Right Muted]';
	}

	return $label;
}

sub rewrite_audg_frame {
	my ($data, %opts) = @_;

	return $data if !defined $data || length($data) < 18 || !$opts{enabled};

	my $balance      = clamp_balance($opts{balance});
	my $mute_channel = normalize_mute_channel($opts{mute_channel});

	# Bit-identical passthrough when centered and no channel is muted.
	return $data if $balance == 0 && $mute_channel eq 'none';

	my ($old_l, $old_r, $dvc, $preamp, $new_l, $new_r, $tail) = unpack('NNCCNN a*', $data);
	$tail = '' unless defined $tail;

	# Recover symmetric base gain so a pre-existing built-in LMS balance offset
	# cannot cause double attenuation.
	my $base_old = $old_l >= $old_r ? $old_l : $old_r;
	my $base_new = $new_l >= $new_r ? $new_l : $new_r;

	# Mute safety: never unmute a player whose gains are both zero.
	return $data if $base_new == 0 && $base_old == 0;

	if ($dvc == 0) {
		return $data unless $opts{allow_fixed_volume};
		$dvc      = 1;
		$base_old = OLD_GAIN_MAX;
		$base_new = FIXED_ONE;
	}

	my ($mult_l, $mult_r) = compute_channel_multipliers(
		balance      => $balance,
		curve        => $opts{curve},
		max_db       => $opts{max_db},
		mute_channel => $mute_channel,
	);

	my $out_old_l = int($base_old * $mult_l + 0.5);
	my $out_old_r = int($base_old * $mult_r + 0.5);
	my $out_new_l = int($base_new * $mult_l + 0.5);
	my $out_new_r = int($base_new * $mult_r + 0.5);

	return pack('NNCCNN a*', $out_old_l, $out_old_r, $dvc, $preamp, $out_new_l, $out_new_r, $tail);
}

1;
