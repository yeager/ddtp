#!/bin/sh
#
# $Id$
#
# Copyright (C) 2008, Felipe Augusto van de Wiel <faw@funlabs.org>
# Copyright (C) 2008, Nicolas François <nicolas.francois@centraliens.net>
#
# This program is free software; you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation; either version 2 of the License, or
# (at your option) any later version.
#
# On Debian systems, you can find the full text of the license in
# /usr/share/common-licenses/GPL-2

set -eu

TESTSUITE_DIR="./testsuite"
CHECK_SCRIPT="../checks/ddtp_i18n_check.sh"

if [ ! -d "$TESTSUITE_DIR" ]; then
	echo "The testsuite directory '$TESTSUITE_DIR' is not a directory" >&2
	exit 1
fi

find "$TESTSUITE_DIR" \( -name "*.gz" -o -name "*.bz2" -o -name "*.log" \) -delete

failures=""

prepare_testsuite () {
	pt_d="$1"
	pt_basename=$(basename "$pt_d")
	pt_dirname=$(dirname "$pt_d")
	pt_tmp=$(mktemp -d testsuite-XXXXXX)
	cp -aH "$pt_d" "$pt_tmp/test"
	cp -aH "$pt_dirname.pkgs/$pt_basename" "$pt_tmp/test.pkgs"
	find "$pt_tmp" -name ".svn" -print0 | xargs -0 rm -rf

	echo "$pt_tmp"
}

clean_testsuite () {
	ct_tmp="$1"
	rm -rf "$ct_tmp"
}

# The good testsuites must not fail
for d in $TESTSUITE_DIR/good/*; do
	tmp=$(prepare_testsuite "$d")
	if $CHECK_SCRIPT "$tmp/test" "$tmp/test.pkgs" > "$d.log" 2>&1; then
		echo " OK* $d"
	else
		echo "*NO  $d"
		failures="$failures $d"
	fi
	clean_testsuite "$tmp"
done

echo ""

# The bad testsuites must fail
for d in $TESTSUITE_DIR/bad/*; do
	tmp=$(prepare_testsuite "$d")
	if $CHECK_SCRIPT "$tmp/test" "$tmp/test.pkgs" > "$d.log" 2>&1; then
		echo "*NO  $d"
		failures="$failures $d"
	else
		echo " OK* $d"
	fi 
	clean_testsuite "$tmp"
done

echo ""

if [ -n "$failures" ]; then
	echo "The following testsuite failed: $failures"
else
	echo "No testsuites failed"
fi

