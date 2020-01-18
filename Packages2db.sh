#!/bin/bash -e

. "${DDTP_CONFIG_FILE}"

INPORT2DB="../Packages2db.pl"

cd "${DDTP_BASE_DIR}/Packages"

load_distribution ()
{
	distribution=$1
	parts=$2
	for part in $parts
	do
		file="Packages_${distribution}_${part}"
		transfile="Translation-en_${distribution}_${part}"

		echo `date`: ${distribution}/${part}

                if [ -r "$transfile.bz2" ] ; then
                        bunzip2 -k -f $transfile.bz2
                else
                        transfile=""
                fi
		bunzip2 -k -f $file.bz2
		echo `date`: Packages bunzip2

#		[ "$distribution" = "lliurex" ] && distribution="gaia"
		$INPORT2DB $file $distribution $transfile
		echo `date`: data in db

		rm -f $file $transfile
	done
}

#load_distribution lliurex gaia

PARTS="main contrib"
#load_distribution squeeze $PARTS
#load_distribution wheezy $PARTS
load_distribution jessie $PARTS
load_distribution stretch $PARTS
load_distribution buster $PARTS
load_distribution bullseye $PARTS

# Clear active before loading sid (which is what counts as active)
psql "${DDTP_PSQL_CONNECTION_STRING}" -c "TRUNCATE active_tb"
psql "${DDTP_PSQL_CONNECTION_STRING}" -c "TRUNCATE part_description_tb"

load_distribution sid $PARTS

# Regular vacuum to cut disk usage
psql "${DDTP_PSQL_CONNECTION_STRING}" -c "VACUUM"

cd "${DDTP_BASE_DIR}"
pg_dump "${DDTP_PSQL_CONNECTION_STRING}" | grep -v 'md5password' |  gzip > pg_dump/pg_ddts.dump.gz
cp -a pg_dump/pg_ddts.dump.gz www/source/pg_ddts_current.dump.gz

chmod 644 pg_dump/pg_ddts.dump.gz www/source/pg_ddts_current.dump.gz
