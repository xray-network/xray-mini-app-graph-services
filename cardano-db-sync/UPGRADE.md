# Upgrade an existing testnet from db-sync 13.7.1.0

Upgrade one network at a time, starting with preprod. Run these commands from the repository root with the existing service `.env` files. Keep any project names and `--env-file` arguments you normally use so Compose reuses the same volumes.

Both networks use stable [cardano-node 11.2.4](https://github.com/IntersectMBO/cardano-node/releases/tag/11.2.4) and [db-sync 13.8.0.0](https://github.com/IntersectMBO/cardano-db-sync/releases/tag/13.8.0.0). Both keep the existing node config, database and LSM state. Startup applies five migrations to a 13.7.1.0 database. Allow time for epoch backfill and ledger replay.

**Preview limitation** — This stable pair targets protocol 11. It cannot follow Preview past the [protocol 12 fork](https://github.com/IntersectMBO/cardano-node/releases/tag/12.0.1). If you need a live Preview tip, defer that upgrade until a compatible stable release is available. The [Dijkstra network](../DIJKSTRA.md) is a separate chain with its own genesis.

## Prepare

Keep the existing `NETWORK`, `COMPOSE_PROJECT_NAME`, IDs, credentials and database name. Verify that the node ID equals `CARDANO_NODE_ID` in the other services and that Koios and db-sync target the same database. **Clear `RESTORE_SNAPSHOT`** in the db-sync environment for an existing database. The node config, db-sync state and database must belong to the same network.

```sh
git submodule update --init koios-tiny/koios/koios-artifacts
(cd cardano-node && docker compose config --images && docker compose pull)
(cd cardano-db-sync && docker compose config --images && docker compose pull)
```

Check the image tags against the versions above. Stop only the target network's services. Leave PostgreSQL running.

```sh
(cd koios-tiny && docker compose stop koios-tiny)
(cd ogmios && docker compose stop ogmios)
(cd cardano-db-sync && docker compose stop -t 300)
(cd cardano-node && docker compose stop -t 300)
```

Take a restorable backup of the network's PostgreSQL database, the db-sync `db-sync-data` volume (LSM state) and the node's `db` and `config` directories. Record the previous Git revision and image tags. Avoid `docker compose down -v`. Rebuilding Koios recreates the `grest` schema and clears its caches. Save any custom objects in that schema.

## Start and verify

```sh
(cd cardano-node && docker compose up -d && docker compose logs --tail=80 -f)
```

Wait for the node to open its socket and advance. Exit log following with Ctrl+C.

```sh
(cd cardano-db-sync && docker compose up -d && docker compose logs --tail=100 -f)
```

Wait for migrations to complete and block processing to resume. Expect stages 16 and 52. Check the network and latest block twice to confirm progress.

```sh
(cd cardano-db-sync && docker compose exec -T cardano-db-sync sh -c '
  export PGPASSWORD="$POSTGRES_PASSWORD"
  exec psql -X -v ON_ERROR_STOP=1 -h "$POSTGRES_HOST" -p "$POSTGRES_PORT" -U "$POSTGRES_USER" -d "$POSTGRES_DB"
' <<'SQL'
SELECT network_name, stage_one, stage_two FROM public.meta CROSS JOIN public.schema_version;
SELECT block_no, epoch_no, time FROM public.block ORDER BY id DESC LIMIT 1;
SQL
)
```

Restart Ogmios after the node opens its socket. Check its logs for compatibility with the upgraded node. Build Koios after the node config is in place because its image includes the genesis files and pinned Koios SQL.

```sh
(cd ogmios && docker compose up -d ogmios && docker compose logs --tail=40)
(cd koios-tiny && docker compose up -d --build --force-recreate koios-tiny && docker compose logs --tail=100 -f koios-tiny)
```

Check for SQL errors. The first index and cache builds can take time. After the scheduled jobs run, verify the era, epoch data and pool retirement trigger.

```sh
(cd koios-tiny && docker compose exec -T koios-tiny sh -c 'exec psql -X -v ON_ERROR_STOP=1 -d "$POSTGRES_DB"' <<'SQL'
SELECT * FROM grest.tip();
SELECT epoch_no, era, blk_count FROM grest.epoch_info() LIMIT 2;
SELECT epoch_no, protocol_major, protocol_minor FROM grest.epoch_params() LIMIT 2;
SELECT tgrelid::regclass FROM pg_trigger WHERE tgname = 'pool_info_retire_status_trigger';
SQL
)
```

The trigger should target `epoch_state`. Check that the Koios tip agrees with the database and that epoch results appear once the caches have populated.

## Rollback

Stop the same services. Restore the matching database, LSM state, node data and configuration from the backup before restarting the old versions. Check out the previous revision, update the submodule and rebuild Koios. Switching image tags alone cannot reverse migrations. A pre-Dijkstra node can only follow Preview up to the fork.
