# Update Preview on an existing server

Keep each service’s current `.env`, Compose project name, node ID and database name. Use the existing checkout so the same volumes are mounted. The updater expects installed Preview containers for cardano-node, db-sync, Ogmios and Koios Tiny, plus Bash, jq, Git and Docker Compose. It leaves Preprod and shared PostgreSQL running.

**Before starting**, have a restorable backup of the Preview database, db-sync ledger volume and node data. Allow free space for the block table rewrite. The updater backs up node configuration only. Run it in tmux if your SSH connection might drop during the Ogmios build.

From the repository root, run

```sh
./update-preview
```

If your existing Preview files are named `.env.preview-1` in each service directory, use `./update-preview .env.preview-1` instead. No new environment variables are required.

The updater checks container ownership, node paths, ledger volume and database identity. It disables snapshot restore for this run and finishes pulls and builds before stopping Preview. On first upgrade it saves the old node JSON files under `config/before-node-12.*`, installs the [12.0.1 Preview configuration](https://book.play.dev.cardano.org/env-preview.html) and keeps your topology. Review any custom node settings against the backup.

[Image pins](../cardano-images.yml) select node 12.0.1 and [db-sync preview-12](https://github.com/IntersectMBO/cardano-db-sync/releases/tag/preview-12) for `NETWORK=preview`. Ogmios builds the pinned [node 12 integration PR](https://github.com/IntersectMBO/ogmios/pull/104). Preview builds apply [Koios SQL type fixes](https://github.com/cardano-community/koios-artifacts/commit/b37b3b6f097e9e39374ca70385670775b0e0e705) to the bundled v1.4.3 RPCs, leaving the submodule unchanged.

Migrations and catch-up continue after the command returns. Koios may restart until the database reaches stage 58. Its initialization recreates the Preview `grest` schema and caches. Check that the block height advances, the schema reaches stages 17 and 58, and the tip shows protocol 12 after epoch 1525 begins. Use the same `--env-file` argument for logs if applicable.

```sh
(cd cardano-db-sync && docker compose logs -f --tail=80 cardano-db-sync)
```

## Manual stable upgrade for Preprod

The following procedure is independent of the Preview update. Skip it if Preprod is already healthy. Run from the repository root in the Preprod deployment with the original project names and environment files.

Preprod uses [cardano-node 11.2.4](https://github.com/IntersectMBO/cardano-node/releases/tag/11.2.4) and [db-sync 13.8.0.0](https://github.com/IntersectMBO/cardano-db-sync/releases/tag/13.8.0.0). Startup applies five migrations from 13.7.1.0.

### Prepare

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

### Start and verify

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

Stop the same services. Restore the matching database, LSM state, node data and configuration from the backup before restarting the old versions. Check out the previous revision, update the submodule and rebuild Koios. Switching image tags alone cannot reverse migrations.
