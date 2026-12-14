# at-lib.sh - single-writer serialization + request/response pairing for atd2.
#
# atd2 owns /dev/wwan0at0 exclusively; writers queue commands by overwriting
# /root/atd.cmd and replies append to /root/atd.log. There are exactly two
# writers in the overlay: 5g-data.sh (supervise/dial) and cp3status (rpcd
# signal query + RAT lock). They used to interleave freely: cp3status fired
# three commands back-to-back (each overwriting atd.cmd before atd2 might
# read it) then grepped the tail of the whole cumulative log, so it could
# report a stale or another writer's reply; a cp3status command landing
# inside 5g-data's at() wait polluted that window the same way.
#
# Lock: mkdir is atomic in POSIX and busybox. The flock applet is NOT
# confirmed on this image (the timeout applet is already absent), so do not
# depend on it. Owner is the pid of the holding shell; re-entrant for the
# same pid so an outer transaction (pdp_up, set_mode sequence, cp3status
# get) can hold the lock across several at_txn calls, including command
# substitution subshells (POSIX keeps the parent shell's pid there). A
# background holder must therefore be a real shell process (setsid sh -c),
# never a backgrounded subshell whose pid dies with the parent.
#
# Every wait is bounded: lock waits and reply waits both take a timeout.
ATD_CMD=${ATD_CMD:-/root/atd.cmd}
ATD_LOG=${ATD_LOG:-/root/atd.log}
AT_LOCK=${AT_LOCK:-/tmp/atd.lock.d}
# Longest legitimate hold is pdp_up (CGACT 20s + CGDATA 45s + addr polls);
# steal only well past that, or when the owner process is gone.
AT_LOCK_STALE=${AT_LOCK_STALE:-180}

at_lock_owner() { cat "$AT_LOCK/owner" 2>/dev/null; }

at_lock_steal() { # <expected-owner>: rename aside first so we never rm a
	# fresh lock another stealer just created; put it back if we grabbed one.
	mv "$AT_LOCK" "$AT_LOCK.dead.$$" 2>/dev/null || return 1
	if [ "$(cat "$AT_LOCK.dead.$$/owner" 2>/dev/null)" != "$1" ]; then
		mv "$AT_LOCK.dead.$$" "$AT_LOCK" 2>/dev/null || rm -rf "$AT_LOCK.dead.$$"
		return 1
	fi
	rm -rf "$AT_LOCK.dead.$$"
}

at_lock_acquire() { # <wait-s> -> 0 held (or already ours), 1 timeout
	[ "$(at_lock_owner)" = "$$" ] && return 0
	waited=0; empty=0
	while ! mkdir "$AT_LOCK" 2>/dev/null; do
		owner=$(at_lock_owner)
		if [ -z "$owner" ]; then
			# mkdir done, owner not written yet (or holder died in
			# between): give it a few seconds, then steal.
			empty=$((empty + 1))
			[ $empty -gt 5 ] && at_lock_steal "" && continue
		elif [ ! -d "/proc/$owner" ]; then
			at_lock_steal "$owner" && continue
		else
			now=$(date +%s); born=$(cat "$AT_LOCK/born" 2>/dev/null || echo "$now")
			[ $((now - born)) -gt "$AT_LOCK_STALE" ] && at_lock_steal "$owner" && continue
		fi
		[ "$waited" -ge "$1" ] && return 1
		sleep 1; waited=$((waited + 1))
	done
	echo $$ > "$AT_LOCK/owner"; date +%s > "$AT_LOCK/born"
	return 0
}

at_lock_release() {
	[ "$(at_lock_owner)" = "$$" ] && rm -rf "$AT_LOCK"
	return 0
}

at_txn() { # at_txn <cmd> <reply-wait-s> [lock-wait-s]
	# Writes one command under the lock and prints ONLY the log lines that
	# arrived after the write (fresh window). Returns as soon as a final
	# result (OK/ERROR/CONNECT/+CME ERROR) lands, else after reply-wait-s.
	# rc=1 (and nothing written) if the lock wait expires.
	outer=0; [ "$(at_lock_owner)" = "$$" ] && outer=1
	at_lock_acquire "${3:-30}" || return 1
	before=$(wc -l < "$ATD_LOG" 2>/dev/null || echo 0)
	printf '%s\n' "$1" > "$ATD_CMD"
	i=0
	while [ $i -lt "$2" ]; do
		if tail -n +$((before + 1)) "$ATD_LOG" 2>/dev/null | grep -v '>>' | \
		   grep -qE '(^|[^A-Z])(OK|ERROR|CONNECT)([^A-Z]|$)|\+(CME|CMS) ERROR'; then
			break
		fi
		sleep 1; i=$((i + 1))
	done
	tail -n +$((before + 1)) "$ATD_LOG" 2>/dev/null | tr -d '\r'
	[ $outer -eq 0 ] && at_lock_release
	return 0
}

at_query() { # at_query <cmd> <reply-prefix> <reply-wait-s> [lock-wait-s]
	# Prints the matching reply line from this command's own fresh window,
	# never a stale line from earlier in the log. If atd2 echoed a command
	# into the window, it must be ours; a foreign echo means the window is
	# polluted and the reply is rejected (empty, rc=1). No echo at all is
	# accepted: the lock + fresh window already pair request and response,
	# and echo behaviour for every command is not device-verified yet.
	resp=$(at_txn "$1" "$3" "${4:-30}") || return 1
	if echo "$resp" | grep -q '>>' && ! echo "$resp" | grep -qF ">> $1"; then
		return 1
	fi
	echo "$resp" | grep -a "^$2" | tail -1
}
