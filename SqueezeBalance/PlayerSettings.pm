package Plugins::SqueezeBalance::PlayerSettings;

# Squeeze-Balance - Left/Right stereo balance plugin for Lyrion Music Server.
# Copyright (c) 2026 mattkoopmans.
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License,
# version 2.

use strict;
use warnings;
use base qw(Slim::Web::Settings);

use Slim::Utils::Prefs;
use Slim::Web::HTTP::CSRF;

my $prefs = preferences('plugin.squeezebalance');

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_SQUEEZEBALANCE');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/SqueezeBalance/settings/player.html');
}

sub needsClient {
	return 1;
}

sub prefs {
	my ($class, $client) = @_;
	return () unless $client;

	Plugins::SqueezeBalance::Plugin::initClientPrefs($client);
	return ($prefs->client($client), qw(enabled balance curve maxDb muteChannel allowFixedVolume));
}

sub handler {
	my ($class, $client, $paramRef) = @_;
	if ($paramRef->{'saveSettings'}) {
		$paramRef->{'pref_enabled'}          = Plugins::SqueezeBalance::Plugin::_as_bool($paramRef->{'pref_enabled'});
		$paramRef->{'pref_allowFixedVolume'} = Plugins::SqueezeBalance::Plugin::_as_bool($paramRef->{'pref_allowFixedVolume'});
	}
	return $class->SUPER::handler($client, $paramRef);
}

sub beforeRender {
	my ($class, $paramRef, $client) = @_;
	return unless $client;

	my $state = Plugins::SqueezeBalance::Plugin::getClientState($client);
	$paramRef->{'sb_state'}        = $state;
	$paramRef->{'sb_supported'}    = $state->{supported};
	$paramRef->{'sb_bridge_player'} = $state->{bridge_player};
	$paramRef->{'sb_fixed_volume'} = $state->{digital_volume_control} ? 0 : 1;
	$paramRef->{'sb_step'}         = Plugins::SqueezeBalance::Plugin::getSliderStep();
	$paramRef->{'prefs'}->{'pref_enabled'}          = Plugins::SqueezeBalance::Plugin::_as_bool($paramRef->{'prefs'}->{'pref_enabled'});
	$paramRef->{'prefs'}->{'pref_allowFixedVolume'} = Plugins::SqueezeBalance::Plugin::_as_bool($paramRef->{'prefs'}->{'pref_allowFixedVolume'});
}

1;
