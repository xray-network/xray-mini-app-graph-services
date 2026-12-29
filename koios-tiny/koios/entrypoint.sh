#!/usr/bin/env bash

WORKDIR=$HOME
PGDATABASE=${POSTGRES_DB}

SHELLEY_GENESIS_JSON=${WORKDIR}/cardano-configurations/shelley-genesis.json
ALONZO_GENESIS_JSON=${WORKDIR}/cardano-configurations/alonzo-genesis.json
RPC_SCRIPTS_DIR=${WORKDIR}/rpc
CRON_SCRIPTS_DIR=${WORKDIR}/cron

echo "${POSTGRES_HOST}:${POSTGRES_PORT}:${POSTGRES_DB}:${POSTGRES_USER}:${POSTGRES_PASSWORD}" > $PGPASSFILE
chmod 0600 $PGPASSFILE

err_exit() {
  printf "${FG_RED}ERROR${NC}: ${1}\n" >&2
  echo -e "Exiting...\n" >&2
  pushd -0 >/dev/null && dirs -c
  exit 1
}

check_db_status() {
  if ! command -v psql &>/dev/null; then
    err_exit "We could not find 'psql' binary in \$PATH , please ensure you've followed the instructions below:\n ${DOCS_URL}/Appendix/postgres"
  fi
  if [[ -z ${PGPASSFILE} || ! -f "${PGPASSFILE}" ]]; then
    err_exit "PGPASSFILE env variable not set or pointing to a non-existing file: ${PGPASSFILE}\n ${DOCS_URL}/Build/dbsync"
  fi
  # Check the migrated database before resetting any existing Koios objects.
  local stage=52
  [[ $NETWORK == preview ]] && stage=58
  if [[ $(psql -XqtA -d "$PGDATABASE" -c "
      SELECT network_name FROM public.meta
      WHERE (SELECT stage_two FROM public.schema_version) >= $stage
        AND EXISTS (SELECT FROM public.epoch_param WHERE protocol_major >= 5)") != "$NETWORK" ]]; then
    err_exit "Expected $NETWORK after db-sync migrations (stage_two >= $stage) and Alonzo sync. Check POSTGRES_DB and db-sync logs."
  fi

  return 0
}

register_pg_cardano() {
  printf "\nRegistering PG_CARDANO extension if not exist..."
  psql "${PGDATABASE}" -qt -c "CREATE EXTENSION IF NOT EXISTS pg_cardano CASCADE;" &>/dev/null
  printf "\n  Done!"
}

reset_grest_schema() {
  printf "\nResetting grest schema if exists from previous installations..."
  local reset_sql_url="${RPC_SCRIPTS_DIR}/db-scripts/reset_grest.sql"
  if ! reset_sql=$(< $reset_sql_url); then
    err_exit "Failed to get reset grest SQL from ${reset_sql_url}."
  fi
  ! output=$(psql "${PGDATABASE}" -q <<<${reset_sql} 2>&1) && err_exit "${output}"
  printf "\n  Done!\n\n"
}

setup_db_basics() {
  local basics_sql_url="${RPC_SCRIPTS_DIR}/db-scripts/basics.sql"

  if ! basics_sql=$(< $basics_sql_url); then
    err_exit "Failed to get basic db setup SQL from ${basics_sql_url}"
  fi
  printf "\nAdding grest schema if missing and granting usage for web_anon..."
  ! output=$(psql "${PGDATABASE}" -v "ON_ERROR_STOP=1" -q <<<${basics_sql} 2>&1) && err_exit "${output}"
  return 0
}

insert_genesis_table_data() {
  local alonzo_genesis=$1
  shift
  local shelley_genesis=("$@")

  psql "${PGDATABASE}" -c "INSERT INTO grest.genesis VALUES (
    '${shelley_genesis[4]}', '${shelley_genesis[2]}', '${shelley_genesis[0]}',
    '${shelley_genesis[1]}', '${shelley_genesis[3]}', '${shelley_genesis[5]}',
    '${shelley_genesis[6]}', '${shelley_genesis[7]}', '${shelley_genesis[8]}',
    '${shelley_genesis[9]}', '${shelley_genesis[10]}', '${alonzo_genesis}'
  );" > /dev/null
}

populate_genesis_table() {
  read -ra SHGENESIS <<<$(jq -r '[
    .activeSlotsCoeff,
    .updateQuorum,
    .networkId,
    .maxLovelaceSupply,
    .networkMagic,
    .epochLength,
    .systemStart,
    .slotsPerKESPeriod,
    .slotLength,
    .maxKESEvolutions,
    .securityParam
    ] | @tsv' <"${SHELLEY_GENESIS_JSON}")
  ALGENESIS="$(jq -c . <"${ALONZO_GENESIS_JSON}")"

  insert_genesis_table_data "${ALGENESIS}" "${SHGENESIS[@]}"
  if [[ $NETWORK == preview ]]; then
    psql "$PGDATABASE" -Xq -v ON_ERROR_STOP=1 -c "
      INSERT INTO grest.era_map VALUES
      ('Basho', 'Dijkstra', 12, 0, 'Leios', 'Ouroboros Linear Leios', 'Dijkstra HF')" || err_exit "Failed to register Preview protocol 12"
  fi
}

setup_cron_jobs() {
  printf "\n\n  (Re)Deploying Cron jobs..."
  printf "\n\n    Execution jobs..."

  for cron_file in $CRON_SCRIPTS_DIR/*.sh; do
    cron_file_name=$(basename $cron_file)
    cron_file_name_no_ext=${cron_file_name%.*}

    [[ ${PGDATABASE} != cexplorer ]] && sed -e "s@DB_NAME=.*@DB_NAME=${PGDATABASE}@" -i "$cron_file"
    sed -i "2i HOME=${WORKDIR}\n" "$cron_file"

    printf "\n      Updating Cron Variables:   \e[32m$cron_file_name_no_ext\e[0m"

    if [[ $cron_file_name_no_ext == "asset-registry-update" ]]; then
      if [[ $NETWORK == "mainnet" ]]
      then
        printf "\n        Custom Rule: Mainnet registry ENV updated!"
        [[ -d "${HOME}/git/cnode-token-registry" ]] && find "${HOME}/git/cnode-token-registry" -mindepth 2 -maxdepth 2 -type f -name "*.json" -exec touch {} +
      else
        printf "\n        Custom Rule: Testnet registry ENV updated!"
        sed -e "s@CNODE_VNAME=.*@CNODE_VNAME=cnode@" \
          -e "s@TR_URL=.*@TR_URL=https://github.com/input-output-hk/metadata-registry-testnet@" \
          -e "s@TR_SUBDIR=.*@TR_SUBDIR=registry@" \
          -i "${CRON_SCRIPTS_DIR}/asset-registry-update.sh"
      fi
      continue
    fi
  done

#  pkill -f crond
#  crond -b -l 8
}

deploy_rpc() {
  local rpc_sql_path=${1}

  if [[ "$rpc_sql_path" == *"*"* ]] || [[ ! -f "$rpc_sql_path" ]]; then
    printf "\n      \e[33mFolder is empty\e[0m (No SQL files found)"
    return 0
  fi

  # Since db-sync 13.7.2.1, public.epoch is a read-only view.
  [[ $rpc_sql_path == */epoch/epoch_summary_corrections_update.sql ]] && return 0

  local rpc_sql=$(< $rpc_sql_path)

  printf "\n      Deploying Function :   \e[32m$(basename ${rpc_sql_path})\e[0m"
  ! output=$(psql "${PGDATABASE}" -v "ON_ERROR_STOP=1" -q <<<${rpc_sql} 2>&1) && printf "\n        \e[31mERROR\e[0m: ${output}"
}

deploy_rpcs() {
  for d in $RPC_SCRIPTS_DIR/*/; do
    if [[ $(basename $d) == 'db-scripts' ]] || [[ $(basename $d) == 'v0' ]] || [[ $(basename $d) == 'extra-rpc' ]]; then
      printf "\n\n    Skipping unnecessary subdir \"$(basename $d)\""
    else
      printf "\n\n    Execution pSQL from subdir \"$(basename $d)\""
      for f in $d*.sql; do
        deploy_rpc $f
      done
    fi
  done

  printf "\n\n    Execution pSQL \"/extra-rpc\" scripts after Koios RPCs init"
  for f in ${RPC_SCRIPTS_DIR}/extra-rpc/*.sql; do
    deploy_rpc $f
  done
}

deploy_query_updates() {
  printf "\n\n(Re)Deploying Postgres RPCs/views/schedule..."
  printf "\n\n  (Re)Deploying GRest objects to DBSync..."

  populate_genesis_table
  deploy_rpcs
  setup_cron_jobs

  printf "\n\nAll RPC functions successfully added to DBSync!"
}

deploy_koios() {
  check_db_status

  register_pg_cardano
  reset_grest_schema
  setup_db_basics
  deploy_query_updates

  touch .success
  printf "\n\nSERVICES INSTALLED! ALL GOOD!\n\n\n"
}

# Check if success installation file not exist, and run the installation
[[ ! -e .success ]] && deploy_koios

pkill -f crond
crond -b -l 8
postgrest ${WORKDIR}/postgrest.conf
