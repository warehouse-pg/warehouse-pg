/*-------------------------------------------------------------------------
 *
 * ic_proxy_server_peer.c
 *
 *    Interconnect Proxy Peer
 *
 * A peer lives in the proxy bgworker and connects to a proxy on an other
 * segment.  When there are N segments, including the coordinator, a proxy bgworker
 * needs to connect to all the other (N - 1) segments, the same amount of peers
 * are needed, too.
 *
 * A peer is identified with the dbid, so two different peers are used to
 * connect to a remote segment's primary and mirror.  The proxy bgworker is not
 * launched on a mirror until it is promoted, so most of time there is only the
 * peer to the segment's primary, but there is a chance for the peer to the
 * mirror to live together with the primary one, this happends during the
 * mirror promotion.
 *
 * There are only one proxy connection between two proxies, a rule is put here
 * that the proxy on segment X connects to the one on segment Y iff X > Y, not
 * the reverse.  This rule is true even if X or Y crashes and relaunches the
 * proxy bgworker.
 *
 * Peers always communicate to each other via ICProxyPkt, a connection must
 * begin with the hand shaking messages.  A hand shaking is needed for a pair
 * of peers to know the information of each other, such as the dbids.
 *
 * Clients can send packets before the peer hand shaking is finished, in such a
 * case a placeholder is registered to hold the early outgoing packets.  Once
 * the peer finishes the hand shaking it replaces the placeholder and handles
 * these early packets in the arriving order.
 *
 * Incoming packets, the one received from a remote peer, is never cached in
 * the peer, they are routed to the target clients, or their placeholders,
 * immediately.
 *
 *
 * Copyright (c) 2020-Present VMware, Inc. or its affiliates.
 *
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "ic_proxy_server.h"
#include "ic_proxy_pkt_cache.h"
#include "ic_proxy_addr.h"
#include "ic_proxy_tls.h"

#include <uv.h>


/*
 * The peer register table, the peer with dbid is stored in [dbid].
 *
 * TODO: not using a fixed length array.
 */
static ICProxyPeer *ic_proxy_peers[65536];


static void ic_proxy_peer_shutdown(ICProxyPeer *peer);
static void ic_proxy_peer_handle_out_cache(ICProxyPeer *peer);
static void ic_proxy_peer_on_data_pkt(void *opaque,
									  const void *data, uint16 size);
static void ic_proxy_peer_send_message(ICProxyPeer *peer,
									   ICProxyMessageType mtype,
									   const ICProxyKey *key,
									   ic_proxy_sent_cb callback);
static void ic_proxy_peer_client_send_hello(ICProxyPeer *peer);
static void ic_proxy_peer_tls_on_cipher_data(uv_stream_t *stream,
											 ssize_t nread,
											 const uv_buf_t *buf);
static void ic_proxy_peer_tls_step_handshake(ICProxyPeer *peer);
static void ic_proxy_peer_tls_drain_rx(ICProxyPeer *peer);
static void ic_proxy_peer_tls_flush(ICProxyPeer *peer);
static void ic_proxy_peer_tls_write(ICProxyPeer *peer, ICProxyPkt *pkt,
									ic_proxy_sent_cb callback, void *opaque);
static void ic_proxy_peer_tls_start(ICProxyPeer *peer, bool is_server);
static void ic_proxy_peer_tls_check_handshake_timeout(ICProxyPeer *peer);

/*
 * How long the remote may take to complete the TLS handshake after we
 * connected to it.  The handshake is two round trips on a local network;
 * a remote that does not get there is not going to: typically a proxy
 * that runs without TLS, takes our ClientHello for a HELLO packet and
 * waits for the rest of it.
 */
#define IC_PROXY_PEER_TLS_HANDSHAKE_TIMEOUT_MS	10000

/*
 * --- TLS overview ---
 *
 * With whpg_interconnect_proxy_tls_enable=on every peer connection carries
 * TLS 1.3, negotiated right after connect / accept and before the HELLO,
 * so all of the peer protocol is encrypted.  The TLS layer is a filter
 * between the socket and the peer state machine, see the comment at
 * ICProxyPeer.tls: libuv keeps owning the socket, OpenSSL only sees two
 * memory BIOs.
 *
 *   - Inbound: uv_read on peer->tcp delivers ciphertext to
 *     ic_proxy_peer_tls_on_cipher_data, which feeds it to OpenSSL, drives
 *     the handshake while it lasts, and then hands SSL_read's plaintext to
 *     peer->tls_real_read_cb — the on_hello_data / on_hello_ack_data /
 *     on_data reader the state machine asked for through
 *     ic_proxy_peer_uv_read_start, with the uv_read_cb signature those
 *     readers already have.
 *   - Outbound: ic_proxy_peer_write hands the packet to
 *     ic_proxy_peer_tls_write instead of ic_proxy_router_write; it
 *     encrypts it and uv_writes the ciphertext, and the sent callback
 *     fires with the packet when that write completes, exactly like a
 *     plain write.  Handshake records and close_notify go out through the
 *     same uv_write queue (ic_proxy_peer_tls_flush), so ordering is
 *     libuv's.
 *   - Teardown is the plain path: close_notify is queued before
 *     uv_shutdown, which sends the FIN after the queued writes; a TLS
 *     failure is handled like a read error (ic_proxy_peer_shutdown).
 *   - A handshake we started and the remote does not complete is given
 *     up after IC_PROXY_PEER_TLS_HANDSHAKE_TIMEOUT_MS, checked from the
 *     server's one-second timer through ic_proxy_peer_connect; the timer
 *     then connects again.
 *
 * Reentrancy: the plaintext readers run from inside the drain loop,
 * ic_proxy_peer_tls_drain_rx.  A reader that re-arms reading there (HELLO
 * ACK handing over to DATA) must not drain OpenSSL's buffered plaintext
 * inline — that would nest ic_proxy_ibuf_push on the same ibuf — so the
 * read-start wrapper only drains when peer->tls_in_read is false;
 * otherwise the loop picks the new reader up on its next iteration.  The
 * flag is set by the loop itself, whoever started it, and by the
 * ciphertext read callback around the handshake step that arms the HELLO
 * reader.
 */

/*
 * uv_read_start / uv_read_stop for a peer.  On a plain peer they are the
 * libuv calls.  On a TLS peer the socket is read by the ciphertext
 * callback and cb is the plaintext reader it feeds.
 */
static inline int
ic_proxy_peer_uv_read_start(ICProxyPeer *peer, uv_read_cb cb)
{
	if (peer->tls == NULL)
		return uv_read_start((uv_stream_t *) &peer->tcp,
							 ic_proxy_pkt_cache_alloc_buffer, cb);

	peer->tls_real_read_cb = cb;

	/* UV_EALREADY when the socket is already being read, harmless */
	uv_read_start((uv_stream_t *) &peer->tcp,
				  ic_proxy_pkt_cache_alloc_buffer,
				  ic_proxy_peer_tls_on_cipher_data);

	/*
	 * Input OpenSSL already holds raises no read event; deliver it now,
	 * unless a drain loop is on the stack: it continues with the new
	 * reader after the current one returns.
	 */
	if (!peer->tls_in_read && ic_proxy_tls_conn_has_pending(peer->tls))
	{
		ic_proxy_peer_tls_drain_rx(peer);
		ic_proxy_peer_tls_flush(peer);
	}

	return 0;
}

/*
 * Write a packet to the peer, encrypted when the peer carries TLS.  Takes
 * ownership of pkt, like ic_proxy_router_write.
 */
static inline void
ic_proxy_peer_write(ICProxyPeer *peer, ICProxyPkt *pkt,
					ic_proxy_sent_cb callback, void *opaque)
{
	if (peer->tls != NULL)
		ic_proxy_peer_tls_write(peer, pkt, callback, opaque);
	else
		ic_proxy_router_write((uv_stream_t *) &peer->tcp, pkt, 0,
							  callback, opaque);
}

static inline void
ic_proxy_peer_uv_read_stop(ICProxyPeer *peer)
{
	if (peer->tls != NULL)
		peer->tls_real_read_cb = NULL;
	uv_read_stop((uv_stream_t *) &peer->tcp);
}


/*
 * Build a delayed packet.
 *
 * We'll take the packet's ownership.
 */
ICProxyDelay *
ic_proxy_peer_build_delay(ICProxyPeer *peer, ICProxyPkt *pkt,
						  ic_proxy_sent_cb callback, void *opaque)
{
	ICProxyDelay *delay;

	delay = ic_proxy_new(ICProxyDelay);
	delay->content = peer ? peer->content : IC_PROXY_INVALID_CONTENT;
	delay->dbid = peer ? peer->dbid : IC_PROXY_INVALID_DBID;
	delay->pkt = pkt;
	delay->callback = callback;
	delay->opaque = opaque;

	return delay;
}

/*
 * Initialize the peer register table.
 */
void
ic_proxy_peer_table_init(void)
{
	memset(ic_proxy_peers, 0, sizeof(ic_proxy_peers));
}

void
ic_proxy_peer_table_uninit(void)
{
	/*
	 * nothing to do for the peers table:
	 * - no need to clear the peers table, we will do that in init();
	 * - no need to free the peers, they should already freed themselves;
	 */
}

/*
 * Update the peer name from the state bits.
 *
 * This function is usually called during logging, so it is good practice not
 * to generate messages in this function.
 */
static void
ic_proxy_peer_update_name(ICProxyPeer *peer)
{
	struct sockaddr_storage peeraddr;
	int			addrlen = sizeof(peeraddr);
	char		sockname[HOST_NAME_MAX] = "";
	char		peername[HOST_NAME_MAX] = "";
	int			sockport = 0;
	int			peerport = 0;

	/*
	 * Show the tcp level connection information in the name, they are not very
	 * useful, though.
	 *
	 * Return codes from ic_proxy_extract_addr() are ignored, as logging should
	 * be avoided in this place.  On the other hand the failures are reflected
	 * in the hostnames and ports, as well as the peer name, so we know it
	 * happens.
	 */
	uv_tcp_getsockname(&peer->tcp, (struct sockaddr *) &peeraddr, &addrlen);
	ic_proxy_extract_sockaddr((struct sockaddr *) &peeraddr,
							  sockname, sizeof(sockname),
							  &sockport, NULL /* family */);

	uv_tcp_getpeername(&peer->tcp, (struct sockaddr *) &peeraddr, &addrlen);
	ic_proxy_extract_sockaddr((struct sockaddr *) &peeraddr,
							  peername, sizeof(peername),
							  &peerport, NULL /* family */);

	snprintf(peer->name, sizeof(peer->name), "peer%s[seg%hd,dbid%hu %s:%d->%s:%d]",
			 (peer->state & IC_PROXY_PEER_STATE_LEGACY) ? ".legacy" : "",
			 peer->content, peer->dbid, sockname, sockport, peername, peerport);
}

/*
 * Unregister a peer.
 */
static void
ic_proxy_peer_unregister(ICProxyPeer *peer)
{
	/* invalid peer */
	if (peer->dbid == IC_PROXY_INVALID_DBID ||
		peer->content == IC_PROXY_INVALID_CONTENT)
		return;

	if (ic_proxy_peers[peer->dbid] == peer)
	{
		/* keep the peer as a placeholder */

		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
			   "ic-proxy: %s: unregistered", peer->name);

		/* reset the state */
		peer->state = 0;
		ic_proxy_peer_update_name(peer);
	}
	else if (ic_proxy_peers[peer->dbid])
	{
		/*
		 * if there is already a placeholder, transfer my cached packets to it
		 */
		ICProxyPeer *placeholder = ic_proxy_peers[peer->dbid];

		placeholder->reqs = list_concat(placeholder->reqs, peer->reqs);
		peer->reqs = NIL;

		/* then free the peer */
		ic_proxy_peer_free(peer);
	}
}

/*
 * Register a peer.
 */
static void
ic_proxy_peer_register(ICProxyPeer *peer)
{
	ICProxyPeer *placeholder = ic_proxy_peers[peer->dbid];

	Assert(peer->dbid > 0);

	if (placeholder)
	{
		/*
		 * FIXME: is it possible for a new peer to come before the legacy one
		 * is ready for message?
		 */

		if (placeholder->state & IC_PROXY_PEER_STATE_READY_FOR_MESSAGE)
		{
			/*
			 * This is not actually a placeholder, but a legacy peer, this
			 * happens due to network problem, etc..
			 */
			elog(WARNING, "ic-proxy: %s(state=0x%08x): found a legacy peer %s(state=0x%08x)",
						 peer->name, peer->state,
						 placeholder->name, placeholder->state);

			placeholder->state |= IC_PROXY_PEER_STATE_LEGACY;
			ic_proxy_peer_update_name(placeholder);

			ic_proxy_peer_shutdown(placeholder);
		}
		else
		{
			/* This is an actual placeholder */
			elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
				   "ic-proxy: %s(state=0x%08x): found my placeholder %s(state=0x%08x)",
						 peer->name, peer->state,
						 placeholder->name, placeholder->state);

			if (placeholder->ibuf.len > 0)
				elog(WARNING, "ic-proxy: %s(state=0x%08x): my placeholder %s(state=0x%08x) has %d bytes in ibuf",
							 peer->name, peer->state,
							 placeholder->name, placeholder->state,
							 placeholder->ibuf.len);

			/* TODO: verify that it's really a placeholder */

			/* transfer the cached pkts */
			peer->reqs = list_concat(peer->reqs, placeholder->reqs);
			placeholder->reqs = NIL;

			/* finally free the placeholder */
			ic_proxy_peer_free(placeholder);
		}
	}

	ic_proxy_peers[peer->dbid] = peer;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
		   "ic-proxy: %s: registered", peer->name);
}

/*
 * Lookup a peer with peerid.
 *
 * We require to pass both content and dbid as arguments, but only dbid is
 * used.
 */
ICProxyPeer *
ic_proxy_peer_lookup(int16 content, uint16 dbid)
{
	Assert(dbid > 0);

	return ic_proxy_peers[dbid];
}

/*
 * Lookup a peer with peerid, create a placeholder if not found.
 */
ICProxyPeer *
ic_proxy_peer_blessed_lookup(uv_loop_t *loop, int16 content, uint16 dbid)
{
	Assert(dbid > 0);

	if (!ic_proxy_peers[dbid])
	{
		ICProxyPeer *peer = ic_proxy_peer_new(loop, content, dbid);

		/* register as a placeholder */
		ic_proxy_peer_register(peer);
	}

	return ic_proxy_peers[dbid];
}

/*
 * Received a complete DATA or MESSAGE packet from a remote peer.
 */
static void
ic_proxy_peer_on_data_pkt(void *opaque, const void *data, uint16 size)
{
	const ICProxyPkt *pkt = data;
	ICProxyPeer *peer = opaque;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG5,
		   "ic-proxy: %s: received %s", peer->name, ic_proxy_pkt_to_str(pkt));

	/* sanity check: drop the packet with incorrect magic number */
	if (!ic_proxy_pkt_is_valid(pkt))
	{
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
			"ic-proxy: %s: received %s, dropping the invalid package (magic number mismatch)",
					peer->name, ic_proxy_pkt_to_str(pkt));
		return;
	}

	if (!(peer->state & IC_PROXY_PEER_STATE_READY_FOR_DATA))
	{
		elog(WARNING, "ic-proxy: %s: not ready to receive DATA yet: %s",
					 peer->name, ic_proxy_pkt_to_str(pkt));
		return;
	}

	ic_proxy_router_route(peer->tcp.loop, ic_proxy_pkt_dup(pkt), NULL, NULL);
}

/*
 * Received bytes from a remote peer.
 */
static void
ic_proxy_peer_on_data(uv_stream_t *stream, ssize_t nread, const uv_buf_t *buf)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) stream, ICProxyPeer, tcp);

	if (unlikely(nread < 0))
	{
		if (nread != UV_EOF)
			elog(WARNING, "ic-proxy: %s: failed to receive DATA: %s",
						 peer->name, uv_strerror(nread));
		else
			elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
				   "ic-proxy: %s: received EOF while waiting for DATA",
						 peer->name);

		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		ic_proxy_peer_shutdown(peer);
		return;
	}
	else if (unlikely(nread == 0))
	{
		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		/* EAGAIN or EWOULDBLOCK, retry */
		return;
	}

	ic_proxy_ibuf_push(&peer->ibuf, buf->base, nread,
					   ic_proxy_peer_on_data_pkt, peer);
	ic_proxy_pkt_cache_free(buf->base);
}

/*
 * Create a peer.
 */
ICProxyPeer *
ic_proxy_peer_new(uv_loop_t *loop, int16 content, uint16 dbid)
{
	ICProxyPeer *peer;

	peer = ic_proxy_new(ICProxyPeer);
	peer->content = content;
	peer->dbid = dbid;
	peer->state = 0;
	peer->reqs = NIL;
	peer->tls = NULL;
	peer->tls_real_read_cb = NULL;
	peer->tls_in_read = false;
	peer->tls_start = 0;

	ic_proxy_ibuf_init_p2p(&peer->ibuf);

	uv_tcp_init(loop, &peer->tcp);
	uv_tcp_nodelay(&peer->tcp, true);
	peer->tcp_open = true;

	ic_proxy_peer_update_name(peer);

	return peer;
}

/*
 * The tcp handle of a freed peer is closed, the memory can go now.
 */
static void
ic_proxy_peer_on_free_close(uv_handle_t *handle)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) handle, ICProxyPeer, tcp);

	ic_proxy_free(peer);
}

/*
 * Free a peer.
 *
 * A peer should only be used if it is really unused.  Most of the time a
 * closed peer is converted to a placeholder, so it should not be freed.  Only
 * a replaced placeholder should be freed.
 */
void
ic_proxy_peer_free(ICProxyPeer *peer)
{
	ListCell   *cell;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG5,
		   "ic-proxy: %s: freeing", peer->name);

	foreach(cell, peer->reqs)
	{
		ICProxyPkt *pkt = lfirst(cell);

		elog(WARNING, "ic-proxy: %s: unhandled outgoing %s, dropping it",
					 peer->name, ic_proxy_pkt_to_str(pkt));

		ic_proxy_pkt_cache_free(pkt);
	}

	list_free(peer->reqs);

	ic_proxy_ibuf_uninit(&peer->ibuf);

	ic_proxy_tls_conn_free(peer->tls);
	peer->tls = NULL;

	/*
	 * A placeholder that was never connected still has its tcp handle in
	 * the loop's handle queue, since uv_tcp_init().  Close the handle
	 * first and free the memory when the loop is done with it, otherwise
	 * the queue keeps pointing into freed memory and the loop writes to it
	 * when a neighbour handle comes or goes.
	 */
	if (peer->tcp_open)
	{
		peer->tcp_open = false;
		/* no ic_proxy_peer_close() from a cancelled connect request */
		peer->state |= IC_PROXY_PEER_STATE_CLOSING;
		uv_close((uv_handle_t *) &peer->tcp, ic_proxy_peer_on_free_close);
	}
	else
		ic_proxy_free(peer);

	/*
	 * TODO: if a peer disconnected, should we also disconnect all the relative
	 * clients?  The concern is that some packets might already be lost.
	 *
	 * Anyway, future packets should not be cached inside the peer.
	 */
}

/*
 * The peer is closed.
 */
static void
ic_proxy_peer_on_close(uv_handle_t *handle)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) handle, ICProxyPeer, tcp);

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
		   "ic-proxy: %s: closed", peer->name);

	/* reset the state */
	peer->state = 0;
	peer->tcp_open = false;

	/* the TLS session dies with the connection */
	ic_proxy_tls_conn_free(peer->tls);
	peer->tls = NULL;
	peer->tls_real_read_cb = NULL;
	peer->tls_in_read = false;

	/* it's unlikely that the ibuf is non-empty, but clear it for sure */
	ic_proxy_ibuf_clear(&peer->ibuf);

	ic_proxy_peer_unregister(peer);
}

/*
 * Close a peer.
 *
 * A peer could only be closed after its shutdown.
 */
static void
ic_proxy_peer_close(ICProxyPeer *peer)
{
	if (peer->state & IC_PROXY_PEER_STATE_CLOSING)
		return;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
		   "ic-proxy: %s: closing", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_CLOSING;

	uv_close((uv_handle_t *) &peer->tcp, ic_proxy_peer_on_close);
}

/*
 * The peer is shutted down.
 */
static void
ic_proxy_peer_on_shutdown(uv_shutdown_t *req, int status)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) req->handle, ICProxyPeer, tcp);

	ic_proxy_free(req);

	if (status < 0)
		elog(WARNING, "ic-proxy: %s: failed to shutdown: %s",
					 peer->name, uv_strerror(status));

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
		   "ic-proxy: %s: shutted down", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_SHUTTED;

	ic_proxy_peer_close(peer);
}

/*
 * Shutdown a peer.
 */
static void
ic_proxy_peer_shutdown(ICProxyPeer *peer)
{
	uv_shutdown_t *req;

	if (peer->state & IC_PROXY_PEER_STATE_SHUTTING)
		return;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
		   "ic-proxy: %s: shutting down", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_SHUTTING;

	/* disconnect all the clients */
	ic_proxy_client_table_shutdown_by_dbid(peer->dbid);

	/*
	 * TLS: queue close_notify; uv_shutdown sends the FIN only after the
	 * queued writes, so the remote reads a clean TLS shutdown.
	 */
	if (peer->tls != NULL)
	{
		ic_proxy_tls_conn_shutdown(peer->tls);
		ic_proxy_peer_tls_flush(peer);
	}

	req = ic_proxy_new(uv_shutdown_t);

	/*
	 * libuv refuses to shut down a stream that is not writable, which is
	 * what it makes of a stream after a read error such as a connection
	 * reset.  No callback comes then, so go on to the close here: a peer
	 * left in the shutting state is never connected again.
	 */
	if (uv_shutdown(req, (uv_stream_t *) &peer->tcp,
					ic_proxy_peer_on_shutdown) < 0)
	{
		ic_proxy_free(req);

		peer->state |= IC_PROXY_PEER_STATE_SHUTTED;

		ic_proxy_peer_close(peer);
	}
}

/*
 * Sent the HELLO ACK message.
 */
static void
ic_proxy_peer_on_sent_hello_ack(void *opaque, const ICProxyPkt *pkt, int status)
{
	ICProxyPeer *peer = opaque;

	if (status < 0)
	{
		ic_proxy_peer_shutdown(peer);
		return;
	}

	peer->state |= IC_PROXY_PEER_STATE_SENT_HELLO_ACK;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: start receiving DATA", peer->name);

	/* it's unlikely that the ibuf is non-empty, but clear it for sure */
	ic_proxy_ibuf_clear(&peer->ibuf);

	/*
	 * If there are early coming packets, make sure to route them before
	 * receiving new data, we must ensure that packets are routed in the same
	 * order as they arrive.
	 */
	ic_proxy_peer_handle_out_cache(peer);

	/* now it's time to receive the normal data */
	ic_proxy_peer_uv_read_start(peer, ic_proxy_peer_on_data);
}

/*
 * Received the complete HELLO message.
 */
static void
ic_proxy_peer_on_hello_pkt(void *opaque, const void *data, uint16 size)
{
	const ICProxyPkt *pkt = data;
	ICProxyPeer *peer = opaque;
	ICProxyKey	key;

	/* we only expect one hello message */
	ic_proxy_peer_uv_read_stop(peer);

	/* sanity check: drop the packet with incorrect magic number */
	if (!ic_proxy_pkt_is_valid(pkt))
	{
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
			"ic-proxy: %s: received %s, dropping the invalid package (magic number mismatch)",
					peer->name, ic_proxy_pkt_to_str(pkt));
		return;
	}

	ic_proxy_key_from_p2c_pkt(&key, pkt);

	/* TODO: verify that old dbid and content are both set or invalid */
	peer->content = key.remoteContentId;
	peer->dbid = key.remoteDbid;

	ic_proxy_peer_update_name(peer);

	/*
	 * A peer could be registered as long as it knows the peer information from
	 * the HELLO message, the client packets will still be cached until the
	 * HELLO ACK is sent out.
	 */
	ic_proxy_peer_register(peer);

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
		   "ic-proxy: %s: received %s, sending HELLO ACK",
				 peer->name, ic_proxy_pkt_to_str(pkt));

	/*
	 * below two state bits can be merged into one, but it is harmless to keep
	 * them as two.
	 */
	peer->state |= IC_PROXY_PEER_STATE_RECEIVED_HELLO;

	peer->state |= IC_PROXY_PEER_STATE_SENDING_HELLO_ACK;

	ic_proxy_key_reverse(&key);
	key.localPid = MyProcPid;

	ic_proxy_peer_send_message(peer, IC_PROXY_MESSAGE_PEER_HELLO_ACK, &key,
							   ic_proxy_peer_on_sent_hello_ack);
}

/*
 * Received some HELLO bytes.
 */
static void
ic_proxy_peer_on_hello_data(uv_stream_t *stream,
							ssize_t nread, const uv_buf_t *buf)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) stream, ICProxyPeer, tcp);

	if (unlikely(nread < 0))
	{
		if (nread != UV_EOF)
			elog(WARNING, "ic-proxy: %s: failed to receive HELLO: %s",
						 peer->name, uv_strerror(nread));
		else
			elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
				   "ic-proxy: %s: received EOF while waiting for HELLO",
						 peer->name);

		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		ic_proxy_peer_shutdown(peer);
		return;
	}
	else if (unlikely(nread == 0))
	{
		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		/* EAGAIN or EWOULDBLOCK, retry */
		return;
	}

	ic_proxy_ibuf_push(&peer->ibuf, buf->base, nread,
					   ic_proxy_peer_on_hello_pkt, peer);
	ic_proxy_pkt_cache_free(buf->base);
}

/*
 * Start reading the HELLO message.
 */
void
ic_proxy_peer_read_hello(ICProxyPeer *peer)
{
	if (peer->state & IC_PROXY_PEER_STATE_RECEIVING_HELLO)
		return;

	/*
	 * Server side of a TLS peer: the handshake comes first.  Start reading
	 * ciphertext; the handshake driver calls back here once it is done,
	 * with peer->tls set, and the normal path below takes over.
	 */
	if (ic_proxy_tls_is_enabled() && peer->tls == NULL)
	{
		/* the accepted socket has addresses now, name the handshake logs */
		ic_proxy_peer_update_name(peer);
		ic_proxy_peer_tls_start(peer, true /* is_server */);
		uv_read_start((uv_stream_t *) &peer->tcp,
					  ic_proxy_pkt_cache_alloc_buffer,
					  ic_proxy_peer_tls_on_cipher_data);
		return;
	}

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: waiting for HELLO", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_RECEIVING_HELLO;

	ic_proxy_peer_uv_read_start(peer, ic_proxy_peer_on_hello_data);
}

/*
 * Received the complete HELLO ACK message.
 */
static void
ic_proxy_peer_on_hello_ack_pkt(void *opaque, const void *data, uint16 size)
{
	const ICProxyPkt *pkt = data;
	ICProxyPeer *peer = opaque;

	if (size < sizeof(*pkt) || size != pkt->len)
		elog(ERROR, "ic-proxy: %s: received incomplete HELLO ACK: size = %d",
					 peer->name, size);

	if (peer->state & IC_PROXY_PEER_STATE_RECEIVED_HELLO_ACK)
	{
		/*
		 * A DATA packet is sent together with the HELLO, so the ibuf push the
		 * DATA here.  I still don't know how would this happen, but this does
		 * happen on the pipeline, so at least let it work.
		 *
		 * TODO: as we can't draw a clear line between handshake and data, it
		 * would be better to merge on_hello* and on_data into one.
		 */
		elog(WARNING, "ic-proxy: %s: early DATA: %s",
					 peer->name, ic_proxy_pkt_to_str(pkt));

		ic_proxy_peer_on_data_pkt(opaque, data, size);
		return;
	}

	/* we only expect one hello ack message */
	ic_proxy_peer_uv_read_stop(peer);

	/* sanity check: drop the packet with incorrect magic number */
	if (!ic_proxy_pkt_is_valid(pkt))
	{
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
			"ic-proxy: %s: received %s, dropping the invalid package (magic number mismatch)",
					peer->name, ic_proxy_pkt_to_str(pkt));
		return;
	}

	if (!ic_proxy_pkt_is(pkt, IC_PROXY_MESSAGE_PEER_HELLO_ACK))
		elog(ERROR, "ic-proxy: %s: received invalid HELLO ACK: %s",
					 peer->name, ic_proxy_pkt_to_str(pkt));

	if (pkt->dstDbid != peer->dbid)
		elog(ERROR, "ic-proxy: %s: received invalid HELLO ACK: %s",
					 peer->name, ic_proxy_pkt_to_str(pkt));

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
		   "ic-proxy: %s: received %s", peer->name, ic_proxy_pkt_to_str(pkt));

	peer->state |= IC_PROXY_PEER_STATE_RECEIVED_HELLO_ACK;

	/* do not clear the ibuf, it could already contain incoming DATA */

	/*
	 * If there are early coming packets, make sure to route them before
	 * receiving new data, we must ensure that packets are routed in the same
	 * order as they arrive.
	 */
	ic_proxy_peer_handle_out_cache(peer);

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: start receiving DATA", peer->name);

	/* now it's time to receive the normal data */
	ic_proxy_peer_uv_read_start(peer, ic_proxy_peer_on_data);
}

/*
 * Received HELLO ACK bytes.
 */
static void
ic_proxy_peer_on_hello_ack_data(uv_stream_t *stream,
								ssize_t nread, const uv_buf_t *buf)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) stream, ICProxyPeer, tcp);

	if (unlikely(nread < 0))
	{
		if (nread != UV_EOF)
			elog(WARNING, "ic-proxy: %s: failed to recv HELLO ACK: %s",
						 peer->name, uv_strerror(nread));
		else
			elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
				   "ic-proxy: %s: received EOF while waiting for HELLO ACK",
						 peer->name);

		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		ic_proxy_peer_shutdown(peer);
		return;
	}
	else if (unlikely(nread == 0))
	{
		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		/* EAGAIN or EWOULDBLOCK, retry */
		return;
	}

	ic_proxy_ibuf_push(&peer->ibuf, buf->base, nread,
					   ic_proxy_peer_on_hello_ack_pkt, peer);
	ic_proxy_pkt_cache_free(buf->base);
}

/*
 * Sent the HELLO message.
 */
static void
ic_proxy_peer_on_sent_hello(void *opaque, const ICProxyPkt *pkt, int status)
{
	ICProxyPeer *peer = opaque;

	if (status < 0)
	{
		ic_proxy_peer_shutdown(peer);
		return;
	}

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
		   "ic-proxy: %s: waiting for HELLO ACK", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_SENT_HELLO;

	peer->state |= IC_PROXY_PEER_STATE_RECEIVING_HELLO_ACK;

	/* wait for hello ack */
	ic_proxy_peer_uv_read_start(peer, ic_proxy_peer_on_hello_ack_data);
}

/*
 * Whether the connected socket's local and remote addresses are the same,
 * see ic_proxy_peer_on_connected().
 */
static bool
ic_proxy_peer_is_self_connected(ICProxyPeer *peer)
{
	struct sockaddr_storage sockaddr;
	struct sockaddr_storage peeraddr;
	int			socklen = sizeof(sockaddr);
	int			peerlen = sizeof(peeraddr);

	if (uv_tcp_getsockname(&peer->tcp, (struct sockaddr *) &sockaddr, &socklen) < 0 ||
		uv_tcp_getpeername(&peer->tcp, (struct sockaddr *) &peeraddr, &peerlen) < 0)
		return false;

	if (sockaddr.ss_family != peeraddr.ss_family)
		return false;

	if (sockaddr.ss_family == AF_INET)
	{
		const struct sockaddr_in *a = (const struct sockaddr_in *) &sockaddr;
		const struct sockaddr_in *b = (const struct sockaddr_in *) &peeraddr;

		return a->sin_port == b->sin_port &&
			a->sin_addr.s_addr == b->sin_addr.s_addr;
	}
	else if (sockaddr.ss_family == AF_INET6)
	{
		const struct sockaddr_in6 *a = (const struct sockaddr_in6 *) &sockaddr;
		const struct sockaddr_in6 *b = (const struct sockaddr_in6 *) &peeraddr;

		return a->sin6_port == b->sin6_port &&
			memcmp(&a->sin6_addr, &b->sin6_addr, sizeof(a->sin6_addr)) == 0;
	}

	return false;
}

/*
 * Connected to a peer.
 */
static void
ic_proxy_peer_on_connected(uv_connect_t *conn, int status)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) conn->handle, ICProxyPeer, tcp);

	ic_proxy_free(conn);

	if (status < 0)
	{
		/* the peer might just not get ready yet, retry later */
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
			   "ic-proxy: %s: failed to connect: %s",
					 peer->name, uv_strerror(status));
		ic_proxy_peer_close(peer);
		return;
	}

	ic_proxy_peer_update_name(peer);

	/*
	 * A connect to a port on this host that nobody listens on can succeed
	 * by connecting the socket to itself (TCP simultaneous open): the kernel
	 * picks the destination port as the ephemeral source port, the SYN is
	 * delivered to the very socket that sent it, and the handshake completes.
	 * The proxy ports usually lie in ip_local_port_range, and the retries to
	 * a mirror or a standby target exactly such unlistened ports, so sooner
	 * or later it happens.  Our HELLO would then come back as the HELLO ACK.
	 * Drop the connection, the timer retries next second.
	 */
	if (ic_proxy_peer_is_self_connected(peer))
	{
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
			   "ic-proxy: %s: the connection goes to itself, dropping it",
					 peer->name);
		ic_proxy_peer_close(peer);
		return;
	}

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG1,
		   "ic-proxy: %s: connected, sending HELLO", peer->name);

	peer->state |= IC_PROXY_PEER_STATE_CONNECTED;

	/* TODO: increase ic_proxy_peer_contents[peer->content] */

	/*
	 * Client side of a TLS peer: handshake first, the HELLO is sent by
	 * the handshake driver once the channel is up.
	 */
	if (ic_proxy_tls_is_enabled())
	{
		ic_proxy_peer_tls_start(peer, false /* is_server */);
		ic_proxy_peer_tls_step_handshake(peer);		/* sends ClientHello */
		if (!(peer->state & IC_PROXY_PEER_STATE_SHUTTING))
			uv_read_start((uv_stream_t *) &peer->tcp,
						  ic_proxy_pkt_cache_alloc_buffer,
						  ic_proxy_peer_tls_on_cipher_data);
		return;
	}

	ic_proxy_peer_client_send_hello(peer);
}

/*
 * Build the HELLO message and send it: directly after connect on a plain
 * peer, after the handshake on a TLS peer.
 */
static void
ic_proxy_peer_client_send_hello(ICProxyPeer *peer)
{
	ICProxyKey	key;

	/* hello packet must be the first one from a client */

	/*
	 * For a peer HELLO message, the only meaningful field is localDbid,
	 * but we also set the content and pid for debugging purpose.
	 */
	ic_proxy_key_init(&key,
					  0						/* sessionId */,
					  0						/* commandId */,
					  0						/* sendSliceIndex */,
					  0						/* recvSliceIndex */,
					  GpIdentity.segindex	/* localContentId */,
					  GpIdentity.dbid		/* localDbid */,
					  MyProcPid				/* localPid */,
					  peer->content			/* remoteContentId */,
					  peer->dbid			/* remoteDbid */,
					  0						/* remotePid */);

	peer->state |= IC_PROXY_PEER_STATE_SENDING_HELLO;

	ic_proxy_peer_send_message(peer, IC_PROXY_MESSAGE_PEER_HELLO, &key,
							   ic_proxy_peer_on_sent_hello);
}

/*
 * Connect to a remote peer.
 */
void
ic_proxy_peer_connect(ICProxyPeer *peer, struct sockaddr_in *dest)
{
	uv_connect_t *conn;
	char		name[HOST_NAME_MAX];

	if (peer->state & IC_PROXY_PEER_STATE_CONNECTING)
	{
		/* this is called once a second, see ic_proxy_server_ensure_peers */
		ic_proxy_peer_tls_check_handshake_timeout(peer);
		return;
	}

	peer->state |= IC_PROXY_PEER_STATE_CONNECTING;

	uv_ip4_name(dest, name, sizeof(name));
	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: connecting to %s:%d",
				 peer->name, name, ntohs(dest->sin_port));

	/*
	 * Reinit the tcp handle after it was closed.  A fresh placeholder has
	 * an initialized one already, and initializing a handle twice links it
	 * into the loop's handle queue twice, which corrupts the queue.
	 */
	if (!peer->tcp_open)
	{
		uv_tcp_init(peer->tcp.loop, &peer->tcp);
		uv_tcp_nodelay(&peer->tcp, true);
		peer->tcp_open = true;
	}

	conn = ic_proxy_new(uv_connect_t);

	uv_tcp_connect(conn, &peer->tcp, (struct sockaddr *) dest,
				   ic_proxy_peer_on_connected);
}

/*
 * Disconnect a peer.
 *
 * The peer can be in any state, the caller only needs to ensure not to call
 * this function from a peer callback.
 */
void
ic_proxy_peer_disconnect(ICProxyPeer *peer)
{
	/* No such a peer yet */
	if (!peer)
		return;

	/* No connection is made or being made */
	if (!(peer->state & IC_PROXY_PEER_STATE_CONNECTING))
		return;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: disconnecting", peer->name);
	ic_proxy_peer_shutdown(peer);
}

/*
 * Send a packet to a remote peer.
 */
void
ic_proxy_peer_route_data(ICProxyPeer *peer, ICProxyPkt *pkt,
						 ic_proxy_sent_cb callback, void *opaque)
{
	if (!(peer->state & IC_PROXY_PEER_STATE_READY_FOR_DATA))
	{
		ICProxyDelay *delay;

		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
			   "ic-proxy: %s: caching outgoing %s",
					 peer->name, ic_proxy_pkt_to_str(pkt));

		delay = ic_proxy_peer_build_delay(peer, pkt, callback, opaque);
		peer->reqs = lappend(peer->reqs, delay);

		return;
	}

	ic_proxy_peer_write(peer, pkt, callback, opaque);
}

/*
 * Send the peer control message, HELLO and HELLO ACK.  The client control
 * message should be sent with ic_proxy_peer_route_data().
 *
 * TODO: it's better to separate the peer messages from the client messages
 * completely.
 */
static void
ic_proxy_peer_send_message(ICProxyPeer *peer, ICProxyMessageType mtype,
						   const ICProxyKey *key, ic_proxy_sent_cb callback)
{
	ICProxyPkt *pkt;

	if (!(peer->state & IC_PROXY_PEER_STATE_READY_FOR_MESSAGE))
		elog(ERROR,
					 "ic-proxy: %s: not ready to send or receive messages",
					 peer->name);

	pkt = ic_proxy_message_new(mtype, key);

	ic_proxy_peer_write(peer, pkt, callback, peer);
}

/*
 * This function is only called on a new peer, so it is not so expansive to
 * rebuild the cache list.
 */
static void
ic_proxy_peer_handle_out_cache(ICProxyPeer *peer)
{
	List	   *reqs;
	ListCell   *cell;

	if (!(peer->state & IC_PROXY_PEER_STATE_READY_FOR_DATA))
		return;

	if (peer->reqs == NIL)
		return;

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: trying to consume the %d cached outgoing pkts",
				 peer->name, list_length(peer->reqs));

	/* First detach all the pkts */
	reqs = peer->reqs;
	peer->reqs = NIL;

	/* Then re-handle them one by one */
	foreach(cell, reqs)
	{
		ICProxyDelay *delay = lfirst(cell);

		/* TODO: can we pass the delay directly? */
		ic_proxy_peer_route_data(peer, delay->pkt,
								 delay->callback, delay->opaque);

		ic_proxy_free(delay);
	}

	elogif(gp_log_interconnect >= GPVARS_VERBOSITY_DEBUG, DEBUG3,
		   "ic-proxy: %s: consumed %d cached pkts",
				 peer->name, list_length(reqs) - list_length(peer->reqs));

	/*
	 * the pkts ownership were transfered during ic_proxy_peer_route_data(),
	 * only need to free the list itself.
	 */
	list_free(reqs);
}


/*
 * ============================================================
 * TLS filter — see the overview near the top of the file.
 * ============================================================
 */

/*
 * Create the TLS state of a freshly connected or accepted peer.
 */
static void
ic_proxy_peer_tls_start(ICProxyPeer *peer, bool is_server)
{
	struct sockaddr_storage remote;
	int			addrlen = sizeof(remote);

	memset(&remote, 0, sizeof(remote));
	uv_tcp_getpeername(&peer->tcp, (struct sockaddr *) &remote, &addrlen);

	peer->tls = ic_proxy_tls_conn_new(is_server, peer->name,
									  (struct sockaddr *) &remote);
	peer->tls_start = uv_now(peer->tcp.loop);
}

/*
 * Give up a handshake that we started and the remote did not complete in
 * time.  Without this the peer would stay in the connecting state for
 * good, never retried, with the packets for it piling up in its cache
 * and the queries that sent them waiting.
 */
static void
ic_proxy_peer_tls_check_handshake_timeout(ICProxyPeer *peer)
{
	if (peer->tls == NULL ||
		ic_proxy_tls_conn_handshake_done(peer->tls) ||
		(peer->state & IC_PROXY_PEER_STATE_SHUTTING))
		return;

	if (uv_now(peer->tcp.loop) - peer->tls_start <
		IC_PROXY_PEER_TLS_HANDSHAKE_TIMEOUT_MS)
		return;

	elog(ic_proxy_tls_conn_failure_elevel(peer->tls),
		 "ic-proxy TLS: %s: the remote did not complete the TLS handshake "
		 "within %d seconds, closing the connection; is "
		 "whpg_interconnect_proxy_tls_enable on there?",
		 peer->name, IC_PROXY_PEER_TLS_HANDSHAKE_TIMEOUT_MS / 1000);

	ic_proxy_peer_shutdown(peer);
}

/*
 * A ciphertext write in flight: the plaintext packet it carries (NULL for
 * handshake / close_notify output) and the user callback to fire when the
 * socket write completes.
 */
typedef struct ICProxyTlsWriteReq
{
	uv_write_t	req;
	ICProxyPeer *peer;
	ICProxyPkt *pkt;
	char	   *cipher;
	ic_proxy_sent_cb callback;
	void	   *opaque;
} ICProxyTlsWriteReq;

static void
ic_proxy_peer_tls_on_write(uv_write_t *req, int status)
{
	ICProxyTlsWriteReq *wreq = (ICProxyTlsWriteReq *) req;

	if (wreq->callback != NULL)
		wreq->callback(wreq->opaque, wreq->pkt, status);
	if (wreq->pkt != NULL)
		ic_proxy_pkt_cache_free(wreq->pkt);
	ic_proxy_free(wreq->cipher);
	ic_proxy_free(wreq);
}

/*
 * Move whatever ciphertext OpenSSL produced to the socket, attaching the
 * plaintext packet (if any) so its callback fires on completion.
 */
static void
ic_proxy_peer_tls_submit(ICProxyPeer *peer, ICProxyPkt *pkt,
						 ic_proxy_sent_cb callback, void *opaque)
{
	ICProxyTlsWriteReq *wreq;
	uv_buf_t	wbuf;
	int			len = ic_proxy_tls_conn_output_pending(peer->tls);
	int			ret;

	if (len <= 0)
	{
		/* only a flush can find nothing: a packet always encrypts to something */
		Assert(pkt == NULL);
		return;
	}

	wreq = ic_proxy_new(ICProxyTlsWriteReq);
	wreq->peer = peer;
	wreq->pkt = pkt;
	wreq->callback = callback;
	wreq->opaque = opaque;
	wreq->cipher = ic_proxy_alloc(len);
	len = ic_proxy_tls_conn_output_take(peer->tls, wreq->cipher, len);

	wbuf.base = wreq->cipher;
	wbuf.len = len;

	ret = uv_write(&wreq->req, (uv_stream_t *) &peer->tcp, &wbuf, 1,
				   ic_proxy_peer_tls_on_write);
	if (ret < 0)
	{
		/* the handle is closing; complete the request like a cancelled write */
		elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
			   "ic-proxy TLS: %s: uv_write failed: %s",
			   peer->name, uv_strerror(ret));
		ic_proxy_peer_tls_on_write(&wreq->req, ret);
	}
}

/*
 * Flush handshake records, KeyUpdates, close_notify: output with no
 * packet attached.
 */
static void
ic_proxy_peer_tls_flush(ICProxyPeer *peer)
{
	if (peer->tls == NULL || (peer->state & IC_PROXY_PEER_STATE_CLOSING))
		return;
	ic_proxy_peer_tls_submit(peer, NULL, NULL, NULL);
}

/*
 * The write path of a TLS peer, see ic_proxy_peer_write.
 */
static void
ic_proxy_peer_tls_write(ICProxyPeer *peer, ICProxyPkt *pkt,
						ic_proxy_sent_cb callback, void *opaque)
{
	Assert(ic_proxy_tls_conn_handshake_done(peer->tls));

	if (!ic_proxy_tls_conn_write(peer->tls, pkt, pkt->len))
	{
		/* like a failed uv_write: complete the request, drop the peer */
		if (callback != NULL)
			callback(opaque, pkt, UV_EPIPE);
		ic_proxy_pkt_cache_free(pkt);
		ic_proxy_peer_shutdown(peer);
		return;
	}

	ic_proxy_peer_tls_submit(peer, pkt, callback, opaque);
}

/*
 * One handshake step with the ciphertext fed so far; flush what it wrote
 * and, when done, resume the role-specific HELLO path.
 */
static void
ic_proxy_peer_tls_step_handshake(ICProxyPeer *peer)
{
	ICProxyTlsHandshakeResult r = ic_proxy_tls_conn_handshake_step(peer->tls);

	if (r == IC_PROXY_TLS_HS_FATAL)
	{
		/* like a read error: drop the clients bound to this dbid, close */
		ic_proxy_peer_shutdown(peer);
		return;
	}

	ic_proxy_peer_tls_flush(peer);

	if (r != IC_PROXY_TLS_HS_DONE)
		return;

	if (peer->state & IC_PROXY_PEER_STATE_ACCEPTED)
		ic_proxy_peer_read_hello(peer);	/* arms the HELLO reader */
	else
	{
		Assert(peer->state & IC_PROXY_PEER_STATE_CONNECTED);
		ic_proxy_peer_client_send_hello(peer);
	}
}

/*
 * Hand decrypted plaintext to the current reader until OpenSSL needs more
 * ciphertext.  The reader is re-read on every iteration: it may switch
 * (HELLO ACK → DATA) or stop reading.
 */
static void
ic_proxy_peer_tls_drain_rx(ICProxyPeer *peer)
{
	bool		save_in_read = peer->tls_in_read;

	/* a reader re-armed by one of our callbacks must not start a nested loop */
	peer->tls_in_read = true;

	for (;;)
	{
		uv_read_cb	cb = peer->tls_real_read_cb;
		size_t		plain_size;
		char	   *plain;
		int			n;

		if (cb == NULL || (peer->state & IC_PROXY_PEER_STATE_CLOSING))
			break;

		plain = ic_proxy_pkt_cache_alloc(&plain_size);
		n = ic_proxy_tls_conn_read(peer->tls, plain, (int) plain_size);
		if (n > 0)
		{
			uv_buf_t	plain_buf = { plain, plain_size };

			cb((uv_stream_t *) &peer->tcp, (ssize_t) n, &plain_buf);
			/* the reader owns the buffer now */
			continue;
		}

		ic_proxy_pkt_cache_free(plain);
		if (n < 0)
		{
			/* close_notify or a fatal error: the reader sees EOF */
			uv_buf_t	empty = { NULL, 0 };

			cb((uv_stream_t *) &peer->tcp, UV_EOF, &empty);
		}
		/* else more ciphertext is needed */
		break;
	}

	peer->tls_in_read = save_in_read;
}

/*
 * The uv_read callback of a TLS peer: ciphertext in, handshake or
 * plaintext out.
 */
static void
ic_proxy_peer_tls_on_cipher_data(uv_stream_t *stream, ssize_t nread,
								 const uv_buf_t *buf)
{
	ICProxyPeer *peer = CONTAINER_OF((void *) stream, ICProxyPeer, tcp);

	if (unlikely(nread < 0))
	{
		uv_read_cb	cb = peer->tls_real_read_cb;
		uv_buf_t	empty = { NULL, 0 };

		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);

		/* no close_notify to a socket that is already gone */
		ic_proxy_tls_conn_remote_closed(peer->tls);

		if (cb != NULL)
		{
			/* the reader logs and shuts the peer down */
			cb(stream, nread, &empty);
			return;
		}

		if (nread != UV_EOF)
			elog(WARNING, "ic-proxy TLS: %s: failed to receive: %s",
				 peer->name, uv_strerror(nread));
		else
			elogif(gp_log_interconnect >= GPVARS_VERBOSITY_VERBOSE, LOG,
				   "ic-proxy TLS: %s: received EOF during the handshake",
				   peer->name);
		ic_proxy_peer_shutdown(peer);
		return;
	}
	else if (unlikely(nread == 0))
	{
		if (buf->base)
			ic_proxy_pkt_cache_free(buf->base);
		return;
	}

	ic_proxy_tls_conn_feed(peer->tls, buf->base, (int) nread);
	ic_proxy_pkt_cache_free(buf->base);

	peer->tls_in_read = true;

	if (!ic_proxy_tls_conn_handshake_done(peer->tls))
		ic_proxy_peer_tls_step_handshake(peer);

	/*
	 * Data that arrived with the handshake's last record, or plain data:
	 * deliver as long as a reader is armed.
	 */
	if (ic_proxy_tls_conn_handshake_done(peer->tls))
		ic_proxy_peer_tls_drain_rx(peer);

	peer->tls_in_read = false;

	/* anything OpenSSL wrote on its own while reading (KeyUpdate, alerts) */
	ic_proxy_peer_tls_flush(peer);
}
