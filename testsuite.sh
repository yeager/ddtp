#!/bin/sh

TESTSUITE_DIR="./testsuite"
CHECK_SCRIPT="./ddtp_i18n_check.sh"

if [ ! -d $TESTSUITE_DIR ]; then
	echo "The testsuite directory '$TESTSUITE_DIR' is not a directory" >&2
	exit 1
fi

find $TESTSUITE_DIR \( -name "*.gz" -o -name "*.bz2" -o -name "SHA256SUMS" \) -delete

failures=""

# The good testsuites must not fail
for d in $TESTSUITE_DIR/good/*; do
	echo "checking $d..."
	dd=$(basename $d)
	cp -aH $d tmp
	cp -aH $TESTSUITE_DIR/good.pkgs/$dd tmp.pkgs
	find tmp tmp.pkgs -name ".svn" | xargs rm -rf
	$CHECK_SCRIPT tmp tmp.pkgs || {
		failures="$failures $d"
	}
	rm -rf tmp tmp.pkgs
done

echo ""

# The bad testsuites must fail
for d in $TESTSUITE_DIR/bad/*; do
	echo "checking $d..."
	dd=$(basename $d)
	cp -aH $d tmp
	cp -aH $TESTSUITE_DIR/bad.pkgs/$dd tmp.pkgs
	find tmp tmp.pkgs -name ".svn" | xargs rm -rf
	$CHECK_SCRIPT tmp tmp.pkgs && {
		failures="$failures $d"
	}
	rm -rf tmp tmp.pkgs
done

echo ""

if [ -n "$failures" ]; then
	echo "The following testsuite failed: $failures"
else
	echo "No testsuites failed"
fi
