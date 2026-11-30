#!/bin/sh
# Closes a Nexus that runs from this checkout before the build replaces app/Nexus, as the Windows build does.
# A Nexus started from another folder is left alone. It gets SIGTERM and quits as from the tray menu;
# after 10 seconds without quitting it is killed.
app="$(readlink -f "$1" 2>/dev/null || echo "$1")"
pids=""
for exe in /proc/[0-9]*/exe; do
    target="$(readlink "$exe" 2>/dev/null)" || continue
    # A Nexus whose binary was already replaced shows it as "(deleted)".
    case "$target" in
        "$app"|"$app (deleted)") pid="${exe#/proc/}"; pids="$pids ${pid%/exe}" ;;
    esac
done
[ -z "$pids" ] && exit 0
for pid in $pids; do
    echo "Closing Nexus (process $pid) so the build can replace it."
    kill -TERM "$pid" 2>/dev/null
done
waited=0
while [ $waited -lt 100 ]; do
    alive=""
    for pid in $pids; do
        kill -0 "$pid" 2>/dev/null && alive="$alive $pid"
    done
    [ -z "$alive" ] && exit 0
    sleep 0.1
    waited=$((waited + 1))
done
for pid in $alive; do
    kill -KILL "$pid" 2>/dev/null
done
exit 0
