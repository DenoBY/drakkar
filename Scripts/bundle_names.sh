#!/bin/sh
# Keeps file names a copy can change out of the bundle. An accented letter has two Unicode spellings, one character or
# a letter and a mark; an install on macOS 27.3 was found with the other spelling than the signature seals, and macOS
# calls such an app damaged.
#
# Usage: Scripts/bundle_names.sh plain <folder>   drops the accents from the names in the folder
#        Scripts/bundle_names.sh check <folder>   fails if a name in the folder has two spellings
set -eu

if [ $# -ne 2 ] || [ ! -d "$2" ]; then
    echo "Usage: Scripts/bundle_names.sh plain|check <folder>" >&2
    exit 64
fi
case $1 in
    plain | check) ;;
    *)
        echo "plain or check, not $1." >&2
        exit 64
        ;;
esac

/usr/bin/perl - "$1" "$2" <<'PERL'
use strict;
use warnings;
use Encode qw(decode encode);
use File::Find;
use Unicode::Normalize qw(NFC NFD);

my ($mode, $folder) = @ARGV;
my @unstable;
finddepth({ no_chdir => 1, wanted => sub {
    my ($parent, $name) = $File::Find::name =~ m{^(.*)/([^/]+)$} or return;
    my $text = decode('UTF-8', $name);
    push @unstable, [$parent, $name, $text] if NFC($text) ne NFD($text);
} }, $folder);

for my $entry (@unstable) {
    my ($parent, $name, $text) = @$entry;
    if ($mode eq 'check') {
        print STDERR "$parent/$name: a copy can change the spelling of this name and break the signature.\n";
        next;
    }
    (my $plain = NFD($text)) =~ s/\p{Mn}//g;
    my $target = "$parent/" . encode('UTF-8', $plain);
    die "$parent/$name: $target is already there.\n" if -e $target;
    rename("$parent/$name", $target) or die "$parent/$name: $!\n";
}
exit($mode eq 'check' && @unstable ? 1 : 0);
PERL
