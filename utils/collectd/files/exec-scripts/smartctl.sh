#!/bin/sh
# Feed smartctl data into collectd (multi-DS)
# to integrate with exec plugin of collectd
#
#   smartctl.sh <disk ID | kernel name> [driver]
#
# The disk is reported under its stable ID from disk-id.sh (serial, WWN or
# PARTUUID), so values stay with the disk when its kernel name (sda, sdb)
# changes. The device is looked up again on every round: an unplugged disk
# is skipped until it comes back. The smartctl driver comes from the map
# unless given.

HOSTNAME="${COLLECTD_HOSTNAME:-ice_nas_new}"
INTERVAL="${COLLECTD_INTERVAL:-60}"
DISKID=/usr/libexec/collectd/disk-id.sh

NAME="$1"
DRIVER_ARG="$2"

if [ -z "$NAME" ]; then
	echo "Usage: $0 <disk ID | disk_device> [driver]" >&2
	exit 1
fi

while true; do
	# "<kernel name> <id> <disk|part> <driver>"
	set -- $($DISKID get "$NAME" 2>/dev/null)
	if [ "$3" = disk ]; then
		DEV=$1 ID=$2 DRIVER=${DRIVER_ARG:-$4}
	elif [ -z "$1" ] && [ -b "/dev/$NAME" ]; then
		# no map (disk-id.sh missing): old behaviour, kernel name
		DEV=$NAME ID=$NAME DRIVER=$DRIVER_ARG
	else
		DEV=""
	fi
	[ "$DRIVER" = "-" ] && DRIVER=""

	SMART_ARGS="-j -A"
	[ -n "$DRIVER" ] && SMART_ARGS="$SMART_ARGS -d $DRIVER"

	[ -n "$DEV" ] && smartctl $SMART_ARGS "/dev/$DEV" 2>/dev/null | jq -r '
		.ata_smart_attributes.table[] |
		.id as $id |
		(("00" + ($id|tostring))[-3:]) as $id3 |
		.name as $name |
		# values with fallback to U
		(.value // "U") as $current |
		(.worst // "U") as $worst |
		(.thresh // "U") as $threshold |
		(.raw.value // "U") as $raw |

		"PUTVAL \"'$HOSTNAME'/smart-'${ID}'/smart_attribute-ctl-" +
		$id3 + "-" + $name +
		"\" interval='$INTERVAL' N:" +
		($current|tostring) + ":" +
		($worst|tostring) + ":" +
		($threshold|tostring) + ":" +
		# one raw for pretty as smartctl doesnt calculate real pretty ones as libsata tries to do:
		($raw|tostring) + ":" +
		($raw|tostring)
	'

	sleep "${INTERVAL%.*}"
done
