use strict;
use warnings;

use Test::More;
use FindBin qw($RealBin);
use File::Spec;
use File::Temp qw(tempdir);

# Mount SqueezeBalance/ under a temporary Plugins/ tree so Perl resolves
# Plugins::SqueezeBalance::* cleanly without touching the repo.
my $tmp_inc = tempdir(CLEANUP => 1);
mkdir File::Spec->catdir($tmp_inc, 'Plugins') or die "mkdir failed: $!";
symlink File::Spec->catdir($RealBin, '..', 'SqueezeBalance'),
	File::Spec->catdir($tmp_inc, 'Plugins', 'SqueezeBalance')
	or die "symlink failed: $!";
unshift @INC, $tmp_inc;

# --- Minimal in-memory LMS mocks ---
our @SENT_FRAMES;
our @REGISTERED_MENUS;
our %DISPATCH;
our @SUBSCRIPTIONS;
our @NOTIFICATIONS;
our %PAGE_LINKS;
our %PREFS_STORE;
our $STRINGS = {};

sub main::WEBUI { 1 }

{
	package MockLog;
	sub new { bless {}, shift }
	sub info {}
	sub debug {}
	sub warn {}
	sub error {}
	sub is_debug { 0 }
}

{
	package Slim::Utils::Log;
	$INC{'Slim/Utils/Log.pm'} = 1;
	sub addLogCategory { return MockLog->new }
}

{
	package MockPrefClient;
	sub new {
		my ($class, $ns, $id) = @_;
		$main::PREFS_STORE{$ns}{clients}{$id} ||= {};
		return bless { ns => $ns, id => $id }, $class;
	}
	sub init {
		my ($self, $defaults) = @_;
		my $h = $main::PREFS_STORE{$self->{ns}}{clients}{$self->{id}};
		for my $k (keys %$defaults) {
			$h->{$k} = $defaults->{$k} unless exists $h->{$k};
		}
	}
	sub get {
		my ($self, $k) = @_;
		return $main::PREFS_STORE{$self->{ns}}{clients}{$self->{id}}{$k};
	}
	sub set {
		my ($self, $k, $v) = @_;
		$main::PREFS_STORE{$self->{ns}}{clients}{$self->{id}}{$k} = $v;
		if (my $cbs = $main::PREFS_STORE{$self->{ns}}{callbacks}{$k}) {
			my $client = $main::PREFS_STORE{_clients}{$self->{id}};
			for my $cb (@$cbs) {
				$cb->($k, $v, $client);
			}
		}
		return ($v, 1);
	}
}

{
	package MockPrefsNS;
	sub new {
		my ($class, $ns) = @_;
		$main::PREFS_STORE{$ns} ||= { global => {}, clients => {}, callbacks => {}, validators => {} };
		return bless { ns => $ns }, $class;
	}
	sub init {
		my ($self, $defaults) = @_;
		my $g = $main::PREFS_STORE{$self->{ns}}{global};
		for my $k (keys %$defaults) {
			$g->{$k} = $defaults->{$k} unless exists $g->{$k};
		}
	}
	sub get {
		my ($self, $k) = @_;
		return $main::PREFS_STORE{$self->{ns}}{global}{$k};
	}
	sub set {
		my ($self, $k, $v) = @_;
		$main::PREFS_STORE{$self->{ns}}{global}{$k} = $v;
		return ($v, 1);
	}
	sub setValidate {
		my ($self, $validator, @names) = @_;
		for my $n (@names) {
			$main::PREFS_STORE{$self->{ns}}{validators}{$n} = $validator;
		}
	}
	sub setChange {
		my ($self, $cb, @names) = @_;
		for my $n (@names) {
			push @{ $main::PREFS_STORE{$self->{ns}}{callbacks}{$n} }, $cb;
		}
	}
	sub client {
		my ($self, $client) = @_;
		my $id = $client->id;
		$main::PREFS_STORE{_clients}{$id} = $client;
		return MockPrefClient->new($self->{ns}, $id);
	}
}

{
	package Slim::Utils::Prefs;
	$INC{'Slim/Utils/Prefs.pm'} = 1;
	use Exporter qw(import);
	our @EXPORT = qw(preferences);
	my %NS;
	sub preferences {
		my ($name) = @_;
		$NS{$name} ||= MockPrefsNS->new($name);
		return $NS{$name};
	}
}

{
	package Slim::Utils::Strings;
	$INC{'Slim/Utils/Strings.pm'} = 1;
	use Exporter qw(import);
	our @EXPORT_OK = qw(string);
	sub string {
		my ($token) = @_;
		return $main::STRINGS->{$token} || $token;
	}
}

{
	package Slim::Plugin::Base;
	$INC{'Slim/Plugin/Base.pm'} = 1;
	sub initPlugin {}
	sub _pluginDataFor { return {} }
}

{
	package Slim::Web::HTTP::CSRF;
	$INC{'Slim/Web/HTTP/CSRF.pm'} = 1;
	sub protectName { $_[1] }
	sub protectURI  { $_[1] }
}

{
	package Slim::Web::Pages;
	$INC{'Slim/Web/Pages.pm'} = 1;
	sub addPageLinks {
		my ($class, $cat, $hash) = @_;
		$main::PAGE_LINKS{$cat}{$_} = $hash->{$_} for keys %$hash;
	}
}

{
	package Slim::Web::Settings;
	$INC{'Slim/Web/Settings.pm'} = 1;
	our @INSTANCES;
	sub new {
		my ($class) = @_;
		push @INSTANCES, $class;
		return bless {}, $class;
	}
}

{
	package Slim::Control::Jive;
	$INC{'Slim/Control/Jive.pm'} = 1;
	sub registerPluginMenu {
		my ($menu, $node) = @_;
		push @main::REGISTERED_MENUS, { node => $node, menu => $menu };
	}
}

{
	package MockRequest;
	sub new {
		my ($class, %args) = @_;
		return bless {
			client   => $args{client},
			cmd      => $args{cmd} || [],
			params   => $args{params} || {},
			is_query => $args{is_query} || 0,
			results  => {},
			loops    => {},
			status   => undef,
		}, $class;
	}
	sub client { $_[0]->{client} }
	sub getParam { $_[0]->{params}{$_[1]} }
	sub getRequest { $_[0]->{cmd}[$_[1]] }
	sub isQuery { $_[0]->{is_query} }
	sub addResult { $_[0]->{results}{$_[1]} = $_[2] }
	sub setResultLoopHash {
		my ($self, $loop, $idx, $hash) = @_;
		$self->{loops}{$loop}[$idx] = $hash;
	}
	sub setStatusDone { $_[0]->{status} = 'done' }
	sub setStatusBadParams { $_[0]->{status} = 'badparams' }
	sub results { $_[0]->{results} }
	sub loop { $_[0]->{loops}{$_[1]} || [] }
	sub status { $_[0]->{status} }
}

{
	package Slim::Control::Request;
	$INC{'Slim/Control/Request.pm'} = 1;
	sub addDispatch {
		my ($cmd_ref, $spec) = @_;
		my $key = join(' ', @$cmd_ref);
		$main::DISPATCH{$key} = $spec;
	}
	sub subscribe {
		my ($cb, $filter) = @_;
		push @main::SUBSCRIPTIONS, { cb => $cb, filter => $filter };
	}
	sub unsubscribe {
		my ($cb) = @_;
		@main::SUBSCRIPTIONS = grep { $_->{cb} != $cb } @main::SUBSCRIPTIONS;
	}
	sub notifyFromArray {
		my ($client, $arr) = @_;
		push @main::NOTIFICATIONS, { client => $client->id, cmd => $arr };
	}
}

{
	package Slim::Player::Squeezebox;
	$INC{'Slim/Player/Squeezebox.pm'} = 1;
	sub isPlayer { 1 }
	sub id { $_[0]->{id} }
	sub model { $_[0]->{model} }
	sub string { Slim::Utils::Strings::string($_[1]) }
	sub volume {
		my ($self, $new_vol) = @_;
		if (defined $new_vol) {
			$self->{vol} = $new_vol;
			my $dvc = Slim::Utils::Prefs::preferences('server')->client($self)->get('digitalVolumeControl');
			$dvc = 1 unless defined $dvc;
			my $lms_bal = Slim::Utils::Prefs::preferences('server')->client($self)->get('balance') || 0;
			my $base_new = $new_vol <= 0 ? 0 : 32768;
			my $base_old = $new_vol <= 0 ? 0 : 64;
			my $l_fac = $lms_bal > 0 ? (25 - $lms_bal) / 25 : 1;
			my $r_fac = $lms_bal < 0 ? (25 + $lms_bal) / 25 : 1;
			my $data = pack('NNCCNN',
				int($base_old * $l_fac), int($base_old * $r_fac),
				$dvc, 255,
				int($base_new * $l_fac), int($base_new * $r_fac),
			);
			$self->sendFrame('audg', \$data);
		}
		return $self->{vol};
	}
	sub sendFrame {
		my ($self, $type, $dataRef) = @_;
		push @main::SENT_FRAMES, { id => $self->id, type => $type, data => $$dataRef };
	}
}

{
	package Slim::Player::Squeezebox2;
	our @ISA = qw(Slim::Player::Squeezebox);
	$INC{'Slim/Player/Squeezebox2.pm'} = 1;
}

{
	package Slim::Player::SqueezeSlave;
	our @ISA = qw(Slim::Player::Squeezebox);
	$INC{'Slim/Player/SqueezeSlave.pm'} = 1;
}

{
	package Slim::Player::HTTP;
	$INC{'Slim/Player/HTTP.pm'} = 1;
	sub isPlayer { 1 }
	sub id { $_[0]->{id} }
	sub model { 'http' }
	sub string { Slim::Utils::Strings::string($_[1]) }
	sub volume { $_[0]->{vol} }
}

my $orig_send_frame = \&Slim::Player::Squeezebox::sendFrame;

require Plugins::SqueezeBalance::Plugin;
Plugins::SqueezeBalance::Plugin->initPlugin();
# Verify idempotent re-init does not double-wrap sendFrame
my $hooked_send_frame = \&Slim::Player::Squeezebox::sendFrame;
Plugins::SqueezeBalance::Plugin->initPlugin();
is(\&Slim::Player::Squeezebox::sendFrame, $hooked_send_frame, 'sendFrame hook is idempotent');

# Check CLI dispatches
for my $key (
	'squeezebalance balance _newvalue',
	'squeezebalance balance ?',
	'squeezebalance slider',
	'squeezebalance status',
	'squeezebalance reset',
	'squeezebalance curve _curve',
	'squeezebalance curve ?',
	'squeezebalance mutechannel _channel',
	'squeezebalance mutechannel ?',
	'squeezebalance nudge _delta',
	'squeezebalance menu _index _quantity',
	'mixer balance _newvalue',
	'mixer balance ?',
) {
	ok(exists $DISPATCH{$key}, "dispatch registered: $key");
}

# Check Jive / Material Skin menu registration
my @nodes = map { $_->{node} } @REGISTERED_MENUS;
ok((grep { $_ eq 'settingsPlayer' } @nodes), 'registered in settingsPlayer node');
ok((grep { $_ eq 'settings' } @nodes), 'registered in settings node');

# Check Settings & PlayerSettings registration and metadata
is(Plugins::SqueezeBalance::Settings->needsClient(), 0, 'Settings needsClient is 0');
is(Plugins::SqueezeBalance::PlayerSettings->needsClient(), 1, 'PlayerSettings needsClient is 1');
ok(exists $PAGE_LINKS{icons}{PLUGIN_SQUEEZEBALANCE}, 'icon page link registered');

my $player = bless { id => 'aa:bb:cc:dd:ee:01', model => 'squeezelite', vol => 60 }, 'Slim::Player::Squeezebox2';
my $boom   = bless { id => 'aa:bb:cc:dd:ee:02', model => 'boom',        vol => 60 }, 'Slim::Player::Squeezebox2';
my $http   = bless { id => 'aa:bb:cc:dd:ee:03', model => 'http',        vol => 60 }, 'Slim::Player::HTTP';

ok(Plugins::SqueezeBalance::Plugin::isPlayerSupported($player), 'squeezelite supported');
ok(!Plugins::SqueezeBalance::Plugin::isPlayerSupported($boom), 'boom excluded');
ok(!Plugins::SqueezeBalance::Plugin::isPlayerSupported($http), 'HTTP client excluded');

# Set stale LMS built-in balance to confirm auto-reset
Slim::Utils::Prefs::preferences('server')->client($player)->set('balance', 10);

sub run_cmd {
	my ($key, %args) = @_;
	my $spec = $DISPATCH{$key} or die "missing dispatch $key";
	my $req = MockRequest->new(%args);
	$spec->[3]->($req);
	return $req;
}

# squeezebalance balance -50 with linear curve
@SENT_FRAMES = ();
my $rc = run_cmd('squeezebalance curve _curve', client => $player, params => { _curve => 'linear' });
is($rc->status, 'done', 'curve set done');
is($rc->results->{_curve}, 'linear', 'curve set linear');

@SENT_FRAMES = ();
my $rb = run_cmd('squeezebalance balance _newvalue', client => $player, params => { _newvalue => '-50' });
is($rb->status, 'done', 'balance -50 done');
is($rb->results->{_balance}, -50, 'balance result -50');
is(Slim::Utils::Prefs::preferences('server')->client($player)->get('balance'), 0, 'built-in LMS balance reset to 0');
ok(scalar(@SENT_FRAMES) >= 1, 'audg frame emitted on balance change');
my ($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $SENT_FRAMES[-1]{data});
is($newL, 32768, 'newL stays 32768 at balance -50');
is($newR, 16384, 'newR attenuated to 16384 at balance -50 linear');

# mixer balance alias
my $rm = run_cmd('mixer balance _newvalue', client => $player, params => { _newvalue => '25' });
is($rm->results->{_balance}, 25, 'mixer balance sets 25');
my $rmq = run_cmd('mixer balance ?', client => $player, is_query => 1);
is($rmq->results->{_balance}, 25, 'mixer balance ? returns 25');

# slider command with valtag and value params
my $rs1 = run_cmd('squeezebalance slider', client => $player, params => { valtag => '-25' });
is($rs1->results->{_balance}, -25, 'slider valtag:-25 works');
my $rs2 = run_cmd('squeezebalance slider', client => $player, params => { value => '30' });
is($rs2->results->{_balance}, 30, 'slider value:30 works');

# nudge command
my $rn = run_cmd('squeezebalance nudge _delta', client => $player, params => { _delta => -10 });
is($rn->results->{_balance}, 20, 'nudge -10 from 30 -> 20');

# mutechannel command
@SENT_FRAMES = ();
my $rmc = run_cmd('squeezebalance mutechannel _channel', client => $player, params => { _channel => 'left' });
is($rmc->results->{_channel}, 'left', 'mutechannel left set');
(undef, undef, undef, undef, $newL, $newR) = unpack('NNCCNN', $SENT_FRAMES[-1]{data});
is($newL, 0, 'mutechannel left zeroes newL');
is($newR, 32768, 'mutechannel left preserves newR');

# status command
my $rst = run_cmd('squeezebalance status', client => $player, is_query => 1);
is($rst->results->{supported}, 1, 'status supported == 1');
is($rst->results->{balance}, 20, 'status balance == 20');
is($rst->results->{mute_channel}, 'left', 'status mute_channel == left');
is($rst->results->{left_db}, '-inf dB', 'status left_db == -inf dB');
is($rst->results->{right_db}, '0.0 dB', 'status right_db == 0.0 dB');

# PlayerSettings::beforeRender
my %param_ref;
Plugins::SqueezeBalance::PlayerSettings->beforeRender(\%param_ref, $player);
is($param_ref{sb_supported}, 1, 'beforeRender sb_supported');
is($param_ref{sb_fixed_volume}, 0, 'beforeRender sb_fixed_volume');
is($param_ref{sb_state}{balance}, 20, 'beforeRender sb_state balance');

# jiveMenu produces Material Skin / Jive slider item with numeric fields
my $rmenu = run_cmd('squeezebalance menu _index _quantity', client => $player, is_query => 1, params => { _index => 0, _quantity => 50 });
is($rmenu->status, 'done', 'menu query done');
my $items = $rmenu->loop('item_loop');
my ($slider) = grep { $_->{slider} } @$items;
ok(defined $slider, 'menu contains slider item');
is($slider->{min}, -100, 'slider min == -100');
is($slider->{max}, 100, 'slider max == 100');
is($slider->{adjust}, 5, 'slider adjust == 5');
is($slider->{initial}, 20, 'slider initial == 20');
is_deeply($slider->{actions}{do}{cmd}, ['squeezebalance', 'slider'], 'slider action command');
is($slider->{actions}{do}{params}{valtag}, 'value', 'slider valtag param');

# reset command
my $rr = run_cmd('squeezebalance reset', client => $player);
is($rr->results->{_balance}, 0, 'reset balance == 0');
my $rst2 = run_cmd('squeezebalance status', client => $player, is_query => 1);
is($rst2->results->{mute_channel}, 'none', 'reset clears muteChannel');

# Boom player audg frames are left untouched
@SENT_FRAMES = ();
Slim::Utils::Prefs::preferences('plugin.squeezebalance')->client($boom)->set('balance', -80);
$boom->volume(60);
is(scalar(@SENT_FRAMES), 1, 'boom emits frame');
($oldL, $oldR, $dvc, $preamp, $newL, $newR) = unpack('NNCCNN', $SENT_FRAMES[-1]{data});
is($newL, 32768, 'boom newL untouched');
is($newR, 32768, 'boom newR untouched');

# Unsupported player menu shows notice and no slider
my $rbmenu = run_cmd('squeezebalance menu _index _quantity', client => $boom, is_query => 1, params => { _index => 0, _quantity => 50 });
my $bitems = $rbmenu->loop('item_loop');
is(scalar(grep { $_->{slider} } @$bitems), 0, 'unsupported player menu has no slider');
is($bitems->[0]{text}, 'PLUGIN_SQUEEZEBALANCE_UNSUPPORTED', 'unsupported player menu shows warning');

# shutdownPlugin restores original sendFrame
Plugins::SqueezeBalance::Plugin->shutdownPlugin();
is(\&Slim::Player::Squeezebox::sendFrame, $orig_send_frame, 'shutdownPlugin restores sendFrame');

done_testing();
