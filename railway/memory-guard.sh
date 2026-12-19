#!/bin/bash
# memory-guard.sh: keeps one agent that parses a huge page from freezing the whole container.
# Railway sets memory.high at 7/8 of the memory limit, and some swap. A container that fills up isn't
# killed there: the kernel slows every process down to a crawl, for many minutes, and the site stops
# answering. So step in just before that point, or when everything has been waiting for memory for
# most of two seconds, and stop the largest process. All of them come back within seconds: the background worker and the web processes (huginn_worker.rb, Puma,
# entrypoint.sh). The worker goes first unless a web process is much larger, or stopping the worker
# a moment ago didn't help.
# Only shell builtins in the loop: starting a program is the first thing that stops working.
cd /sys/fs/cgroup || exit 0
read -r ceiling < memory.high || ceiling=max
[ "$ceiling" = max ] && { read -r ceiling < memory.max || ceiling=max; }
[ "$ceiling" = max ] && exit 0
ceiling=$((ceiling / 1048576))
reserve=$((ceiling / 20)) # for the program files in use, which count too
[ $reserve -lt 35 ] && reserve=35
high=$((ceiling - reserve))

exec {never}<> <(:)
last=-1000 since=0 stall_then=0
while :; do
  read -r -t 0.25 -u "$never" _
  swap=0
  { read -r _ anon && read -r _ _ && read -r _ kernel; } < memory.stat || continue
  [ -r memory.swap.current ] && read -r swap < memory.swap.current
  mb=$(((anon + kernel + swap) / 1048576))
  why="memory is at $mb of $ceiling MB"
  if [ $mb -lt $high ]; then
    # "full": microseconds in which every process was waiting for memory
    now=${EPOCHREALTIME/[.,]/}
    [ $((now - since)) -lt 2000000 ] && continue
    stalled=$stall_then
    { read -r _ && read -r _ _ _ _ stalled; } 2>/dev/null < memory.pressure
    stalled=${stalled#total=}
    share=$(((stalled - stall_then) * 100 / (now - since)))
    [ "$since" -eq 0 ] && share=0
    since=$now stall_then=$stalled
    [ $share -lt 50 ] && continue
    why="$why and every process waits for it"
  fi

  worker=
  [ -r /tmp/huginn-worker.pid ] && read -r worker < /tmp/huginn-worker.pid
  ahead=150000
  [ $((SECONDS - last)) -lt 90 ] && ahead=0
  most=0 pid= name=
  for dir in /proc/[0-9]*; do
    kb=0
    while read -r key value _; do
      case "$key" in RssAnon:) kb=$value ;; VmSwap:) kb=$((kb + value)); break ;; esac
    done 2>/dev/null < "$dir/status"
    score=$kb
    [ "${dir#/proc/}" = "$worker" ] && score=$((kb + ahead))
    [ "$score" -gt $most ] && most=$score pid=${dir#/proc/} size=$kb
  done
  [ -n "$pid" ] || continue
  name="a web process"
  [ "$pid" = "$worker" ] && name="the background worker" last=$SECONDS
  kill -KILL "$pid" 2>/dev/null
  echo "railway: $why; stopped $name ($((size / 1024)) MB), which starts again" >&2
  read -r -t 1.5 -u "$never" _
done
