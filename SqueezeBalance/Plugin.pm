package Plugins::SqueezeBalance::Plugin;

# Squeeze-Balance - Left/Right stereo balance plugin for Lyrion Music Server.
# Copyright (c) 2026 mattkoopmans.
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License,
# version 2.

use strict;
use warnings;
use base qw(Slim::Plugin::Base);

use Scalar::Util qw(blessed looks_like_number);

use Slim::Control::Jive;
use Slim::Control::Request;
use Slim::Player::Squeezebox;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);

use Plugins::SqueezeBalance::Balance qw(
	MIN_BALANCE
	MAX_BALANCE
	DEFAULT_CURVE
	DEFAULT_MAX_DB
	DEFAULT_STEP
	MIN_MAX_DB
	MAX_MAX_DB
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

use constant ICON => 'plugins/SqueezeBalance/html/images/icon.svg';

my $prefs       = preferences('plugin.squeezebalance');
my $serverPrefs = preferences('server');

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.squeezebalance',
	defaultLevel => 'ERROR',
	description  => 'PLUGIN_SQUEEZEBALANCE',
});

my $ORIG_SEND_FRAME;
my %IN_APPLY;
my $INITIALIZED = 0;

sub getDisplayName {
	return 'PLUGIN_SQUEEZEBALANCE';
}

sub initPlugin {
	my $class = shift;

	$class->SUPER::initPlugin(@_);

	$prefs->init({
		defaultEnabled => 1,
		defaultCurve   => DEFAULT_CURVE,
		defaultMaxDb   => DEFAULT_MAX_DB,
		defaultStep    => DEFAULT_STEP,
	});

	$prefs->setValidate({ validator => 'numlimit', low => MIN_MAX_DB, high => MAX_MAX_DB }, 'defaultMaxDb');
	$prefs->setValidate({ validator => 'intlimit', low => 1, high => 25 }, 'defaultStep');
	$prefs->setValidate({ validator => 'intlimit', low => MIN_BALANCE, high => MAX_BALANCE }, 'balance');
	$prefs->setValidate({ validator => 'numlimit', low => MIN_MAX_DB, high => MAX_MAX_DB }, 'maxDb');

	$prefs->setValidate(sub {
		my ($val) = @_;
		return defined $val && $val =~ /^(?:logarithmic|constant_power|linear)$/i ? 1 : 0;
	}, 'defaultCurve', 'curve');

	$prefs->setValidate(sub {
		my ($val) = @_;
		return defined $val && $val =~ /^(?:none|left|right)$/i ? 1 : 0;
	}, 'muteChannel');

	$prefs->setChange(
		sub {
			my ($pref, $val, $client) = @_;
			return unless $client;
			applyBalance($client);
		},
		'enabled', 'balance', 'curve', 'maxDb', 'muteChannel', 'allowFixedVolume',
	);

	_installSendFrameHook();

	Slim::Control::Request::subscribe(\&_onClientEvent, [['client'], ['new', 'reconnect']]);

	# CLI / JSON-RPC API
	Slim::Control::Request::addDispatch(['squeezebalance', 'balance', '_newvalue'], [1, 0, 1, \&cmdBalance]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'balance', '?'],         [1, 1, 0, \&cmdBalance]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'slider'],               [1, 0, 1, \&cmdSlider]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'status'],               [1, 1, 1, \&cmdStatus]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'reset'],                [1, 0, 0, \&cmdReset]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'curve', '_curve'],      [1, 0, 0, \&cmdCurve]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'curve', '?'],           [1, 1, 0, \&cmdCurve]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'mutechannel', '_channel'], [1, 0, 0, \&cmdMuteChannel]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'mutechannel', '?'],     [1, 1, 0, \&cmdMuteChannel]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'nudge', '_delta'],      [1, 0, 0, \&cmdNudge]);
	Slim::Control::Request::addDispatch(['squeezebalance', 'menu', '_index', '_quantity'], [1, 1, 1, \&jiveMenu]);

	# Standard LMS mixer namespace alias
	Slim::Control::Request::addDispatch(['mixer', 'balance', '_newvalue'], [1, 0, 1, \&cmdBalance]);
	Slim::Control::Request::addDispatch(['mixer', 'balance', '?'],         [1, 1, 0, \&cmdBalance]);

	# Register Jive / Material Skin menus
	my @playerMenu = ({
		stringToken => 'PLUGIN_SQUEEZEBALANCE',
		id          => 'pluginSqueezeBalancePlayer',
		'icon-id'   => ICON,
		weight      => 15,
		actions     => {
			go => {
				player => 0,
				cmd    => ['squeezebalance', 'menu'],
			},
		},
	});
	Slim::Control::Jive::registerPluginMenu(\@playerMenu, 'settingsPlayer');

	my @settingsMenu = ({
		stringToken => 'PLUGIN_SQUEEZEBALANCE',
		id          => 'pluginSqueezeBalanceSettings',
		'icon-id'   => ICON,
		weight      => 15,
		actions     => {
			go => {
				player => 0,
				cmd    => ['squeezebalance', 'menu'],
			},
		},
	});
	Slim::Control::Jive::registerPluginMenu(\@settingsMenu, 'settings');

	if (main::WEBUI) {
		require Plugins::SqueezeBalance::Settings;
		require Plugins::SqueezeBalance::PlayerSettings;
		Plugins::SqueezeBalance::Settings->new;
		Plugins::SqueezeBalance::PlayerSettings->new;

		Slim::Web::Pages->addPageLinks('icons', { $class->getDisplayName() => ICON });
	}

	$INITIALIZED = 1;
	$log->info('Squeeze-Balance plugin initialized');
	return 1;
}

sub shutdownPlugin {
	my $class = shift;

	_restoreSendFrameHook();
	Slim::Control::Request::unsubscribe(\&_onClientEvent);
	$INITIALIZED = 0;

	if (my $super = Slim::Plugin::Base->can('shutdownPlugin')) {
		$super->($class, @_);
	}
	return 1;
}

sub _installSendFrameHook {
	return if defined $ORIG_SEND_FRAME;

	$ORIG_SEND_FRAME = \&Slim::Player::Squeezebox::sendFrame;

	no warnings 'redefine';
	*Slim::Player::Squeezebox::sendFrame = sub {
		my ($client, $type, $dataRef) = @_;

		if (
			defined $type
			&& $type eq 'audg'
			&& ref($dataRef) eq 'SCALAR'
			&& isPlayerSupported($client)
		) {
			my $cprefs = initClientPrefs($client);
			my $rewritten = rewrite_audg_frame(
				$$dataRef,
				enabled            => $cprefs->get('enabled') ? 1 : 0,
				balance            => $cprefs->get('balance'),
				curve              => $cprefs->get('curve'),
				max_db             => $cprefs->get('maxDb'),
				mute_channel       => $cprefs->get('muteChannel'),
				allow_fixed_volume => $cprefs->get('allowFixedVolume') ? 1 : 0,
			);
			$dataRef = \$rewritten;
		}

		return $ORIG_SEND_FRAME->($client, $type, $dataRef);
	};
}

sub _restoreSendFrameHook {
	return unless defined $ORIG_SEND_FRAME;

	no warnings 'redefine';
	*Slim::Player::Squeezebox::sendFrame = $ORIG_SEND_FRAME;
	undef $ORIG_SEND_FRAME;
}

sub isPlayerSupported {
	my ($client) = @_;
	return 0 unless blessed($client) && $client->isPlayer();
	return 0 unless $client->isa('Slim::Player::Squeezebox2') || $client->isa('Slim::Player::SqueezeSlave');

	my $model = $client->model() || '';
	return 0 if $model =~ /boom/i;

	return 1;
}

sub initClientPrefs {
	my ($client) = @_;
	my $cprefs = $prefs->client($client);

	$cprefs->init({
		enabled          => $prefs->get('defaultEnabled') ? 1 : 0,
		balance          => 0,
		curve            => normalize_curve($prefs->get('defaultCurve')),
		maxDb            => normalize_max_db($prefs->get('defaultMaxDb')),
		muteChannel      => 'none',
		allowFixedVolume => 0,
	});

	return $cprefs;
}

sub getSliderStep {
	my $step = $prefs->get('defaultStep');
	$step = DEFAULT_STEP unless defined $step && looks_like_number($step);
	$step = int($step + 0.5);
	$step = 1  if $step < 1;
	$step = 25 if $step > 25;
	return $step;
}

sub getClientState {
	my ($client) = @_;

	my $supported = isPlayerSupported($client);
	my $cprefs    = $client ? initClientPrefs($client) : undef;

	my $enabled            = $cprefs ? ($cprefs->get('enabled') ? 1 : 0) : 0;
	my $balance            = $cprefs ? clamp_balance($cprefs->get('balance')) : 0;
	my $curve              = $cprefs ? normalize_curve($cprefs->get('curve')) : DEFAULT_CURVE;
	my $max_db             = $cprefs ? normalize_max_db($cprefs->get('maxDb')) : DEFAULT_MAX_DB;
	my $mute_channel       = $cprefs ? normalize_mute_channel($cprefs->get('muteChannel')) : 'none';
	my $allow_fixed_volume = $cprefs ? ($cprefs->get('allowFixedVolume') ? 1 : 0) : 0;

	my $dvc = 1;
	if ($client) {
		my $raw_dvc = $serverPrefs->client($client)->get('digitalVolumeControl');
		$dvc = defined $raw_dvc ? ($raw_dvc ? 1 : 0) : 1;
	}

	my $active = ($supported && $enabled && ($balance != 0 || $mute_channel ne 'none') && ($dvc || $allow_fixed_volume)) ? 1 : 0;

	my ($mult_l, $mult_r) = compute_channel_multipliers(
		balance      => $enabled ? $balance : 0,
		curve        => $curve,
		max_db       => $max_db,
		mute_channel => $enabled ? $mute_channel : 'none',
	);

	my $left_db_num  = multiplier_to_db($mult_l);
	my $right_db_num = multiplier_to_db($mult_r);

	return {
		supported              => $supported,
		enabled                => $enabled,
		balance                => $balance,
		curve                  => $curve,
		max_db                 => $max_db,
		mute_channel           => $mute_channel,
		allow_fixed_volume     => $allow_fixed_volume,
		digital_volume_control => $dvc,
		left_gain              => $mult_l,
		right_gain             => $mult_r,
		left_pct               => int($mult_l * 100 + 0.5),
		right_pct              => int($mult_r * 100 + 0.5),
		left_db                => format_db($mult_l),
		right_db               => format_db($mult_r),
		left_db_num            => $left_db_num,
		right_db_num           => $right_db_num,
		label                  => format_balance_label($balance, $mute_channel),
		active                 => $active,
	};
}

sub applyBalance {
	my ($client) = @_;
	return unless $client;

	my $id = eval { $client->id } || "$client";
	return if $IN_APPLY{$id};
	local $IN_APPLY{$id} = 1;

	my $cprefs = initClientPrefs($client);
	my $balance      = clamp_balance($cprefs->get('balance'));
	my $mute_channel = normalize_mute_channel($cprefs->get('muteChannel'));

	if (isPlayerSupported($client) && $cprefs->get('enabled') && ($balance != 0 || $mute_channel ne 'none')) {
		my $scprefs = $serverPrefs->client($client);
		my $old_lms_balance = $scprefs->get('balance');
		if (defined $old_lms_balance && $old_lms_balance != 0) {
			$log->info("Resetting built-in LMS balance ($old_lms_balance -> 0) for $id to prevent double attenuation");
			$scprefs->set('balance', 0);
		}
	}

	if (isPlayerSupported($client)) {
		my $vol = $client->volume();
		if (defined $vol) {
			$client->volume($vol);
		}
	}

	Slim::Control::Request::notifyFromArray($client, ['squeezebalance', 'changed', $balance]);
	return 1;
}

sub _onClientEvent {
	my ($request) = @_;
	my $client = $request->client();
	return unless $client;

	initClientPrefs($client);
	applyBalance($client);
}

sub _isBalanceQuery {
	my ($request) = @_;
	return 1 if $request->isQuery([['squeezebalance', 'mixer'], ['balance']]);

	my $raw = $request->getParam('_newvalue');
	return 1 if !defined $raw || $raw eq '?';
	return 0;
}

sub cmdBalance {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $cprefs = initClientPrefs($client);

	if (_isBalanceQuery($request)) {
		my $val = clamp_balance($cprefs->get('balance'));
		$request->addResult('_balance', $val);
		$request->setStatusDone();
		return;
	}

	my $raw     = $request->getParam('_newvalue');
	my $current = clamp_balance($cprefs->get('balance'));
	my $new_val = parse_balance_value($raw, $current);

	if (!defined $new_val) {
		$request->setStatusBadParams();
		return;
	}

	$cprefs->set('balance', $new_val);
	applyBalance($client);

	$request->addResult('_balance', $new_val);
	$request->setStatusDone();
}

sub cmdSlider {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $raw = $request->getParam('valtag');
	$raw = $request->getParam('value')   unless defined $raw;
	$raw = $request->getParam('balance') unless defined $raw;
	$raw = $request->getParam('_value')  unless defined $raw;
	$raw = $request->getRequest(2)       unless defined $raw;

	my $cprefs  = initClientPrefs($client);
	my $current = clamp_balance($cprefs->get('balance'));
	my $new_val = parse_balance_value($raw, $current);

	if (!defined $new_val) {
		$request->setStatusBadParams();
		return;
	}

	$cprefs->set('balance', $new_val);
	applyBalance($client);

	$request->addResult('_balance', $new_val);
	$request->setStatusDone();
}

sub cmdStatus {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $state = getClientState($client);
	for my $k (qw(
		supported enabled balance curve max_db mute_channel
		allow_fixed_volume digital_volume_control left_gain right_gain
		left_pct right_pct left_db right_db label active
	)) {
		$request->addResult($k, $state->{$k});
	}

	$request->setStatusDone();
}

sub cmdReset {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $cprefs = initClientPrefs($client);
	$cprefs->set('balance', 0);
	$cprefs->set('muteChannel', 'none');
	applyBalance($client);

	$request->addResult('_balance', 0);
	$request->setStatusDone();
}

sub cmdCurve {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $cprefs = initClientPrefs($client);

	if ($request->isQuery([['squeezebalance'], ['curve']])) {
		$request->addResult('_curve', normalize_curve($cprefs->get('curve')));
		$request->setStatusDone();
		return;
	}

	my $raw = $request->getParam('_curve');
	if (!defined $raw || $raw eq '?') {
		$request->addResult('_curve', normalize_curve($cprefs->get('curve')));
		$request->setStatusDone();
		return;
	}

	if ($raw !~ /^(?:logarithmic|constant_power|linear)$/i) {
		$request->setStatusBadParams();
		return;
	}

	my $curve = lc($raw);
	$cprefs->set('curve', $curve);
	applyBalance($client);

	$request->addResult('_curve', $curve);
	$request->setStatusDone();
}

sub cmdMuteChannel {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $cprefs = initClientPrefs($client);

	if ($request->isQuery([['squeezebalance'], ['mutechannel']])) {
		$request->addResult('_channel', normalize_mute_channel($cprefs->get('muteChannel')));
		$request->setStatusDone();
		return;
	}

	my $raw = $request->getParam('_channel');
	if (!defined $raw || $raw eq '?') {
		$request->addResult('_channel', normalize_mute_channel($cprefs->get('muteChannel')));
		$request->setStatusDone();
		return;
	}

	if ($raw !~ /^(?:none|left|right)$/i) {
		$request->setStatusBadParams();
		return;
	}

	my $channel = lc($raw);
	$cprefs->set('muteChannel', $channel);
	applyBalance($client);

	$request->addResult('_channel', $channel);
	$request->setStatusDone();
}

sub cmdNudge {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $delta = $request->getParam('_delta');
	if (!defined $delta || !looks_like_number($delta)) {
		$request->setStatusBadParams();
		return;
	}

	my $cprefs  = initClientPrefs($client);
	my $current = clamp_balance($cprefs->get('balance'));
	my $new_val = clamp_balance($current + $delta);

	$cprefs->set('balance', $new_val);
	applyBalance($client);

	$request->addResult('_balance', $new_val);
	$request->setStatusDone();
}

sub _str {
	my ($client, $token) = @_;
	if ($client && $client->can('string')) {
		return $client->string($token);
	}
	return string($token);
}

sub jiveMenu {
	my ($request) = @_;
	my $client = $request->client();
	if (!$client) {
		$request->setStatusBadParams();
		return;
	}

	my $state = getClientState($client);
	my $step  = getSliderStep();
	my @items;

	if (!$state->{supported}) {
		push @items, {
			text => _str($client, 'PLUGIN_SQUEEZEBALANCE_UNSUPPORTED'),
			type => 'text',
		};
	}
	else {
		if (!$state->{digital_volume_control} && !$state->{allow_fixed_volume}) {
			push @items, {
				text => _str($client, 'PLUGIN_SQUEEZEBALANCE_FIXED_VOL_WARN'),
				type => 'text',
			};
		}

		push @items, {
			text       => sprintf('%s: %s (L: %s / R: %s)', _str($client, 'PLUGIN_SQUEEZEBALANCE_BALANCE'), $state->{label}, $state->{left_db}, $state->{right_db}),
			nextWindow => 'refresh',
		};

		push @items, {
			slider      => 1,
			min         => MIN_BALANCE + 0,
			max         => MAX_BALANCE + 0,
			adjust      => $step + 0,
			initial     => $state->{balance} + 0,
			sliderIcons => '',
			nextWindow  => 'refresh',
			actions     => {
				do => {
					player => 0,
					cmd    => ['squeezebalance', 'slider'],
					params => {
						valtag => 'value',
					},
				},
			},
		};

		push @items, {
			text       => _str($client, 'PLUGIN_SQUEEZEBALANCE_CENTER'),
			nextWindow => 'refresh',
			actions    => {
				go => {
					player => 0,
					cmd    => ['squeezebalance', 'reset'],
				},
			},
		};

		push @items, {
			text       => sprintf('%s (-%d)', _str($client, 'PLUGIN_SQUEEZEBALANCE_SHIFT_LEFT'), $step),
			nextWindow => 'refresh',
			actions    => {
				go => {
					player => 0,
					cmd    => ['squeezebalance', 'nudge', -$step],
				},
			},
		};

		push @items, {
			text       => sprintf('%s (+%d)', _str($client, 'PLUGIN_SQUEEZEBALANCE_SHIFT_RIGHT'), $step),
			nextWindow => 'refresh',
			actions    => {
				go => {
					player => 0,
					cmd    => ['squeezebalance', 'nudge', $step],
				},
			},
		};

		my @curves = (
			['logarithmic',    'PLUGIN_SQUEEZEBALANCE_CURVE_LOG'],
			['constant_power', 'PLUGIN_SQUEEZEBALANCE_CURVE_CP'],
			['linear',         'PLUGIN_SQUEEZEBALANCE_CURVE_LINEAR'],
		);
		for my $entry (@curves) {
			my ($curve_id, $token) = @$entry;
			push @items, {
				text       => sprintf('%s: %s', _str($client, 'PLUGIN_SQUEEZEBALANCE_CURVE'), _str($client, $token)),
				radio      => ($state->{curve} eq $curve_id ? 1 : 0),
				nextWindow => 'refresh',
				actions    => {
					go => {
						player => 0,
						cmd    => ['squeezebalance', 'curve', $curve_id],
					},
				},
			};
		}

		my @mutes = (
			['none',  'PLUGIN_SQUEEZEBALANCE_MUTE_NONE'],
			['left',  'PLUGIN_SQUEEZEBALANCE_MUTE_LEFT'],
			['right', 'PLUGIN_SQUEEZEBALANCE_MUTE_RIGHT'],
		);
		for my $entry (@mutes) {
			my ($mute_id, $token) = @$entry;
			push @items, {
				text       => sprintf('%s: %s', _str($client, 'PLUGIN_SQUEEZEBALANCE_MUTE_CHANNEL'), _str($client, $token)),
				radio      => ($state->{mute_channel} eq $mute_id ? 1 : 0),
				nextWindow => 'refresh',
				actions    => {
					go => {
						player => 0,
						cmd    => ['squeezebalance', 'mutechannel', $mute_id],
					},
				},
			};
		}
	}

	my $total = scalar @items;
	my $index = $request->getParam('_index');
	my $qty   = $request->getParam('_quantity');

	$index = 0 unless defined $index && looks_like_number($index) && $index >= 0;
	$index = int($index);
	$qty   = $total unless defined $qty && looks_like_number($qty) && $qty >= 0;
	$qty   = int($qty);

	my $end = $index + $qty - 1;
	$end = $total - 1 if $end >= $total;

	$request->addResult('offset', $index);
	$request->addResult('count', $total);

	if ($index < $total && $qty > 0) {
		my $pos = 0;
		for my $i ($index .. $end) {
			$request->setResultLoopHash('item_loop', $pos++, $items[$i]);
		}
	}

	$request->setStatusDone();
}

1;
