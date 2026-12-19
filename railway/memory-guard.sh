#!/bin/bash
# memory-guard.sh LIMIT_MB
# One agent that parses a huge page can fill the container. The kernel then doesn't always kill
# something: with a little file cache left to reclaim, every process can crawl for many minutes and
# the site stops answering. So step in just before that point and stop the largest process. All of
# them come back within seconds: the background worker and the web processes (huginn_worker.rb,
# Puma, entrypoint.sh). The worker goes first unless a web process is much larger, or stopping the
# worker a moment ago didn't help.
# Only shell builtins in the loop: starting a program is the first thing that stops working.
limit=$1
reserve=$((limit * 15 / 100))
[ $reserve -lt 90 ] && reserve=90
[ $reserve -gt 200 ] && reserve=200
high=$((limit - reserve))

exec {never}<> <(:)
last=-1000
while :; do
  read -r -t 0.25 -u "$never" _
  read -r _ anon < /sys/fs/cgroup/memory.stat || continue
  mb=$((anon / 1048576))
  [ $mb -lt $high ] && continue

  worker=
  [ -r /tmp/huginn-worker.pid ] && read -r worker < /tmp/huginn-worker.pid
  ahead=150000
  [ $((SECONDS - last)) -lt 90 ] && ahead=0
  most=0 pid= name=
  for dir in /proc/[0-9]*; do
    kb=0
    while read -r key value _; do [ "$key" = RssAnon: ] && { kb=$value; break; }; done 2>/dev/null < "$dir/status"
    score=$kb
    [ "${dir#/proc/}" = "$worker" ] && score=$((kb + ahead))
    [ "$score" -gt $most ] && most=$score pid=${dir#/proc/} size=$kb
  done
  [ -n "$pid" ] || continue
  name="a web process"
  [ "$pid" = "$worker" ] && name="the background worker" last=$SECONDS
  kill -KILL "$pid" 2>/dev/null
  echo "railway: memory is at $mb of $limit MB; stopped $name ($((size / 1024)) MB), which starts again" >&2
  read -r -t 1.5 -u "$never" _
done
