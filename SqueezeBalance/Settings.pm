package Plugins::SqueezeBalance::Settings;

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
	return Slim::Web::HTTP::CSRF->protectURI('plugins/SqueezeBalance/settings/basic.html');
}

sub needsClient {
	return 0;
}

sub prefs {
	return ($prefs, qw(defaultEnabled defaultCurve defaultMaxDb defaultStep));
}

sub handler {
	my ($class, $client, $paramRef) = @_;
	if ($paramRef->{'saveSettings'}) {
		$paramRef->{'pref_defaultEnabled'} = Plugins::SqueezeBalance::Plugin::_as_bool($paramRef->{'pref_defaultEnabled'});
	}
	return $class->SUPER::handler($client, $paramRef);
}

1;
