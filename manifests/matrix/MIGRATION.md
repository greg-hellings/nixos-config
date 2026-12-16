# Dendrite -> Zendrite migration runbook

Zendrite is a maintained fork of Dendrite (https://codefloe.com/pat-s/zendrite).
It upgrades the existing `matrix` Postgres database in place. The server name,
signing key and user IDs all stay the same.

## Why

On 2026-12-15, during jeremiah's I/O hang, Dendrite 0.15.2's embedded NATS
logged `nats: disconnected during fetch` and every pull consumer returned for
good. In Dendrite, a worker that returns is never restarted. The roomserver
kept storing events, but the sync API stopped at 16:26 UTC and clients saw no
new messages for about 26 hours, until the pod was restarted by hand.

The Zendrite fixes for this failure:
- Disconnect, reconnecting, leadership-change and no-responder fetch errors are
  treated as transient and retried. Any other unknown error is retried with
  backoff and no longer kills the worker (`setup/jetstream/helpers.go`,
  `IsTransientFetchError`).
- #449 (v3.4.0): consumer acks/naks have deadlines, so a lost reply can't stall
  a consumer.
- #448 (v3.4.0): keepalives survive a lost progress reply.
- #472 (v3.4.0): batched state writes, so one large room no longer holds up the
  sync consumer for minutes.
- #746 (v3.10.1): servers with more than 1000 active rooms no longer break
  createRoom or restarts.
- v3.7 to v3.8: rooms whose stored state went wrong get repaired, rejected
  events are rechecked, and missing auth/prev events are fetched. Those are the
  "missing state / unable to find power level event" warnings that the 0upti.me
  and nixos.org rooms produce thousands of times a day.

## Before merging

1. Make a fresh CNPG backup (the daily `postgres-backup` also works):
   `kubectl -n db create -f - <<<'{"apiVersion":"postgresql.cnpg.io/v1","kind":"Backup","metadata":{"name":"pre-zendrite"},"spec":{"cluster":{"name":"postgres"},"method":"plugin","pluginConfiguration":{"name":"barman-cloud.cloudnative-pg.io"}}}'`
   Copy the method and plugin settings from an existing Backup object if they differ.
2. Check free space. The first start compacts `syncapi_output_room_events`
   (currently about 1 GB). The postgres PVC is 110Gi, so this is fine.
3. Optional: decide on `room_server.auto_purge_empty_rooms`. This PR sets it to
   `never`. Once Zendrite is up, review `GET /_zendrite/admin/emptyRooms` and
   switch to the default (`on_all_forgotten`) if the list looks right.

## Rollout

1. Merge, then `kubectl apply -k manifests` (or `-k manifests/matrix`).
   - The ExternalSecret re-renders `dendrite-config` with `zendrite.yaml`.
   - The PVC `zendrite-data` gets created.
   - The Recreate strategy stops Dendrite before Zendrite starts.
2. Watch it come up:
   `kubectl -n matrix logs -f deploy/dendrite`
   Expect the schema migration (`dendrite_version` gets renamed to
   `zendrite_version`) and then `Starting external listener on :8008`. The
   startup probe allows 30 minutes.
3. Check it:
   - `curl -s https://matrix.thehellings.com/_matrix/client/versions` returns 200.
   - `curl -s https://matrix.thehellings.com/_matrix/federation/v1/version` shows Zendrite 4.0.0.
   - Send a message in a DM and confirm it arrives on another client.
   - Check that the haproxy `matrix` backend is all 200s.
4. The old JetStream data was never persisted, so there's nothing to clean up.
   Zendrite builds new `Zendrite*` streams from the database.
5. Optionally reclaim the space freed by the compaction (this locks the table
   briefly, so run it in a quiet window):
   `VACUUM FULL syncapi_output_room_events;`

## Rollback

Zendrite's schema migrations are one-way, so restore from the pre-migration
CNPG backup rather than just putting back the Dendrite image:
1. `kubectl -n matrix scale deploy/dendrite --replicas=0`
2. Restore the `matrix` database from the `pre-zendrite` backup (CNPG
   recovery into the `postgres` cluster or a new one).
3. `git revert` this PR and `kubectl apply -k manifests/matrix`.

## Follow-ups (not in this PR)

- haproxy on linode still health-checks `/`. It could check
  `/_zendrite/monitor/health` through the `matrix.k3s` ingress instead.
- Expose `/metrics` (`zendrite_jetstream_consumer_pending_messages`,
  `..._last_ack_timestamp_seconds`) on an internal-only port and alert when
  pending > 0 while the last ack is older than 10 minutes. That alert would
  have caught the Dec 15 stall within minutes. Today `/metrics` is served on
  the public listener, so it stays disabled.
- Zendrite's built-in HA (Kubernetes Lease, external NATS cluster) is now
  supported, if a second replica ever becomes worth having.
