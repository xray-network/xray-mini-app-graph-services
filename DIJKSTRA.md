# Dijkstra testnet

This stack follows the [public Dijkstra testnet](https://book.play.dev.cardano.org/adv-dijkstra.html) with network magic **6**. It starts with a new database and follows the transition from Conway to Dijkstra at **epoch 14**, November 1, 2026 at 00:00 UTC. Preprod and Preview keep their own configurations and data.

The [node files](cardano-node/config/dijkstra) come from the [Cardano Operations Book](https://book.play.dev.cardano.org/adv-dijkstra.html) environment `environments-pre/dijkstra`. The only change to the published configuration is an explicit `TestDijkstraHardForkAtEpoch` of 14. All five genesis files and their hashes are unchanged. The published v2 configuration enables experimental protocols and hard forks on node 11.2.4. [DB Sync 13.8.0.0](https://github.com/IntersectMBO/cardano-db-sync/blob/13.8.0.0/cardano-db-sync/src/Cardano/DbSync/Config/Cardano.hs) reads the same fork settings. This network has its own genesis and peers, distinct from the Preview protocol 12 release.

## Start a separate stack

Run from the repository root with the shared PostgreSQL service running. Use the existing PostgreSQL credentials in `.env.dijkstra`. The example assumes a new instance with ID 1 and available host ports. Use the same ID for the node and its consumers. Keep the separate project names below to isolate the Compose volumes and containers.

```sh
git submodule update --init koios-tiny/koios/koios-artifacts
cp -n .env.dijkstra.example .env.dijkstra
```

After filling in credentials, start the node. It copies missing files to `volumes/cardano-node-dijkstra-1/config` and keeps existing files on restart.

```sh
docker compose --env-file .env.dijkstra -p dijkstra-node -f cardano-node/docker-compose.yml up -d
docker compose --env-file .env.dijkstra -p dijkstra-node -f cardano-node/docker-compose.yml logs --tail=80 -f
```

Once the socket opens and the node is syncing, exit log following with Ctrl+C. Start db-sync and Ogmios. Leave `RESTORE_SNAPSHOT` empty. The default database name is `db-sync-dijkstra-1`.

```sh
docker compose --env-file .env.dijkstra -p dijkstra-sync -f cardano-db-sync/docker-compose.yml up -d
docker compose --env-file .env.dijkstra -p dijkstra-ogmios -f ogmios/docker-compose.yml up -d
docker compose --env-file .env.dijkstra -p dijkstra-sync -f cardano-db-sync/docker-compose.yml logs --tail=80 -f
```

Once db-sync has populated `epoch_param`, build Koios. The proxy uses Ogmios's container port 1337. The host mapping remains 13376.

```sh
OGMIOS_PORT=1337 docker compose --env-file .env.dijkstra -p dijkstra-koios -f koios-tiny/docker-compose.yml up -d --build
```

## Verify the fork

After syncing through epoch 14, confirm the database reports network `dijkstra`, protocol 11 at epoch 13, protocol 12 at epoch 14, and a Dijkstra tip.

```sh
docker compose --env-file .env.dijkstra -p dijkstra-koios -f koios-tiny/docker-compose.yml exec -T koios-tiny sh -c 'exec psql -X -v ON_ERROR_STOP=1 -d "$POSTGRES_DB"' <<'SQL'
SELECT network_name FROM public.meta;
SELECT epoch_no, protocol_major FROM public.epoch_param WHERE epoch_no IN (13, 14) ORDER BY epoch_no;
SELECT * FROM grest.tip();
SQL
```

If the node stops advancing, check the node logs and the [published topology](https://book.play.dev.cardano.org/environments-pre/dijkstra/topology.json). This experimental network depends on its public relays. Keep its volumes separate even if those relays are unavailable.
