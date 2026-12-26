use strict;
use warnings;

use Test::More;
use FindBin qw($RealBin);
use lib "$RealBin/../SqueezeBalance";

BEGIN {
	require "$RealBin/../SqueezeBalance/Balance.pm";
	Plugins::SqueezeBalance::Balance->import(qw(
		MIN_BALANCE MAX_BALANCE DEFAULT_CURVE DEFAULT_MAX_DB PI
		clamp_balance parse_balance_value normalize_curve normalize_max_db
		normalize_mute_channel compute_channel_multipliers
		multiplier_to_db format_db format_balance_label
	));
}

sub approx {
	my ($got, $expected, $tol, $name) = @_;
	$tol = 1e-6 unless defined $tol;
	ok(abs($got - $expected) <= $tol, "$name (got=$got, expected=$expected)");
}

# clamp_balance
is(clamp_balance(undef), 0, 'clamp_balance(undef) == 0');
is(clamp_balance('abc'), 0, 'clamp_balance(non-numeric) == 0');
is(clamp_balance(0), 0, 'clamp_balance(0) == 0');
is(clamp_balance(-0.2), 0, 'clamp_balance(-0.2) == 0');
is(clamp_balance(25.4), 25, 'clamp_balance rounds down 25.4 -> 25');
is(clamp_balance(25.6), 26, 'clamp_balance rounds up 25.6 -> 26');
is(clamp_balance(-25.6), -26, 'clamp_balance rounds negative -25.6 -> -26');
is(clamp_balance(-150), -100, 'clamp_balance clamps below -100');
is(clamp_balance(250), 100, 'clamp_balance clamps above +100');

# parse_balance_value
is(parse_balance_value(undef, 10), undef, 'parse undef -> undef');
is(parse_balance_value('', 10), undef, 'parse empty -> undef');
is(parse_balance_value('   ', 10), undef, 'parse whitespace -> undef');
is(parse_balance_value('bogus', 10), undef, 'parse bogus -> undef');
is(parse_balance_value('center', 40), 0, 'parse center -> 0');
is(parse_balance_value('CENTRE', -40), 0, 'parse CENTRE -> 0');
is(parse_balance_value('reset', -20), 0, 'parse reset -> 0');
is(parse_balance_value('-25', 10), -25, 'parse bare -25 is absolute');
is(parse_balance_value('+25', -10), 25, 'parse bare +25 is absolute');
is(parse_balance_value('valtag:-30', 0), -30, 'parse valtag:-30 strips prefix');
is(parse_balance_value('value:45', 0), 45, 'parse value:45 strips prefix');
is(parse_balance_value('+=15', -5), 10, 'parse +=15 is relative');
is(parse_balance_value('-=15', 5), -10, 'parse -=15 is relative');
is(parse_balance_value('+=50', 80), 100, 'parse += clamps at 100');
is(parse_balance_value('-=50', -80), -100, 'parse -= clamps at -100');
is(parse_balance_value('left:10', 25), 15, 'parse left:10 shifts left');
is(parse_balance_value('right:10', -25), -15, 'parse right:10 shifts right');
is(parse_balance_value('150', 0), 100, 'parse 150 clamps to 100');
is(parse_balance_value('-150', 0), -100, 'parse -150 clamps to -100');

# normalizers
is(normalize_curve('LINEAR'), 'linear', 'normalize_curve LINEAR');
is(normalize_curve('constant_power'), 'constant_power', 'normalize_curve constant_power');
is(normalize_curve('unknown'), DEFAULT_CURVE, 'normalize_curve fallback');
is(normalize_max_db(undef), DEFAULT_MAX_DB, 'normalize_max_db undef -> default');
is(normalize_max_db(2), 6, 'normalize_max_db clamps low to 6');
is(normalize_max_db(120), 96, 'normalize_max_db clamps high to 96');
is(normalize_max_db(42), 42, 'normalize_max_db keeps 42');
is(normalize_mute_channel('LEFT'), 'left', 'normalize_mute_channel LEFT');
is(normalize_mute_channel('right'), 'right', 'normalize_mute_channel right');
is(normalize_mute_channel('invalid'), 'none', 'normalize_mute_channel fallback');

# All 3 curves: symmetry, unity headroom invariant, hard mute at +/-100
for my $curve (qw(logarithmic constant_power linear)) {
	for my $bal (-100, -75, -50, -25, -1, 0, 1, 25, 50, 75, 100) {
		my ($l, $r) = compute_channel_multipliers(balance => $bal, curve => $curve, max_db => 36);
		my ($lp, $rp) = compute_channel_multipliers(balance => -$bal, curve => $curve, max_db => 36);
		approx($l, $rp, 1e-9, "$curve symmetry L($bal)==R(" . -$bal . ")");
		approx($r, $lp, 1e-9, "$curve symmetry R($bal)==L(" . -$bal . ")");
		my $max_ch = $l >= $r ? $l : $r;
		approx($max_ch, 1.0, 1e-9, "$curve unity headroom at $bal");
		ok($l >= 0.0 && $l <= 1.0 && $r >= 0.0 && $r <= 1.0, "$curve bounds at $bal");
	}
	my ($fl_l, $fl_r) = compute_channel_multipliers(balance => -100, curve => $curve, max_db => 36);
	is($fl_l, 1.0, "$curve -100 leaves L at 1.0");
	is($fl_r, 0.0, "$curve -100 mutes R to 0.0");

	my ($fr_l, $fr_r) = compute_channel_multipliers(balance => 100, curve => $curve, max_db => 36);
	is($fr_l, 0.0, "$curve +100 mutes L to 0.0");
	is($fr_r, 1.0, "$curve +100 leaves R at 1.0");
}

# Exact midpoint checks
{
	my ($l, $r) = compute_channel_multipliers(balance => -50, curve => 'linear');
	approx($l, 1.0, 1e-9, 'linear -50 L=1.0');
	approx($r, 0.5, 1e-9, 'linear -50 R=0.5');

	($l, $r) = compute_channel_multipliers(balance => 50, curve => 'constant_power');
	approx($l, cos(PI / 4.0), 1e-9, 'constant_power +50 L=cos(pi/4)');
	approx($r, 1.0, 1e-9, 'constant_power +50 R=1.0');

	($l, $r) = compute_channel_multipliers(balance => 50, curve => 'logarithmic', max_db => 36);
	approx(multiplier_to_db($l), -18.0, 1e-6, 'logarithmic +50 max_db=36 gives -18.0 dB on L');
	approx($r, 1.0, 1e-9, 'logarithmic +50 R=1.0');
}

# Channel mute overrides
{
	my ($l, $r) = compute_channel_multipliers(balance => 0, mute_channel => 'left');
	is($l, 0.0, 'mute left zeroes L');
	is($r, 1.0, 'mute left keeps R at 1.0');

	($l, $r) = compute_channel_multipliers(balance => -30, mute_channel => 'right');
	is($l, 1.0, 'mute right keeps L at 1.0');
	is($r, 0.0, 'mute right zeroes R');
}

# multiplier_to_db & format_db
approx(multiplier_to_db(1.0), 0.0, 1e-9, 'multiplier_to_db(1.0)==0.0');
is(multiplier_to_db(0.0), undef, 'multiplier_to_db(0.0)==undef');
approx(multiplier_to_db(0.5), -6.0205999, 1e-4, 'multiplier_to_db(0.5)~=-6.02 dB');
is(format_db(1.0), '0.0 dB', 'format_db(1.0)');
is(format_db(0.0), '-inf dB', 'format_db(0.0)');
is(format_db(0.5), '-6.0 dB', 'format_db(0.5)');

# format_balance_label
is(format_balance_label(0, 'none'), 'Center (0)', 'label center');
is(format_balance_label(-25, 'none'), 'L 25', 'label L 25');
is(format_balance_label(25, 'none'), 'R 25', 'label R 25');
is(format_balance_label(-100, 'none'), 'Full Left (-100)', 'label Full Left');
is(format_balance_label(100, 'none'), 'Full Right (+100)', 'label Full Right');
is(format_balance_label(0, 'left'), 'Center (0) [Left Muted]', 'label left muted');
is(format_balance_label(15, 'right'), 'R 15 [Right Muted]', 'label right muted');

done_testing();
