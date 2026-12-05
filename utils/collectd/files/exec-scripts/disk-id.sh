#!/bin/sh
# Stable IDs for disks and partitions, for the collectd disk and smart plugins
# and smartctl.sh. Kernel names (sda, sdb1) change on plug/unplug; these don't.
#
#   disk-id.sh update        rebuild the map (collectd start, block hotplug)
#   disk-id.sh get <name>    print the map line for an ID or a kernel name
#
# Map: /var/run/collectd-diskids, one device per line:
#   <kernel name> <id> <disk|part> <smartctl driver, "-" if none works>
#
# Disk ID, first that exists:
#   1. serial number   (sysfs for NVMe/MMC, else smartctl -i; tries "-d sat"
#                       so USB bridges report the drive's own serial)
#   2. WWN             wwn-0x<16 hex digits>
#   3. partuuid-<PARTUUID> of the first partition holding a filesystem
#      (swap and empty partitions skipped), else of the first partition
# A serial or WWN gets the drive's vendor and model in front:
# <vendor>_<model>_<serial>, e.g. Micron_MTFDDAV256TBN-1AR15ABHA_UFZNP01ZRAGMUQ.
# Models that don't start with the vendor's name get it from a table of
# model prefixes.
# A disk with none of these keeps its kernel name.
#
# Partition ID, first that exists and no other present partition shares:
#   1. partition name  (GPT PARTLABEL)
#   2. filesystem label
#   3. part-<PARTUUID>
#   4. <disk ID>-part<N>

MAP=/var/run/collectd-diskids
LOCK=/var/lock/collectd-diskids.lock

clean() {
	# trim, and keep only characters safe in RRD file names
	echo "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/[^A-Za-z0-9._-]/_/g'
}

# smartctl identity of /dev/$1: prints "<driver> <serial> <model> <wwn>",
# "-" for each one missing
smart_ident() {
	local drv out
	command -v smartctl >/dev/null && command -v jq >/dev/null || return 1
	for drv in auto sat; do
		out=$(smartctl -i -j -d $drv "/dev/$1" 2>/dev/null | jq -r '
			[ (.serial_number // "-"),
			  # one word; OpenWrt jq has no regex functions
			  ((.model_name // "") | split(" ") | map(select(. != ""))
			     | join("_") | if . == "" then "-" else . end),
			  (if .wwn and .wwn.naa > 0
			   then "\(.wwn.naa) \(.wwn.oui) \(.wwn.id)" else "-" end)
			] | join(" ")') || continue
		# neither serial nor WWN: try the next driver
		case "$out" in ""|"- "*" -") continue ;; esac
		echo "$drv $out"
		return 0
	done
	return 1
}

part_num() {
	cat "/sys/class/block/$1/partition" 2>/dev/null
}

# partitions of disk $1 in partition-number order
partitions() {
	local p
	for p in /sys/block/$1/$1*; do
		[ -f "$p/partition" ] && echo "$(part_num ${p##*/}) ${p##*/}"
	done | sort -n | cut -d' ' -f2
}

partuuid_id() {
	local p type uuid first=""
	for p in $(partitions "$1"); do
		uuid=$(blkid -s PARTUUID -o value "/dev/$p" 2>/dev/null)
		[ -n "$uuid" ] || continue
		[ -n "$first" ] || first=$uuid
		type=$(blkid -s TYPE -o value "/dev/$p" 2>/dev/null)
		case "$type" in ""|swap) continue ;; esac
		echo "partuuid-$uuid"
		return 0
	done
	[ -n "$first" ] && echo "partuuid-$first"
}

# names a partition can go by: PARTLABEL, then filesystem LABEL
part_names() {
	local tag
	for tag in PARTLABEL LABEL; do
		clean "$(blkid -s $tag -o value "/dev/$1" 2>/dev/null)"
	done | grep -v '^$' | awk '!seen[$0]++'
}

# $1 partition, $2 disk ID, $3 file with the names of all present partitions
part_id() {
	local name uuid
	for name in $(part_names "$1"); do
		[ "$(grep -cxF "$name" "$3")" = 1 ] && { echo "$name"; return; }
	done
	uuid=$(clean "$(blkid -s PARTUUID -o value "/dev/$1" 2>/dev/null)")
	if [ -n "$uuid" ]; then echo "part-$uuid"; else echo "$2-part$(part_num $1)"; fi
}

# vendor_model <cleaned model>: the model with the vendor in front
vendor_model() {
	local v=""
	case "$1" in
		*_*)                   echo "$1"; return ;;   # "KINGSTON SKC2500M82000G"
		TS*)                   v=Transcend ;;
		MTFD*)                 v=Micron ;;
		CT*)                   v=Crucial ;;
		MZ*)                   v=Samsung ;;
		SSDSC*|SSDPE*)         v=Intel ;;
		SDSSD*)                v=SanDisk ;;
		ST[0-9]*)              v=Seagate ;;
		WD*)                   v=WDC ;;
		HGST*|HUS*|HDS*|HTS*)  v=HGST ;;
		SA400*|SKC*|SUV*)      v=KINGSTON ;;
	esac
	echo "${v:+${v}_}$1"
}

disk_id() {
	local k=$1 serial="" drv="-" model="" ident naa oui id
	serial=$(clean "$(cat /sys/block/$k/device/serial 2>/dev/null)")
	if ident=$(smart_ident "$k"); then
		set -- $ident
		drv=$1
		[ -n "$serial" ] || [ "$2" = "-" ] || serial=$(clean "$2")
		[ "$3" = "-" ] || model=$(clean "$3")
		if [ -z "$serial" ] && [ "$4" != "-" ]; then
			naa=$4 oui=$5 id=$6
			serial=$(printf 'wwn-0x%x%06x%09x' "$naa" "$oui" "$id")
		fi
	fi
	# the drive's own model (smartctl), else sysfs; not for USB bridges,
	# whose sysfs model is the bridge's
	[ -n "$model" ] || [ "$drv" != auto ] ||
		model=$(clean "$(cat /sys/block/$k/device/model 2>/dev/null)")
	[ -n "$serial" ] && [ -n "$model" ] && serial="$(vendor_model "$model")_$serial"
	[ -n "$serial" ] || serial=$(partuuid_id "$k")
	echo "${serial:-$k} $drv"
}

update() {
	local d k id drv p tmp=$MAP.$$ names=$MAP.names.$$ seen=" "
	for p in $(awk '$4 ~ /[0-9]$/ { print $4 }' /proc/partitions); do
		[ -f "/sys/class/block/$p/partition" ] && part_names "$p"
	done > "$names"
	for d in /sys/block/*; do
		k=${d##*/}
		case "$k" in
			sd*|hd*|vd*|nvme*n*|mmcblk*) ;;
			*) continue ;;
		esac
		case "$k" in mmcblk*boot*|mmcblk*rpmb) continue ;; esac
		set -- $(disk_id "$k")
		id=$1 drv=$2
		# two devices with the same ID (cloned disks, bad bridges): keep both apart
		case "$seen" in *" $id "*) id="$id-$k" ;; esac
		seen="$seen$id "
		echo "$k $id disk $drv"
		for p in $(partitions "$k"); do
			echo "$p $(part_id "$p" "$id" "$names") part $drv"
		done
	done > "$tmp"
	rm -f "$names"
	mv "$tmp" "$MAP"
}

case "$1" in
	update)
		mkdir -p "${MAP%/*}" "${LOCK%/*}"
		exec 9>"$LOCK"
		flock 9
		update
		;;
	get)
		[ -n "$2" ] || { echo "usage: $0 get <id|kernel name>" >&2; exit 1; }
		[ -f "$MAP" ] || "$0" update
		awk -v n="$2" '$1 == n || $2 == n { print; found = 1; exit } END { exit !found }' "$MAP"
		;;
	*)
		echo "usage: $0 update | get <id|kernel name>" >&2
		exit 1
		;;
esac
