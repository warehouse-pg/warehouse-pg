#!/bin/bash

set -eo pipefail

# Let ssltestuser in with a client certificate.
function set_client_ca {
    echo "ssl_ca_file='root.crt'" >> $1/postgresql.conf
    echo "hostssl     all         ssltestuser 0.0.0.0/0    cert" >> $1/pg_hba.conf
}

function set_ssl_on {
    echo "ssl=on" >> $1/postgresql.conf
    cat >> $1/postgresql.conf <<-EOF
ssl_cert_file='server.crt'
ssl_key_file='server.key'
EOF
    set_client_ca $1
}

# With gp_internal_tls the cluster runs with SSL already, and the server
# certificate of a segment is the cluster's.  Only the coordinator, whose
# server certificate belongs to the external domain, gets the one of this
# test; the other nodes keep theirs and learn the CA of the client certificate.
INTERNAL_TLS=$(psql -AXqt -d postgres -c 'show gp_internal_tls')
if [ "$INTERNAL_TLS" != "disable" ]; then
    INTERNAL_TLS_CA=$(psql -AXqt -d postgres -c 'show gp_internal_tls_ca_file')
    case "$INTERNAL_TLS_CA" in
        /*) ;;
        *) INTERNAL_TLS_CA=$MASTER_DATA_DIRECTORY/$INTERNAL_TLS_CA ;;
    esac
    export INTERNAL_TLS_CA
fi

./gen_gpdb_certs.sh
for dir in $(find $MASTER_DATA_DIRECTORY/../../.. -name pg_hba.conf)
    do
        if [ -z "$INTERNAL_TLS_CA" ] || [ $(dirname $dir) -ef $MASTER_DATA_DIRECTORY ]; then
            set_ssl_on $(dirname $dir)/
        else
            set_client_ca $(dirname $dir)/
        fi
done

gpstop -ar
createuser ssltestuser -s || true
