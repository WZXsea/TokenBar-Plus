#!/bin/sh
set -eu

script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
publisher="$script_directory/antigravity_quota_statusline"
settings=$(/usr/bin/perl -MJSON::PP -e '
    my $publisher = shift;
    my $quote = chr(39);
    $publisher =~ s/$quote/$quote . chr(34) . $quote . chr(34) . $quote/ge;
    print encode_json({statusLine => {
        type => "command", command => "$quote$publisher$quote",
        enabled => JSON::PP::true, stack_with_default => JSON::PP::true
    }});
' "$publisher")

exec "${ANTIGRAVITY_CLI:-agy}" --settings "$settings" "$@"
