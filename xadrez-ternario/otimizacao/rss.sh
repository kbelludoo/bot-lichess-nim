#!/bin/bash
mkfifo /tmp/rss-in-$$ 2>/dev/null
"$@" < /tmp/rss-in-$$ > /tmp/rss-out-$$ 2>&1 &
pid=$!
exec 3> /tmp/rss-in-$$
printf "uci\nisready\n" >&3
sleep 1
echo "RSS repouso KB: $(grep VmRSS /proc/$pid/status | awk '{print $2}')"
printf "position startpos\ngo nodes 2000000\n" >&3
sleep 1
echo "RSS buscando KB: $(grep VmRSS /proc/$pid/status | awk '{print $2}')"
printf "quit\n" >&3
sleep 0.3
kill $pid 2>/dev/null
rm -f /tmp/rss-in-$$ /tmp/rss-out-$$
