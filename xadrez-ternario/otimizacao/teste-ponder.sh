#!/bin/bash
# Prova manual: bestmove+ponder, go ponder, ponderhit e stop.
mkfifo /tmp/ponder-in-$$ 2>/dev/null
./motor_ponder engine --juiza=X --pesos=$PWD/pesos_C4v.bin < /tmp/ponder-in-$$ > /tmp/ponder-out-$$.txt 2>&1 &
pid=$!
exec 3> /tmp/ponder-in-$$
printf "uci\nisready\nposition startpos\ngo movetime 300\n" >&3
sleep 1
echo "--- apos go movetime 300:"; cat /tmp/ponder-out-$$.txt
# pondera na resposta prevista e acerta (ponderhit apos 1s)
printf "position startpos moves d2d4 d7d5\ngo ponder movetime 300\n" >&3
sleep 1
echo "--- ponderando (sem bestmove ainda):"; tail -2 /tmp/ponder-out-$$.txt
printf "ponderhit\n" >&3
sleep 1
echo "--- apos ponderhit:"; tail -2 /tmp/ponder-out-$$.txt
# pondera e erra (stop)
printf "position startpos moves d2d4 d7d5 c2c4 e7e6\ngo ponder movetime 300\n" >&3
sleep 0.5
printf "stop\n" >&3
sleep 0.5
echo "--- apos stop:"; tail -2 /tmp/ponder-out-$$.txt
printf "quit\n" >&3
sleep 0.3
kill $pid 2>/dev/null
rm -f /tmp/ponder-in-$$ /tmp/ponder-out-$$.txt
