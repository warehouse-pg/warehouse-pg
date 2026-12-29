#!/bin/bash
# start a python http server (port is $1) in background

which python3 > /dev/null
if [ $? -eq 0 ] 
then
    # WHPG (WHPGN-1938): the proxy that is to find the port taken listens on
    # the address its host name resolves to, which is an IPv6 one on a host
    # that has the name on ::1.  A server bound to :: holds the port for
    # both families; where that does not start (no IPv6), the IPv4 wildcard
    # address is all there is to hold.
    python3 -m http.server $1 --bind :: >/dev/null 2>&1 &
    pid=$!
    sleep 1
    if ! kill -0 $pid 2>/dev/null
    then
        python3 -m http.server $1 >/dev/null 2>&1 &
    fi
    echo "started a http server"
    exit 0
fi

which python2 > /dev/null
if [ $? -eq 0 ] 
then
    python2 -m SimpleHTTPServer $1 >/dev/null 2>&1 &
    echo "started a http server"
    exit 0
fi

echo "no python found"
exit 1
