use strict;
use warnings;

use Test::More;
use FindBin qw($RealBin);

BEGIN {
	require "$RealBin/../SqueezeBalance/Balance.pm";
	Plugins::SqueezeBalance::Balance->import(qw(
		FIXED_ONE OLD_GAIN_MAX rewrite_audg_frame
	));
}

# Short/invalid frames pass through unchanged
is(rewrite_audg_frame(undef, enabled => 1, balance => -20), undef, 'undef frame unchanged');
my $short = pack('NNCC', 100, 100, 1, 255);
is(rewrite_audg_frame($short, enabled => 1, balance => -20), $short, 'short frame unchanged');

# 18-byte, 22-byte (sequenceNumber), and 28-byte (controllerSequenceId) packets
my $pkt18 = pack('NNCCNN', 64, 64, 1, 200, 32768, 32768);
my $pkt22 = pack('NNCCNNN', 64, 64, 1, 180, 32768, 32768, 42);
my $pkt28 = pack('NNCCNNNa6', 64, 64, 1, 150, 32768, 32768, 99, "ABCDEF");

is(length($pkt18), 18, '18-byte audg length');
is(length($pkt22), 22, '22-byte audg length');
is(length($pkt28), 28, '28-byte audg length');

# Disabled or centered -> bit-identical passthrough
is(rewrite_audg_frame($pkt18, enabled => 0, balance => -50), $pkt18, 'disabled returns identical bytes');
is(rewrite_audg_frame($pkt22, enabled => 1, balance => 0, mute_channel => 'none'), $pkt22, 'centered returns identical bytes');
is(rewrite_audg_frame($pkt28, enabled => 1, balance => 0, mute_channel => 'none'), $pkt28, 'centered 28-byte returns identical bytes');

# Rewriting preserves preamp and trailing bytes across 18/22/28-byte frames
for my $case (
	['18-byte', $pkt18, 200, ''],
	['22-byte', $pkt22, 180, pack('N', 42)],
	['28-byte', $pkt28, 150, pack('Na6', 99, 'ABCDEF')],
) {
	my ($label, $pkt, $exp_preamp, $exp_tail) = @$case;
	my $out = rewrite_audg_frame(
		$pkt,
		enabled => 1,
		balance => -50,
		curve   => 'linear',
	);
	is(length($out), length($pkt), "$label preserves frame length");
	my ($oldL, $oldR, $dvc, $preamp, $newL, $newR, $tail) = unpack('NNCCNN a*', $out);
	is($oldL, 64, "$label oldL kept at base gain");
	is($oldR, 32, "$label oldR attenuated to 50%");
	is($dvc, 1, "$label dvc preserved");
	is($preamp, $exp_preamp, "$label preamp preserved");
	is($newL, 32768, "$label newL kept at base gain");
	is($newR, 16384, "$label newR attenuated to 50%");
	is($tail, $exp_tail, "$label trailing bytes preserved");
}

# Recovery from pre-existing LMS built-in balance offset (no double attenuation)
{
	my $skewed = pack('NNCCNN', 100, 50, 1, 255, 40000, 20000);
	my $out = rewrite_audg_frame($skewed, enabled => 1, balance => 50, curve => 'linear');
	my ($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $out);
	is($oldL, 50, 'skewed recovery oldL uses max base gain 100 * 0.5');
	is($oldR, 100, 'skewed recovery oldR uses max base gain 100');
	is($newL, 20000, 'skewed recovery newL uses max base gain 40000 * 0.5');
	is($newR, 40000, 'skewed recovery newR uses max base gain 40000');
}

# Mute safety: never unmutes a muted player (even with allow_fixed_volume=1)
{
	my $muted = pack('NNCCNN', 0, 0, 1, 255, 0, 0);
	is(rewrite_audg_frame($muted, enabled => 1, balance => -50, curve => 'linear'), $muted, 'muted dvc=1 untouched');

	my $muted_fixed = pack('NNCCNN', 0, 0, 0, 255, 0, 0);
	is(
		rewrite_audg_frame($muted_fixed, enabled => 1, balance => -50, allow_fixed_volume => 1),
		$muted_fixed,
		'muted dvc=0 untouched even with allow_fixed_volume=1'
	);
}

# Fixed volume handling (dvc == 0)
{
	my $fixed = pack('NNCCNN', 128, 128, 0, 255, 65536, 65536);
	is(
		rewrite_audg_frame($fixed, enabled => 1, balance => -50, curve => 'linear', allow_fixed_volume => 0),
		$fixed,
		'fixed volume untouched by default'
	);

	my $out = rewrite_audg_frame($fixed, enabled => 1, balance => 50, curve => 'linear', allow_fixed_volume => 1);
	my ($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $out);
	is($dvc, 1, 'allow_fixed_volume switches dvc to 1');
	is($oldL, int(OLD_GAIN_MAX * 0.5 + 0.5), 'allow_fixed_volume attenuates oldL');
	is($oldR, OLD_GAIN_MAX, 'allow_fixed_volume keeps oldR at OLD_GAIN_MAX');
	is($newL, int(FIXED_ONE * 0.5 + 0.5), 'allow_fixed_volume attenuates newL');
	is($newR, FIXED_ONE, 'allow_fixed_volume keeps newR at unity FIXED_ONE');
}

# Mute channel override works even when balance == 0
{
	my $out = rewrite_audg_frame($pkt18, enabled => 1, balance => 0, mute_channel => 'left');
	my ($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $out);
	is($oldL, 0, 'mute left zeroes oldL');
	is($oldR, 64, 'mute left preserves oldR');
	is($newL, 0, 'mute left zeroes newL');
	is($newR, 32768, 'mute left preserves newR');
}

# Full right (+100) hard mutes left channel
{
	my $out = rewrite_audg_frame($pkt18, enabled => 1, balance => 100, curve => 'logarithmic', max_db => 36);
	my ($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $out);
	is($oldL, 0, '+100 zeroes oldL');
	is($oldR, 64, '+100 keeps oldR');
	is($newL, 0, '+100 zeroes newL');
	is($newR, 32768, '+100 keeps newR');
}

done_testing();
