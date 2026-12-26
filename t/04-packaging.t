use strict;
use warnings;

use Test::More;
use FindBin qw($RealBin);
use File::Spec;
use File::Temp qw(tempdir);

my $root        = File::Spec->catdir($RealBin, '..');
my $plugin_dir  = File::Spec->catdir($root, 'SqueezeBalance');
my $install_xml = File::Spec->catfile($plugin_dir, 'install.xml');
my $repo_xml    = File::Spec->catfile($root, 'repo.xml');
my $strings_txt = File::Spec->catfile($plugin_dir, 'strings.txt');

# 1. Validate XML well-formedness and consistency via python3 (stdlib xml.etree)
my $xml_check = qx(python3 - "$install_xml" "$repo_xml" "$plugin_dir" <<'PY'
import os, sys, xml.etree.ElementTree as ET

install_path, repo_path, plugin_dir = sys.argv[1:4]
it = ET.parse(install_path).getroot()
rt = ET.parse(repo_path).getroot()

module = it.findtext('module', '').strip()
version = it.findtext('version', '').strip()
icon = it.findtext('icon', '').strip()
options_url = it.findtext('optionsURL', '').strip()
name_tok = it.findtext('name', '').strip()
desc_tok = it.findtext('description', '').strip()

assert module == 'Plugins::SqueezeBalance::Plugin', f'bad module: {module}'
assert version, 'missing version'
assert name_tok, 'missing name token'
assert desc_tok, 'missing description token'

plugin_el = rt.find('./plugins/plugin')
assert plugin_el is not None, 'missing <plugin> in repo.xml'
assert plugin_el.attrib.get('name') == 'SqueezeBalance', f'bad repo plugin name: {plugin_el.attrib}'
assert plugin_el.attrib.get('version') == version, f'version mismatch: {plugin_el.attrib.get("version")} != {version}'

# Verify referenced icon and optionsURL files exist inside HTML/EN/
icon_file = os.path.join(plugin_dir, 'HTML', 'EN', icon)
opts_file = os.path.join(plugin_dir, 'HTML', 'EN', options_url)
assert os.path.isfile(icon_file), f'missing icon file: {icon_file}'
assert os.path.isfile(opts_file), f'missing optionsURL file: {opts_file}'

print(f'OK {version} {name_tok} {desc_tok}')
PY
);
is($?, 0, 'install.xml and repo.xml are valid and consistent');
like($xml_check, qr/^OK /, 'XML validation returned OK');
chomp $xml_check;
my (undef, $version, $xml_name_tok, $xml_desc_tok) = split /\s+/, $xml_check;

# 2. Parse strings.txt and verify tab-indented EN entries
open my $sfh, '<', $strings_txt or die "cannot open $strings_txt: $!";
my %en_strings;
my $current_key;
while (my $line = <$sfh>) {
	$line =~ s/\r?\n$//;
	next if $line eq '' || $line =~ /^#/;
	if ($line =~ /^([A-Z0-9_]+)$/) {
		$current_key = $1;
	}
	elsif ($line =~ /^\tEN\t(.+)$/) {
		ok(defined $current_key, "EN entry has preceding key: $line");
		$en_strings{$current_key} = $1;
	}
}
close $sfh;

ok(exists $en_strings{$xml_name_tok}, "strings.txt defines $xml_name_tok");
ok(exists $en_strings{$xml_desc_tok}, "strings.txt defines $xml_desc_tok");

# 3. Verify every PLUGIN_SQUEEZEBALANCE* token referenced in .pm and .html exists in strings.txt
my @source_files = (
	File::Spec->catfile($plugin_dir, 'Plugin.pm'),
	File::Spec->catfile($plugin_dir, 'Settings.pm'),
	File::Spec->catfile($plugin_dir, 'PlayerSettings.pm'),
	File::Spec->catfile($plugin_dir, 'HTML', 'EN', 'plugins', 'SqueezeBalance', 'settings', 'basic.html'),
	File::Spec->catfile($plugin_dir, 'HTML', 'EN', 'plugins', 'SqueezeBalance', 'settings', 'player.html'),
);

my %seen_tokens;
for my $path (@source_files) {
	open my $fh, '<', $path or die "cannot open $path: $!";
	local $/;
	my $content = <$fh>;
	close $fh;
	while ($content =~ /\b(PLUGIN_SQUEEZEBALANCE(?:_[A-Z0-9_]+)?)\b/g) {
		$seen_tokens{$1} = 1;
	}
}

ok(scalar(keys %seen_tokens) >= 15, 'found expected PLUGIN_SQUEEZEBALANCE tokens');
for my $tok (sort keys %seen_tokens) {
	ok(exists $en_strings{$tok}, "strings.txt defines referenced token $tok");
}

# 4. Run scripts/package.sh into a temporary dir and verify ZIP layout
my $tmp_out = tempdir(CLEANUP => 1);
my $pkg_script = File::Spec->catfile($root, 'scripts', 'package.sh');
my $pkg_out = qx(bash "$pkg_script" --out-dir "$tmp_out" 2>&1);
is($?, 0, 'scripts/package.sh exits 0') or diag($pkg_out);

my $zip_path = File::Spec->catfile($tmp_out, "SqueezeBalance-$version.zip");
ok(-f $zip_path, "ZIP created at $zip_path");

my $listing = qx(unzip -Z1 "$zip_path");
is($?, 0, 'unzip -Z1 succeeds');
my %entries = map { chomp; $_ => 1 } split /\n/, $listing;
ok($entries{'install.xml'}, 'ZIP contains install.xml at root');
ok($entries{'Plugin.pm'}, 'ZIP contains Plugin.pm at root');
ok($entries{'Balance.pm'}, 'ZIP contains Balance.pm at root');
ok($entries{'strings.txt'}, 'ZIP contains strings.txt at root');
ok(!grep({ m{^SqueezeBalance/} } keys %entries), 'ZIP has no top-level SqueezeBalance/ wrapper directory');

done_testing();
