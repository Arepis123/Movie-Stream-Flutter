# Local patches to dtorrent_task_v2 0.5.4

Vendored from pub.dev (BSD 3-Clause, see LICENSE) because magnet metadata
downloads never completed. Used by the iOS build only (Android uses libtorrent).

1. `lib/src/peer/extensions/extended_processor.dart` — `getExtendedEventNameById`
   resolved incoming BEP 10 extended messages with the *remote* id map first.
   Incoming messages use the ids *we* advertised, so e.g. a ut_metadata reply
   (our id 1) was dispatched as ut_pex (the peer's id 1) and dropped.
   Now checks the local map first.

2. `lib/src/metadata/metadata_downloader.dart` — `_processPeerDispose` never
   removed the peer from `_availablePeers`, so metadata requests kept going to
   disconnected peers. Now removes it and immediately re-queues owed pieces.

3. Same file — on a metadata request timeout the silent peer is dropped from
   `_availablePeers` (when others exist) so the retry goes to a different peer.

4. `lib/src/task.dart` — `_forwardPortIfAvailable` is disabled. UPnP discovery
   sends SSDP multicast; the send failure ("No route to host") escaped as an
   unhandled error and `task.start()` never returned. iOS also blocks multicast
   without the com.apple.developer.networking.multicast entitlement, and port
   forwarding cannot work behind a VPN.

5. `lib/src/task.dart` — LSD (local service discovery, multicast) is not
   started: `_lsd.start()` never completed, so `task.start()` hung forever.

6. `lib/src/torrent/torrent_parser.dart` — `_extractInfoDictBytes` found the
   info dict's end by counting raw 'd'/'e' bytes (including inside strings and
   binary piece hashes), so the info hash was wrong for real torrents. Replaced
   with a proper bencode walker.
